// SCCore — see SCCore.h.

#import "SCCore.h"

#import <os/lock.h>
#import <stdatomic.h>

#import "SCBLE.h"
#import "SCConfig.h"
#import "SCGameController.h"
#import "SCHaptics.h"
#import "SCLog.h"
#import "SCMotion.h"
#import "SCOverlay.h"
#include "SCEngine.h"
#include "SCOptions.h"

#pragma mark - Settings

typedef NS_ENUM(NSInteger, SCGyroStickMode) {
    SCGyroStickOff,
    SCGyroStickAlways,
    SCGyroStickWhileHeld,       // only while the chosen control is held
    SCGyroStickUnlessHeld,      // always, except while the chosen control is held
};

// A control that gates the gyro: either a bit of the button field or a trigger pull.
typedef struct {
    uint32_t mask;
    BOOL leftTrigger, rightTrigger;
} SCGate;

// Settings that may change while the game runs (SCCoreReloadSettings). Guarded by gLock, as
// is the layout of the controls, which the engine holds.
typedef struct {
    double stickDeadZone;
    BOOL padHaptics;
    double padHapticStrength, padTickDistance;
    SCGyroStickMode gyroStickMode;
    SCGate gyroStickGate;
    SCGyroStickConfig gyroStick;
    BOOL gyroStickWorldYaw;     // steer about the vertical instead of the controller's own axis
} SCLiveSettings;

static SCLiveSettings gLive;

// Settings that are read once.
static struct {
    double gyroScale, accelScale;
    SCAxisMap gcGyroMap, gcAccelMap, cmGyroMap, cmAccelMap;
    BOOL hasGCFusionGyroMap;        // gcFusionGyroMap given explicitly
    SCAxisMap gcFusionGyroMap;      // raw gyro -> the profile's acceleration frame
    double fusionKp;
    BOOL gyroAutoCalibrate;
    BOOL calibrationLog;
    BOOL rawDump;
} gSettings;

// Rates and thresholds that are not worth exposing.
static const double kImuDeadAfterSeconds   = 0.5;   // no fresh IMU timestamp for this long = not live
static const double kTriggerGateThreshold  = 0.3;   // a trigger counts as "held" for gating past this
static const double kEngineTickAfterSeconds = 0.045; // no report for this long: the engine is told the time instead
static const double kSilenceAfterSeconds   = 0.5;   // no report at all for this long = stalled
static const double kMinStepSeconds        = 0.0002; // floor for device-clock steps only
static const double kMaxStepSeconds        = 0.1;   // longest time one sample is taken to stand for
static const double kUnitWindowSeconds     = 2.0;   // length of one device-against-host comparison
static const int    kUnitWindowMinSamples  = 50;
static const double kUnitWindowsAgree      = 0.03;  // two windows this close make a verdict
static const double kUnitSnap              = 0.05;  // a ratio this close to 1 or a power of two is that
static const double kUnitDeliveryGap       = 0.001; // an arrival this long after the previous one starts a delivery
static const double kUnitCheckPatience     = 10.0;  // say so if no verdict after this long
static const double kImplausibleStepSeconds = 0.25; // a device step this long is a jump of the counter
static const double kImplausibleLeadSeconds = 0.06; // ... and so is one this much longer than the wait for the report
static const int    kFreezeReports         = 8;     // this many reports in a row repeating the timestamp, over more than kIdleAfterSeconds, is a freeze
static const int    kUnitOtherWindows      = 4;     // agreeing windows needed to adopt another unit than the documented one
static const double kNoRotationRepeatSeconds = 0.1; // how often "not rotating" is repeated while the IMU is silent
static const double kIdleAfterSeconds      = 0.05;  // IMU samples this late count as missing
static const double kAccelScaleHintSeconds = 2.0;
static const unsigned long long kMaxRawDumpBytes = 20ull * 1024 * 1024;

#pragma mark - State (guarded by gLock)

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;

static BOOL       gHasState;
static SCRawState gState;
static SCEngine  *gEngine;              // what the layout makes of the reports
static SCEngineOutput gOut;             // ... of the latest one: what the game's controller shows
static uint32_t   gOverlayPresses;      // how many of the requests for the floating menu were passed on
static uint32_t   gLatchedButtons;      // pressed in any report since the last take
static uint64_t   gReportCount;
static uint64_t   gRejectedCount;

static BOOL     gHasImuTimestamp;
static uint32_t gImuTimestamp;
static SCReportKind gImuKind;           // layout the stored timestamp came from
static double   gLastFreshImuHostTime;
static double   gLastReportHostTime;
static BOOL     gImuLive;
static uint64_t gImuSampleCount;        // index of the newest sample, real or "not rotating"
static uint64_t gImuFreshCount;         // real samples only, for the rate in the status line

// Device-clock calibration. The IMU timestamp unit is documented as 1 us (layout A) and
// 32 us (layout B) but was never confirmed on hardware, so the first seconds of data are
// compared with the host clock and the measured ratio is used from then on.
static BOOL   gUnitChecked;         // the documented unit was confirmed for this link and layout: measuring is over
static BOOL   gUseDeviceClock;      // device-clock steps are in use (confirmed, or another unit adopted for now)
static double gUnitCheckStartHostTime;      // when measuring began, for the patience line
static double gUnitWindowStartHost;         // arrival time of the sample the current window starts at (0 = none yet)
static double gUnitWindowDeviceSeconds;     // device clock elapsed since then, in documented units
static int    gUnitWindowSamples;
static double gUnitPreviousRatio;           // result of the window before (0 = none)
static int    gUnitWindowsMeasured;
static BOOL   gUnitOddLogged;               // "does not behave like a clock" was said for this link
static int    gUnitAgreeStreak;             // consecutive windows that agreed with the one before
static double gUnitLastRatio;               // the last window's result, kept across restarts, for the log
static int    gUnitInterruptions;
static double gFrozenSince;                 // arrival time of the first report that repeated the timestamp (0 = none)
static double gFrozenLast;                  // ... and of the latest one
static int    gFrozenReports;               // how many in a row
static BOOL   gUnitCheckPatienceLogged;
static double gDeviceClockScale = 1.0;

// Reports stopped arriving although the link is up (see SCCoreNoteSilence).
static BOOL   gSilent;
static double gSilentSince;

// Time the accelerometer has read something other than about 1 G, for the scale hint.
static double gAccelOffScaleSeconds, gAccelZeroSeconds;
static BOOL   gAccelScaleHintLogged, gAccelZeroLogged;
static int    gBiasLearnCountLogged, gBiasRejectedLogged;
static SCVec3 gBiasLogged;
static _Atomic int gReportsLoggedThisLink;
static _Atomic int gLinkEventLines;

// Stalls, returns and IMU restarts: each one matters when reading a log, so the first
// thirty of a link are written as they happen and only then at most one per kind every
// ten seconds.
#define LOG_LINK_EVENT(key, ...) do { \
        if (atomic_fetch_add(&gLinkEventLines, 1) < 30) SCLog(__VA_ARGS__); \
        else SCLogEvery(key, 10.0, __VA_ARGS__); \
    } while (0)

static SCGyroBias  gBias;
static SCFusion    gGCFusion, gCMFusion;
static SCGyroStick gGyroStick;
static SCOrientation gFusionOrientation;

static BOOL           gHasMotion;
static SCMotionSample gMotion;

static BOOL          gHasBattery;
static SCCoreBattery gBattery;
static int           gBatteryPercentLogged;

static _Atomic int  gOrientation = SCOrientationPortrait;
static _Atomic BOOL gLinkReady;

// Status-line bookkeeping.
static double   gStatusLastTime;
static uint64_t gStatusLastReports, gStatusLastImu;

#pragma mark - Raw dump

static dispatch_queue_t gDumpQueue;
static NSFileHandle *gDumpHandle;
static unsigned long long gDumpBytes;

