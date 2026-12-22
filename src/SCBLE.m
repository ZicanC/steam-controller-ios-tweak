// SCBLE — the Bluetooth LE link to the 2026 Steam Controller (CoreBluetooth central).
//
// One controller at a time, driven by a small state machine (docs/spec/00-consolidated.md,
// section 2). Everything below runs on one private serial queue:
//
//   S0 idle         wait for the central manager to report "powered on"
//   S1 finding      every 5 s: remembered identifier, then peripherals the system already
//                   holds a connection to, then (once) a 20 s unfiltered scan
//   S2 connecting   connectPeripheral: with no timeout; a pending connect is also how the
//                   link comes back after the controller was switched off. A candidate
//                   whose attempt fails is kept and connected again by the next S1 pass;
//                   an unnamed peripheral taken on trial gets one attempt only
//   S3 discovering  services, then the characteristics of the Valve service (5 s watchdog
//                   per step)
//   S4 subscribing  setNotifyValue:YES, re-issued every second until the first state
//                   report. Nothing is written to the controller for the first
//                   `writeBeforeReady` seconds (3). If no report has come by then, the
//                   maintenance message is written anyway and repeated every 2 s: a
//                   controller that iPadOS holds as a keyboard ("lizard mode") may send no
//                   reports until that mode is switched off.
//   S5 ready        first 45-byte state report. From here on the maintenance message
//                   (lizard mode off + IMU on) is written now and every 2 s, and SCCore is
//                   told the time five times a second so it notices reports stopping.
//
// Input reports are handed to SCCore unparsed, tagged by the characteristic they arrived on.
//
// The discovery recipe (system-connected peripherals filtered by name, an unfiltered timed
// scan, re-issuing setNotifyValue: until the first report and treating that report as
// "pairing accepted", the high-priority serial queue, the UUID-to-report-id rule) follows
// Valve's CoreBluetooth backend in SDL, src/hidapi/ios/hid.m (Copyright (C) 2021 Valve
// Corporation, zlib licence). The behaviour is ported; the code is not.
//
// Nothing here has been run against a real controller yet. Every step that depends on
// hardware (GATT table, property bits, write length, pairing behaviour, report rate) is
// written to the log so one run on the iPad answers it.

#import "SCBLE.h"

#import <CoreBluetooth/CoreBluetooth.h>
#import <os/lock.h>
#import <stdatomic.h>

#import "SCConfig.h"
#import "SCCore.h"
#import "SCLog.h"
#import "SCProtocol.h"

#pragma mark - Timing

static const NSTimeInterval kFindInterval          = 5.0;    // S1 repeat period
static const NSTimeInterval kScanDuration          = 20.0;   // one timed scan
static const NSTimeInterval kDiscoveryTimeout      = 5.0;    // watchdog per S3 step
static const NSTimeInterval kNotifyRetryInterval   = 1.0;    // S4 setNotifyValue: retry
static const NSTimeInterval kInputChoiceWindow     = 1.0;    // 7A vs 7C decision window
static const NSTimeInterval kMaintenanceMinGap     = 0.5;    // on-request maintenance rate limit
static const NSTimeInterval kImuCheckDelay         = 0.5;    // "did the IMU start" check after a write
static const NSTimeInterval kRumbleResendInterval  = 0.040;  // firmware stops rumble after ~50 ms
static const NSTimeInterval kRumbleAckTimeout      = 1.0;    // give up waiting for a rumble write result
static const NSTimeInterval kShortLivedLink        = 2.0;    // a link shorter than this is not re-armed at once
static const NSTimeInterval kReportStallWarning    = 3.0;    // READY but no reports for this long
static const NSTimeInterval kWriteResultTimeout    = 32.0;   // ATT closes a request after 30 s; no result comes later
static const NSTimeInterval kSilenceTickInterval   = 0.05;   // SCCoreNoteSilence period while READY
static const NSTimeInterval kBatteryPatience       = 3.0;    // READY this long without a battery report: read it
static const NSTimeInterval kWriteBeforeReadyDefault = 3.0;  // config writeBeforeReady
static const NSTimeInterval kWriteBeforeReadyMin   = 1.0;    // shorter would beat the first report of a healthy link
static const NSTimeInterval kWriteBeforeReadyMax   = 3600.0; // longer is "never" in practice; also keeps the timer arithmetic in range
static const NSTimeInterval kUnsubscribedWriteGrace = 30.0;  // S4 fallback wait while no subscription is acknowledged

static const NSUInteger kVerboseWriteResults       = 10;     // write results logged one by one per link
static const NSUInteger kMaxPendingFeatureWrites   = 4;      // unacknowledged writes before skipping
static const NSUInteger kMaxLoggedStrangers        = 24;     // non-matching advertisers named per scan

// Feature write lengths tried in order; 0 stands for "the message without padding".
static const NSUInteger kFeatureLadder[] = { 64, 63, 62, 0 };
static const NSInteger  kFeatureLadderSteps = (NSInteger)(sizeof(kFeatureLadder) / sizeof(kFeatureLadder[0]));

#pragma mark - Small helpers

typedef NS_ENUM(NSInteger, SCLinkState) {
    SCLinkIdle = 0,                     // S0
    SCLinkFinding,                      // S1
    SCLinkConnecting,                   // S2
    SCLinkDiscoveringServices,          // S3
    SCLinkDiscoveringCharacteristics,   // S3
    SCLinkSubscribing,                  // S4
    SCLinkReady,                        // S5
};

static NSString *SCLinkStateName(SCLinkState state)
{
    switch (state) {
        case SCLinkIdle:                       return @"idle";
        case SCLinkFinding:                    return @"finding";
        case SCLinkConnecting:                 return @"connecting";
        case SCLinkDiscoveringServices:        return @"discoveringServices";
        case SCLinkDiscoveringCharacteristics: return @"discoveringCharacteristics";
        case SCLinkSubscribing:                return @"subscribing";
        case SCLinkReady:                      return @"ready";
    }
    return @"?";
}

static NSString *SCCentralStateName(CBManagerState state)
{
    switch (state) {
        case CBManagerStateUnknown:      return @"unknown";
        case CBManagerStateResetting:    return @"resetting";
        case CBManagerStateUnsupported:  return @"unsupported";
        case CBManagerStateUnauthorized: return @"unauthorized";
        case CBManagerStatePoweredOff:   return @"poweredOff";
        case CBManagerStatePoweredOn:    return @"poweredOn";
    }
    return [NSString stringWithFormat:@"state%ld", (long)state];
}

// What a CBManagerAuthorization value means, for the log. Nothing here says which app the
// system's prompt names: under LiveContainer that is an open question the owner answers by
// looking at the prompt.
static NSString *SCAuthorizationMeaning(CBManagerAuthorization authorization)
{
    switch (authorization) {
        case CBManagerAuthorizationNotDetermined:
            return @"not determined: nobody has answered the Bluetooth permission prompt yet; the system may show it now";
        case CBManagerAuthorizationRestricted:
            return @"restricted: Bluetooth use is blocked by Screen Time or a management profile";
        case CBManagerAuthorizationDenied:
            return @"denied: Bluetooth permission was refused; it can be allowed in Settings > Privacy & Security > Bluetooth";
        case CBManagerAuthorizationAllowedAlways:
            return @"allowed";
    }
    return @"a value this build does not know";
}

static NSString *SCPeripheralStateName(CBPeripheralState state)
{
    switch (state) {
        case CBPeripheralStateDisconnected:  return @"disconnected";
        case CBPeripheralStateConnecting:    return @"connecting";
        case CBPeripheralStateConnected:     return @"connected";
        case CBPeripheralStateDisconnecting: return @"disconnecting";
    }
    return [NSString stringWithFormat:@"state%ld", (long)state];
}

static NSString *SCPropertiesDescription(CBCharacteristicProperties properties)
{
    static const struct { CBCharacteristicProperties bit; const char *name; } kBits[] = {
        { CBCharacteristicPropertyBroadcast,                  "broadcast" },
        { CBCharacteristicPropertyRead,                       "read" },
        { CBCharacteristicPropertyWriteWithoutResponse,       "writeNoResponse" },
        { CBCharacteristicPropertyWrite,                      "write" },
        { CBCharacteristicPropertyNotify,                     "notify" },
        { CBCharacteristicPropertyIndicate,                   "indicate" },
        { CBCharacteristicPropertyAuthenticatedSignedWrites,  "signedWrite" },
        { CBCharacteristicPropertyExtendedProperties,         "extended" },
        { CBCharacteristicPropertyNotifyEncryptionRequired,   "notifyNeedsEncryption" },
        { CBCharacteristicPropertyIndicateEncryptionRequired, "indicateNeedsEncryption" },
    };
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (size_t i = 0; i < sizeof(kBits) / sizeof(kBits[0]); i++) {
        if (properties & kBits[i].bit) {
            [names addObject:@(kBits[i].name)];
        }
    }
    return [NSString stringWithFormat:@"0x%03lX [%@]", (unsigned long)properties, [names componentsJoinedByString:@" "]];
}

static BOOL SCErrorIsATT(NSError *error)
{
    return [error.domain isEqualToString:CBATTErrorDomain];
}

// ATT errors that mean "this link is not paired / encrypted (yet)".
static BOOL SCErrorIsSecurity(NSError *error)
{
    if (!SCErrorIsATT(error)) {
        return NO;
    }
    switch (error.code) {
        case CBATTErrorInsufficientAuthentication:
        case CBATTErrorInsufficientAuthorization:
        case CBATTErrorInsufficientEncryptionKeySize:
        case CBATTErrorInsufficientEncryption:
            return YES;
        default:
            return NO;
    }
}

static BOOL SCErrorIsPairingRemoved(NSError *error)
{
    return [error.domain isEqualToString:CBErrorDomain] && error.code == CBErrorPeerRemovedPairingInformation;
}

// Domain, code, symbolic name and, where the user can do something about it, what to do.
static NSString *SCErrorDescription(NSError *_Nullable error)
{
    if (!error) {
        return @"no error";
    }
    const char *name = NULL;
    const char *advice = NULL;
    static const char *kPairAgain =
        "the link is not paired or not encrypted: accept the pairing request on the iPad; if none "
        "appears, forget the controller in Settings > Bluetooth and pair it again";
    if (SCErrorIsATT(error)) {
        switch (error.code) {
            case CBATTErrorInvalidHandle:                 name = "invalid handle"; break;
            case CBATTErrorReadNotPermitted:              name = "read not permitted"; break;
            case CBATTErrorWriteNotPermitted:             name = "write not permitted"; break;
            case CBATTErrorInvalidPdu:                    name = "invalid PDU"; break;
            case CBATTErrorInsufficientAuthentication:    name = "insufficient authentication"; advice = kPairAgain; break;
            case CBATTErrorRequestNotSupported:           name = "request not supported"; break;
            case CBATTErrorInvalidOffset:                 name = "invalid offset (value longer than the attribute)"; break;
            case CBATTErrorInsufficientAuthorization:     name = "insufficient authorization"; advice = kPairAgain; break;
            case CBATTErrorPrepareQueueFull:              name = "prepare queue full"; break;
            case CBATTErrorAttributeNotFound:             name = "attribute not found"; break;
            case CBATTErrorAttributeNotLong:              name = "attribute not long"; break;
            case CBATTErrorInsufficientEncryptionKeySize: name = "insufficient encryption key size"; advice = kPairAgain; break;
            case CBATTErrorInvalidAttributeValueLength:   name = "invalid attribute value length"; break;
            case CBATTErrorUnlikelyError:                 name = "unlikely error"; break;
            case CBATTErrorInsufficientEncryption:        name = "insufficient encryption"; advice = kPairAgain; break;
            case CBATTErrorUnsupportedGroupType:          name = "unsupported group type"; break;
            case CBATTErrorInsufficientResources:         name = "insufficient resources"; break;
            default: break;
        }
        return [NSString stringWithFormat:@"ATT error 0x%02lX (%s) \"%@\"%s%s", (long)error.code, name ? name : "unnamed",
                error.localizedDescription, advice ? " - " : "", advice ? advice : ""];
    }
    if ([error.domain isEqualToString:CBErrorDomain]) {
        switch (error.code) {
            case CBErrorInvalidParameters:      name = "invalid parameters"; break;
            case CBErrorInvalidHandle:          name = "invalid handle"; break;
            case CBErrorNotConnected:           name = "not connected"; break;
            case CBErrorOutOfSpace:             name = "out of space"; break;
            case CBErrorOperationCancelled:     name = "operation cancelled"; break;
            case CBErrorConnectionTimeout:
                name = "connection timeout";
                advice = "the controller was switched off or went out of range; the link is re-armed and comes back by itself";
                break;
            case CBErrorPeripheralDisconnected:
                name = "peripheral disconnected";
                advice = "the controller closed the link (switched off or idle); the link is re-armed and comes back by itself";
                break;
            case CBErrorUUIDNotAllowed:         name = "UUID not allowed"; break;
            case CBErrorConnectionFailed:       name = "connection failed"; break;
            case CBErrorConnectionLimitReached:
                name = "connection limit reached";
                advice = "too many Bluetooth LE accessories are connected: disconnect one in Settings > Bluetooth";
                break;
            case CBErrorUnknownDevice:          name = "unknown device"; break;
            case CBErrorOperationNotSupported:  name = "operation not supported"; break;
            case CBErrorPeerRemovedPairingInformation:
                name = "peer removed pairing information";
                advice = "the controller no longer knows this iPad: forget the controller in Settings > Bluetooth and pair again";
                break;
            case CBErrorEncryptionTimedOut:
                name = "encryption timed out";
                advice = "if this repeats, forget the controller in Settings > Bluetooth and pair again";
                break;
            case CBErrorTooManyLEPairedDevices:
                name = "too many paired LE devices";
                advice = "remove unused devices in Settings > Bluetooth, then pair the controller again";
                break;
            default: break;
        }
        return [NSString stringWithFormat:@"CoreBluetooth error %ld (%s) \"%@\"%s%s", (long)error.code, name ? name : "unnamed",
                error.localizedDescription, advice ? " - " : "", advice ? advice : ""];
    }
    return [NSString stringWithFormat:@"%@ error %ld \"%@\"", error.domain, (long)error.code, error.localizedDescription];
}

static NSString *SCPeripheralDescription(CBPeripheral *_Nullable peripheral)
{
    if (!peripheral) {
        return @"(none)";
    }
    NSString *name = peripheral.name;
    return [NSString stringWithFormat:@"%@ %@", name ? [NSString stringWithFormat:@"\"%@\"", name] : @"(no name)",
            peripheral.identifier.UUIDString];
}

// CoreBluetooth hands out one CBPeripheral object per device and central, but nothing
// documents that, so identity is decided by the identifier.
static BOOL SCSamePeripheral(CBPeripheral *_Nullable a, CBPeripheral *_Nullable b)
{
    if (!a || !b) {
        return NO;
    }
    return a == b || [a.identifier isEqual:b.identifier];
}

// The first eight hex digits tell the Valve characteristics apart. A 16-bit UUID prints as
// four digits, so it is returned whole.
static NSString *SCShortUUID(CBUUID *uuid)
{
    NSString *text = uuid.UUIDString;
    return text.length > 8 ? [text substringToIndex:8] : text;
}

static void SCTimerCancel(dispatch_source_t __strong *timer)
{
    if (*timer) {
        dispatch_source_cancel(*timer);
        *timer = nil;
    }
}

static const char *SCFeatureName(SCFeatureMessage message)
{
    switch (message) {
        case SCFeatureMaintenance:          return "maintenance (lizard off + IMU on)";
        case SCFeatureLizardOff:            return "lizard off";
        case SCFeatureImuOff:               return "IMU off";
        case SCFeatureClearDigitalMappings: return "clear digital mappings";
        case SCFeatureLizardOffWatchdogOff: return "lizard off + watchdog off";
        case SCFeatureSetDefaultMappings:   return "set default mappings";
        case SCFeatureLoadDefaultSettings:  return "load default settings";
        case SCFeatureCount:                break;
    }
    return "unknown";
}

