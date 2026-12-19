// SCCore — see SCCore.h.

#import "SCCore.h"

#import <os/lock.h>
#import <stdatomic.h>

#import "SCBLE.h"
#import "SCConfig.h"
#import "SCGameController.h"
#import "SCLog.h"
#import "SCMotion.h"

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

static struct {
    double stickDeadZone;
    double triggerFloor;
    double gyroScale, accelScale;
    SCAxisMap gcGyroMap, gcAccelMap, cmGyroMap, cmAccelMap;
    double fusionKp;
    BOOL gyroAutoCalibrate;
    SCGyroStickMode gyroStickMode;
    SCGate gyroStickGate;
    SCGyroStickConfig gyroStick;
    BOOL calibrationLog;
    BOOL rawDump;
} gSettings;

// Rates and thresholds that are not worth exposing.
static const double kImuDeadAfterSeconds   = 0.5;   // no fresh IMU timestamp for this long = not live
static const double kTriggerGateThreshold  = 0.3;   // a trigger counts as "held" for gating past this
static const double kMinStepSeconds        = 0.0002;
static const double kMaxStepSeconds        = 0.05;
static const double kUnitCheckSeconds      = 2.0;   // how long to compare device and host clocks
static const unsigned long long kMaxRawDumpBytes = 20ull * 1024 * 1024;

#pragma mark - State (guarded by gLock)

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;

static BOOL       gHasState;
static SCRawState gState;
static uint32_t   gLatchedButtons;      // pressed in any report since the last take
static uint64_t   gReportCount;
static uint64_t   gRejectedCount;

static BOOL     gHasImuTimestamp;
static uint32_t gImuTimestamp;
static SCReportKind gImuKind;           // layout the stored timestamp came from
static double   gLastFreshImuHostTime;
static double   gLastReportHostTime;
static BOOL     gImuLive;
static uint64_t gImuSampleCount;

// Device-clock calibration. The IMU timestamp unit is documented as 1 us (layout A) and
// 32 us (layout B) but was never confirmed on hardware, so the first seconds of data are
// compared with the host clock and the measured ratio is used from then on.
static BOOL   gUnitChecked;
static double gUnitCheckDeviceSeconds, gUnitCheckHostSeconds, gUnitCheckStartHostTime;
static double gDeviceClockScale = 1.0;

static SCGyroBias  gBias;
static SCFusion    gGCFusion, gCMFusion;
static SCGyroStick gGyroStick;
static SCOrientation gFusionOrientation;

static BOOL           gHasMotion;
static SCMotionSample gMotion;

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
        if (gDumpBytes > kMaxRawDumpBytes) return;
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
    [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
    gDumpHandle = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!gDumpHandle) return;
    gDumpQueue = dispatch_queue_create("dev.sctweak.rawdump", DISPATCH_QUEUE_SERIAL);
    SCLog(@"core: raw dump of every notification -> %@", path);
}

#pragma mark - Init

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
        SCLog(@"core: config gyroStickButton = '%@' is not a known control; using rpadTouch", name);
        gate.mask = SC_BTN_RPAD_TOUCH;
    }
    return gate;
}

void SCCoreInit(void) {
    gSettings.stickDeadZone = SCConfigDouble(@"stickDeadZone", 0.08);
    gSettings.triggerFloor  = SCConfigDouble(@"triggerFloor", 0.02);
    gSettings.gyroScale     = SCConfigDouble(@"gyroScale", 1.0);
    gSettings.accelScale    = SCConfigDouble(@"accelScale", 1.0);
    gSettings.gcGyroMap     = axisMapSetting(@"gcGyroMap", @"+x+y+z");
    gSettings.gcAccelMap    = axisMapSetting(@"gcAccelMap", @"-x-z+y");
    gSettings.cmGyroMap     = axisMapSetting(@"cmGyroMap", @"+x+z-y");
    gSettings.cmAccelMap    = axisMapSetting(@"cmAccelMap", @"-x-z+y");
    gSettings.fusionKp      = SCConfigDouble(@"fusionKp", 1.0);
    gSettings.gyroAutoCalibrate = SCConfigBool(@"gyroAutoCalibrate", YES);

    NSString *mode = SCConfigString(@"gyroStick", @"always").lowercaseString;
    if ([mode isEqualToString:@"off"]) gSettings.gyroStickMode = SCGyroStickOff;
    else if ([mode isEqualToString:@"hold"]) gSettings.gyroStickMode = SCGyroStickWhileHeld;
    else if ([mode isEqualToString:@"release"]) gSettings.gyroStickMode = SCGyroStickUnlessHeld;
    else {
        if (![mode isEqualToString:@"always"]) SCLog(@"core: config gyroStick = '%@' unknown (off|always|hold|release); using always", mode);
        gSettings.gyroStickMode = SCGyroStickAlways;
    }
    gSettings.gyroStickGate = gateSetting(SCConfigString(@"gyroStickButton", @"rpadTouch"));
    gSettings.gyroStick.fullScaleDps  = SCConfigDouble(@"gyroStickFullScale", 200.0);
    gSettings.gyroStick.deadZoneDps   = SCConfigDouble(@"gyroStickDeadZone", 1.5);
    gSettings.gyroStick.minOutput     = SCConfigDouble(@"gyroStickMinOutput", 0.0);
    gSettings.gyroStick.curve         = SCConfigDouble(@"gyroStickCurve", 1.0);
    gSettings.gyroStick.smoothing     = SCConfigDouble(@"gyroStickSmoothing", 0.3);
    gSettings.gyroStick.invertX       = SCConfigBool(@"gyroStickInvertX", NO);
    gSettings.gyroStick.invertY       = SCConfigBool(@"gyroStickInvertY", NO);
    gSettings.gyroStick.useRollForYaw = [SCConfigString(@"gyroStickSteer", @"yaw").lowercaseString isEqualToString:@"roll"];

    gSettings.calibrationLog = SCConfigBool(@"calibrationLog", NO);
    gSettings.rawDump        = SCConfigBool(@"rawDump", NO);
    if (gSettings.rawDump) openRawDump();

    SCGyroBiasReset(&gBias);
    SCFusionReset(&gGCFusion);
    SCFusionReset(&gCMFusion);
    SCGyroStickReset(&gGyroStick);
    gFusionOrientation = SCOrientationPortrait;
}