static void rawDump(SCReportKind kind, const uint8_t *bytes, size_t length, double hostTime) {
    if (!gDumpQueue) return;
    NSData *copy = [NSData dataWithBytes:bytes length:length];
    dispatch_async(gDumpQueue, ^{
        if (gDumpBytes > kMaxRawDumpBytes) {
            SCLogOnce(@"core.rawdump.full", @"core: the raw dump reached %llu MB and stops here; the log continues",
                      kMaxRawDumpBytes / (1024 * 1024));
            return;
        }
        NSMutableString *line = [NSMutableString stringWithFormat:@"%.6f %02x ", hostTime, (unsigned)kind];
        const uint8_t *p = copy.bytes;
        for (NSUInteger i = 0; i < copy.length; i++) [line appendFormat:@"%02x", p[i]];
        [line appendString:@"\n"];
        NSData *data = [line dataUsingEncoding:NSASCIIStringEncoding];
        @try { [gDumpHandle writeData:data]; gDumpBytes += data.length; } @catch (NSException *e) {}
    });
}

static void openRawDump(void) {
    NSString *directory = SCLogDirectory();
    if (!directory) return;
    NSString *path = [directory stringByAppendingPathComponent:@"SCTweak.raw.log"];
    NSFileManager *files = [NSFileManager defaultManager];
    // Recording while a recording is being played back would overwrite the file being read
    // (or produce a copy of it), so a replay run never dumps.
    if ([SCConfigString(@"source", @"ble").lowercaseString isEqualToString:@"replay"]) {
        SCLog(@"core: rawDump is ignored while source = replay");
        return;
    }
    // Keep the previous session: the usual sequence is "reproduce, quit, relaunch to try a
    // setting", and the relaunch must not erase the recording of the failing run.
    NSDictionary *existing = [files attributesOfItemAtPath:path error:nil];
    if (existing && existing.fileSize > 0) {
        NSString *previous = [path stringByAppendingString:@".1"];
        [files removeItemAtPath:previous error:nil];
        if ([files moveItemAtPath:path toPath:previous error:nil]) {
            SCLog(@"core: the previous raw dump was kept as %@", previous.lastPathComponent);
        }
    }
    [files createFileAtPath:path contents:nil attributes:nil];
    gDumpHandle = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!gDumpHandle) return;
    gDumpQueue = dispatch_queue_create("dev.sctweak.rawdump", DISPATCH_QUEUE_SERIAL);
    SCLog(@"core: raw dump of every notification -> %@", path);
}

#pragma mark - Reading settings

static SCAxisMap axisMapSetting(NSString *key, NSString *defaultText) {
    NSString *text = SCConfigString(key, defaultText);
    SCAxisMap map;
    if (SCAxisMapParse(text.UTF8String, &map)) return map;
    SCLog(@"core: config %@ = '%@' is not a signed axis permutation like '%@'; using the default", key, text, defaultText);
    SCAxisMapParse(defaultText.UTF8String, &map);
    return map;
}

static SCGate gateSetting(NSString *name) {
    static NSDictionary<NSString *, NSNumber *> *masks;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        masks = @{
            @"rpadtouch": @(SC_BTN_RPAD_TOUCH), @"lpadtouch": @(SC_BTN_LPAD_TOUCH),
            @"rpadclick": @(SC_BTN_RPAD_CLICK), @"lpadclick": @(SC_BTN_LPAD_CLICK),
            @"rsticktouch": @(SC_BTN_RSTICK_TOUCH), @"lsticktouch": @(SC_BTN_LSTICK_TOUCH),
            @"rgrip": @(SC_BTN_RGRIP_TOUCH), @"lgrip": @(SC_BTN_LGRIP_TOUCH),
            @"l4": @(SC_BTN_L4), @"l5": @(SC_BTN_L5), @"r4": @(SC_BTN_R4), @"r5": @(SC_BTN_R5),
            @"lb": @(SC_BTN_LB), @"rb": @(SC_BTN_RB), @"l3": @(SC_BTN_L3), @"r3": @(SC_BTN_R3),
            @"a": @(SC_BTN_A), @"b": @(SC_BTN_B), @"x": @(SC_BTN_X), @"y": @(SC_BTN_Y),
            @"qam": @(SC_BTN_QAM),
        };
    });
    SCGate gate = { 0, NO, NO };
    NSString *key = name.lowercaseString;
    if ([key isEqualToString:@"lt"]) gate.leftTrigger = YES;
    else if ([key isEqualToString:@"rt"]) gate.rightTrigger = YES;
    else if (masks[key]) gate.mask = masks[key].unsignedIntValue;
    else {
        SCLogOnce([@"core.gyroStickButton." stringByAppendingString:key],
                  @"core: config gyroStickButton = '%@' is not a known control; using rpadTouch", name);
        gate.mask = SC_BTN_RPAD_TOUCH;
    }
    return gate;
}

#pragma mark - Settings that may change while the game runs

// A number that has to lie within limits, or the default and a line in the log.
static double limitedSetting(NSString *key, double defaultValue, double minimum, double maximum) {
    double value = SCConfigDouble(key, defaultValue);
    if (value >= minimum && value <= maximum) return value;
    SCLogOnce([NSString stringWithFormat:@"core.range.%@.%g", key, value], @"core: config %@ = %g is outside %g..%g; using %g",
              key, value, minimum, maximum, defaultValue);
    return defaultValue;
}

static SCLiveSettings readLiveSettings(void) {
    SCLiveSettings live = {0};
    live.stickDeadZone = limitedSetting(@"stickDeadZone", 0.08, SC_STICK_DEAD_ZONE_LIMITS);
    live.padHaptics = SCConfigBool(@"padHaptics", YES);
    live.padHapticStrength = limitedSetting(@"padHapticStrength", 1.0, SC_PAD_HAPTIC_STRENGTH_LIMITS);
    live.padTickDistance = limitedSetting(@"padTickDistance", 0.1, SC_PAD_TICK_DISTANCE_LIMITS);

    // Off unless asked for. The gyro reaches games as motion of its own (the controller's
    // motion profile and CMMotionManager), and a game with gyro aiming of its own treats
    // any right-stick movement as the player taking over: a stick that moves with the gyro
    // works against it. The mapping is for games that have no gyro support at all.
    NSString *mode = SCConfigString(@"gyroStick", @"off").lowercaseString;
    if ([mode isEqualToString:@"always"]) live.gyroStickMode = SCGyroStickAlways;
    else if ([mode isEqualToString:@"hold"]) live.gyroStickMode = SCGyroStickWhileHeld;
    else if ([mode isEqualToString:@"release"]) live.gyroStickMode = SCGyroStickUnlessHeld;
    else {
        if (![mode isEqualToString:@"off"]) {
            SCLogOnce([@"core.gyroStick." stringByAppendingString:mode], @"core: config gyroStick = '%@' unknown (off|always|hold|release); using off", mode);
        }
        live.gyroStickMode = SCGyroStickOff;
    }
    live.gyroStickGate = gateSetting(SCConfigString(@"gyroStickButton", @"rpadTouch"));
    live.gyroStick.fullScaleDps  = limitedSetting(@"gyroStickFullScale", 200.0, SC_GYRO_FULL_SCALE_LIMITS);
    live.gyroStick.deadZoneDps   = SCConfigDouble(@"gyroStickDeadZone", 1.5);
    live.gyroStick.minOutput     = SCConfigDouble(@"gyroStickMinOutput", 0.0);
    live.gyroStick.curve         = SCConfigDouble(@"gyroStickCurve", 1.0);
    live.gyroStick.smoothing     = SCConfigDouble(@"gyroStickSmoothing", 0.3);
    live.gyroStick.invertX       = SCConfigBool(@"gyroStickInvertX", NO);
    live.gyroStick.invertY       = SCConfigBool(@"gyroStickInvertY", NO);
    NSString *steer = SCConfigString(@"gyroStickSteer", @"yaw").lowercaseString;
    live.gyroStick.useRollForYaw = [steer isEqualToString:@"roll"];
    live.gyroStickWorldYaw = [steer isEqualToString:@"world"];
    if (![@[@"yaw", @"roll", @"world"] containsObject:steer]) {
        SCLogOnce([@"core.steer." stringByAppendingString:steer], @"core: config gyroStickSteer = '%@' unknown (yaw|roll|world); using yaw", steer);
    }
    return live;
}