#pragma mark - SCBLEPendingWrite

// A feature write whose result has not been reported yet. CoreBluetooth reports results in
// the order the writes were issued, so a FIFO of these pairs each result with its write.
@interface SCBLEPendingWrite : NSObject
@property (nonatomic) SCFeatureMessage message;
@property (nonatomic) NSUInteger length;
@property (nonatomic) NSInteger ladderStep;
@property (nonatomic) double sentAt;
@property (nonatomic) BOOL beforeReady;     // written in S4 by the writeBeforeReady fallback
@property (nonatomic, copy) NSString *reason;
@end

@implementation SCBLEPendingWrite
@end

#pragma mark - SCBLELink

typedef NS_ENUM(NSInteger, SCInputPreference) {
    SCInputAuto = 0,
    SCInputOnlyA,       // config input=45
    SCInputOnlyB,       // config input=47
};

typedef NS_ENUM(NSInteger, SCFeatureLengthMode) {
    SCFeatureLengthLadder = 0,  // 64 -> 63 -> 62 -> unpadded, driven by write errors
    SCFeatureLengthFixed,
    SCFeatureLengthUnpadded,
};

@interface SCBLELink : NSObject <CBCentralManagerDelegate, CBPeripheralDelegate>
- (void)start;
- (void)requestMaintenance;
- (void)setRumbleLow:(uint16_t)low high:(uint16_t)high;
- (void)padPulse:(SCPadSide)pad on:(uint16_t)onMicros off:(uint16_t)offMicros repeat:(uint16_t)repeat;
- (NSString *)statusLine;
@end

@implementation SCBLELink {
    dispatch_queue_t _queue;
    CBCentralManager *_central;

    // Config, read once in -init.
    SCInputPreference _inputPreference;
    BOOL _linuxInit;
    BOOL _restoreOnExit;
    BOOL _subscribeAll;
    NSTimeInterval _maintenanceInterval;
    NSTimeInterval _writeBeforeReady;       // 0 = never write before the first report
    NSTimeInterval _rescanInterval;
    NSString *_namePrefix;
    SCFeatureLengthMode _featureLengthMode;
    NSUInteger _featureFixedLength;
    NSInteger _featureWriteTypeOverride;    // -1 = from the property bits

    // CBUUIDs, built once.
    CBUUID *_uuidService, *_uuidInputA, *_uuidInputB, *_uuidFeature, *_uuidBattery, *_uuidRumble, *_uuidPulse;
    NSArray<CBUUID *> *_systemConnectedFilter;

    // State machine. Touched on _queue only.
    SCLinkState _state;
    uint64_t _linkGeneration;               // bumped whenever the current link is torn down
    CBPeripheral *_peripheral;              // the one candidate / link; retained while a connect is outstanding
    BOOL _peripheralIsPresent;              // seen connected to the system or advertising (not just remembered)
    BOOL _connectOwed;                      // no connect is outstanding on _peripheral; the next find pass issues one
    BOOL _peripheralOnTrial;                // unnamed candidate that has not shown the Valve service yet
    NSUUID *_savedIdentifier;
    NSMutableSet<NSUUID *> *_rejected;      // candidates that turned out not to be the controller
    double _connectIssuedAt;
    double _connectedAt;
    double _readyAt;
    BOOL _coreReady;                        // SCCoreSetLinkReady(YES) is in effect
    BOOL _shuttingDown;                     // the app is terminating; write nothing more
    dispatch_source_t _silenceTimer;        // SCCoreNoteSilence while _coreReady
    double _backgroundedAt;                 // 0 while the app is in the foreground
    double _backgroundLongestWritePause;    // longest time between two maintenance writes since _backgroundedAt

    // S1.
    dispatch_source_t _findTimer;
    uint64_t _findPasses;
    NSMutableSet<NSUUID *> *_perServiceProbed;  // acceptable peripherals the one-service-at-a-time query has covered
    BOOL _scanCredit;                       // one scan is owed (power-on, app became active)
    BOOL _scanning;
    double _nextRescanAt;
    dispatch_source_t _scanTimer;
    NSUInteger _scanSeen, _scanStrangersLogged;

    // S3 / S4.
    dispatch_source_t _watchdogTimer;
    dispatch_source_t _notifyTimer;
    NSUInteger _notifyAttempts;
    NSArray<CBCharacteristic *> *_subscriptions;
    double _subscribingSince;

    // S4 fallback: the maintenance message written before the first report (writeBeforeReady).
    dispatch_source_t _earlyWriteTimer;
    BOOL _earlyWritesStarted;               // feature writes are allowed in S4 on this link
    uint64_t _earlyWritesSent, _earlyWritesAcked, _earlyWritesFailed;
    double _firstEarlyWriteAt, _lastEarlyWriteAt;

    // Characteristics of the current link.
    CBCharacteristic *_inputA, *_inputB, *_feature, *_battery, *_rumble, *_pulse;
    CBCharacteristic *_activeInput;
    SCReportKind _activeKind;
    double _inputChoiceDeadline;
    dispatch_source_t _inputChoiceTimer;

    // Feature channel.
    CBCharacteristicWriteType _featureWriteType;
    NSInteger _ladderStep;                  // index into kFeatureLadder; survives reconnects
    BOOL _ladderSettled;                    // a length was accepted; survives reconnects
    BOOL _ladderExhaustedThisLink;
    NSMutableArray<SCBLEPendingWrite *> *_pendingFeatureWrites;
    BOOL _featureResultsMissing;            // this link does not report write results; writes go out untracked
    dispatch_source_t _maintenanceTimer;
    dispatch_source_t _maintenanceRequestTimer;
    double _lastMaintenanceWriteAt;
    BOOL _maintenanceConfirmedThisLink;
    BOOL _lastFeatureWriteFailed;
    NSUInteger _featureResultsLogged;
    uint64_t _featureWritesOK, _featureWritesFailed, _featureWritesUnconfirmed, _featureWritesSkipped;
    uint64_t _featureOKSinceSummary;
    double _lastWriteSummaryAt;
    uint64_t _maintenanceRequests, _maintenanceRequestWrites;
    atomic_flag _maintenanceRequestQueued;

    // Rumble.
    uint16_t _rumbleLow, _rumbleHigh;       // what the game asked for
    BOOL _rumblePaused;                     // app is not active
    BOOL _rumbleOnDevice;                   // the last body written was non-zero
    BOOL _rumbleInFlight, _rumbleResendOwed;
    double _rumbleSentAt;
    CBCharacteristicWriteType _rumbleWriteType;
    dispatch_source_t _rumbleTimer;
    uint64_t _rumbleWrites, _rumbleErrors;

    // Trackpad haptic pulses: short and frequent, so never queued. One with-response write
    // in flight at a time; a pulse asked for meanwhile replaces any earlier waiting one and
    // goes out when the write finishes, unless it has gone stale by then.
    CBCharacteristicWriteType _pulseWriteType;
    BOOL _pulseInFlight, _pulseWaiting;
    double _pulseSentAt, _pulseWaitingSince;
    uint8_t _pulseWaitingBody[SC_PULSE_LEN];
    uint64_t _pulseWrites, _pulseErrors, _pulseDropped;

    // Notification statistics.
    uint64_t _valuesA, _valuesB, _valuesBattery;    // values seen per characteristic on this link
    BOOL _batteryAskedFor;                  // its characteristic was read, or cannot be
    NSCountedSet<NSString *> *_otherNotifyCounts;
    uint64_t _reportCount, _wrongLengthCount, _inactiveInputDrops, _strayValues;
    double _lastReportAt;
    double _windowStart, _windowLength, _windowGapSum, _windowGapMin, _windowGapMax;
    uint64_t _windowCount, _windowBursts;
    double _rateHz, _rateGapMin, _rateGapMean, _rateGapMax;

    // Published summary for other threads.
    os_unfair_lock _statusLock;
    NSString *_status;
}

#pragma mark Setup

- (instancetype)init
{
    self = [super init];
    if (!self) {
        return nil;
    }

    // All CoreBluetooth callbacks arrive here. Valve's backend runs its queue at high
    // priority because slow consumers make iOS stop delivering notifications without
    // disconnecting; nothing on this queue may block.
    _queue = dispatch_queue_create("sctweak.ble", DISPATCH_QUEUE_SERIAL);
    dispatch_set_target_queue(_queue, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0));

    _uuidService = [CBUUID UUIDWithString:@SC_UUID_SERVICE];
    _uuidInputA  = [CBUUID UUIDWithString:@SC_UUID_INPUT_A];
    _uuidInputB  = [CBUUID UUIDWithString:@SC_UUID_INPUT_B];
    _uuidFeature = [CBUUID UUIDWithString:@SC_UUID_FEATURE];
    _uuidBattery = [CBUUID UUIDWithString:@SC_UUID_BATTERY];
    _uuidRumble  = [CBUUID UUIDWithString:@SC_UUID_RUMBLE];
    _uuidPulse   = [CBUUID UUIDWithString:@SC_UUID_PAD_PULSE];

    // retrieveConnectedPeripheralsWithServices: returns the union over the list. Valve
    // passes Device Information only; which services iPadOS indexes for this controller
    // is unknown, so the vendor service, HID and Battery are listed as well.
    _systemConnectedFilter = @[ [CBUUID UUIDWithString:@"180A"], _uuidService,
                                [CBUUID UUIDWithString:@"1812"], [CBUUID UUIDWithString:@"180F"] ];

    _rejected = [NSMutableSet set];
    _perServiceProbed = [NSMutableSet set];
    _pendingFeatureWrites = [NSMutableArray array];
    _otherNotifyCounts = [NSCountedSet set];
    _statusLock = OS_UNFAIR_LOCK_INIT;
    _status = @"ble: not started";
    atomic_flag_clear(&_maintenanceRequestQueued);

    [self readConfig];
    return self;
}

- (void)readConfig
{
    NSString *input = [SCConfigString(@"input", @"auto") lowercaseString];
    if ([input isEqualToString:@"45"]) {
        _inputPreference = SCInputOnlyA;
    } else if ([input isEqualToString:@"47"]) {
        _inputPreference = SCInputOnlyB;
    } else {
        _inputPreference = SCInputAuto;
        if (![input isEqualToString:@"auto"]) {
            SCLog(@"BLE: config input=%@ is not auto, 45 or 47; using auto", input);
        }
    }

    _linuxInit     = SCConfigBool(@"linuxInit", NO);
    _restoreOnExit = SCConfigBool(@"restoreOnExit", NO);
    _subscribeAll  = SCConfigBool(@"bleSubscribeAll", NO);
    _namePrefix    = SCConfigString(@"bleNamePrefix", @SC_BLE_NAME_PREFIX);

    NSInteger maintenanceMs = SCConfigInteger(@"maintenanceMs", 2000);
    _maintenanceInterval = (double)MIN(MAX(maintenanceMs, (NSInteger)250), (NSInteger)10000) / 1000.0;

    // Seconds without a state report in S4 before the maintenance message is written
    // anyway; 0 = never. (Text that is not a number is reported by SCConfig itself.)
    double beforeReady = SCConfigDouble(@"writeBeforeReady", kWriteBeforeReadyDefault);
    if (beforeReady < 0.0) {
        _writeBeforeReady = kWriteBeforeReadyDefault;
        SCLog(@"BLE: config writeBeforeReady=%g is negative; it is a number of seconds (0 = never write before the first "
              @"state report). Using the default, %g.", beforeReady, kWriteBeforeReadyDefault);
    } else if (beforeReady > 0.0 && beforeReady < kWriteBeforeReadyMin) {
        _writeBeforeReady = kWriteBeforeReadyMin;
        SCLog(@"BLE: config writeBeforeReady=%g is shorter than a healthy link needs for its first report; using %g s",
              beforeReady, kWriteBeforeReadyMin);
    } else if (beforeReady > kWriteBeforeReadyMax) {
        _writeBeforeReady = kWriteBeforeReadyMax;
        SCLog(@"BLE: config writeBeforeReady=%g is longer than an hour; using %g s. To never write before the first state "
              @"report, set writeBeforeReady=0.", beforeReady, kWriteBeforeReadyMax);
    } else {
        _writeBeforeReady = beforeReady;
    }

    double rescan = SCConfigDouble(@"bleRescan", 0.0);
    _rescanInterval = rescan > 0.0 ? MAX(rescan, 5.0) : 0.0;

    NSString *length = [SCConfigString(@"featureLen", @"auto") lowercaseString];
    if ([length isEqualToString:@"auto"]) {
        _featureLengthMode = SCFeatureLengthLadder;
    } else if ([length isEqualToString:@"short"]) {
        _featureLengthMode = SCFeatureLengthUnpadded;
    } else if (length.integerValue >= 2 && length.integerValue <= SC_FEATURE_LEN) {
        _featureLengthMode = SCFeatureLengthFixed;
        _featureFixedLength = (NSUInteger)length.integerValue;
    } else {
        _featureLengthMode = SCFeatureLengthLadder;
        SCLog(@"BLE: config featureLen=%@ is not auto, short or 2..%d; using auto", length, SC_FEATURE_LEN);
    }

    NSString *writeType = [SCConfigString(@"featureWriteType", @"auto") lowercaseString];
    if ([writeType isEqualToString:@"response"]) {
        _featureWriteTypeOverride = CBCharacteristicWriteWithResponse;
    } else if ([writeType isEqualToString:@"noresponse"]) {
        _featureWriteTypeOverride = CBCharacteristicWriteWithoutResponse;
    } else {
        _featureWriteTypeOverride = -1;
        if (![writeType isEqualToString:@"auto"]) {
            SCLog(@"BLE: config featureWriteType=%@ is not auto, response or noresponse; using auto", writeType);
        }
    }
}

- (void)start
{
    // UIKit posts these on iOS; they are named by string so the file also builds for the
    // macOS probe, where nobody posts them. The link is kept across resign-active (the
    // pairing alert itself makes the app inactive); only rumble pauses. It is also kept in
    // the background, keep-alive included: a game that comes back must work at once, and
    // LiveContainer's Bluetooth background mode means the process may well keep running.
    // The two background notifications only write a log line saying so.
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(appDidBecomeActive:) name:@"UIApplicationDidBecomeActiveNotification" object:nil];
    [center addObserver:self selector:@selector(appWillResignActive:) name:@"UIApplicationWillResignActiveNotification" object:nil];
    [center addObserver:self selector:@selector(appDidEnterBackground:) name:@"UIApplicationDidEnterBackgroundNotification" object:nil];
    [center addObserver:self selector:@selector(appWillEnterForeground:) name:@"UIApplicationWillEnterForegroundNotification" object:nil];
    [center addObserver:self selector:@selector(appWillTerminate:) name:@"UIApplicationWillTerminateNotification" object:nil];

    // Everything else happens on the queue, so no state is shared with the caller's thread.
    dispatch_async(_queue, ^{
        [self startOnQueue];
    });
}