#pragma mark - IMU

static inline SCVec3 scaled(SCVec3 v, double k) { return SCVec3Make(v.x * k, v.y * k, v.z * k); }
static inline SCVec3 minus(SCVec3 a, SCVec3 b) { return SCVec3Make(a.x - b.x, a.y - b.y, a.z - b.z); }

static BOOL gyroStickActive(const SCRawState *state) {
    if (gSettings.gyroStickMode == SCGyroStickOff) return NO;
    if (gSettings.gyroStickMode == SCGyroStickAlways) return YES;
    SCGate gate = gSettings.gyroStickGate;
    BOOL held = (state->buttons & gate.mask) != 0;
    if (gate.leftTrigger)  held = held || state->trigL / 32767.0 > kTriggerGateThreshold;
    if (gate.rightTrigger) held = held || state->trigR / 32767.0 > kTriggerGateThreshold;
    return gSettings.gyroStickMode == SCGyroStickWhileHeld ? held : !held;
}

// Step length for one fresh IMU sample. Notifications arrive in bursts over BLE, so the
// device clock gives much steadier steps than arrival times; the host clock is used until
// the device clock's unit has been measured.
static double stepSeconds(const SCRawState *state, double hostTime) {
    double hostStep = gLastFreshImuHostTime > 0 ? hostTime - gLastFreshImuHostTime : 0.004;
    double deviceStep = gHasImuTimestamp
        ? SCImuTimestampDeltaMicros(state->kind, gImuTimestamp, state->imuTimestamp) / 1e6 : 0.0;

    if (!gUnitChecked && gHasImuTimestamp) {
        if (gUnitCheckStartHostTime == 0) gUnitCheckStartHostTime = hostTime;
        gUnitCheckDeviceSeconds += deviceStep;
        gUnitCheckHostSeconds += hostStep;
        if (hostTime - gUnitCheckStartHostTime >= kUnitCheckSeconds && gUnitCheckDeviceSeconds > 0) {
            double ratio = gUnitCheckDeviceSeconds / gUnitCheckHostSeconds;
            gUnitChecked = YES;
            if (ratio > 0.8 && ratio < 1.25) {
                gDeviceClockScale = 1.0;
                SCLog(@"core: IMU timestamp unit confirmed (device/host clock ratio %.3f over %.1f s)", ratio, gUnitCheckHostSeconds);
            } else {
                gDeviceClockScale = 1.0 / ratio;
                SCLog(@"core: IMU timestamp unit is NOT as documented: device/host clock ratio %.4f "
                      @"(1/16 = 0.0625 would mean 16 us ticks, 1/32 = 0.031 would mean 32 us). "
                      @"Scaling device steps by %.3f from now on.", ratio, gDeviceClockScale);
            }
        }
    }

    double step = gUnitChecked ? deviceStep * gDeviceClockScale : hostStep;
    if (step < kMinStepSeconds) step = kMinStepSeconds;
    if (step > kMaxStepSeconds) step = kMaxStepSeconds;
    return step;
}