static SCEngineOptions engineOptions(const SCLiveSettings *live) {
    return (SCEngineOptions){ .stickDeadZone = live->stickDeadZone, .tickDistance = live->padTickDistance };
}

// For values that may hold a command's name, in whatever language ("%s" would not read UTF-8).
static NSString *fromUTF8(const char *text) { return [NSString stringWithUTF8String:text] ?: @"(not UTF-8)"; }

static void layoutProblem(void *context, const char *key, const char *value, const char *problem) {
    NSString *place = (__bridge NSString *)context, *setting = [NSString stringWithFormat:@"%s = '%@'", key, fromUTF8(value)];
    SCLogOnce([NSString stringWithFormat:@"core.layout.%@.%@", place, setting],
              @"core: WARNING: %@ (%@) is not understood and was left out: %@", setting, place, fromUTF8(problem));
}

// What every control does, put together from all the places settings come from. The caller
// frees it.
static SCLayout *readLayout(void) {
    SCLayout *layout = malloc(sizeof(SCLayout));
    if (!layout) return NULL;
    SCLayoutSetDefaults(layout);
    SCConfigReadGroup(^BOOL(NSString *key) {
        return SCLayoutOwnsKey(key.UTF8String);
    }, ^(NSString *place, NSArray<NSString *> *keys, NSArray<NSString *> *values) {
        NSUInteger count = keys.count;
        const char **keyTexts = calloc(count, sizeof(char *)), **valueTexts = calloc(count, sizeof(char *));
        if (keyTexts && valueTexts) {
            for (NSUInteger i = 0; i < count; i++) {
                keyTexts[i] = keys[i].UTF8String ?: "";
                valueTexts[i] = values[i].UTF8String ?: "";
            }
            SCLayoutApplyAll(layout, keyTexts, valueTexts, (int)count, layoutProblem, (__bridge void *)place);
        }
        free(keyTexts);
        free(valueTexts);
    });
    return layout;
}

static void addLine(void *context, const char *key, const char *value) {
    [(__bridge NSMutableArray *)context addObject:[NSString stringWithFormat:@"%s = %@", key, fromUTF8(value)]];
}

static NSString *layoutDescription(const SCLayout *layout) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    SCLayoutWrite(layout, addLine, (__bridge void *)lines);
    return lines.count ? [lines componentsJoinedByString:@"; "] : @"(nothing changed)";
}

static void logLiveSettings(const SCLiveSettings *live, const SCLayout *layout) {
    SCLog(@"core: controls, where they differ from the defaults: %@", layoutDescription(layout));
    NSString *haptics = live->padHaptics
        ? [NSString stringWithFormat:@"on (strength %.2f, a tick every %.2f)", live->padHapticStrength, live->padTickDistance] : @"off";
    SCLog(@"core: stick dead zone %.2f; haptic pulses on the trackpads %@; gyro to right stick %@", live->stickDeadZone, haptics,
          live->gyroStickMode == SCGyroStickOff ? @"off" : @"on");
}

void SCCoreReloadSettings(void) {
    SCLiveSettings live = readLiveSettings();
    SCLayout *layout = readLayout();
    if (!layout) return;
    os_unfair_lock_lock(&gLock);
    if (live.gyroStickMode != gLive.gyroStickMode) SCGyroStickReset(&gGyroStick);
    gLive = live;
    SCEngineSetOptions(gEngine, engineOptions(&live));
    SCEngineSetLayout(gEngine, layout);
    os_unfair_lock_unlock(&gLock);
    free(layout);
    // The next report, or the time passing without one, shows the game the difference.
}

void SCCoreLogSettings(void) {
    SCLayout *layout = malloc(sizeof(SCLayout));
    if (!layout) return;
    SCCoreCopyLayout(layout);
    os_unfair_lock_lock(&gLock);
    SCLiveSettings live = gLive;
    os_unfair_lock_unlock(&gLock);
    logLiveSettings(&live, layout);
    free(layout);
}

void SCCoreCopyLayout(SCLayout *layout) {
    os_unfair_lock_lock(&gLock);
    if (gEngine) *layout = *SCEngineLayout(gEngine);
    else SCLayoutSetDefaults(layout);
    os_unfair_lock_unlock(&gLock);
}

#pragma mark - What the engine asks for besides buttons and sticks

typedef struct {
    double micros[2];       // haptic pulse on the left and the right trackpad; 0 = none
    BOOL   overlay;         // the floating menu was asked for
} SCEffects;

// Takes over what an update of the engine came up with. Caller holds gLock and passes the
// result to `performEffects` after letting go of it.
static SCEffects adoptOutputLocked(const SCEngineOutput *out) {
    SCEffects effects = {0};
    if (gLive.padHaptics) {
        for (int i = 0; i < 2; i++) {
            if (out->pulse[i]) effects.micros[i] = fmin(fmax(out->pulse[i] * gLive.padHapticStrength, 20), 2000);
        }
    }
    if (out->overlayPresses != gOverlayPresses) {
        gOverlayPresses = out->overlayPresses;
        effects.overlay = YES;
    }
    gOut = *out;
    // What is pressed again and again has pauses that count as much as its presses.
    gLatchedButtons |= out->buttons & ~out->repeated;
    return effects;
}

static void performEffects(SCEffects effects) {
    for (int i = 0; i < 2; i++) {
        if (effects.micros[i] <= 0) continue;
        static _Atomic int logged;
        if (atomic_fetch_add(&logged, 1) < 5) {
            SCLog(@"core: haptic pulse: %@ pad, %.0f us", i ? @"right" : @"left", effects.micros[i]);
        }
        SCBLEPadPulse(i ? SCPadRight : SCPadLeft, (uint16_t)effects.micros[i], 0, 1);
    }
    if (effects.overlay) SCOverlayRequested();
}

#pragma mark - Init

void SCCoreInit(void) {
    gSettings.gyroScale     = SCConfigDouble(@"gyroScale", 1.0);
    gSettings.accelScale    = SCConfigDouble(@"accelScale", 1.0);
    gSettings.gcGyroMap     = axisMapSetting(@"gcGyroMap", @"+x+y+z");
    gSettings.gcAccelMap    = axisMapSetting(@"gcAccelMap", @"-x-z+y");
    gSettings.cmGyroMap     = axisMapSetting(@"cmGyroMap", @"+x+z-y");
    gSettings.cmAccelMap    = axisMapSetting(@"cmAccelMap", @"-x-z+y");
    // Normally derived from gcAccelMap (see processImu); an explicit map is the way out
    // if the gyro and the accelerometer turn out not to share their axes.
    NSString *fusionMap = SCConfigString(@"gcFusionGyroMap", @"auto");
    gSettings.hasGCFusionGyroMap = NO;
    if (![fusionMap.lowercaseString isEqualToString:@"auto"]) {
        gSettings.hasGCFusionGyroMap = SCAxisMapParse(fusionMap.UTF8String, &gSettings.gcFusionGyroMap);
        if (!gSettings.hasGCFusionGyroMap) {
            SCLog(@"core: config gcFusionGyroMap = '%@' is neither auto nor a signed axis permutation like '+x+z-y'; using auto", fusionMap);
        }
    }
    gSettings.fusionKp      = SCConfigDouble(@"fusionKp", 1.0);
    gSettings.gyroAutoCalibrate = SCConfigBool(@"gyroAutoCalibrate", YES);

    SCLiveSettings live = readLiveSettings();
    SCLayout *layout = readLayout();
    if (layout) logLiveSettings(&live, layout);
    os_unfair_lock_lock(&gLock);
    gLive = live;
    SCEngineFree(gEngine);
    gEngine = layout ? SCEngineCreate(layout, engineOptions(&live)) : NULL;
    memset(&gOut, 0, sizeof(gOut));
    gOverlayPresses = 0;
    os_unfair_lock_unlock(&gLock);
    free(layout);

    gSettings.calibrationLog = SCConfigBool(@"calibrationLog", NO);
    gSettings.rawDump        = SCConfigBool(@"rawDump", NO);
    if (gSettings.rawDump) openRawDump();

    SCGyroBiasReset(&gBias);
    gBiasLearnCountLogged = gBiasRejectedLogged = 0;
    gBiasLogged = SCVec3Make(0, 0, 0);
    gAccelOffScaleSeconds = gAccelZeroSeconds = 0;
    gAccelScaleHintLogged = gAccelZeroLogged = NO;
    SCFusionReset(&gGCFusion);
    SCFusionReset(&gCMFusion);
    SCGyroStickReset(&gGyroStick);
    gFusionOrientation = SCOrientationPortrait;
}