- (void)startOnQueue
{
    _savedIdentifier = [self loadSavedIdentifier];
    SCLog(@"BLE: starting. remembered controller: %@; input=%@ maintenance every %.0f ms, %@, linuxInit=%d, name prefix \"%@\"",
          _savedIdentifier ? _savedIdentifier.UUIDString : @"none",
          _inputPreference == SCInputOnlyA ? @"45" : _inputPreference == SCInputOnlyB ? @"47" : @"auto",
          _maintenanceInterval * 1000.0,
          _writeBeforeReady > 0.0 ? [NSString stringWithFormat:@"also written if no state report comes within %g s of subscribing", _writeBeforeReady]
                                  : @"never written before the first state report (writeBeforeReady=0)",
          _linuxInit, _namePrefix);

    // Reading the authorization shows no prompt. Logged before the manager exists, so the
    // log tells a session that ran before the permission prompt was answered from one
    // that ran after, and from one where no prompt was needed.
    CBManagerAuthorization authorization = [CBCentralManager authorization];
    SCLog(@"BLE: Bluetooth authorization before creating the central manager: %ld (%@)", (long)authorization,
          SCAuthorizationMeaning(authorization));

    // No options: no state restoration (it would relaunch the LiveContainer host, not the
    // guest) and no power alert. Creating the manager is what triggers the Bluetooth
    // permission prompt if nobody has answered it yet. The manager reports its state
    // through centralManagerDidUpdateState: shortly after; it is never powered on yet here.
    _central = [[CBCentralManager alloc] initWithDelegate:self queue:_queue options:nil];
    [self publishStatus];
}

#pragma mark Remembered identifier

- (nullable NSString *)savedIdentifierPath
{
    NSString *directory = SCLogDirectory();
    return directory ? [directory stringByAppendingPathComponent:@"SCTweak.peripheral"] : nil;
}

- (nullable NSUUID *)loadSavedIdentifier
{
    NSString *path = [self savedIdentifierPath];
    if (!path) {
        SCLog(@"BLE: no log directory, so the controller's identifier cannot be remembered between launches");
        return nil;
    }
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    for (NSString *line in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (trimmed.length == 0 || [trimmed hasPrefix:@"#"]) {
            continue;
        }
        NSUUID *identifier = [[NSUUID alloc] initWithUUIDString:trimmed];
        if (!identifier) {
            SCLog(@"BLE: %@ does not contain a UUID (\"%@\"); ignoring it", path, trimmed);
        }
        return identifier;
    }
    return nil;
}

// Called at READY: only a peripheral that produced a state report is worth remembering.
- (void)rememberIdentifier:(NSUUID *)identifier
{
    if ([identifier isEqual:_savedIdentifier]) {
        return;
    }
    _savedIdentifier = identifier;
    NSString *path = [self savedIdentifierPath];
    if (!path) {
        return;
    }
    NSString *text = [identifier.UUIDString stringByAppendingString:@"\n"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSError *error = nil;
        if ([text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
            SCLog(@"BLE: remembered controller %@ in %@", identifier.UUIDString, path);
        } else {
            SCLog(@"BLE: could not write %@: %@", path, error.localizedDescription);
        }
    });
}

#pragma mark Timers and state

// The link object lives for the whole process, so timers capturing it is intended.
- (dispatch_source_t)timerAfter:(NSTimeInterval)delay repeating:(NSTimeInterval)interval handler:(dispatch_block_t)handler
{
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    uint64_t repeat = interval > 0.0 ? (uint64_t)(interval * NSEC_PER_SEC) : DISPATCH_TIME_FOREVER;
    uint64_t leeway = (uint64_t)(MIN((interval > 0.0 ? interval : delay) * 0.1, 0.05) * NSEC_PER_SEC);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(delay, 0.0) * NSEC_PER_SEC)), repeat, leeway);
    dispatch_source_set_event_handler(timer, handler);
    dispatch_resume(timer);
    return timer;
}

- (void)setState:(SCLinkState)state reason:(NSString *)reason
{
    if (state != _state) {
        SCLog(@"BLE: %@ -> %@ (%@)", SCLinkStateName(_state), SCLinkStateName(state), reason);
        _state = state;
    }
    [self publishStatus];
}

- (void)publishStatus
{
    NSMutableString *line = [NSMutableString stringWithFormat:@"ble: state=%@ central=%@", SCLinkStateName(_state),
                             _central ? SCCentralStateName(_central.state) : @"none"];
    if (_peripheral) {
        [line appendFormat:@" dev=%@%@", SCPeripheralDescription(_peripheral),
         _state >= SCLinkDiscoveringServices ? @"" : _connectOwed ? @" (connect due at the next find pass)" : @" (connect pending)"];
    }
    if (_scanning) {
        [line appendString:@" scanning"];
    }
    if (_state == SCLinkSubscribing) {
        [line appendFormat:@" notifyAttempts=%lu", (unsigned long)_notifyAttempts];
        if (_earlyWritesStarted) {
            [line appendFormat:@" writesBeforeReady sent/ok/err=%llu/%llu/%llu", (unsigned long long)_earlyWritesSent,
             (unsigned long long)_earlyWritesAcked, (unsigned long long)_earlyWritesFailed];
        }
    }
    if (_state == SCLinkReady) {
        [line appendFormat:@" input=0x%02X up=%.0fs rate=%.1fHz gapMs=%.1f/%.1f/%.1f", (unsigned)_activeKind,
         SCUptime() - _readyAt, _rateHz, _rateGapMin * 1000.0, _rateGapMean * 1000.0, _rateGapMax * 1000.0];
    }
    [line appendFormat:@" reports=%llu badLen=%llu otherInputDropped=%llu", (unsigned long long)_reportCount,
     (unsigned long long)_wrongLengthCount, (unsigned long long)_inactiveInputDrops];
    if (_strayValues) {
        [line appendFormat:@" stray=%llu", (unsigned long long)_strayValues];
    }
    [line appendFormat:@" featWrites ok/err/unconfirmed/skipped=%llu/%llu/%llu/%llu featLen=%@ imuRequests=%llu",
     (unsigned long long)_featureWritesOK, (unsigned long long)_featureWritesFailed,
     (unsigned long long)_featureWritesUnconfirmed, (unsigned long long)_featureWritesSkipped,
     [self featureLengthDescription], (unsigned long long)_maintenanceRequests];
    if (_rumble || _rumbleWrites) {
        [line appendFormat:@" rumble=%u/%u writes=%llu err=%llu", _rumbleLow, _rumbleHigh,
         (unsigned long long)_rumbleWrites, (unsigned long long)_rumbleErrors];
    }
    if (_pulse || _pulseWrites) {
        [line appendFormat:@" padPulses=%llu err=%llu dropped=%llu", (unsigned long long)_pulseWrites,
         (unsigned long long)_pulseErrors, (unsigned long long)_pulseDropped];
    }
    os_unfair_lock_lock(&_statusLock);
    _status = [line copy];
    os_unfair_lock_unlock(&_statusLock);
}

- (NSString *)statusLine
{
    os_unfair_lock_lock(&_statusLock);
    NSString *status = _status;
    os_unfair_lock_unlock(&_statusLock);
    return status;
}

// Forgets everything that belongs to the current connection. The peripheral itself is
// kept or dropped by the caller.
- (void)resetLinkWithReason:(NSString *)reason
{
    _linkGeneration++;
    SCTimerCancel(&_watchdogTimer);
    SCTimerCancel(&_notifyTimer);
    SCTimerCancel(&_earlyWriteTimer);
    SCTimerCancel(&_inputChoiceTimer);
    SCTimerCancel(&_maintenanceTimer);
    SCTimerCancel(&_maintenanceRequestTimer);
    SCTimerCancel(&_rumbleTimer);
    SCTimerCancel(&_silenceTimer);

    // Service and characteristic objects are invalid after a disconnect.
    _inputA = _inputB = _feature = _battery = _rumble = _pulse = nil;
    _pulseInFlight = _pulseWaiting = NO;
    _activeInput = nil;
    _activeKind = SCReportUnknown;
    _subscriptions = nil;
    _notifyAttempts = 0;
    _subscribingSince = 0.0;
    _earlyWritesStarted = NO;
    _earlyWritesSent = _earlyWritesAcked = _earlyWritesFailed = 0;
    _firstEarlyWriteAt = _lastEarlyWriteAt = 0.0;

    if (_pendingFeatureWrites.count > 0) {
        SCLog(@"BLE: %lu feature write(s) were still unanswered when the link went away", (unsigned long)_pendingFeatureWrites.count);
        [_pendingFeatureWrites removeAllObjects];
    }
    _featureResultsMissing = NO;
    _maintenanceConfirmedThisLink = NO;
    _ladderExhaustedThisLink = NO;
    _lastFeatureWriteFailed = NO;
    _featureResultsLogged = 0;
    _featureOKSinceSummary = 0;
    _lastMaintenanceWriteAt = 0.0;
    _rumbleInFlight = _rumbleResendOwed = _rumbleOnDevice = NO;

    _valuesA = _valuesB = _valuesBattery = 0;
    _batteryAskedFor = NO;
    [_otherNotifyCounts removeAllObjects];
    _lastReportAt = 0.0;
    _windowStart = 0.0;
    _rateHz = _rateGapMin = _rateGapMean = _rateGapMax = 0.0;

    if (_coreReady) {
        _coreReady = NO;
        SCLog(@"BLE: link no longer ready (%@)", reason);
        SCCoreSetLinkReady(NO);
    }
}

#pragma mark App life cycle (main thread -> queue)

- (void)appDidBecomeActive:(NSNotification *)note
{
    dispatch_async(_queue, ^{
        [self handleAppDidBecomeActive];
    });
}

- (void)appWillResignActive:(NSNotification *)note
{
    dispatch_async(_queue, ^{
        [self handleAppWillResignActive];
    });
}

- (void)appDidEnterBackground:(NSNotification *)note
{
    dispatch_async(_queue, ^{
        [self handleAppDidEnterBackground];
    });
}

- (void)appWillEnterForeground:(NSNotification *)note
{
    dispatch_async(_queue, ^{
        [self handleAppWillEnterForeground];
    });
}

- (void)appWillTerminate:(NSNotification *)note
{
    // Best effort: give the queue a moment to hand the goodbye writes to CoreBluetooth,
    // but never hang the terminating app on it.
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(_queue, ^{
        [self teardownForExit];
        dispatch_semaphore_signal(done);
    });
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)));
}

- (void)handleAppDidBecomeActive
{
    if (_rumblePaused) {
        _rumblePaused = NO;
        [self applyRumble];
    }
    if (_central.state != CBManagerStatePoweredOn) {
        return;
    }
    if (_state == SCLinkReady) {
        // The keep-alive may have been starved while the app was inactive.
        [self handleMaintenanceRequestFrom:@"app became active"];
        return;
    }
    if (_state >= SCLinkDiscoveringServices) {
        return;
    }
    // The user may just have paired or switched on the controller in Settings: look
    // again now, give rejected candidates another chance and allow one more scan.
    SCLog(@"BLE: app became active while %@; looking for the controller again", SCLinkStateName(_state));
    [_rejected removeAllObjects];
    if (!_scanning) {
        _scanCredit = YES;
    }
    [self findPass];
}

- (void)handleAppWillResignActive
{
    if (!_rumblePaused) {
        _rumblePaused = YES;
        [self applyRumble];
    }
}

// The link, the keep-alive and (in S4) the writes before the first report all continue in
// the background on purpose. Whether iPadOS lets the process run there is not known; the
// foreground line says what happened.
- (BOOL)keepAliveIsRunning
{
    return _state == SCLinkReady && _feature != nil && !_shuttingDown;
}

- (void)handleAppDidEnterBackground
{
    _backgroundedAt = SCUptime();
    _backgroundLongestWritePause = 0.0;
    if ([self keepAliveIsRunning]) {
        SCLog(@"BLE: the app went to the background (link %@). The link is kept and the maintenance message keeps going out "
              @"every %.0f ms for as long as iPadOS lets the game run, so the controller stays out of keyboard mode while the "
              @"game is merely in the background, and it works at once when the game comes back. To give the controller back to "
              @"iPadOS, quit the game: the controller returns to keyboard mode by itself a few seconds after the last message.",
              SCLinkStateName(_state), _maintenanceInterval * 1000.0);
    } else {
        SCLog(@"BLE: the app went to the background (link %@). Nothing changes: looking for, connecting to and subscribing to "
              @"the controller all continue for as long as iPadOS lets the game run.", SCLinkStateName(_state));
    }
}

- (void)handleAppWillEnterForeground
{
    double now = SCUptime();
    double away = _backgroundedAt > 0.0 ? now - _backgroundedAt : 0.0;
    double longestPause = _backgroundLongestWritePause;
    _backgroundedAt = 0.0;
    _backgroundLongestWritePause = 0.0;
    if (![self keepAliveIsRunning]) {
        SCLog(@"BLE: the app is coming back to the foreground after %.0f s (link %@); nothing was stopped in the background.",
              away, SCLinkStateName(_state));
        return;
    }
    // A pause much longer than the keep-alive period means the process did not run. The
    // time since the last write cannot show that by itself: when iPadOS resumes a paused
    // process the overdue keep-alive timer fires at once, usually before this notification
    // arrives, so the last write then looks fresh. Hence the longest pause between two
    // writes is measured as they go out (writeMaintenanceBecause).
    double sinceWrite = _lastMaintenanceWriteAt > 0.0 ? now - _lastMaintenanceWriteAt : 0.0;
    longestPause = MAX(longestPause, sinceWrite);
    BOOL starved = longestPause > 2.0 * _maintenanceInterval + 1.0;
    SCLog(@"BLE: the app is coming back to the foreground after %.0f s (link %@). The keep-alive was not stopped in the "
          @"background; the last maintenance message went out %.1f s ago and the longest pause between two of them was %.1f s, "
          @"so %@", away, SCLinkStateName(_state), sinceWrite, longestPause,
          starved ? @"iPadOS paused the game for a while and the controller may have gone back to keyboard mode in that time. "
                    @"The message is going out again now that the game runs."
                  : @"it kept running and the controller should still be out of keyboard mode.");
}

// Zero rumble, IMU off, then nothing: the firmware watchdog turns lizard mode back on by
// itself once the keep-alive stops. Default mappings / settings only with restoreOnExit.
// The same goes for a link that is still waiting for its first report but has already
// been written to (writeBeforeReady). A link that was never written to gets no goodbye.
- (void)teardownForExit
{
    BOOL writtenBeforeReady = (_state == SCLinkSubscribing && _earlyWritesStarted && _earlyWritesSent > 0);
    SCTimerCancel(&_earlyWriteTimer);
    if (_state != SCLinkReady && !writtenBeforeReady) {
        // Whatever state the link reaches in the moments that are left, stay silent.
        _shuttingDown = YES;
        return;
    }
    SCLog(@"BLE: app is terminating%@; sending goodbye writes (best effort)",
          writtenBeforeReady ? @" while still waiting for the first state report" : @"");
    SCTimerCancel(&_maintenanceTimer);
    SCTimerCancel(&_maintenanceRequestTimer);
    SCTimerCancel(&_rumbleTimer);
    if (_rumble && _rumbleOnDevice) {
        _rumbleInFlight = NO;
        [self writeRumbleLow:0 high:0];
    }
    [self writeFeature:SCFeatureImuOff reason:@"exit"];
    if (_restoreOnExit) {
        [self writeFeature:SCFeatureSetDefaultMappings reason:@"exit, restoreOnExit"];
        [self writeFeature:SCFeatureLoadDefaultSettings reason:@"exit, restoreOnExit"];
    }
    // Reports keep arriving until the process is gone, and SCCore will notice the IMU
    // stopping: do not let that turn it back on.
    _shuttingDown = YES;
}

#pragma mark S0: central state