// Processes one fresh IMU sample. Caller holds gLock.
static void processImu(const SCRawState *state, double hostTime) {
    double dt = stepSeconds(state, hostTime);

    SCVec3 rawGyroDps = scaled(SCVec3Make(state->gyro[0], state->gyro[1], state->gyro[2]),
                               SC_GYRO_DPS_PER_LSB * gSettings.gyroScale);
    SCVec3 rawAccelG = scaled(SCVec3Make(state->accel[0], state->accel[1], state->accel[2]),
                              SC_ACCEL_G_PER_LSB * gSettings.accelScale);
    double accelMagnitude = SCVec3Length(rawAccelG);

    if (gSettings.gyroAutoCalibrate) {
        BOOL hadBias = gBias.hasBias;
        rawGyroDps = SCGyroBiasUpdate(&gBias, rawGyroDps, accelMagnitude, dt);
        if (!hadBias && gBias.hasBias) {
            SCLog(@"core: gyro zero offset learned: %.2f %.2f %.2f deg/s; |accel| at rest %.3f G (expect 1.000)",
                  gBias.bias.x, gBias.bias.y, gBias.bias.z, accelMagnitude);
        }
    }

    SCGyroStickAccumulate(&gGyroStick, &gSettings.gyroStick, rawGyroDps, dt, gyroStickActive(state));

    SCVec3 gyroRad = scaled(rawGyroDps, M_PI / 180.0);

    // GCMotion: controller frame.
    SCVec3 gcRate = SCAxisMapApply(gSettings.gcGyroMap, gyroRad);
    SCVec3 gcAccel = SCAxisMapApply(gSettings.gcAccelMap, rawAccelG);
    SCFusionUpdate(&gGCFusion, gcRate, gcAccel, dt, gSettings.fusionKp);
    SCVec3 gcGravity = SCFusionGravity(&gGCFusion);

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

static void handleBattery(const uint8_t *bytes, size_t length) {
    SCBattery battery;
    if (!SCParseBattery(bytes, length, &battery)) {
        SCLogOnce(@"core.battery.bad", @"core: battery notification of %zu bytes ignored (expected %d)", length, SC_BATTERY_LEN);
        return;
    }
    SCLogEvery(@"core.battery", 120, @"core: battery %u%% state %u %u mV", battery.percent, battery.chargeState, battery.batteryMillivolts);
}

void SCCoreHandleNotification(SCReportKind kind, const uint8_t *bytes, size_t length, double hostTime) {
    if (!bytes) return;
    if (gSettings.rawDump) rawDump(kind, bytes, length, hostTime);

    if (kind == SCReportBattery) { handleBattery(bytes, length); return; }

    // The first few reports of each kind in full, then one every ten seconds: enough to
    // check the layout by hand without flooding the log.
    NSString *kindKey = [NSString stringWithFormat:@"core.raw.%02x", (unsigned)kind];
    static _Atomic int firstReportsLogged;
    if (atomic_load(&firstReportsLogged) < 5) {
        atomic_fetch_add(&firstReportsLogged, 1);
        SCLogHex([NSString stringWithFormat:@"core: report 0x%02x", (unsigned)kind], bytes, length);
    } else {
        SCLogEvery(kindKey, 10, @"core: report 0x%02x: %@", (unsigned)kind, SCHexString(bytes, length));
    }

    SCRawState state;
    if (!SCParseState(kind, bytes, length, &state)) { logRejected(kind, bytes, length); return; }

    BOOL freshImu = NO, becameLive = NO, wentDead = NO, askMaintenance = NO;
    SCMotionSample sample;

    os_unfair_lock_lock(&gLock);
    gState = state;
    gHasState = YES;
    gLatchedButtons |= state.buttons;
    gReportCount++;

    // The two layouts count time in different units and widths. If the stream moves from
    // one characteristic to the other, the stored timestamp means nothing to the new one,
    // and a unit measured (or half measured) on the old one does not apply.
    if (gHasImuTimestamp && state.kind != gImuKind) {
        gHasImuTimestamp = NO;
        gUnitChecked = NO;
        gUnitCheckDeviceSeconds = gUnitCheckHostSeconds = gUnitCheckStartHostTime = 0;
        gDeviceClockScale = 1.0;
    }
    gImuKind = state.kind;

    freshImu = !gHasImuTimestamp || state.imuTimestamp != gImuTimestamp;
    // The very first report only establishes the timestamp; a sample needs a step.
    if (freshImu && gHasImuTimestamp) {
        processImu(&state, hostTime);
        sample = gMotion;
        if (!gImuLive) { gImuLive = YES; becameLive = YES; }
    } else {
        freshImu = NO;
        // No new IMU data in this report: count the time as "no rotation" so the gyro
        // stick returns to centre instead of holding its last deflection.
        double idle = gLastReportHostTime > 0 ? hostTime - gLastReportHostTime : 0.0;
        if (idle > kMaxStepSeconds) idle = kMaxStepSeconds;
        SCGyroStickAccumulate(&gGyroStick, &gSettings.gyroStick, SCVec3Make(0, 0, 0), idle, NO);
        if (gHasImuTimestamp && hostTime - gLastFreshImuHostTime > kImuDeadAfterSeconds) {
            askMaintenance = YES;
            if (gImuLive) { gImuLive = NO; gMotion.live = NO; wentDead = YES; }
        }
    }
    if (freshImu || !gHasImuTimestamp) gLastFreshImuHostTime = hostTime;
    gImuTimestamp = state.imuTimestamp;
    gHasImuTimestamp = YES;
    gLastReportHostTime = hostTime;
    os_unfair_lock_unlock(&gLock);

    if (becameLive) {
        SCLog(@"core: IMU is live (timestamp advancing)");
        SCCMSetControllerLive(YES);
    }
    if (wentDead) {
        SCLog(@"core: IMU stopped (reports still arriving, timestamp frozen for %.1f s); asking for the enable command again", kImuDeadAfterSeconds);
        SCCMSetControllerLive(NO);
    }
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

void SCCoreSetLinkReady(BOOL ready) {
    BOOL wasLive = NO;
    os_unfair_lock_lock(&gLock);
    atomic_store(&gLinkReady, ready);
    if (!ready) {
        // Start from scratch on the next connection: stale orientation or a stale
        // timestamp would produce one wild sample.
        wasLive = gImuLive;
        gHasState = NO;
        gLatchedButtons = 0;
        gHasImuTimestamp = NO;
        gLastFreshImuHostTime = 0;
        gLastReportHostTime = 0;
        gImuLive = NO;
        gHasMotion = NO;
        gMotion.live = NO;
        SCFusionReset(&gGCFusion);
        SCFusionReset(&gCMFusion);
        SCGyroStickReset(&gGyroStick);
    }
    os_unfair_lock_unlock(&gLock);

    SCLog(@"core: link %@", ready ? @"ready" : @"lost");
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
    SCRawState state = gState;
    uint32_t latched = gLatchedButtons;
    gLatchedButtons = 0;
    float gyroX = 0, gyroY = 0;
    if (gSettings.gyroStickMode != SCGyroStickOff) {
        SCGyroStickOutput(&gGyroStick, &gSettings.gyroStick, &gyroX, &gyroY);
    }
    frame->reportCount = gReportCount;
    os_unfair_lock_unlock(&gLock);

    SCNormalizeStick(state.lx, state.ly, gSettings.stickDeadZone, &frame->lx, &frame->ly);
    SCNormalizeStick(state.rx, state.ry, gSettings.stickDeadZone, &frame->rx, &frame->ry);
    frame->rx = fmaxf(-1.0f, fminf(1.0f, frame->rx + gyroX));
    frame->ry = fmaxf(-1.0f, fminf(1.0f, frame->ry + gyroY));
    // Latched bits count for everything derived from buttons, so a d-pad or full-pull tap
    // that began and ended between two takes is shown once like any other button.
    uint32_t shown = state.buttons | latched;
    frame->lt = SCNormalizeTrigger(state.trigL, (shown & SC_BTN_LT_FULL) != 0, gSettings.triggerFloor);
    frame->rt = SCNormalizeTrigger(state.trigR, (shown & SC_BTN_RT_FULL) != 0, gSettings.triggerFloor);
    frame->dpadX = (float)(((shown & SC_BTN_DPAD_RIGHT) != 0) - ((shown & SC_BTN_DPAD_LEFT) != 0));
    frame->dpadY = (float)(((shown & SC_BTN_DPAD_UP) != 0) - ((shown & SC_BTN_DPAD_DOWN) != 0));
    frame->buttons = shown;
    // Something was pressed and released again between two takes: it is shown as pressed
    // now and needs one more take to show the release.
    if (followUp) *followUp = frame->buttons != state.buttons;
    return YES;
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
    double imuRate = elapsed > 0 ? (gImuSampleCount - gStatusLastImu) / elapsed : 0;
    gStatusLastTime = now;
    gStatusLastReports = gReportCount;
    gStatusLastImu = gImuSampleCount;
    uint64_t reports = gReportCount, rejected = gRejectedCount;
    BOOL live = gImuLive, hasBias = gBias.hasBias;
    SCVec3 bias = gBias.bias;
    SCVec3 accel = gMotion.rawAccelG;
    os_unfair_lock_unlock(&gLock);

    return [NSString stringWithFormat:@"core: reports %llu (%.0f/s) dropped %llu | imu %@ %.0f/s |accel| %.2f G bias %@",
            reports, reportRate, rejected, live ? @"live" : @"not live", imuRate, SCVec3Length(accel),
            hasBias ? [NSString stringWithFormat:@"%.2f %.2f %.2f", bias.x, bias.y, bias.z] : @"not learned"];
}