#pragma mark - IMU

static inline SCVec3 scaled(SCVec3 v, double k) { return SCVec3Make(v.x * k, v.y * k, v.z * k); }
static inline SCVec3 minus(SCVec3 a, SCVec3 b) { return SCVec3Make(a.x - b.x, a.y - b.y, a.z - b.z); }

static BOOL gyroStickActive(const SCRawState *state) {
    if (gLive.gyroStickMode == SCGyroStickOff) return NO;
    if (gLive.gyroStickMode == SCGyroStickAlways) return YES;
    SCGate gate = gLive.gyroStickGate;
    BOOL held = (state->buttons & gate.mask) != 0;
    if (gate.leftTrigger)  held = held || state->trigL / 32767.0 > kTriggerGateThreshold;
    if (gate.rightTrigger) held = held || state->trigR / 32767.0 > kTriggerGateThreshold;
    return gLive.gyroStickMode == SCGyroStickWhileHeld ? held : !held;
}

static void restartUnitWindows(void) {
    gUnitWindowStartHost = 0;
    gUnitWindowDeviceSeconds = 0;
    gUnitWindowSamples = 0;
    gUnitPreviousRatio = 0;
    gUnitAgreeStreak = 0;
    gUnitInterruptions++;
}

static void resetUnitCheck(void) {
    gUnitChecked = NO;
    gUseDeviceClock = NO;
    gUnitCheckStartHostTime = 0;
    gUnitWindowsMeasured = 0;
    gUnitLastRatio = 0;
    gUnitOddLogged = NO;
    gUnitCheckPatienceLogged = NO;
    gDeviceClockScale = 1.0;
    restartUnitWindows();
    gUnitInterruptions = 0;
}

// `agreeing` consecutive windows (two or more) read `ratio` (device clock elapsed, in
// documented units, over host clock elapsed). Decides whether the device clock can be used
// for integration steps and in which unit it counts.
//
// The documented unit is believed on two windows and is final. Anything else needs four,
// and stays open to revision: a backlog that drains at a steady multiple of real time
// looks exactly like another unit for as long as it lasts, and it cannot last.
static void concludeUnitCheck(SCReportKind kind, double ratio, int agreeing) {
    if (fabs(ratio - 1.0) <= kUnitSnap) {
        BOOL revised = gUseDeviceClock && gDeviceClockScale != 1.0;
        gUnitChecked = YES;
        gUseDeviceClock = YES;
        gDeviceClockScale = 1.0;
        SCLog(@"core: IMU timestamp unit confirmed for report 0x%02x (device/host clock ratio %.3f, measured over %d windows of %.0f s)%@",
              (unsigned)kind, ratio, gUnitWindowsMeasured, kUnitWindowSeconds,
              revised ? @"; the different unit reported earlier was a passing state of the link" : @"");
        return;
    }
    if (agreeing < kUnitOtherWindows) return;

    // A different unit shows up as a clean power of two. Anything else that is steady is a
    // counter that is not a clock, and is not used.
    for (int exponent = -6; exponent <= 6; exponent++) {
        double candidate = ldexp(1.0, exponent);
        if (exponent == 0 || fabs(ratio / candidate - 1.0) > kUnitSnap) continue;
        double scale = 1.0 / candidate;
        if (gUseDeviceClock && gDeviceClockScale == scale) return;      // known already
        gUseDeviceClock = YES;
        gDeviceClockScale = scale;
        SCLog(@"core: IMU timestamp of report 0x%02x counts in a different unit than documented: device/host clock "
              @"ratio %.4f in %d consecutive windows of %.0f s, i.e. one tick is %g times the documented one. Steps "
              @"are scaled accordingly and the check goes on. Nothing needs changing, but please report this line.",
              (unsigned)kind, ratio, agreeing, kUnitWindowSeconds, scale);
        return;
    }
    gUseDeviceClock = NO;
    if (!gUnitOddLogged) {
        gUnitOddLogged = YES;
        SCLog(@"core: IMU timestamp of report 0x%02x does not behave like a clock: it steadily advances %.4f s (in "
              @"documented units) per second here, which is no unit this code knows. Arrival times are used for motion "
              @"instead, which is slightly less smooth, and the check goes on. Please report this line together with a "
              @"rawDump recording.", (unsigned)kind, ratio);
    }
}

// Compares the controller's clock with ours to learn the unit of the IMU timestamp.
//
// What makes this awkward is delivery. Reports arrive several at a time, so single
// arrival steps are zero or several ticks long. The Bluetooth queue can be held up (the
// game is loading) and then hands over everything it kept at once: a long step on our
// clock followed by many steps with none. Reports can be lost, which the timestamps do
// not mind. So nothing is concluded from single steps, and no step is left out, because
// leaving out one side of a hold-up is exactly what skews the result. Instead whole
// windows are measured from end to end (the device clock's total against ours), windows
// start and end at the first report of a delivery so that the two ends are comparable,
// and a verdict needs consecutive windows that agree. A window that contains a hold-up
// or its catch-up simply disagrees with its neighbours and is ignored.
static void measureUnit(const SCRawState *state, double hostTime, double hostStep, double deviceStep) {
    if (gUnitCheckStartHostTime == 0) gUnitCheckStartHostTime = hostTime;
    BOOL startsDelivery = hostStep > kUnitDeliveryGap;

    if (gUnitWindowStartHost == 0) {
        if (startsDelivery) gUnitWindowStartHost = hostTime;    // this sample is the window's first end
    } else {
        gUnitWindowDeviceSeconds += deviceStep;
        gUnitWindowSamples++;
        double hostElapsed = hostTime - gUnitWindowStartHost;
        if (startsDelivery && hostElapsed >= kUnitWindowSeconds && gUnitWindowSamples >= kUnitWindowMinSamples) {
            double ratio = gUnitWindowDeviceSeconds / hostElapsed;
            double previous = gUnitPreviousRatio;
            gUnitWindowsMeasured++;
            gUnitLastRatio = ratio;
            // The next window starts where this one ends.
            gUnitWindowStartHost = hostTime;
            gUnitWindowDeviceSeconds = 0;
            gUnitWindowSamples = 0;
            gUnitPreviousRatio = ratio;
            if (ratio > 0 && previous > 0 && fabs(ratio / previous - 1.0) <= kUnitWindowsAgree) {
                gUnitAgreeStreak++;
                concludeUnitCheck(state->kind, (ratio + previous) / 2.0, gUnitAgreeStreak + 1);
                if (gUnitChecked) return;
            } else {
                gUnitAgreeStreak = 0;
            }
        }
    }
    if (!gUnitCheckPatienceLogged && !gUseDeviceClock && hostTime - gUnitCheckStartHostTime > kUnitCheckPatience) {
        gUnitCheckPatienceLogged = YES;
        NSString *last = gUnitWindowsMeasured > 0
            ? [NSString stringWithFormat:@"%d windows measured, the last one read ratio %.3f", gUnitWindowsMeasured, gUnitLastRatio]
            : @"no window could be completed";
        SCLog(@"core: the IMU timestamp unit could not be settled in %.0f s (%@; the measurement was interrupted %d times "
              @"by a pause of the IMU or of delivery); arrival times are used for motion meanwhile, and the check goes on",
              kUnitCheckPatience, last, gUnitInterruptions);
    }
}