- (void)centralManagerDidUpdateState:(CBCentralManager *)central
{
    CBManagerState state = central.state;
    switch (state) {
        case CBManagerStatePoweredOn:
            SCLog(@"BLE: central powered on");
            break;
        case CBManagerStatePoweredOff:
            SCLog(@"BLE: Bluetooth is switched off. Turn it on in Settings > Bluetooth (the Control Centre button only "
                  @"disconnects accessories); the controller is picked up as soon as it is back.");
            break;
        case CBManagerStateUnauthorized: {
            CBManagerAuthorization authorization = [CBCentralManager authorization];
            if (authorization == CBManagerAuthorizationRestricted) {
                SCLog(@"BLE: Bluetooth use is restricted on this device (Screen Time or a management profile); "
                      @"the controller cannot be reached until that restriction is lifted.");
            } else {
                SCLog(@"BLE: Bluetooth permission was denied (authorization %ld). Allow it in Settings > Privacy & Security > "
                      @"Bluetooth > LiveContainer, then start the game again.", (long)authorization);
            }
            break;
        }
        case CBManagerStateUnsupported:
            SCLog(@"BLE: this device or process cannot act as a Bluetooth LE central (expected in the simulator; "
                  @"use source=synthetic there). If this is LiveContainer's multitask mode, start the game in normal mode.");
            break;
        case CBManagerStateResetting:
            SCLog(@"BLE: the system Bluetooth service is restarting; the link is dropped and resumes when it is back");
            break;
        case CBManagerStateUnknown:
            SCLog(@"BLE: central state not known yet; waiting");
            break;
        default:
            SCLog(@"BLE: unexpected central state %ld; waiting", (long)state);
            break;
    }

    if (state == CBManagerStatePoweredOn) {
        if (_state == SCLinkIdle) {
            [self setState:SCLinkFinding reason:@"central powered on"];
            _scanCredit = YES;
            _findTimer = [self timerAfter:kFindInterval repeating:kFindInterval handler:^{
                [self findPass];
            }];
            [self findPass];
        }
        return;
    }

    // Any other state invalidates every CBPeripheral; start from scratch on the next
    // "powered on".
    SCTimerCancel(&_findTimer);
    SCTimerCancel(&_scanTimer);
    _scanning = NO;
    [self resetLinkWithReason:[NSString stringWithFormat:@"central %@", SCCentralStateName(state)]];
    _peripheral.delegate = nil;
    _peripheral = nil;
    _connectOwed = NO;
    _peripheralOnTrial = NO;
    [_rejected removeAllObjects];
    [self setState:SCLinkIdle reason:[NSString stringWithFormat:@"central %@", SCCentralStateName(state)]];
}

#pragma mark S1: finding

- (BOOL)nameMatches:(nullable NSString *)name
{
    return name != nil && [name hasPrefix:_namePrefix];
}

// One pass of the find loop: remembered identifier, system-connected peripherals, and a
// timed scan when nothing is known to be present.
- (void)findPass
{
    if (_central.state != CBManagerStatePoweredOn || _state >= SCLinkDiscoveringServices) {
        return;
    }
    _findPasses++;
    double now = SCUptime();

    // a. The peripheral remembered from an earlier launch. The system returns it whether
    //    or not the controller is on, so it is only good for a pending connect.
    CBPeripheral *remembered = nil;
    if (_savedIdentifier && ![_rejected containsObject:_savedIdentifier]) {
        remembered = [_central retrievePeripheralsWithIdentifiers:@[ _savedIdentifier ]].firstObject;
        if (remembered) {
            SCLogOnce([@"ble.remembered." stringByAppendingString:_savedIdentifier.UUIDString],
                      @"BLE: candidate (remembered): %@ state=%@", SCPeripheralDescription(remembered),
                      SCPeripheralStateName(remembered.state));
        } else {
            SCLogOnce([@"ble.remembered.gone." stringByAppendingString:_savedIdentifier.UUIDString],
                      @"BLE: the remembered controller %@ is not known to this device any more (unpaired?)",
                      _savedIdentifier.UUIDString);
        }
    }

    // b. Peripherals the system is connected to right now. A controller paired in
    //    Settings does not advertise, so this is the only way to see it. The best one
    //    wins: the remembered controller, then a matching name, then an unnamed peripheral.
    NSArray<CBPeripheral *> *connected = [_central retrieveConnectedPeripheralsWithServices:_systemConnectedFilter];
    CBPeripheral *best = nil;
    NSInteger bestRank = 0, currentRank = 0;
    NSUInteger presentCount = 0;
    BOOL newlyPresent = NO;
    for (CBPeripheral *candidate in connected) {
        NSString *verdict;
        NSInteger rank = 0;
        if ([_rejected containsObject:candidate.identifier]) {
            verdict = @"rejected earlier (not a usable controller, or an unnamed peripheral that did not respond)";
        } else if ([candidate.identifier isEqual:_savedIdentifier]) {
            verdict = @"accepted: the remembered controller";
            rank = 3;
        } else if ([self nameMatches:candidate.name]) {
            verdict = @"accepted: name matches";
            rank = 2;
        } else if (candidate.name == nil) {
            // Whether iPadOS fills in the name for a system-connected peripheral is
            // unknown; an unnamed one is tried and kept only if it has the Valve service.
            verdict = @"accepted on trial: no name, will be checked for the Valve service";
            rank = 1;
        } else {
            verdict = [NSString stringWithFormat:@"ignored: name does not start with \"%@\"", _namePrefix];
        }
        SCLogOnce([NSString stringWithFormat:@"ble.connected.%@.%ld", candidate.identifier.UUIDString, (long)rank],
                  @"BLE: candidate (connected to the system): %@ state=%@ - %@", SCPeripheralDescription(candidate),
                  SCPeripheralStateName(candidate.state), verdict);
        if (rank == 0) {
            continue;
        }
        presentCount++;
        if (![_perServiceProbed containsObject:candidate.identifier]) {
            [_perServiceProbed addObject:candidate.identifier];
            newlyPresent = YES;
        }
        if (SCSamePeripheral(candidate, _peripheral)) {
            currentRank = rank;
        }
        if (rank > bestRank) {
            best = candidate;
            bestRank = rank;
        }
    }

    // Which of the four services makes the system list the controller is not known, and
    // the query above cannot tell: it returns the union. So the first pass also asks for
    // each service alone and logs the answers. It is repeated only on a pass that sees an
    // acceptable peripheral for the first time (the controller may be switched on after
    // the game was started); every other pass is the one query above.
    if (_findPasses == 1 || newlyPresent) {
        [self logSystemConnectedPerService];
    }

    if (currentRank > 0 && currentRank >= bestRank) {
        // The current candidate is still the best one. Its connect is outstanding unless
        // the previous attempt failed.
        _peripheralIsPresent = YES;
        if (_connectOwed) {
            [self connectTo:_peripheral present:YES source:@"connected to the system, new attempt"];
        } else if (now - _connectIssuedAt >= kFindInterval / 2.0
                   && [self dropTrialCandidateBecause:@"is connected to the system but did not connect here since the previous find pass"]) {
            return;     // dropping it ran a new find pass for the next candidate
        }
    } else if (best) {
        // Also taken when a connect is pending on a lesser candidate (one that is only
        // remembered, or an unnamed one on trial): that connect may never complete.
        [self connectTo:best present:YES source:@"connected to the system"];
        _peripheralOnTrial = (bestRank == 1);
    } else if (_peripheral) {
        if (_connectOwed) {
            [self connectTo:_peripheral present:NO source:@"new attempt after a failed one"];
        }
    } else if (remembered) {
        [self connectTo:remembered present:NO source:@"remembered identifier"];
    }

    // c. Nothing is known to be present: scan once for a controller that is advertising
    //    (pairing mode, or switched on but not yet connected by the system). Never
    //    continuously: Valve warns that this disturbs other controllers nearby.
    BOOL scanDue = _scanCredit || (_rescanInterval > 0.0 && _nextRescanAt > 0.0 && now >= _nextRescanAt);
    if (presentCount == 0 && scanDue && !_scanning) {
        _scanCredit = NO;
        [self startScan];
    }

    if (_findPasses <= 3) {
        SCLog(@"BLE: find pass %llu: remembered=%@ systemConnected=%lu accepted=%lu pending=%@ scanning=%d",
              (unsigned long long)_findPasses, remembered ? @"yes" : @"no", (unsigned long)connected.count,
              (unsigned long)presentCount, SCPeripheralDescription(_peripheral), _scanning);
    } else {
        SCLogEvery(@"ble.find", 60.0, @"BLE: still looking (pass %llu): systemConnected=%lu accepted=%lu pending=%@ "
                   @"for %.0f s. Is the controller switched on and paired in Settings > Bluetooth?",
                   (unsigned long long)_findPasses, (unsigned long)connected.count, (unsigned long)presentCount,
                   SCPeripheralDescription(_peripheral), _peripheral ? now - _connectIssuedAt : 0.0);
    }
    [self publishStatus];
}

// One retrieveConnectedPeripheralsWithServices: call per service of the find filter, each
// answer in the log. Diagnostic only: nothing is decided from it.
- (void)logSystemConnectedPerService
{
    SCLog(@"BLE: asking the system for its connected peripherals one service at a time, to show which service finds the "
          @"controller (find pass %llu; the find loop itself asks for all of them together):", (unsigned long long)_findPasses);
    for (CBUUID *uuid in _systemConnectedFilter) {
        NSString *what = [uuid isEqual:_uuidService] ? @"Valve controller service"
                       : [uuid.UUIDString isEqualToString:@"180A"] ? @"Device Information"
                       : [uuid.UUIDString isEqualToString:@"1812"] ? @"HID"
                       : [uuid.UUIDString isEqualToString:@"180F"] ? @"Battery" : @"?";
        NSArray<CBPeripheral *> *found = [_central retrieveConnectedPeripheralsWithServices:@[ uuid ]];
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (CBPeripheral *peripheral in found) {
            [names addObject:SCPeripheralDescription(peripheral)];
        }
        SCLog(@"BLE:   service %@ (%@) alone returns %lu peripheral(s)%@%@", uuid.UUIDString, what, (unsigned long)found.count,
              names.count ? @": " : @"", [names componentsJoinedByString:@", "]);
    }
}

- (void)startScan
{
    _scanning = YES;
    _scanSeen = 0;
    _scanStrangersLogged = 0;
    SCLog(@"BLE: scanning for %.0f s for an advertising controller (name starting \"%@\")", kScanDuration, _namePrefix);
    // No service filter: the Valve service is not in the advertising packet.
    [_central scanForPeripheralsWithServices:nil options:nil];
    _scanTimer = [self timerAfter:kScanDuration repeating:0.0 handler:^{
        [self stopScanBecause:@"time is up"];
    }];
}

- (void)stopScanBecause:(NSString *)reason
{
    SCTimerCancel(&_scanTimer);
    if (!_scanning) {
        return;
    }
    _scanning = NO;
    if (_central.state == CBManagerStatePoweredOn) {
        [_central stopScan];
    }
    _nextRescanAt = _rescanInterval > 0.0 ? SCUptime() + _rescanInterval : 0.0;
    SCLog(@"BLE: scan stopped (%@); %lu advertiser(s) seen", reason, (unsigned long)_scanSeen);
    [self publishStatus];
}

- (void)centralManager:(CBCentralManager *)central
 didDiscoverPeripheral:(CBPeripheral *)peripheral
     advertisementData:(NSDictionary<NSString *, id> *)advertisementData
                  RSSI:(NSNumber *)RSSI
{
    if (!_scanning) {
        return;
    }
    _scanSeen++;
    NSString *localName = advertisementData[CBAdvertisementDataLocalNameKey];
    NSArray<CBUUID *> *advertisedServices = advertisementData[CBAdvertisementDataServiceUUIDsKey];
    BOOL matches = [self nameMatches:localName] || [self nameMatches:peripheral.name]
                || [peripheral.identifier isEqual:_savedIdentifier]
                || [advertisedServices containsObject:_uuidService];
    if (!matches) {
        // The full advertised name of the controller is not known from any reference;
        // naming the strangers shows what to put in bleNamePrefix if the match fails.
        NSString *name = localName ?: peripheral.name;
        if (name && _scanStrangersLogged < kMaxLoggedStrangers) {
            _scanStrangersLogged++;
            SCLog(@"BLE: scan saw \"%@\" (RSSI %@), not a controller by name", name, RSSI);
        }
        return;
    }
    SCLog(@"BLE: candidate (advertising): %@ localName=\"%@\" RSSI=%@ advertisement=%@", SCPeripheralDescription(peripheral),
          localName, RSSI, [advertisementData.description stringByReplacingOccurrencesOfString:@"\n" withString:@" "]);
    if ([_rejected containsObject:peripheral.identifier]) {
        SCLog(@"BLE: ... rejected earlier in this session; ignoring");
        return;
    }
    if (_state >= SCLinkDiscoveringServices) {
        return;
    }
    if (SCSamePeripheral(peripheral, _peripheral)) {
        if (_connectOwed) {
            [self connectTo:peripheral present:YES source:@"advertising, new attempt"];
        } else {
            _peripheralIsPresent = YES;     // the pending connect will complete by itself
        }
        return;
    }
    if (_peripheral && _peripheralIsPresent) {
        SCLog(@"BLE: ... already connecting to %@; ignoring this one", SCPeripheralDescription(_peripheral));
        return;
    }
    [self connectTo:peripheral present:YES source:@"advertising"];
}

#pragma mark S2: connecting