// Step length for one fresh IMU sample. Notifications arrive in bursts over BLE, so the
// device clock gives much steadier steps than arrival times; arrival times are used until
// the device clock's unit has been measured against the host clock.
//
// `wasLive` is whether the previous fresh sample was recent. When it is NO this sample is
// the first after the IMU was off or frozen: the timestamp field then jumps from whatever
// constant it held to the controller's running clock, which says nothing about how much
// time passed, so that step is neither measured nor used.
static double stepSeconds(const SCRawState *state, double hostTime, BOOL wasLive) {
    double hostStep = gLastFreshImuHostTime > 0 ? hostTime - gLastFreshImuHostTime : 0.004;
    if (hostStep < 0) hostStep = 0;
    if (!wasLive) {
        if (!gUnitChecked) restartUnitWindows();
        return fmin(hostStep, 0.01);
    }

    double deviceStep = SCImuTimestampDeltaMicros(state->kind, gImuTimestamp, state->imuTimestamp) / 1e6;

    // A counter that was reset or went backwards reads as a step of minutes or more: no
    // unit explains that. Such a step is not time, on either side of the verdict.
    BOOL counterJumped = deviceStep > 30.0;
    // Reports kept arriving with the same timestamp for a while before this one: the IMU,
    // and perhaps its clock, stood still. Whatever the counter did meanwhile is not time.
    // (Measured between the first and the last repeating report, not up to this one, and
    // only for a real run of them: when reports outpace the IMU, the few repeats around a
    // delivery gap or a lost delivery are not a freeze.)
    BOOL afterFreeze = gFrozenReports >= kFreezeReports && gFrozenLast - gFrozenSince > kIdleAfterSeconds;
    // Nothing arrived for a long time. What follows is either a backlog or a fresh start,
    // and a window that straddles the gap can pair up with the next one to agree on half
    // or double the truth.
    BOOL afterGap = hostStep > kImuDeadAfterSeconds;
    if (!gUnitChecked) {
        if (counterJumped || afterFreeze || afterGap) restartUnitWindows();
        else measureUnit(state, hostTime, hostStep, deviceStep);
    }

    if (gUseDeviceClock) {
        double step = deviceStep * gDeviceClockScale;
        // A step that long, or much longer than the time since the previous report without
        // a delivery gap to explain it, is a jump of the counter and not a tick; the
        // arrival time is the better guess for that one sample.
        if (counterJumped || step >= kImplausibleStepSeconds || step > hostStep + kImplausibleLeadSeconds) {
            return fmin(hostStep, kMaxStepSeconds);
        }
        return fmin(fmax(step, kMinStepSeconds), kMaxStepSeconds);
    }
    // Arrival times: several reports delivered together have steps of nearly zero, and a
    // floor would count that time twice.
    return fmin(hostStep, kMaxStepSeconds);
}

// Processes one fresh IMU sample. Caller holds gLock.
static void processImu(const SCRawState *state, double hostTime, BOOL wasLive) {
    double dt = stepSeconds(state, hostTime, wasLive);

    SCVec3 rawGyroDps = scaled(SCVec3Make(state->gyro[0], state->gyro[1], state->gyro[2]),
                               SC_GYRO_DPS_PER_LSB * gSettings.gyroScale);
    SCVec3 rawAccelG = scaled(SCVec3Make(state->accel[0], state->accel[1], state->accel[2]),
                              SC_ACCEL_G_PER_LSB * gSettings.accelScale);
    double accelMagnitude = SCVec3Length(rawAccelG);

    if (gSettings.gyroAutoCalibrate) {
        rawGyroDps = SCGyroBiasUpdate(&gBias, rawGyroDps, rawAccelG, dt);
        // Every change is logged, not only the first: a slow steady turn can be mistaken
        // for an offset, and the log is the only place that shows it.
        if (gBias.learnCount != gBiasLearnCountLogged) {
            BOOL first = gBiasLearnCountLogged == 0;
            SCVec3 change = minus(gBias.bias, gBiasLogged);
            gBiasLearnCountLogged = gBias.learnCount;
            if (first) {
                gBiasLogged = gBias.bias;
                SCLog(@"core: gyro zero offset learned: %.2f %.2f %.2f deg/s; |accel| at rest %.3f G (expect 1.000)",
                      gBias.bias.x, gBias.bias.y, gBias.bias.z, accelMagnitude);
            } else if (SCVec3Length(change) > 0.5) {
                gBiasLogged = gBias.bias;
                // Changes are at least one still window apart, so this cannot flood.
                SCLog(@"core: gyro zero offset changed to %.2f %.2f %.2f deg/s (by %.2f)",
                      gBias.bias.x, gBias.bias.y, gBias.bias.z, SCVec3Length(change));
            }
        }
        // (Only for readings that could conceivably be an offset; a fast steady turn is
        // rejected as well, but that needs no comment.)
        if (gBias.rejectedCount != gBiasRejectedLogged && SCVec3Length(gBias.lastRejected) < 25.0) {
            gBiasRejectedLogged = gBias.rejectedCount;
            SCLogEvery(@"core.bias.rejected", 30.0, @"core: the controller was steady for a while but its gyro read %.2f %.2f %.2f deg/s, "
                       @"too much to be a zero offset, so it was not learned. If the controller really was lying still, the gyro "
                       @"scale is off (gyroScale) or this unit has a large offset; please report this line.",
                       gBias.lastRejected.x, gBias.lastRejected.y, gBias.lastRejected.z);
        }
    }

    // The accelerometer scale is taken from another Valve device, not from this one's data
    // sheet. If it is wrong nothing reads 1 G, the zero offset is never learned and gravity
    // is never corrected, so say what to set.
    // (The limits are the zero-offset learner's: outside them it never learns.)
    if (accelMagnitude > 0.05 && fabs(accelMagnitude - 1.0) > 0.15) {
        gAccelOffScaleSeconds += dt;
        if (!gAccelScaleHintLogged && gAccelOffScaleSeconds > kAccelScaleHintSeconds) {
            gAccelScaleHintLogged = YES;
            SCLog(@"core: the accelerometer has read %.2f G rather than about 1 G for %.0f s. If the controller was at rest, "
                  @"its scale is not what was assumed: set accelScale = %.3f in SCTweak.conf (it is %.3f now) and "
                  @"please report this line.",
                  accelMagnitude, kAccelScaleHintSeconds, gSettings.accelScale / accelMagnitude, gSettings.accelScale);
        }
    } else if (accelMagnitude > 0.05) {
        gAccelOffScaleSeconds = 0;
    } else {
        gAccelZeroSeconds += dt;
        if (!gAccelZeroLogged && gAccelZeroSeconds > kAccelScaleHintSeconds) {
            gAccelZeroLogged = YES;
            SCLog(@"core: the accelerometer has read nothing (%.3f G) for %.0f s while the gyro is running. Gravity and "
                  @"attitude then come from the gyro alone and drift, and the gyro's zero offset cannot be learned. The "
                  @"gyro-to-stick mapping is not affected. Please report this line together with a rawDump recording.",
                  accelMagnitude, kAccelScaleHintSeconds);
        }
    }

    SCVec3 gyroRad = scaled(rawGyroDps, M_PI / 180.0);

    // GCMotion: controller frame. Apple reports a controller's rotation rate and its
    // acceleration in two different frames (the rate frame has z up for a controller lying
    // flat, the acceleration frame has y up; SDL's GameController backend undoes exactly
    // this). Gravity and attitude belong to the acceleration frame, so the filter needs
    // the rate in that frame. The gyro and the accelerometer are one chip with one set of
    // axes, so that is the raw rate taken through the acceleration map as a rotation,
    // whatever gcGyroMap publishes: with the default map x stays, y is raw z, z is minus
    // raw y. (gcFusionGyroMap is for a chip whose two halves do not share their axes.)
    SCVec3 gcRate = SCAxisMapApply(gSettings.gcGyroMap, gyroRad);
    SCVec3 gcAccel = SCAxisMapApply(gSettings.gcAccelMap, rawAccelG);
    SCVec3 gcRateInAccelFrame = gSettings.hasGCFusionGyroMap
        ? SCAxisMapApply(gSettings.gcFusionGyroMap, gyroRad)
        : SCAxisMapApplyToRate(gSettings.gcAccelMap, gyroRad);
    SCFusionUpdate(&gGCFusion, gcRateInAccelFrame, gcAccel, dt, gSettings.fusionKp);
    SCVec3 gcGravity = SCFusionGravity(&gGCFusion);

    // Gyro to stick. Steering normally follows the controller's own yaw axis; "world"
    // follows the vertical instead, so that turning left turns left however far the
    // controller is tilted. That needs gravity, hence the order.
    SCVec3 stickRate = rawGyroDps;
    if (gLive.gyroStickWorldYaw && gGCFusion.initialised) {
        SCVec3 rateDps = scaled(gcRateInAccelFrame, 180.0 / M_PI);
        stickRate.z = -(rateDps.x * gcGravity.x + rateDps.y * gcGravity.y + rateDps.z * gcGravity.z);
    }
    SCGyroStickAccumulate(&gGyroStick, &gLive.gyroStick, stickRate, dt, gyroStickActive(state));

    // CoreMotion: the controller stands in for the tablet, so its vectors are first put in
    // the frame of the screen as the player sees it and then into the device frame, which
    // depends on how the interface is rotated.
    SCOrientation orientation = (SCOrientation)atomic_load(&gOrientation);
    if (orientation != gFusionOrientation) {
        gFusionOrientation = orientation;
        SCFusionReset(&gCMFusion);
    }
    SCVec3 cmRate = SCScreenToDevice(SCAxisMapApply(gSettings.cmGyroMap, gyroRad), orientation);
    SCVec3 cmAccel = SCScreenToDevice(SCAxisMapApply(gSettings.cmAccelMap, rawAccelG), orientation);
    SCFusionUpdate(&gCMFusion, cmRate, cmAccel, dt, gSettings.fusionKp);
    SCVec3 cmGravity = SCFusionGravity(&gCMFusion);

    gMotion.index = ++gImuSampleCount;
    gImuFreshCount++;
    gMotion.hostTime = hostTime;
    gMotion.live = YES;
    gMotion.gcRotationRate = gcRate;
    gMotion.gcAcceleration = gcAccel;
    gMotion.gcGravity = gcGravity;
    gMotion.gcUserAcceleration = minus(gcAccel, gcGravity);
    gMotion.gcAttitude = gGCFusion.q;
    gMotion.cmRotationRate = cmRate;
    gMotion.cmAcceleration = cmAccel;
    gMotion.cmGravity = cmGravity;
    gMotion.cmUserAcceleration = minus(cmAccel, cmGravity);
    gMotion.cmAttitude = gCMFusion.q;
    gMotion.rawGyroDps = rawGyroDps;
    gMotion.rawAccelG = rawAccelG;
    gHasMotion = YES;
}