- (void)connectTo:(CBPeripheral *)peripheral present:(BOOL)present source:(NSString *)source
{
    if (_peripheral && !SCSamePeripheral(_peripheral, peripheral)) {
        SCLog(@"BLE: dropping the candidate %@ in favour of %@", SCPeripheralDescription(_peripheral),
              SCPeripheralDescription(peripheral));
        CBPeripheral *old = _peripheral;
        _peripheral = nil;
        old.delegate = nil;
        [_central cancelPeripheralConnection:old];
    }
    // The peripheral must be retained for as long as the connect is outstanding, or the
    // request is dropped silently.
    _peripheral = peripheral;
    _peripheralIsPresent = present;
    _peripheralOnTrial = NO;
    _connectOwed = NO;
    _connectIssuedAt = SCUptime();
    peripheral.delegate = self;
    [self setState:SCLinkConnecting reason:[NSString stringWithFormat:@"%@: %@", source, SCPeripheralDescription(peripheral)]];
    // No timeout on purpose: the request stays pending until the controller shows up.
    [_central connectPeripheral:peripheral options:nil];
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral
{
    if (!SCSamePeripheral(peripheral, _peripheral)) {
        SCLog(@"BLE: %@ connected but is not the current candidate; closing it", SCPeripheralDescription(peripheral));
        [_central cancelPeripheralConnection:peripheral];
        return;
    }
    if (_state >= SCLinkDiscoveringServices) {
        // Starting discovery again on a link that is already in use would leave it
        // subscribed but never ready.
        SCLog(@"BLE: \"connected\" reported again for %@ while %@; ignored", SCPeripheralDescription(peripheral),
              SCLinkStateName(_state));
        return;
    }
    [self stopScanBecause:@"connected"];
    _peripheral = peripheral;
    _connectOwed = NO;
    peripheral.delegate = self;
    _connectedAt = SCUptime();
    SCLog(@"BLE: connected to %@ after %.1f s", SCPeripheralDescription(peripheral), _connectedAt - _connectIssuedAt);
    [self logWriteLimitsAt:@"connect"];
    [self beginServiceDiscoveryBecause:@"connected"];
}

- (void)centralManager:(CBCentralManager *)central didFailToConnectPeripheral:(CBPeripheral *)peripheral error:(nullable NSError *)error
{
    SCLogEvery([@"ble.connectFailed." stringByAppendingString:peripheral.identifier.UUIDString], 30.0,
               @"BLE: connecting to %@ failed: %@", SCPeripheralDescription(peripheral), SCErrorDescription(error));
    if (!SCSamePeripheral(peripheral, _peripheral)) {
        return;
    }
    if ([self dropTrialCandidateBecause:@"could not be connected"]) {
        return;
    }
    // Not re-armed here: a connect that fails at once (pairing removed on one side) would
    // spin. The peripheral stays retained and the next find pass issues a new connect.
    [self resetLinkWithReason:@"connect failed"];
    [self oweConnectBecause:@"connect failed; new attempt at the next find pass"];
}

// An unnamed peripheral is tried only because the system may not report the controller's
// name. Other accessories match that description too, and one that does not answer must
// not keep the controller behind it in the list waiting: it gets one attempt. Returns YES
// if the current candidate was such a peripheral and has been dropped.
- (BOOL)dropTrialCandidateBecause:(NSString *)what
{
    if (!_peripheralOnTrial || !_peripheral) {
        return NO;
    }
    SCLog(@"BLE: unnamed candidate %@ %@; it is ignored until the app becomes active again",
          SCPeripheralDescription(_peripheral), what);
    [self abandonPeripheralRejecting:YES reason:@"unnamed candidate did not respond"];
    return YES;
}

// The current candidate has no connect outstanding any more and must not get one at once.
// It is kept, because a controller that was found by scanning is neither remembered nor
// connected to the system yet, so nothing but this object leads back to it.
- (void)oweConnectBecause:(NSString *)reason
{
    _connectOwed = YES;
    _peripheralIsPresent = NO;
    [self setState:SCLinkFinding reason:reason];
}

- (void)centralManager:(CBCentralManager *)central didDisconnectPeripheral:(CBPeripheral *)peripheral error:(nullable NSError *)error
{
    if (!SCSamePeripheral(peripheral, _peripheral)) {
        SCLog(@"BLE: %@ disconnected (not the current link): %@", SCPeripheralDescription(peripheral), SCErrorDescription(error));
        return;
    }
    double now = SCUptime();
    double lifetime = _connectedAt > 0.0 ? now - _connectedAt : 0.0;
    SCLog(@"BLE: disconnected from %@ in state %@ after %.1f s, %llu reports: %@", SCPeripheralDescription(peripheral),
          SCLinkStateName(_state), lifetime, (unsigned long long)_reportCount, SCErrorDescription(error));

    if ([self dropTrialCandidateBecause:@"disconnected before its services were known"]) {
        return;
    }
    BOOL wasConnected = _state >= SCLinkDiscoveringServices;
    [self resetLinkWithReason:@"disconnected"];
    _connectedAt = 0.0;

    if (!wasConnected || lifetime < kShortLivedLink || (error && SCErrorIsPairingRemoved(error))) {
        // A link that dies at once would be re-established and die again in a tight loop;
        // leave it to the next find pass (at most 5 s away).
        [self oweConnectBecause:@"disconnected; new attempt at the next find pass"];
        return;
    }

    // The reconnect mechanism: a connect on the same retained peripheral stays pending
    // until the controller is switched on again. The find loop keeps running beside it.
    _peripheralIsPresent = NO;
    _connectOwed = NO;
    _connectIssuedAt = now;
    [_central connectPeripheral:_peripheral options:nil];
    [self setState:SCLinkFinding reason:@"disconnected; connect re-armed on the same peripheral"];
}

#pragma mark S3: discovering

- (void)logWriteLimitsAt:(NSString *)moment
{
    NSUInteger withoutResponse = [_peripheral maximumWriteValueLengthForType:CBCharacteristicWriteWithoutResponse];
    NSUInteger withResponse = [_peripheral maximumWriteValueLengthForType:CBCharacteristicWriteWithResponse];
    // The first value is ATT_MTU - 3, which is also the largest notification that fits.
    SCLog(@"BLE: at %@: maximumWriteValueLength withoutResponse=%lu withResponse=%lu%@", moment,
          (unsigned long)withoutResponse, (unsigned long)withResponse,
          withoutResponse < SC_STATE_LEN ? @" - smaller than a 45-byte state report; reports would arrive truncated "
                                           @"unless the MTU exchange is still in progress" : @"");
}

- (void)armWatchdogFor:(NSString *)step
{
    SCTimerCancel(&_watchdogTimer);
    uint64_t generation = _linkGeneration;
    _watchdogTimer = [self timerAfter:kDiscoveryTimeout repeating:0.0 handler:^{
        [self watchdogFiredFor:step generation:generation];
    }];
}

- (void)watchdogFiredFor:(NSString *)step generation:(uint64_t)generation
{
    SCTimerCancel(&_watchdogTimer);
    if (generation != _linkGeneration || !_peripheral) {
        return;
    }
    SCLog(@"BLE: %@ of %@ did not finish within %.0f s; closing the connection and looking again", step,
          SCPeripheralDescription(_peripheral), kDiscoveryTimeout);
    if ([self dropTrialCandidateBecause:@"did not answer service discovery"]) {
        return;
    }
    [self abandonPeripheralRejecting:NO reason:[NSString stringWithFormat:@"%@ timed out", step]];
}

// Closes the connection and returns to S1. With `reject`, the peripheral is dropped and
// not tried again until the app becomes active or Bluetooth restarts. Without it (a step
// that failed or timed out), the peripheral is kept and connected again by the next find
// pass.
- (void)abandonPeripheralRejecting:(BOOL)reject reason:(NSString *)reason
{
    CBPeripheral *peripheral = _peripheral;
    [self resetLinkWithReason:reason];
    _connectedAt = 0.0;
    if (!peripheral) {
        [self setState:SCLinkFinding reason:reason];
        return;
    }
    if (!reject) {
        [_central cancelPeripheralConnection:peripheral];
        [self oweConnectBecause:reason];
        return;
    }
    [_rejected addObject:peripheral.identifier];
    _peripheral = nil;
    _connectOwed = NO;
    _peripheralOnTrial = NO;
    peripheral.delegate = nil;
    [_central cancelPeripheralConnection:peripheral];
    [self setState:SCLinkFinding reason:reason];
    [self findPass];    // another candidate may be waiting
}

- (void)beginServiceDiscoveryBecause:(NSString *)reason
{
    [self setState:SCLinkDiscoveringServices reason:reason];
    [self armWatchdogFor:@"service discovery"];
    [_peripheral discoverServices:nil];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(nullable NSError *)error
{
    if (!SCSamePeripheral(peripheral, _peripheral) || _state != SCLinkDiscoveringServices) {
        return;
    }
    SCTimerCancel(&_watchdogTimer);
    if (error) {
        SCLog(@"BLE: service discovery failed: %@", SCErrorDescription(error));
        if (![self dropTrialCandidateBecause:@"failed service discovery"]) {
            [self abandonPeripheralRejecting:NO reason:@"service discovery failed"];
        }
        return;
    }

    CBService *valve = nil;
    for (CBService *service in peripheral.services) {
        BOOL isValve = [service.UUID isEqual:_uuidService];
        SCLog(@"BLE: GATT service %@%@%@", service.UUID.UUIDString, service.isPrimary ? @"" : @" (secondary)",
              isValve ? @"  <- Valve controller service" : @"");
        if (isValve) {
            valve = service;
        }
    }
    if (!valve) {
        SCLog(@"BLE: %@ has no Valve service %@ among its %lu service(s): not a Steam Controller this tweak can use. "
              @"It is ignored until the app becomes active again.", SCPeripheralDescription(peripheral),
              _uuidService.UUIDString, (unsigned long)peripheral.services.count);
        [self abandonPeripheralRejecting:YES reason:@"no Valve service"];
        return;
    }

    _peripheralOnTrial = NO;    // whatever its name, it is a Valve controller
    [self setState:SCLinkDiscoveringCharacteristics reason:@"Valve service found"];
    [self armWatchdogFor:@"characteristic discovery"];
    [peripheral discoverCharacteristics:nil forService:valve];
}

// Role of a characteristic for the log. Valve's rule for the ones without a fixed role:
// the fourth UUID byte minus 0x35 is the HID report id, and ids from 0x80 are output reports.
- (NSString *)roleOfCharacteristic:(CBCharacteristic *)characteristic
{
    CBUUID *uuid = characteristic.UUID;
    if ([uuid isEqual:_uuidInputA])  { return @"input report 0x45 (state, layout A)"; }
    if ([uuid isEqual:_uuidInputB])  { return @"input report 0x47 (state, layout B)"; }
    if ([uuid isEqual:_uuidFeature]) { return @"feature / command channel"; }
    if ([uuid isEqual:_uuidBattery]) { return @"input report 0x43 (battery)"; }
    if ([uuid isEqual:_uuidRumble])  { return @"output report 0x80 (rumble)"; }
    if ([uuid isEqual:_uuidPulse])   { return @"output report 0x81 (trackpad haptic pulse)"; }

    NSString *text = uuid.UUIDString.uppercaseString;
    if (text.length == 36 && [text hasPrefix:@"100F6C"] && [text hasSuffix:@SC_UUID_SUFFIX]) {
        unsigned int byte = 0;
        [[NSScanner scannerWithString:[text substringWithRange:NSMakeRange(6, 2)]] scanHexInt:&byte];
        if (byte == 0x33) {
            return @"2015 Steam Controller input";
        }
        if (byte > 0x35) {
            unsigned int reportId = byte - 0x35;
            return [NSString stringWithFormat:@"%@ 0x%02X (by the UUID rule; unused)",
                    reportId >= 0x80 ? @"output report" : @"report", reportId];
        }
    }
    return @"unknown";
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverCharacteristicsForService:(CBService *)service error:(nullable NSError *)error
{
    if (!SCSamePeripheral(peripheral, _peripheral) || _state != SCLinkDiscoveringCharacteristics
        || ![service.UUID isEqual:_uuidService]) {
        return;
    }
    SCTimerCancel(&_watchdogTimer);
    if (error) {
        SCLog(@"BLE: characteristic discovery failed: %@", SCErrorDescription(error));
        [self abandonPeripheralRejecting:NO reason:@"characteristic discovery failed"];
        return;
    }

    // The table of the real device is not in any reference: log all of it, every time.
    BOOL sawLegacyInput = NO;
    NSMutableArray<CBCharacteristic *> *otherNotifying = [NSMutableArray array];
    SCLog(@"BLE: GATT table of the Valve service, %lu characteristic(s):", (unsigned long)service.characteristics.count);
    for (CBCharacteristic *characteristic in service.characteristics) {
        CBUUID *uuid = characteristic.UUID;
        NSString *role = [self roleOfCharacteristic:characteristic];
        SCLog(@"BLE: GATT   %@  properties=%@  %@", uuid.UUIDString, SCPropertiesDescription(characteristic.properties), role);
        if ([uuid isEqual:_uuidInputA]) {
            _inputA = characteristic;
        } else if ([uuid isEqual:_uuidInputB]) {
            _inputB = characteristic;
        } else if ([uuid isEqual:_uuidFeature]) {
            _feature = characteristic;
        } else if ([uuid isEqual:_uuidBattery]) {
            _battery = characteristic;
        } else if ([uuid isEqual:_uuidRumble]) {
            _rumble = characteristic;
        } else if ([uuid isEqual:_uuidPulse]) {
            _pulse = characteristic;
        } else {
            if ([role hasPrefix:@"2015"]) {
                sawLegacyInput = YES;
            }
            if (characteristic.properties & (CBCharacteristicPropertyNotify | CBCharacteristicPropertyIndicate)) {
                [otherNotifying addObject:characteristic];
            }
        }
    }
    [self logWriteLimitsAt:@"characteristic discovery"];

    if (!_inputA && !_inputB) {
        SCLog(@"BLE: no input characteristic (neither %@ nor %@) in the Valve service: no reports can be received.%@ "
              @"The device is ignored until the app becomes active again.", _uuidInputA.UUIDString, _uuidInputB.UUIDString,
              sawLegacyInput ? @" This looks like the 2015 Steam Controller, which is not supported." : @"");
        [self abandonPeripheralRejecting:YES reason:@"no input characteristic"];
        return;
    }
    if (!_feature) {
        SCLog(@"BLE: no feature characteristic %@: lizard mode cannot be turned off and the IMU cannot be enabled. "
              @"Buttons and sticks may still work; the gyro will not.", _uuidFeature.UUIDString);
    } else {
        _featureWriteType = [self writeTypeForCharacteristic:_feature override:_featureWriteTypeOverride label:@"feature"];
    }
    if (_rumble) {
        _rumbleWriteType = [self writeTypeForCharacteristic:_rumble override:-1 label:@"rumble"];
    }
    if (_pulse) {
        _pulseWriteType = [self writeTypeForCharacteristic:_pulse override:-1 label:@"trackpad pulse"];
    }

    // Which of the two state characteristics a given firmware streams on is unknown:
    // subscribe to both unless the config pins one.
    NSMutableArray<CBCharacteristic *> *subscriptions = [NSMutableArray array];
    BOOL useA = _inputA != nil, useB = _inputB != nil;
    if (_inputPreference == SCInputOnlyA) {
        if (_inputA) {
            useB = NO;
        } else {
            SCLog(@"BLE: config input=45 but the controller has no %@; using what exists", _uuidInputA.UUIDString);
        }
    } else if (_inputPreference == SCInputOnlyB) {
        if (_inputB) {
            useA = NO;
        } else {
            SCLog(@"BLE: config input=47 but the controller has no %@; using what exists", _uuidInputB.UUIDString);
        }
    }
    if (useA) { [subscriptions addObject:_inputA]; }
    if (useB) { [subscriptions addObject:_inputB]; }
    if (_battery) { [subscriptions addObject:_battery]; }
    if (_subscribeAll) {
        [subscriptions addObjectsFromArray:otherNotifying];
    }
    for (CBCharacteristic *characteristic in subscriptions) {
        if (!(characteristic.properties & (CBCharacteristicPropertyNotify | CBCharacteristicPropertyIndicate))) {
            SCLog(@"BLE: %@ advertises neither notify nor indicate; subscribing anyway", characteristic.UUID.UUIDString);
        }
    }
    _subscriptions = subscriptions;

    [self setState:SCLinkSubscribing reason:@"characteristics found"];
    _notifyAttempts = 0;
    _subscribingSince = SCUptime();
    _notifyTimer = [self timerAfter:kNotifyRetryInterval repeating:kNotifyRetryInterval handler:^{
        [self subscribePass];
    }];
    [self armEarlyWrites];
    [self subscribePass];
}

- (CBCharacteristicWriteType)writeTypeForCharacteristic:(CBCharacteristic *)characteristic override:(NSInteger)override label:(NSString *)label
{
    CBCharacteristicProperties properties = characteristic.properties;
    CBCharacteristicWriteType type;
    NSString *why;
    if (override >= 0) {
        type = (CBCharacteristicWriteType)override;
        why = @"forced by config";
    } else if (properties & CBCharacteristicPropertyWrite) {
        type = CBCharacteristicWriteWithResponse;
        why = @"property bits";
    } else if (properties & CBCharacteristicPropertyWriteWithoutResponse) {
        type = CBCharacteristicWriteWithoutResponse;
        why = @"property bits";
    } else {
        // Valve writes with response without looking at the bits.
        type = CBCharacteristicWriteWithResponse;
        why = @"no write bit advertised; trying with response anyway";
    }
    SCLog(@"BLE: %@ writes go out %@ (%@)", label,
          type == CBCharacteristicWriteWithResponse ? @"with response" : @"without response", why);
    return type;
}

- (void)peripheral:(CBPeripheral *)peripheral didModifyServices:(NSArray<CBService *> *)invalidatedServices
{
    if (!SCSamePeripheral(peripheral, _peripheral) || _state < SCLinkDiscoveringServices) {
        return;
    }
    // The system caches the GATT database of a bonded device; a firmware update or a
    // re-pair invalidates it while connected. Once the Valve service is in use, only its
    // own invalidation matters: the characteristic objects of other services are not held.
    BOOL valveInvalidated = NO;
    for (CBService *service in invalidatedServices) {
        if ([service.UUID isEqual:_uuidService]) {
            valveInvalidated = YES;
        }
    }
    if (_state >= SCLinkSubscribing && !valveInvalidated) {
        SCLog(@"BLE: the controller changed its services (%lu invalidated, not the Valve service); the link is kept",
              (unsigned long)invalidatedServices.count);
        return;
    }
    SCLog(@"BLE: the controller changed its services (%lu invalidated%@); discovering again",
          (unsigned long)invalidatedServices.count, valveInvalidated ? @", among them the Valve service" : @"");
    [self resetLinkWithReason:@"services changed"];
    [self beginServiceDiscoveryBecause:@"services changed"];
}

- (void)peripheralDidUpdateName:(CBPeripheral *)peripheral
{
    SCLog(@"BLE: peripheral name is now %@", SCPeripheralDescription(peripheral));
}

#pragma mark S4: subscribing

// Until the user has accepted the pairing request, setNotifyValue: fails silently, and
// CoreBluetooth never says when pairing completed. So the request is repeated until a
// state report proves it worked. Nothing is written to the controller at first: Valve
// found that talking to a half-paired controller can upset the system's Bluetooth stack.
// See earlyWriteTick for what happens when no report comes at all.
- (void)subscribePass
{
    if (_state != SCLinkSubscribing || !_peripheral) {
        SCTimerCancel(&_notifyTimer);
        return;
    }
    _notifyAttempts++;
    NSMutableArray<NSString *> *summary = [NSMutableArray array];
    for (CBCharacteristic *characteristic in _subscriptions) {
        [summary addObject:[NSString stringWithFormat:@"%@ notifying=%d", SCShortUUID(characteristic.UUID),
                            characteristic.isNotifying]];
        [_peripheral setNotifyValue:YES forCharacteristic:characteristic];
    }
    if (_notifyAttempts <= 3) {
        SCLog(@"BLE: setNotifyValue:YES, attempt %lu (%@)", (unsigned long)_notifyAttempts, [summary componentsJoinedByString:@", "]);
    } else {
        SCLogEvery(@"ble.subscribe", 10.0, @"BLE: still no state report after %lu subscribe attempts (%@). Maintenance message "
                   @"before the first report: %@. If the iPad shows a pairing request, accept it. If notifying=1 already, press a "
                   @"button on the controller. If neither helps, forget the controller in Settings > Bluetooth and pair it again.",
                   (unsigned long)_notifyAttempts, [summary componentsJoinedByString:@", "], [self earlyWriteDescription]);
    }
    [self publishStatus];
}

#pragma mark S4 fallback: writing before the first report

// On the owner's iPad the controller pairs as a keyboard: its firmware starts in "lizard
// mode" and iPadOS holds the connection through HID-over-GATT. Whether such a controller
// sends state reports on the Valve service before lizard mode is switched off is not
// known. If it does not, waiting for the first report before the first write would wait
// for ever, so after `writeBeforeReady` seconds without a report the maintenance message
// (lizard off + IMU on) goes out anyway, and again every maintenance period, until the
// first report arrives or the link goes away. The link still becomes READY only on the
// first state report.
- (void)armEarlyWrites
{
    SCTimerCancel(&_earlyWriteTimer);
    if (!_feature || _shuttingDown) {
        return;     // the missing feature characteristic already has its own log line
    }
    if (_writeBeforeReady <= 0.0) {
        SCLog(@"BLE: writeBeforeReady=0: nothing is written to the controller until its first state report arrives");
        return;
    }
    SCLog(@"BLE: waiting for the first state report; if none has come after %g s the maintenance message is sent anyway "
          @"(writeBeforeReady)", _writeBeforeReady);
    _earlyWriteTimer = [self timerAfter:_writeBeforeReady repeating:_maintenanceInterval handler:^{
        [self earlyWriteTick];
    }];
}

// Whether the controller acknowledged the subscription to a state report. The battery
// characteristic does not count: it can be open to read while the input ones still wait
// for pairing.
- (BOOL)anySubscriptionNotifying
{
    return _inputA.isNotifying || _inputB.isNotifying;
}

- (void)earlyWriteTick
{
    if (_state != SCLinkSubscribing || !_feature || !_peripheral || _shuttingDown) {
        SCTimerCancel(&_earlyWriteTimer);
        return;
    }
    double waited = SCUptime() - _subscribingSince;
    if (!_earlyWritesStarted) {
        // "No report although the controller accepted the subscription" is the lizard
        // mode case. While no subscription has been acknowledged at all, the likelier
        // reason is a pairing request that is still open, the one moment Valve warns
        // against writing in; then the write waits, but not for ever.
        BOOL notifying = [self anySubscriptionNotifying];
        if (!notifying && waited < kUnsubscribedWriteGrace) {
            SCLogEvery(@"ble.early.held", 10.0, @"BLE: no state report %.0f s after subscribing, but the controller has not "
                       @"acknowledged any subscription either, so a pairing request may still be open: accept it if the iPad "
                       @"shows one. The maintenance message is held back until a subscription is acknowledged, at the latest "
                       @"until %.0f s after subscribing.", waited, kUnsubscribedWriteGrace);
            return;
        }
        _earlyWritesStarted = YES;
        SCLog(@"BLE: no state report %.0f s after subscribing (%@); the controller may be waiting for lizard mode to be "
              @"switched off, sending the maintenance message now and every %.0f ms until the first report arrives. "
              @"Set writeBeforeReady=0 to never write before the first report.", waited,
              notifying ? @"the subscription was acknowledged" : @"no subscription was acknowledged either",
              _maintenanceInterval * 1000.0);
    }
    [self writeMaintenanceBecause:@"no state report yet"];
    [self publishStatus];
}

// For the "still no state report" line: are writes going out, and does the controller
// acknowledge them?
- (NSString *)earlyWriteDescription
{
    if (!_feature) {
        return @"not possible, the controller has no feature characteristic";
    }
    if (_writeBeforeReady <= 0.0) {
        return @"not sent, writeBeforeReady=0";
    }
    if (!_earlyWritesStarted) {
        // (This line and the first fallback write are due at the same moment when
        // writeBeforeReady is a whole number of seconds, in either order.)
        if (SCUptime() - _subscribingSince < _writeBeforeReady || [self anySubscriptionNotifying]) {
            return [NSString stringWithFormat:@"not sent yet, it starts %g s after subscribing", _writeBeforeReady];
        }
        return [NSString stringWithFormat:@"held back until a subscription is acknowledged (notifying=1), at the latest "
                @"until %.0f s after subscribing", kUnsubscribedWriteGrace];
    }
    if (_featureWriteType == CBCharacteristicWriteWithoutResponse) {
        return [NSString stringWithFormat:@"sent %llu time(s) without response, a write type the controller never "
                @"acknowledges", (unsigned long long)_earlyWritesSent];
    }
    NSString *verdict;
    if (_earlyWritesAcked > 0) {
        verdict = @"the controller accepts the writes but still sends no report";
    } else if (_earlyWritesFailed > 0) {
        verdict = @"the controller rejects the writes, see the FAILED lines above";
    } else {
        verdict = @"the controller has not answered any of them";
    }
    return [NSString stringWithFormat:@"sent %llu time(s), %llu acknowledged, %llu rejected, %lu unanswered%@ (%@)",
            (unsigned long long)_earlyWritesSent, (unsigned long long)_earlyWritesAcked, (unsigned long long)_earlyWritesFailed,
            (unsigned long)_pendingFeatureWrites.count,
            _featureResultsMissing ? @", write results are not reported on this link" : @"", verdict];
}

- (void)peripheral:(CBPeripheral *)peripheral
    didUpdateNotificationStateForCharacteristic:(CBCharacteristic *)characteristic
                                          error:(nullable NSError *)error
{
    if (!SCSamePeripheral(peripheral, _peripheral)) {
        return;
    }
    NSString *uuid = characteristic.UUID.UUIDString;
    if (error) {
        SCLogEvery([@"ble.notifyState.error." stringByAppendingString:uuid], 10.0, @"BLE: subscribing to %@ failed: %@", uuid,
                   SCErrorDescription(error));
    } else {
        SCLogEvery([NSString stringWithFormat:@"ble.notifyState.%@.%d", uuid, characteristic.isNotifying], 10.0,
                   @"BLE: %@ notifying=%d", uuid, characteristic.isNotifying);
    }
}

#pragma mark S5: ready, and every notification

- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic error:(nullable NSError *)error
{
    double now = SCUptime();
    if (!SCSamePeripheral(peripheral, _peripheral)) {
        return;
    }
    CBUUID *uuid = characteristic.UUID;
    if (_state != SCLinkSubscribing && _state != SCLinkReady) {
        // A value that is still in flight from a link that was just closed, or from
        // characteristics that are being discovered again. Acting on it would make the
        // link "ready" with no characteristics to write to.
        _strayValues++;
        SCLogEvery(@"ble.value.stray", 10.0, @"BLE: value on %@ while %@; ignored (%llu so far)", uuid.UUIDString,
                   SCLinkStateName(_state), (unsigned long long)_strayValues);
        return;
    }
    if (error) {
        SCLogEvery([@"ble.value.error." stringByAppendingString:uuid.UUIDString], 10.0, @"BLE: value update on %@ failed: %@",
                   uuid.UUIDString, SCErrorDescription(error));
        return;
    }
    NSData *value = characteristic.value;
    if (!value) {
        return;
    }
    const uint8_t *bytes = value.bytes;
    NSUInteger length = value.length;

    // The characteristic decides what a value is; both state layouts are 45 bytes long.
    SCReportKind kind = SCReportUnknown;
    uint64_t *seen = NULL;
    if ([uuid isEqual:_uuidInputB]) {
        kind = SCReportStateB;
        seen = &_valuesB;
    } else if ([uuid isEqual:_uuidInputA]) {
        kind = SCReportStateA;
        seen = &_valuesA;
    } else if ([uuid isEqual:_uuidBattery]) {
        kind = SCReportBattery;
        seen = &_valuesBattery;
    }

    if (kind == SCReportUnknown) {
        // Only reached with bleSubscribeAll, or for a read nobody asked for. Never parsed.
        NSString *key = uuid.UUIDString;
        if ([_otherNotifyCounts countForObject:key] < 5) {
            [_otherNotifyCounts addObject:key];
            SCLogHex([NSString stringWithFormat:@"BLE: value on %@ (%lu bytes, not parsed)", key, (unsigned long)length], bytes, length);
        } else {
            SCLogEvery([@"ble.other." stringByAppendingString:key], 10.0, @"BLE: value on %@ (%lu bytes, not parsed): %@", key,
                       (unsigned long)length, SCHexString(bytes, length));
        }
        return;
    }

    // The first five values of each characteristic on every connection, with the UUID
    // they arrived on. SCCore keeps sampling the stream it is given after that.
    if (++*seen <= 5) {
        SCLogHex([NSString stringWithFormat:@"BLE: value #%llu on %@ (report 0x%02X, %lu bytes)", (unsigned long long)*seen,
                  SCShortUUID(uuid), (unsigned)kind, (unsigned long)length], bytes, length);
    }

    if (kind == SCReportStateA || kind == SCReportStateB) {
        if (length != SC_STATE_LEN) {
            _wrongLengthCount++;
            if (length == 20) {
                SCLogEvery(@"ble.len20", 30.0, @"BLE: state report of 20 bytes instead of %d: the ATT MTU was never raised above the "
                           @"default 23, so reports are truncated and unusable (%llu so far)", SC_STATE_LEN,
                           (unsigned long long)_wrongLengthCount);
            } else {
                SCLogEvery(@"ble.len", 30.0, @"BLE: state report of %lu bytes instead of %d (%llu wrong-length reports so far)",
                           (unsigned long)length, SC_STATE_LEN, (unsigned long long)_wrongLengthCount);
            }
            if (_activeInput && ![uuid isEqual:_activeInput.UUID]) {
                return;
            }
        } else if (!_activeInput) {
            if (![self isSubscribedTo:uuid]) {
                // Only possible when the config pins the other state characteristic and
                // something else in this process turned notifications on for this one.
                _inactiveInputDrops++;
                SCLogEvery(@"ble.value.unsubscribed", 30.0, @"BLE: state report 0x%02X on %@, which config input= excludes; "
                           @"ignored (%llu so far)", (unsigned)kind, uuid.UUIDString, (unsigned long long)_inactiveInputDrops);
                return;
            }
            [self becomeReadyWithInput:characteristic kind:kind at:now];
            [self noteReportAt:now];
        } else if ([uuid isEqual:_activeInput.UUID]) {
            [self noteReportAt:now];
        } else if (![self adoptSecondInput:characteristic kind:kind at:now]) {
            _inactiveInputDrops++;
            return;
        }
    }

    SCCoreHandleNotification(kind, bytes, length, now);
}

// The first full-length state report: pairing is complete and notifications work.
- (void)becomeReadyWithInput:(CBCharacteristic *)characteristic kind:(SCReportKind)kind at:(double)now
{
    SCTimerCancel(&_notifyTimer);
    SCTimerCancel(&_earlyWriteTimer);   // from here on the keep-alive below is the only periodic writer
    _activeInput = characteristic;
    _activeKind = kind;
    _readyAt = now;
    _reportCount = 0;
    _windowStart = 0.0;
    SCLog(@"BLE: first state report (0x%02X on %@) %.1f s after connecting, after %lu subscribe attempt(s)", (unsigned)kind,
          characteristic.UUID.UUIDString, now - _connectedAt, (unsigned long)_notifyAttempts);
    [self logWriteLimitsAt:@"ready"];
    [self setState:SCLinkReady reason:@"first state report"];
    [self rememberIdentifier:_peripheral.identifier];

    // If both state characteristics are subscribed, the other one gets one second to
    // show up; after that the choice is final.
    CBCharacteristic *other = [self otherSubscribedInput];
    if (other) {
        _inputChoiceDeadline = now + kInputChoiceWindow;
        uint64_t generation = _linkGeneration;
        _inputChoiceTimer = [self timerAfter:kInputChoiceWindow repeating:0.0 handler:^{
            [self closeInputChoice:generation];
        }];
    } else {
        _inputChoiceDeadline = 0.0;
    }

    _coreReady = YES;
    SCCoreSetLinkReady(YES);
    // Reports that stop without a disconnect must not leave the last rotation acting on
    // the game, and a long press becomes due without a report. SCCore can only notice if it
    // is told the time while nothing arrives, and it wants that from this queue, the one
    // that delivers the reports and link changes.
    _silenceTimer = [self timerAfter:kSilenceTickInterval repeating:kSilenceTickInterval handler:^{
        [self silenceTick];
    }];

    // The first write to the controller, then the keep-alive. Without a feature
    // characteristic the timer still runs for the stall check and the status line.
    NSTimeInterval firstKeepAlive = _maintenanceInterval;
    if (_earlyWritesSent == 0) {
        [self writeMaintenanceBecause:@"ready"];
    } else {
        // The maintenance message already went out while waiting for this report.
        double sinceLast = now - _lastEarlyWriteAt;
        BOOL justWritten = sinceLast < kMaintenanceMinGap;
        BOOL noResponse = (_featureWriteType == CBCharacteristicWriteWithoutResponse);
        SCLog(@"BLE: this first report came %.1f s after the maintenance message was first written without one (%llu written, "
              @"%llu acknowledged, %llu rejected%@); the last one went out %.0f ms ago, so %@", now - _firstEarlyWriteAt,
              (unsigned long long)_earlyWritesSent, (unsigned long long)_earlyWritesAcked, (unsigned long long)_earlyWritesFailed,
              noResponse ? @", written without response" : @"", sinceLast * 1000.0,
              justWritten ? @"it is not repeated now; the keep-alive carries on from it" : @"it is written again now");
        if (justWritten) {
            firstKeepAlive = MAX(_maintenanceInterval - sinceLast, 0.05);
        } else {
            [self writeMaintenanceBecause:@"ready"];
        }
        if (!_maintenanceConfirmedThisLink && (_earlyWritesAcked > 0 || noResponse)) {
            _maintenanceConfirmedThisLink = YES;
            [self afterFirstMaintenance];
        }
    }
    _maintenanceTimer = [self timerAfter:firstKeepAlive repeating:_maintenanceInterval handler:^{
        [self maintenanceTick];
    }];
    [self applyRumble];
}

// Twenty times a second while READY (see SCCoreNoteSilence). Cancelled in
// resetLinkWithReason before SCCore is told that the link is gone.
- (void)silenceTick
{
    if (!_coreReady) {
        SCTimerCancel(&_silenceTimer);
        return;
    }
    SCCoreNoteSilence(SCUptime());
}

- (BOOL)isSubscribedTo:(CBUUID *)uuid
{
    for (CBCharacteristic *characteristic in _subscriptions) {
        if ([characteristic.UUID isEqual:uuid]) {
            return YES;
        }
    }
    return NO;
}

- (nullable CBCharacteristic *)otherSubscribedInput
{
    for (CBCharacteristic *characteristic in _subscriptions) {
        BOOL isInput = [characteristic.UUID isEqual:_uuidInputA] || [characteristic.UUID isEqual:_uuidInputB];
        if (isInput && ![characteristic.UUID isEqual:_activeInput.UUID]) {
            return characteristic;
        }
    }
    return nil;
}

// A state report on the characteristic that is not the active source. Inside the decision
// window the newer packet (0x47) wins; afterwards the active source stays. Returns YES if
// this report now belongs to the active source.
- (BOOL)adoptSecondInput:(CBCharacteristic *)characteristic kind:(SCReportKind)kind at:(double)now
{
    if (_inputChoiceDeadline <= 0.0 || now > _inputChoiceDeadline) {
        return NO;
    }
    CBCharacteristic *loser;
    BOOL adopted = NO;
    if (kind == SCReportStateB && _activeKind == SCReportStateA) {
        loser = _activeInput;
        _activeInput = characteristic;
        _activeKind = kind;
        adopted = YES;
        [self noteReportAt:now];
    } else {
        loser = characteristic;
    }
    SCLog(@"BLE: both state characteristics deliver; keeping report 0x47 (%@) and unsubscribing from 0x45 (%@)",
          _uuidInputB.UUIDString, _uuidInputA.UUIDString);
    _inputChoiceDeadline = 0.0;
    SCTimerCancel(&_inputChoiceTimer);
    [_peripheral setNotifyValue:NO forCharacteristic:loser];
    [self publishStatus];
    return adopted;
}

- (void)closeInputChoice:(uint64_t)generation
{
    SCTimerCancel(&_inputChoiceTimer);
    if (generation != _linkGeneration || _state != SCLinkReady || _inputChoiceDeadline <= 0.0) {
        return;
    }
    _inputChoiceDeadline = 0.0;
    CBCharacteristic *other = [self otherSubscribedInput];
    if (other) {
        SCLog(@"BLE: only report 0x%02X (%@) delivers; unsubscribing from the silent %@", (unsigned)_activeKind,
              _activeInput.UUID.UUIDString, other.UUID.UUIDString);
        [_peripheral setNotifyValue:NO forCharacteristic:other];
    }
}

// Notification rate and inter-arrival jitter of the active source. The rate iPadOS
// negotiates is unknown (references measured 66 to 157 Hz on other hosts).
- (void)noteReportAt:(double)now
{
    _reportCount++;
    if (_windowStart <= 0.0) {
        _windowStart = now;
        _windowLength = 2.0;
        _windowCount = 0;
        _windowBursts = 0;
        _windowGapSum = 0.0;
        _windowGapMin = 0.0;
        _windowGapMax = 0.0;
        _lastReportAt = now;
        return;
    }
    double gap = now - _lastReportAt;
    _lastReportAt = now;
    _windowGapSum += gap;
    if (_windowCount == 0 || gap < _windowGapMin) { _windowGapMin = gap; }
    if (gap > _windowGapMax) { _windowGapMax = gap; }
    if (gap < 0.001) { _windowBursts++; }
    _windowCount++;

    double elapsed = now - _windowStart;
    if (elapsed < _windowLength) {
        return;
    }
    _rateHz = (double)_windowCount / elapsed;
    _rateGapMin = _windowGapMin;
    _rateGapMean = _windowGapSum / (double)_windowCount;
    _rateGapMax = _windowGapMax;
    SCLog(@"BLE: report rate %.1f Hz over %.0f s (%llu reports; gap min/mean/max %.1f/%.1f/%.1f ms; %llu arrived within 1 ms "
          @"of the previous one, i.e. batched)", _rateHz, elapsed, (unsigned long long)_windowCount, _rateGapMin * 1000.0,
          _rateGapMean * 1000.0, _rateGapMax * 1000.0, (unsigned long long)_windowBursts);
    // First figure after 2 s, the next after 10 s, then once a minute.
    _windowLength = _windowLength < 10.0 ? 10.0 : 60.0;
    _windowStart = now;
    _windowCount = 0;
    _windowBursts = 0;
    _windowGapSum = 0.0;
    _windowGapMin = 0.0;
    _windowGapMax = 0.0;
}

#pragma mark Feature channel

- (NSString *)featureLengthDescription
{
    switch (_featureLengthMode) {
        case SCFeatureLengthFixed:    return [NSString stringWithFormat:@"%lu(fixed)", (unsigned long)_featureFixedLength];
        case SCFeatureLengthUnpadded: return @"unpadded(fixed)";
        case SCFeatureLengthLadder:   break;
    }
    NSUInteger length = kFeatureLadder[_ladderStep];
    return [NSString stringWithFormat:@"%@(%@)", length ? [NSString stringWithFormat:@"%lu", (unsigned long)length] : @"unpadded",
            _ladderSettled ? @"accepted" : @"untested"];
}

// Valve's iOS code puts 64 bytes on the air and its Android code 62, so the firmware
// tolerates more than one length; which lengths this firmware accepts through
// CoreBluetooth is unknown. The ladder starts at 64.
- (NSUInteger)featureWriteLengthFor:(size_t)meaningful
{
    NSUInteger length = 0;
    switch (_featureLengthMode) {
        case SCFeatureLengthFixed:    length = _featureFixedLength; break;
        case SCFeatureLengthUnpadded: length = 0; break;
        case SCFeatureLengthLadder:   length = kFeatureLadder[_ladderStep]; break;
    }
    return MAX(length, (NSUInteger)meaningful);
}

// Writes one feature message. Only in S5, or in S4 once the writeBeforeReady fallback has
// started on this link: otherwise nothing may be written before the first report.
- (BOOL)writeFeature:(SCFeatureMessage)message reason:(NSString *)reason
{
    BOOL beforeReady = (_state == SCLinkSubscribing && _earlyWritesStarted);
    if ((_state != SCLinkReady && !beforeReady) || !_feature || !_peripheral || _shuttingDown) {
        return NO;
    }
    uint8_t body[SC_FEATURE_LEN] = { 0 };
    size_t meaningful = SCBuildFeature(message, body);
    if (meaningful < 2 || meaningful > SC_FEATURE_LEN) {
        SCLogOnce([NSString stringWithFormat:@"ble.feature.unbuilt.%d", (int)message],
                  @"BLE: feature message %d (%s) could not be built; not sent", (int)message, SCFeatureName(message));
        return NO;
    }
    NSUInteger length = [self featureWriteLengthFor:meaningful];
    double now = SCUptime();

    if (_featureWriteType == CBCharacteristicWriteWithoutResponse) {
        // A value longer than this limit is dropped by CoreBluetooth without any report.
        NSUInteger limit = [_peripheral maximumWriteValueLengthForType:CBCharacteristicWriteWithoutResponse];
        if (meaningful > limit) {
            SCLogEvery(@"ble.feature.tooLong", 30.0, @"BLE: %s needs %lu bytes but a write without response carries at most %lu; not sent",
                       SCFeatureName(message), (unsigned long)meaningful, (unsigned long)limit);
            _featureWritesSkipped++;
            return NO;
        }
        length = MIN(length, limit);
        [_peripheral writeValue:[NSData dataWithBytes:body length:length] forCharacteristic:_feature type:CBCharacteristicWriteWithoutResponse];
        _featureWritesUnconfirmed++;
        [self noteWriteBeforeReady:beforeReady message:message at:now];
        if (_featureResultsLogged < kVerboseWriteResults) {
            _featureResultsLogged++;
            SCLog(@"BLE: write %@ <- %s, %lu bytes, without response (%@): no result is reported for this write type; "
                  @"success shows as the IMU going live", SCShortUUID(_feature.UUID), SCFeatureName(message),
                  (unsigned long)length, reason);
        }
        // The follow-up to the first maintenance write belongs to READY (becomeReady
        // catches up on it if the message already went out in S4).
        if (message == SCFeatureMaintenance && !_maintenanceConfirmedThisLink && _state == SCLinkReady) {
            _maintenanceConfirmedThisLink = YES;
            [self afterFirstMaintenance];
        }
        return YES;
    }

    if (!_featureResultsMissing && _pendingFeatureWrites.count >= kMaxPendingFeatureWrites) {
        double oldest = now - _pendingFeatureWrites.firstObject.sentAt;
        if (oldest < kWriteResultTimeout) {
            // CoreBluetooth sends one request at a time; more writes would only queue up.
            _featureWritesSkipped++;
            SCLogEvery(@"ble.feature.backlog", 10.0, @"BLE: %lu feature writes are still unanswered (oldest %.1f s ago); skipping %s. "
                       @"The controller is not acknowledging writes.", (unsigned long)_pendingFeatureWrites.count, oldest,
                       SCFeatureName(message));
            return NO;
        }
        // The controller must answer a write request within 30 s or the link is closed.
        // Unanswered for longer on a live link means the results are simply not being
        // reported, and skipping writes for ever would let lizard mode come back.
        SCLog(@"BLE: %lu feature writes got no result for %.0f s although the link is up, so write results are not reported "
              @"on this link. Writing without waiting for them from now on; the write length stays %@.",
              (unsigned long)_pendingFeatureWrites.count, oldest, [self featureLengthDescription]);
        _featureWritesUnconfirmed += _pendingFeatureWrites.count;
        [_pendingFeatureWrites removeAllObjects];
        _featureResultsMissing = YES;
    }
    if (_featureResultsMissing) {
        [_peripheral writeValue:[NSData dataWithBytes:body length:length] forCharacteristic:_feature type:CBCharacteristicWriteWithResponse];
        _featureWritesUnconfirmed++;
        [self noteWriteBeforeReady:beforeReady message:message at:now];
        return YES;
    }
    SCBLEPendingWrite *pending = [[SCBLEPendingWrite alloc] init];
    pending.message = message;
    pending.length = length;
    pending.ladderStep = _ladderStep;
    pending.sentAt = now;
    pending.beforeReady = beforeReady;
    pending.reason = reason;
    [_pendingFeatureWrites addObject:pending];
    [_peripheral writeValue:[NSData dataWithBytes:body length:length] forCharacteristic:_feature type:CBCharacteristicWriteWithResponse];
    [self noteWriteBeforeReady:beforeReady message:message at:now];
    return YES;
}

// Counts the maintenance messages that really went out in S4, for the log and for READY.
- (void)noteWriteBeforeReady:(BOOL)beforeReady message:(SCFeatureMessage)message at:(double)now
{
    if (!beforeReady || message != SCFeatureMaintenance) {
        return;
    }
    if (_earlyWritesSent++ == 0) {
        _firstEarlyWriteAt = now;
    }
    _lastEarlyWriteAt = now;
}

- (void)writeMaintenanceBecause:(NSString *)reason
{
    // Stamped even if the write was skipped (unanswered writes piling up), so that
    // requests are not retried faster than their rate limit.
    double now = SCUptime();
    if (_backgroundedAt > 0.0 && _lastMaintenanceWriteAt > 0.0) {
        // For the line written when the app returns to the foreground.
        _backgroundLongestWritePause = MAX(_backgroundLongestWritePause, now - _lastMaintenanceWriteAt);
    }
    _lastMaintenanceWriteAt = now;
    [self writeFeature:SCFeatureMaintenance reason:reason];
}

// The keep-alive. The firmware watchdog re-enables lizard mode (and, as far as anyone
// knows, drops the IMU setting) a few seconds after the last settings message.
- (void)maintenanceTick
{
    if (_state != SCLinkReady) {
        SCTimerCancel(&_maintenanceTimer);
        return;
    }
    double now = SCUptime();
    [self askForBatteryAt:now];
    if (_feature) {
        [self writeMaintenanceBecause:@"keep-alive"];
        if (_maintenanceConfirmedThisLink && now - _readyAt > 2.0 && !SCCoreImuIsLive()) {
            SCLogEvery(@"ble.imuDead", 30.0, @"BLE: the IMU timestamp is not advancing although the maintenance message is being "
                       @"written (%@). To experiment, set featureLen=short or linuxInit=1 in SCTweak.conf.",
                       [self featureLengthDescription]);
        }
    }
    if (_lastReportAt > 0.0 && now - _lastReportAt > kReportStallWarning) {
        SCLogEvery(@"ble.stall", 30.0, @"BLE: no state report for %.1f s although the link is up. iOS can stop delivering "
                   @"notifications without disconnecting; if this persists, switch the controller off and on.", now - _lastReportAt);
    }
    if (_featureOKSinceSummary > 0 && now - _lastWriteSummaryAt >= 60.0) {
        SCLog(@"BLE: %llu feature write(s) acknowledged in the last %.0f s (%@)", (unsigned long long)_featureOKSinceSummary,
              now - _lastWriteSummaryAt, [self featureLengthDescription]);
        _featureOKSinceSummary = 0;
        _lastWriteSummaryAt = now;
    }
    [self publishStatus];
}

// The controller reports its battery by notification, but when - at once, on a change, once
// a minute - is not documented. If none has come a while after the link was ready, the value
// is read once instead.
- (void)askForBatteryAt:(double)now
{
    if (_batteryAskedFor || !_battery || _valuesBattery > 0 || now - _readyAt < kBatteryPatience) {
        return;
    }
    _batteryAskedFor = YES;
    if (_battery.properties & CBCharacteristicPropertyRead) {
        SCLog(@"BLE: no battery report in the first %.0f s; reading the characteristic", now - _readyAt);
        [_peripheral readValueForCharacteristic:_battery];
    } else {
        SCLog(@"BLE: no battery report in the first %.0f s, and the characteristic cannot be read; waiting for one", now - _readyAt);
    }
}

// SCCore asks for this when reports keep coming but the IMU timestamp stands still. At
// most one write per 500 ms; a request inside that window is served when it ends.
- (void)handleMaintenanceRequestFrom:(NSString *)origin
{
    if (_state != SCLinkReady || !_feature || _shuttingDown) {
        return;
    }
    double now = SCUptime();
    double earliest = _lastMaintenanceWriteAt + kMaintenanceMinGap;
    if (now >= earliest) {
        [self writeRequestedMaintenance:origin];
        return;
    }
    if (_maintenanceRequestTimer) {
        return;
    }
    uint64_t generation = _linkGeneration;
    _maintenanceRequestTimer = [self timerAfter:earliest - now repeating:0.0 handler:^{
        [self deferredMaintenanceRequest:origin generation:generation];
    }];
}

- (void)deferredMaintenanceRequest:(NSString *)origin generation:(uint64_t)generation
{
    SCTimerCancel(&_maintenanceRequestTimer);
    if (generation != _linkGeneration || _state != SCLinkReady) {
        return;
    }
    // A keep-alive that went out in the meantime already did the job.
    if (SCUptime() - _lastMaintenanceWriteAt < kMaintenanceMinGap - 0.02) {
        return;
    }
    [self writeRequestedMaintenance:origin];
}

- (void)writeRequestedMaintenance:(NSString *)origin
{
    _maintenanceRequestWrites++;
    if (_maintenanceRequestWrites <= 5) {
        SCLog(@"BLE: re-sending the maintenance message on request (%@), #%llu", origin, (unsigned long long)_maintenanceRequestWrites);
    } else {
        SCLogEvery(@"ble.maintenanceRequest", 10.0, @"BLE: re-sending the maintenance message on request (%@), #%llu of %llu requests",
                   origin, (unsigned long long)_maintenanceRequestWrites, (unsigned long long)_maintenanceRequests);
    }
    [self writeMaintenanceBecause:origin];
}

// Runs once per link, after the first maintenance write was accepted (or, for writes
// without response, sent).
- (void)afterFirstMaintenance
{
    if (_linuxInit) {
        // The Linux driver's recipe. It is proven over HID-over-GATT only, never over the
        // vendor characteristic, hence opt-in. The keep-alive continues regardless.
        SCLog(@"BLE: linuxInit=1: sending \"clear digital mappings\" and \"lizard off + watchdog off\"");
        [self writeFeature:SCFeatureClearDigitalMappings reason:@"linuxInit"];
        [self writeFeature:SCFeatureLizardOffWatchdogOff reason:@"linuxInit"];
    }
    uint64_t generation = _linkGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kImuCheckDelay * NSEC_PER_SEC)), _queue, ^{
        [self checkImuAfterFirstMaintenance:generation];
    });
}

// The only proof that the controller understood the settings message: the IMU timestamp
// in the state report starts to advance.
- (void)checkImuAfterFirstMaintenance:(uint64_t)generation
{
    if (generation != _linkGeneration || _state != SCLinkReady) {
        return;
    }
    BOOL live = SCCoreImuIsLive();
    SCLog(@"BLE: %.0f ms after %@ the IMU is %@", kImuCheckDelay * 1000.0,
          _earlyWritesSent > 0 ? @"the maintenance message was known to be accepted on the ready link (it was first written before the first report)"
                               : @"the first maintenance write",
          live ? @"live: the feature channel works" : @"NOT live yet (it is requested again with every keep-alive)");
}

- (void)featureWriteFinishedWithError:(nullable NSError *)error
{
    SCBLEPendingWrite *write = _pendingFeatureWrites.firstObject;
    if (!write) {
        SCLogEvery(@"ble.feature.unmatched", 10.0, @"BLE: write result on the feature characteristic that no tracked write is "
                   @"waiting for: %@", SCErrorDescription(error));
        return;
    }
    [_pendingFeatureWrites removeObjectAtIndex:0];
    double took = (SCUptime() - write.sentAt) * 1000.0;
    NSString *target = SCShortUUID(_uuidFeature);
    if (write.beforeReady && write.message == SCFeatureMaintenance) {
        if (error) {
            _earlyWritesFailed++;
        } else {
            _earlyWritesAcked++;
        }
    }

    if (!error) {
        _featureWritesOK++;
        // Every result is logged while it is news: the first ones of a link, anything
        // other than the keep-alive, and the first success after a failure. The steady
        // stream of identical keep-alive results is summarised once a minute.
        if (_featureResultsLogged < kVerboseWriteResults || _lastFeatureWriteFailed || write.message != SCFeatureMaintenance) {
            _featureResultsLogged++;
            SCLog(@"BLE: write %@ <- %s, %lu bytes, with response (%@): ok after %.0f ms", target, SCFeatureName(write.message),
                  (unsigned long)write.length, write.reason, took);
            _lastWriteSummaryAt = SCUptime();
        } else {
            _featureOKSinceSummary++;
        }
        _lastFeatureWriteFailed = NO;
        if (write.message == SCFeatureMaintenance) {
            if (_featureLengthMode == SCFeatureLengthLadder && !_ladderSettled && write.ladderStep == _ladderStep) {
                _ladderSettled = YES;
                SCLog(@"BLE: feature write length settled at %lu bytes; used for every feature write from now on",
                      (unsigned long)write.length);
            }
            if (!_maintenanceConfirmedThisLink && _state == SCLinkReady) {
                _maintenanceConfirmedThisLink = YES;
                [self afterFirstMaintenance];
            }
        }
        return;
    }

    _featureWritesFailed++;
    _lastFeatureWriteFailed = YES;
    if (_featureWritesFailed <= 20) {
        SCLog(@"BLE: write %@ <- %s, %lu bytes, with response (%@): FAILED after %.0f ms: %@", target, SCFeatureName(write.message),
              (unsigned long)write.length, write.reason, took, SCErrorDescription(error));
    } else {
        SCLogEvery(@"ble.feature.error", 10.0, @"BLE: write %@ <- %s, %lu bytes: FAILED (%llu failures so far): %@", target,
                   SCFeatureName(write.message), (unsigned long)write.length, (unsigned long long)_featureWritesFailed,
                   SCErrorDescription(error));
    }

    // The length ladder. Only an ATT error says something about the value itself; a
    // pairing error or a lost connection would fail at every length.
    BOOL aboutTheValue = SCErrorIsATT(error) && !SCErrorIsSecurity(error);
    if (write.message != SCFeatureMaintenance || !aboutTheValue || _featureLengthMode != SCFeatureLengthLadder
        || _ladderSettled || write.ladderStep != _ladderStep) {
        return;
    }
    if (_ladderStep + 1 < kFeatureLadderSteps) {
        _ladderStep++;
        if (_ladderExhaustedThisLink) {
            return;     // going round again, one length per attempt; already reported
        }
        NSUInteger next = kFeatureLadder[_ladderStep];
        SCLog(@"BLE: %lu-byte feature write rejected; next attempt uses %@", (unsigned long)write.length,
              next ? [NSString stringWithFormat:@"%lu bytes", (unsigned long)next] : @"the message without padding");
        [self writeMaintenanceBecause:@"length ladder"];
    } else {
        _ladderStep = 0;
        _ladderExhaustedThisLink = YES;
        // With the IMU off the message is requested twice a second, so the ladder goes
        // round every two seconds: report it once a minute.
        SCLogEvery(@"ble.feature.exhausted", 60.0, @"BLE: the feature characteristic rejected every write length (64, 63, 62 and "
                   @"unpadded). Lizard mode stays on and the gyro stays off. The ladder keeps going round, one length per attempt.");
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didWriteValueForCharacteristic:(CBCharacteristic *)characteristic error:(nullable NSError *)error
{
    if (!SCSamePeripheral(peripheral, _peripheral)) {
        return;
    }
    if ([characteristic.UUID isEqual:_uuidFeature]) {
        [self featureWriteFinishedWithError:error];
    } else if ([characteristic.UUID isEqual:_uuidRumble]) {
        [self rumbleWriteFinishedWithError:error];
    } else if ([characteristic.UUID isEqual:_uuidPulse]) {
        [self pulseWriteFinishedWithError:error];
    } else {
        SCLog(@"BLE: write result on %@, which this tweak never writes: %@", characteristic.UUID.UUIDString, SCErrorDescription(error));
    }
}

#pragma mark Rumble

// Brings the controller in line with what the game asked for. The firmware stops a rumble
// by itself after about 50 ms, so a non-zero value is repeated every 40 ms; stopping
// takes one all-zero body.
- (void)applyRumble
{
    BOOL wanted = (_rumbleLow != 0 || _rumbleHigh != 0);
    if (_state != SCLinkReady || _shuttingDown) {
        return;
    }
    if (!_rumble) {
        if (wanted) {
            SCLogOnce(@"ble.rumble.none", @"BLE: rumble requested but the controller has no rumble characteristic %@; ignored",
                      _uuidRumble.UUIDString);
        }
        return;
    }
    if (wanted && !_rumblePaused) {
        [self writeRumbleLow:_rumbleLow high:_rumbleHigh];
        if (!_rumbleTimer) {
            _rumbleTimer = [self timerAfter:kRumbleResendInterval repeating:kRumbleResendInterval handler:^{
                [self rumbleTick];
            }];
        }
    } else {
        SCTimerCancel(&_rumbleTimer);
        if (_rumbleOnDevice) {
            [self writeRumbleLow:0 high:0];
        }
    }
}

- (void)rumbleTick
{
    if (_state != SCLinkReady || !_rumble || _rumblePaused || (_rumbleLow == 0 && _rumbleHigh == 0)) {
        SCTimerCancel(&_rumbleTimer);
        return;
    }
    [self writeRumbleLow:_rumbleLow high:_rumbleHigh];
}

- (void)writeRumbleLow:(uint16_t)low high:(uint16_t)high
{
    double now = SCUptime();
    // With-response writes queue up inside CoreBluetooth. Never stack them: wait for the
    // previous result and then send whatever is wanted at that moment.
    if (_rumbleInFlight && now - _rumbleSentAt < kRumbleAckTimeout) {
        _rumbleResendOwed = YES;
        return;
    }
    uint8_t body[SC_RUMBLE_LEN] = { 0 };
    SCBuildRumble(low, high, body);
    [_peripheral writeValue:[NSData dataWithBytes:body length:sizeof(body)] forCharacteristic:_rumble type:_rumbleWriteType];
    _rumbleWrites++;
    _rumbleSentAt = now;
    _rumbleInFlight = (_rumbleWriteType == CBCharacteristicWriteWithResponse);
    _rumbleResendOwed = NO;
    _rumbleOnDevice = (low != 0 || high != 0);
    if (_rumbleWrites <= 3) {
        SCLog(@"BLE: write %@ <- rumble low=%u high=%u, %d bytes, %@", SCShortUUID(_uuidRumble), low, high,
              SC_RUMBLE_LEN, _rumbleInFlight ? @"with response" : @"without response");
    }
}

- (void)rumbleWriteFinishedWithError:(nullable NSError *)error
{
    _rumbleInFlight = NO;
    if (error) {
        _rumbleErrors++;
        SCLogEvery(@"ble.rumble.error", 10.0, @"BLE: rumble write FAILED (%llu of %llu): %@", (unsigned long long)_rumbleErrors,
                   (unsigned long long)_rumbleWrites, SCErrorDescription(error));
    } else if (_rumbleWrites <= 3) {
        SCLog(@"BLE: rumble write ok");
    }
    if (_rumbleResendOwed && _state == SCLinkReady && _rumble) {
        _rumbleResendOwed = NO;
        BOOL wanted = (_rumbleLow != 0 || _rumbleHigh != 0) && !_rumblePaused;
        if (wanted) {
            [self writeRumbleLow:_rumbleLow high:_rumbleHigh];
        } else if (_rumbleOnDevice) {
            [self writeRumbleLow:0 high:0];
        }
    }
}

- (void)setRumbleLow:(uint16_t)low high:(uint16_t)high
{
    dispatch_async(_queue, ^{
        [self applyRumbleLow:low high:high];
    });
}

- (void)applyRumbleLow:(uint16_t)low high:(uint16_t)high
{
    if (low == _rumbleLow && high == _rumbleHigh) {
        return;
    }
    _rumbleLow = low;
    _rumbleHigh = high;
    [self applyRumble];
}

#pragma mark Trackpad pulses

// A pulse that waited longer than this would be felt after the event it belongs to.
static const double kPulseStaleSeconds = 0.08;

- (void)padPulse:(SCPadSide)pad on:(uint16_t)onMicros off:(uint16_t)offMicros repeat:(uint16_t)repeat
{
    uint8_t body[SC_PULSE_LEN];
    SCBuildPadPulse(pad, onMicros, offMicros, repeat, body);
    NSData *data = [NSData dataWithBytes:body length:sizeof(body)];
    dispatch_async(_queue, ^{
        [self sendPulse:data];
    });
}

- (void)sendPulse:(NSData *)data
{
    if (_state != SCLinkReady || _shuttingDown) {
        return;
    }
    if (!_pulse) {
        SCLogOnce(@"ble.pulse.none", @"BLE: trackpad haptics requested but the controller has no pulse characteristic %@ "
                  @"(see the GATT table above); the pads stay silent", _uuidPulse.UUIDString);
        return;
    }
    double now = SCUptime();
    if (_pulseInFlight && now - _pulseSentAt < kRumbleAckTimeout) {
        if (_pulseWaiting) {
            _pulseDropped++;
        }
        memcpy(_pulseWaitingBody, data.bytes, SC_PULSE_LEN);
        _pulseWaiting = YES;
        _pulseWaitingSince = now;
        return;
    }
    [_peripheral writeValue:data forCharacteristic:_pulse type:_pulseWriteType];
    _pulseWrites++;
    _pulseSentAt = now;
    _pulseInFlight = (_pulseWriteType == CBCharacteristicWriteWithResponse);
    if (_pulseWrites <= 3) {
        SCLog(@"BLE: write %@ <- trackpad pulse %@, %@", SCShortUUID(_uuidPulse), SCHexString(data.bytes, data.length),
              _pulseInFlight ? @"with response" : @"without response");
    }
}

- (void)pulseWriteFinishedWithError:(nullable NSError *)error
{
    _pulseInFlight = NO;
    if (error) {
        _pulseErrors++;
        SCLogEvery(@"ble.pulse.error", 10.0, @"BLE: trackpad pulse write FAILED (%llu of %llu): %@",
                   (unsigned long long)_pulseErrors, (unsigned long long)_pulseWrites, SCErrorDescription(error));
    } else if (_pulseWrites <= 3) {
        SCLog(@"BLE: trackpad pulse write ok");
    }
    if (_pulseWaiting) {
        _pulseWaiting = NO;
        if (SCUptime() - _pulseWaitingSince <= kPulseStaleSeconds) {
            [self sendPulse:[NSData dataWithBytes:_pulseWaitingBody length:SC_PULSE_LEN]];
        } else {
            _pulseDropped++;
        }
    }
}

#pragma mark Requests from other threads

- (void)requestMaintenance
{
    // SCCore may call this for every report while the IMU is stalled; one queued request
    // at a time is enough.
    if (atomic_flag_test_and_set(&_maintenanceRequestQueued)) {
        return;
    }
    dispatch_async(_queue, ^{
        [self serveQueuedMaintenanceRequest];
    });
}

- (void)serveQueuedMaintenanceRequest
{
    atomic_flag_clear(&_maintenanceRequestQueued);
    _maintenanceRequests++;
    [self handleMaintenanceRequestFrom:@"IMU stalled"];
}

@end

#pragma mark - C interface

static SCBLELink *SCBLESharedLink(void)
{
    static SCBLELink *link;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        link = [[SCBLELink alloc] init];
    });
    return link;
}