// The IMU stopped delivering: what the game last saw must not go on acting. Publishes a
// sample with a new index (consumers only write new ones) that says "not rotating, not
// accelerating" and keeps the orientation. Caller holds gLock.
static void publishNoRotation(double hostTime) {
    SCVec3 zero = SCVec3Make(0, 0, 0);
    gMotion.index = ++gImuSampleCount;
    gMotion.hostTime = hostTime;
    gMotion.live = NO;
    gMotion.gcRotationRate = gMotion.cmRotationRate = gMotion.rawGyroDps = zero;
    gMotion.gcUserAcceleration = gMotion.cmUserAcceleration = zero;
    gMotion.gcAcceleration = gMotion.gcGravity;
    gMotion.cmAcceleration = gMotion.cmGravity;
}

#pragma mark - In

static void logRejected(SCReportKind kind, const uint8_t *bytes, size_t length) {
    uint64_t count;
    os_unfair_lock_lock(&gLock);
    count = ++gRejectedCount;
    os_unfair_lock_unlock(&gLock);
    if (count > 8) return;
    SCLogHex([NSString stringWithFormat:@"core: dropped notification kind 0x%02x, %zu bytes (expected %d)",
              (unsigned)kind, length, SC_STATE_LEN], bytes, length);
    if (length == 20) {
        SCLog(@"core: 20-byte notifications mean the link is still at the minimum ATT MTU; the controller needs a larger one to send its 45-byte report");
    }
}

static NSString *batteryStateName(SCCoreBatteryState state) {
    switch (state) {
        case SCCoreBatteryDischarging: return @"in use";
        case SCCoreBatteryCharging:    return @"charging";
        case SCCoreBatteryFull:        return @"full, on external power";
        case SCCoreBatteryUnknown:     break;
    }
    return @"state unknown";
}

static void handleBattery(const uint8_t *bytes, size_t length, double hostTime) {
    SCBattery report;
    if (!SCParseBattery(bytes, length, &report)) {
        SCLogOnce(@"core.battery.bad", @"core: battery notification of %zu bytes ignored (expected %d)", length, SC_BATTERY_LEN);
        return;
    }
    SCCoreBattery battery = { .percent = report.percent, .state = SCCoreBatteryUnknown, .hostTime = hostTime };
    if (report.chargeState == SC_CHARGE_DISCHARGING) battery.state = SCCoreBatteryDischarging;
    else if (report.chargeState == SC_CHARGE_CHARGING) battery.state = SCCoreBatteryCharging;
    else if (report.chargeState == SC_CHARGE_DONE) battery.state = SCCoreBatteryFull;

    os_unfair_lock_lock(&gLock);
    BOOL first = !gHasBattery, worthALine = first || gBattery.state != battery.state || abs(battery.percent - gBatteryPercentLogged) >= 5;
    gBattery = battery;
    gHasBattery = YES;
    if (worthALine) gBatteryPercentLogged = battery.percent;
    os_unfair_lock_unlock(&gLock);

    if (worthALine) {
        SCLog(@"core: battery %d%%, %@ (state %u, %u mV)", battery.percent, batteryStateName(battery.state),
              report.chargeState, report.batteryMillivolts);
    }
    // The whole first report: the meaning of its later bytes is only known from other drivers.
    if (first) SCLogHex(@"core: battery report", bytes, length);
}