void SCBLEStart(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // An SDL game built with its own Steam Controller support brings a second central
        // for the same controller. Whether the two coexist is untested.
        BOOL standDown = SCConfigBool(@"standDownIfSDLBLE", NO);
        SCBLELink *link = SCBLESharedLink();
        if (NSClassFromString(@"HIDBLEManager") != Nil) {
            SCLog(@"BLE: this app contains SDL's own Steam Controller BLE code (class HIDBLEManager); two centrals may "
                  @"compete for the controller. Set standDownIfSDLBLE=1 to leave the controller to the game.");
            if (standDown) {
                SCLog(@"BLE: standDownIfSDLBLE=1: not starting the link");
                return;
            }
        }
        [link start];
    });
}

void SCBLERequestMaintenance(void)
{
    [SCBLESharedLink() requestMaintenance];
}

void SCBLESetRumble(uint16_t lowFrequency, uint16_t highFrequency)
{
    [SCBLESharedLink() setRumbleLow:lowFrequency high:highFrequency];
}

void SCBLEPadPulse(SCPadSide pad, uint16_t onMicros, uint16_t offMicros, uint16_t repeat)
{
    [SCBLESharedLink() padPulse:pad on:onMicros off:offMicros repeat:repeat];
}

NSString *SCBLEStatusLine(void)
{
    return [SCBLESharedLink() statusLine];
}