void SCCoreHandleNotification(SCReportKind kind, const uint8_t *bytes, size_t length, double hostTime) {
    if (!bytes) return;
    if (gSettings.rawDump) rawDump(kind, bytes, length, hostTime);

    if (kind == SCReportBattery) { handleBattery(bytes, length, hostTime); return; }

    // The first few reports of each kind in full, then one every ten seconds: enough to
    // check the layout by hand without flooding the log.
    NSString *kindKey = [NSString stringWithFormat:@"core.raw.%02x", (unsigned)kind];
    if (atomic_load(&gReportsLoggedThisLink) < 5) {
        atomic_fetch_add(&gReportsLoggedThisLink, 1);
        SCLogHex([NSString stringWithFormat:@"core: report 0x%02x", (unsigned)kind], bytes, length);
    } else {
        SCLogEvery(kindKey, 10, @"core: report 0x%02x: %@", (unsigned)kind, SCHexString(bytes, length));
    }

    SCRawState state;
    if (!SCParseState(kind, bytes, length, &state)) { logRejected(kind, bytes, length); return; }

    BOOL freshImu = NO, becameLive = NO, wentDead = NO, askMaintenance = NO, resumed = NO, repeatNoRotation = NO;
    SCMotionSample sample;
    uint32_t previousTimestamp = 0;
    double liveHostStep = 0, silentFor = 0;

    os_unfair_lock_lock(&gLock);
    gState = state;
    gHasState = YES;
    SCEngineOutput out;
    SCEngineUpdate(gEngine, &state, hostTime, &out);
    SCEffects effects = adoptOutputLocked(&out);
    gReportCount++;
    if (gSilent) {
        gSilent = NO;
        resumed = YES;
        silentFor = hostTime - gSilentSince;
    }

    // The two layouts count time in different units and widths. If the stream moves from
    // one characteristic to the other, the stored timestamp means nothing to the new one,
    // and a unit measured (or half measured) on the old one does not apply.
    if (gHasImuTimestamp && state.kind != gImuKind) {
        gHasImuTimestamp = NO;
        gFrozenSince = 0;
        gFrozenReports = 0;
        resetUnitCheck();
    }
    gImuKind = state.kind;

    freshImu = !gHasImuTimestamp || state.imuTimestamp != gImuTimestamp;
    // The very first report only establishes the timestamp; a sample needs a step.
    if (freshImu && gHasImuTimestamp) {
        // gImuLive still describes the time before this sample: NO means the timestamp
        // was frozen (IMU off) until now, and stepSeconds must not read a step from it.
        previousTimestamp = gImuTimestamp;
        liveHostStep = hostTime - gLastFreshImuHostTime;
        processImu(&state, hostTime, gImuLive);
        gFrozenSince = 0;
        gFrozenReports = 0;
        sample = gMotion;
        if (!gImuLive) { gImuLive = YES; becameLive = YES; }
    } else {
        freshImu = NO;
        if (gHasImuTimestamp) {
            if (gFrozenSince == 0) gFrozenSince = hostTime;
            gFrozenLast = hostTime;
            gFrozenReports++;
        }
        // No new IMU data in this report. A report or two without a new sample is normal
        // when reports outpace the IMU, and the next sample's step covers that time. Only
        // when samples are really missing is the time counted as "no rotation", so that
        // the gyro stick returns to centre instead of holding its last deflection.
        if (gHasImuTimestamp && hostTime - gLastFreshImuHostTime > kIdleAfterSeconds) {
            double idle = gLastReportHostTime > 0 ? hostTime - gLastReportHostTime : 0.0;
            if (idle > kMaxStepSeconds) idle = kMaxStepSeconds;
            SCGyroStickAccumulate(&gGyroStick, &gLive.gyroStick, SCVec3Make(0, 0, 0), idle, NO);
        }
        if (gHasImuTimestamp && hostTime - gLastFreshImuHostTime > kImuDeadAfterSeconds) {
            askMaintenance = YES;
            if (gImuLive) {
                gImuLive = NO;
                wentDead = YES;
                publishNoRotation(hostTime);
                sample = gMotion;
            } else if (gHasMotion && hostTime - gMotion.hostTime > kNoRotationRepeatSeconds) {
                // Said again now and then: a game that takes one sample in several may
                // have skipped the first "not rotating" and would keep its last rate.
                publishNoRotation(hostTime);
                sample = gMotion;
                repeatNoRotation = YES;
            }
        }
    }
    if (freshImu || !gHasImuTimestamp) gLastFreshImuHostTime = hostTime;
    gImuTimestamp = state.imuTimestamp;
    gHasImuTimestamp = YES;
    gLastReportHostTime = hostTime;
    os_unfair_lock_unlock(&gLock);

    performEffects(effects);

    // (Throttled after the first few: a controller that only reports when something is
    // touched would otherwise write these lines at the rate the player presses buttons.)
    if (resumed) LOG_LINK_EVENT(@"core.resumed", @"core: reports are arriving again after %.1f s of silence", silentFor);
    if (becameLive) {
        // The numbers show what the timestamp field held before the IMU was switched on
        // (zero, a frozen value, or already running), which nobody has seen on hardware.
        LOG_LINK_EVENT(@"core.live", @"core: IMU is live (timestamp advancing): report 0x%02x, timestamp %u -> %u, %.3f s "
                   @"after the previous change; this report: %@", (unsigned)kind, previousTimestamp, state.imuTimestamp,
                   liveHostStep, SCHexString(bytes, length));
        SCCMSetControllerLive(YES);
    }
    if (wentDead) {
        SCLog(@"core: IMU stopped (reports still arriving, timestamp frozen for %.1f s); asking for the enable command again", kImuDeadAfterSeconds);
        // Push clients get the "no rotation" sample before the hand-back.
        SCCMSampleAvailable(&sample);
        SCCMSetControllerLive(NO);
    }
    if (repeatNoRotation) SCCMSampleAvailable(&sample);
    // Reports without a moving IMU timestamp mean the enable setting is not in effect
    // (never applied, or undone by the controller's watchdog).
    if (askMaintenance) SCBLERequestMaintenance();

    if (freshImu) {
        SCCMSampleAvailable(&sample);
        if (gSettings.calibrationLog) {
            SCLogEvery(@"core.calibration", 0.2,
                       @"calib raw gyro dps %+7.1f %+7.1f %+7.1f  accel G %+5.2f %+5.2f %+5.2f | "
                       @"GC rot %+5.2f %+5.2f %+5.2f grav %+5.2f %+5.2f %+5.2f | "
                       @"CM rot %+5.2f %+5.2f %+5.2f grav %+5.2f %+5.2f %+5.2f",
                       sample.rawGyroDps.x, sample.rawGyroDps.y, sample.rawGyroDps.z,
                       sample.rawAccelG.x, sample.rawAccelG.y, sample.rawAccelG.z,
                       sample.gcRotationRate.x, sample.gcRotationRate.y, sample.gcRotationRate.z,
                       sample.gcGravity.x, sample.gcGravity.y, sample.gcGravity.z,
                       sample.cmRotationRate.x, sample.cmRotationRate.y, sample.cmRotationRate.z,
                       sample.cmGravity.x, sample.cmGravity.y, sample.cmGravity.z);
        }
    }
    SCGCFrameAvailable();
}

void SCCoreNoteSilence(double hostTime) {
    BOOL stalled = NO, wasLive = NO, hadMotion = NO, repeat = NO, changed = NO;
    SCMotionSample sample;
    SCEffects effects = {0};
    os_unfair_lock_lock(&gLock);
    if (gSilent && gHasMotion && hostTime - gMotion.hostTime > kNoRotationRepeatSeconds) {
        publishNoRotation(hostTime);
        sample = gMotion;
        repeat = YES;
    }
    if (atomic_load(&gLinkReady) && gHasState && !gSilent && gLastReportHostTime > 0 &&
        hostTime - gLastReportHostTime > kSilenceAfterSeconds) {
        gSilent = YES;
        gSilentSince = gLastReportHostTime;
        stalled = YES;
        wasLive = gImuLive;
        gImuLive = NO;
        // Buttons and sticks stay: a controller that only reports changes looks exactly
        // like this while nothing is touched. The rotation must go, because a rate is
        // only true for the moment it was measured. So must a thumb on a trackpad, if the
        // IMU was streaming: the controller then reports all the time, so this is a gap and
        // not a thumb at rest, and the touch it showed may have ended in it. (Without the
        // IMU a still thumb may simply send nothing, like a still stick.)
        SCGyroStickReset(&gGyroStick);
        hadMotion = gHasMotion;
        if (hadMotion) {
            publishNoRotation(hostTime);
            sample = gMotion;
        }
    }
    // A long press becomes due, a tap or a pause between two presses ends: such things
    // happen without a report too.
    if (atomic_load(&gLinkReady) && gHasState && hostTime - gLastReportHostTime > kEngineTickAfterSeconds) {
        SCEngineOutput out, before = gOut;
        SCEngineTick(gEngine, hostTime, stalled && wasLive, &out);
        effects = adoptOutputLocked(&out);
        changed = out.buttons != before.buttons || out.lx != before.lx || out.ly != before.ly || out.rx != before.rx ||
                  out.ry != before.ry || out.lt != before.lt || out.rt != before.rt;
    }
    os_unfair_lock_unlock(&gLock);
    performEffects(effects);
    if (repeat) SCCMSampleAvailable(&sample);
    if (!stalled) {
        if (changed) SCGCFrameAvailable();
        return;
    }

    LOG_LINK_EVENT(@"core.silent", @"core: no report for %.1f s although the link is up; the gyro is taken off the stick "
               @"and motion reads 'not rotating' until reports return (buttons and sticks are left as they were)",
               kSilenceAfterSeconds);
    if (hadMotion) SCCMSampleAvailable(&sample);
    if (wasLive) SCCMSetControllerLive(NO);
    SCGCFrameAvailable();
}

void SCCoreSetLinkReady(BOOL ready) {
    BOOL wasLive = NO;
    os_unfair_lock_lock(&gLock);
    atomic_store(&gLinkReady, ready);
    if (ready) {
        // Rates in the status line are measured from here, so the first line after a
        // connection does not read "0/s" for a stream that is running.
        gStatusLastTime = SCUptime();
        gStatusLastReports = gReportCount;
        gStatusLastImu = gImuFreshCount;
    }
    if (!ready) {
        // Start from scratch on the next connection: stale orientation or a stale
        // timestamp would produce one wild sample.
        wasLive = gImuLive;
        gHasState = NO;
        gLatchedButtons = 0;
        SCEngineReset(gEngine);
        memset(&gOut, 0, sizeof(gOut));
        gHasBattery = NO;
        gHasImuTimestamp = NO;
        gLastFreshImuHostTime = 0;
        gLastReportHostTime = 0;
        gImuLive = NO;
        gHasMotion = NO;
        gMotion.live = NO;
        gSilent = NO;
        gFrozenSince = 0;
        gFrozenReports = 0;
        // The next controller (or the same one after a firmware change) may count time
        // differently, and its first reports are worth seeing in full again.
        resetUnitCheck();
        atomic_store(&gReportsLoggedThisLink, 0);
        atomic_store(&gLinkEventLines, 0);
        SCFusionReset(&gGCFusion);
        SCFusionReset(&gCMFusion);
        SCGyroStickReset(&gGyroStick);
    }
    os_unfair_lock_unlock(&gLock);

    SCLog(@"core: link %@", ready ? @"ready" : @"lost");
    // No rumble survives a lost link: the controller would only stop by its own timeout.
    if (!ready) SCHapticsStopAll();
    if (wasLive) SCCMSetControllerLive(NO);
    SCGCSetLinkReady(ready);
}

#pragma mark - Out

BOOL SCCoreTakeGamepadFrame(SCGamepadFrame *frame, BOOL *followUp) {
    if (!frame) return NO;
    os_unfair_lock_lock(&gLock);
    if (!gHasState) {
        os_unfair_lock_unlock(&gLock);
        return NO;
    }
    SCEngineOutput out = gOut;
    uint32_t latched = gLatchedButtons;
    gLatchedButtons = 0;
    float gyroX = 0, gyroY = 0;
    if (gLive.gyroStickMode != SCGyroStickOff) SCGyroStickOutput(&gGyroStick, &gLive.gyroStick, &gyroX, &gyroY);
    frame->reportCount = gReportCount;
    os_unfair_lock_unlock(&gLock);

    frame->lx = out.lx;
    frame->ly = out.ly;
    frame->rx = fmaxf(-1.0f, fminf(1.0f, out.rx + gyroX));
    frame->ry = fmaxf(-1.0f, fminf(1.0f, out.ry + gyroY));
    // Latched bits count for everything derived from buttons, so a d-pad or full-pull tap
    // that began and ended between two takes is shown once like any other button.
    uint32_t shown = out.buttons | latched;
    frame->lt = (shown & SC_BTN_LT_FULL) ? 1.0f : out.lt;
    frame->rt = (shown & SC_BTN_RT_FULL) ? 1.0f : out.rt;
    frame->dpadX = (float)(((shown & SC_BTN_DPAD_RIGHT) != 0) - ((shown & SC_BTN_DPAD_LEFT) != 0));
    frame->dpadY = (float)(((shown & SC_BTN_DPAD_UP) != 0) - ((shown & SC_BTN_DPAD_DOWN) != 0));
    frame->buttons = shown;
    frame->repeated = out.repeated;
    // Something was pressed and released again between two takes: it is shown as pressed
    // now and needs one more take to show the release.
    if (followUp) *followUp = shown != out.buttons;
    return YES;
}

BOOL SCCoreCopyControls(SCRawState *state) {
    if (!state) return NO;
    os_unfair_lock_lock(&gLock);
    BOOL has = gHasState;
    if (has) *state = gState;
    os_unfair_lock_unlock(&gLock);
    return has;
}

BOOL SCCoreCopyBattery(SCCoreBattery *battery) {
    os_unfair_lock_lock(&gLock);
    BOOL has = gHasBattery;
    if (has && battery) *battery = gBattery;
    os_unfair_lock_unlock(&gLock);
    return has;
}

BOOL SCCoreCopyMotionSample(SCMotionSample *sample) {
    if (!sample) return NO;
    os_unfair_lock_lock(&gLock);
    BOOL has = gHasMotion;
    if (has) *sample = gMotion;
    os_unfair_lock_unlock(&gLock);
    return has;
}

void SCCoreSetInterfaceOrientation(SCOrientation orientation) {
    int previous = atomic_exchange(&gOrientation, (int)orientation);
    if (previous != (int)orientation) SCLog(@"core: interface orientation %d -> %d", previous, (int)orientation);
}

BOOL SCCoreLinkIsReady(void) { return atomic_load(&gLinkReady); }

BOOL SCCoreImuIsLive(void) {
    os_unfair_lock_lock(&gLock);
    BOOL live = gImuLive;
    os_unfair_lock_unlock(&gLock);
    return live;
}

NSString *SCCoreStatusLine(void) {
    double now = SCUptime();
    os_unfair_lock_lock(&gLock);
    double elapsed = gStatusLastTime > 0 ? now - gStatusLastTime : 0;
    double reportRate = elapsed > 0 ? (gReportCount - gStatusLastReports) / elapsed : 0;
    double imuRate = elapsed > 0 ? (gImuFreshCount - gStatusLastImu) / elapsed : 0;
    gStatusLastTime = now;
    gStatusLastReports = gReportCount;
    gStatusLastImu = gImuFreshCount;
    uint64_t reports = gReportCount, rejected = gRejectedCount;
    BOOL live = gImuLive, hasBias = gBias.hasBias;
    SCVec3 bias = gBias.bias;
    SCVec3 accel = gMotion.rawAccelG;
    BOOL hasBattery = gHasBattery;
    SCCoreBattery battery = gBattery;
    os_unfair_lock_unlock(&gLock);

    return [NSString stringWithFormat:@"core: reports %llu (%.0f/s) dropped %llu | imu %@ %.0f/s |accel| %.2f G bias %@ | battery %@",
            reports, reportRate, rejected, live ? @"live" : @"not live", imuRate, SCVec3Length(accel),
            hasBias ? [NSString stringWithFormat:@"%.2f %.2f %.2f", bias.x, bias.y, bias.z] : @"not learned",
            hasBattery ? [NSString stringWithFormat:@"%d%% %@", battery.percent, batteryStateName(battery.state)] : @"not reported"];
}
