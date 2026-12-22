// Tests for SCCore: the real SCCore.m with the layout, the engine and the protocol, and with
// the log, the config and the neighbouring modules replaced by recorders. Reports are built with
// SCEncodeState from a controller simulated in its raw frame:
//
//   raw gyro  x = pitch (far edge rising +), y = roll, z = yaw (turning left +)
//   raw accel reads +1 G on z when the controller lies flat (it reports the support force)
//
//   make test

#import <Foundation/Foundation.h>

#import "SCBLE.h"
#import "SCConfig.h"
#import "SCCore.h"
#import "SCGameController.h"
#import "SCLog.h"
#import "SCMotion.h"
#import "SCOverlay.h"

#pragma mark - Recorders standing in for the other modules

static NSMutableArray<NSString *> *gLog;
static NSMutableDictionary<NSString *, NSString *> *gConfig;
static NSMutableDictionary<NSString *, NSNumber *> *gLogEveryLast;
static NSMutableArray<NSString *> *gEvents;         // order of calls into the other modules
static SCMotionSample gLastPushed;
static int gPushedSamples, gMaintenanceRequests, gFramesAvailable, gOverlayRequests;
static double gNow;

static void record(NSString *line) { [gLog addObject:line]; if (getenv("VERBOSE")) printf("    | %s\n", line.UTF8String); }

void SCLog(NSString *format, ...) {
    va_list args; va_start(args, format);
    record([[NSString alloc] initWithFormat:format arguments:args]);
    va_end(args);
}
void SCLogOnce(NSString *key, NSString *format, ...) {
    if (gLogEveryLast[key]) return;
    gLogEveryLast[key] = @(gNow);
    va_list args; va_start(args, format);
    record([[NSString alloc] initWithFormat:format arguments:args]);
    va_end(args);
}
void SCLogEvery(NSString *key, NSTimeInterval seconds, NSString *format, ...) {
    NSNumber *last = gLogEveryLast[key];
    if (last && gNow - last.doubleValue < seconds) return;
    gLogEveryLast[key] = @(gNow);
    va_list args; va_start(args, format);
    record([[NSString alloc] initWithFormat:format arguments:args]);
    va_end(args);
}
NSString *SCHexString(const uint8_t *bytes, size_t length) {
    NSMutableString *s = [NSMutableString string];
    for (size_t i = 0; i < length; i++) [s appendFormat:@"%02x", bytes[i]];
    return s;
}
void SCLogHex(NSString *prefix, const uint8_t *bytes, size_t length) { record([NSString stringWithFormat:@"%@: %@", prefix, SCHexString(bytes, length)]); }
NSString *SCLogDirectory(void) { return nil; }
double SCUptime(void) { return gNow; }

NSString *SCConfigString(NSString *key, NSString *defaultValue) { return gConfig[key] ?: defaultValue; }
double SCConfigDouble(NSString *key, double defaultValue) { return gConfig[key] ? gConfig[key].doubleValue : defaultValue; }
NSInteger SCConfigInteger(NSString *key, NSInteger defaultValue) { return gConfig[key] ? gConfig[key].integerValue : defaultValue; }
BOOL SCConfigBool(NSString *key, BOOL defaultValue) { return gConfig[key] ? gConfig[key].boolValue : defaultValue; }

// One source of settings is enough here; config_tests covers how several are combined.
void SCConfigReadGroup(BOOL (^NS_NOESCAPE owns)(NSString *), void (^NS_NOESCAPE visit)(NSString *, NSArray<NSString *> *, NSArray<NSString *> *)) {
    NSMutableArray *keys = [NSMutableArray array], *values = [NSMutableArray array];
    for (NSString *key in [gConfig.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if (owns(key)) { [keys addObject:key]; [values addObject:gConfig[key]]; }
    }
    if (keys.count) visit(@"the test", keys, values);
}

void SCOverlayRequested(void) { gOverlayRequests++; }
static NSMutableArray<NSNumber *> *gSets;           // what the floating menu was told to say
void SCOverlaySetChanged(int set) { [gSets addObject:@(set)]; }
void SCBLERequestMaintenance(void) { gMaintenanceRequests++; }
void SCHapticsStopAll(void) {}
static NSMutableArray<NSString *> *gPulses;
void SCBLEPadPulse(SCPadSide pad, uint16_t onMicros, uint16_t offMicros, uint16_t repeat) {
    [gPulses addObject:[NSString stringWithFormat:@"%@ %u", pad == SCPadLeft ? @"L" : @"R", onMicros]];
}
void SCGCSetLinkReady(BOOL ready) { [gEvents addObject:ready ? @"gc ready" : @"gc lost"]; }
void SCGCFrameAvailable(void) { gFramesAvailable++; }
void SCCMSetControllerLive(BOOL live) { [gEvents addObject:live ? @"cm live" : @"cm not live"]; }
void SCCMSampleAvailable(const SCMotionSample *sample) {
    gLastPushed = *sample;
    gPushedSamples++;
    [gEvents addObject:sample->live ? @"cm sample" : @"cm zero sample"];
}

#pragma mark - Checks

static int gChecks, gFailed;
static const char *gScenario = "";

static void check(BOOL ok, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);
static void check(BOOL ok, NSString *format, ...) {
    va_list args; va_start(args, format);
    NSString *what = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    gChecks++;
    if (!ok) { gFailed++; printf("FAIL  [%s] %s\n", gScenario, what.UTF8String); }
    else if (getenv("VERBOSE")) printf("ok    [%s] %s\n", gScenario, what.UTF8String);
}

static BOOL logHas(NSString *text) {
    for (NSString *line in gLog) if ([line containsString:text]) return YES;
    return NO;
}
static BOOL near(double a, double b, double tolerance) { return fabs(a - b) <= tolerance; }
static double angleDegrees(SCVec3 a, SCVec3 b) {
    double dot = a.x * b.x + a.y * b.y + a.z * b.z;
    double la = SCVec3Length(a), lb = SCVec3Length(b);
    if (la < 1e-9 || lb < 1e-9) return 999;
    double c = dot / (la * lb);
    return acos(fmax(-1.0, fmin(1.0, c))) * 180.0 / M_PI;
}

#pragma mark - The simulated controller

static int16_t clamp16(double v) { return (int16_t)fmax(-32768, fmin(32767, lround(v))); }

typedef struct {
    SCReportKind kind;
    BOOL   imuOn;           // off: the IMU block is whatever `frozen*` says and never changes
    double tickMicros;      // how many microseconds one timestamp tick really is
    uint64_t clockMicros;   // the controller's own running clock
    uint32_t frozenTimestamp;
    SCVec3 rateDps;         // raw frame
    SCVec3 accelG;          // raw frame
    uint32_t buttons;
    int16_t lx, ly, rx, ry;             // sticks
    double lt, rt;                      // triggers, 0..1
    double lpad[2], rpad[2];            // trackpad positions, -1..1 (touch bits in buttons)
    uint8_t seq;
} Sim;

static Sim simMake(SCReportKind kind) {
    Sim s = { 0 };
    s.kind = kind;
    s.imuOn = YES;
    s.tickMicros = kind == SCReportStateA ? 1.0 : 32.0;
    s.clockMicros = 600ull * 1000 * 1000;       // the controller has been on for ten minutes
    s.accelG = SCVec3Make(0, 0, 1);
    return s;
}


// Sends one report after `stepSeconds` of host (and controller) time.
static void simStep(Sim *s, double stepSeconds) {
    gNow += stepSeconds;
    s->clockMicros += (uint64_t)llround(stepSeconds * 1e6);

    SCRawState state = { 0 };
    state.kind = s->kind;
    state.seq = s->seq++;
    state.buttons = s->buttons;
    state.lx = s->lx; state.ly = s->ly; state.rx = s->rx; state.ry = s->ry;
    state.trigL = (uint16_t)lround(s->lt * 32767); state.trigR = (uint16_t)lround(s->rt * 32767);
    state.lpadX = clamp16(s->lpad[0] * 32767); state.lpadY = clamp16(s->lpad[1] * 32767);
    state.rpadX = clamp16(s->rpad[0] * 32767); state.rpadY = clamp16(s->rpad[1] * 32767);
    if (s->imuOn) {
        uint64_t ticks = (uint64_t)((double)s->clockMicros / s->tickMicros);
        state.imuTimestamp = s->kind == SCReportStateA ? (uint32_t)ticks : (uint32_t)(ticks & 0xFFFF);
        for (int i = 0; i < 3; i++) {
            double rate = i == 0 ? s->rateDps.x : (i == 1 ? s->rateDps.y : s->rateDps.z);
            double accel = i == 0 ? s->accelG.x : (i == 1 ? s->accelG.y : s->accelG.z);
            state.gyro[i] = clamp16(rate / SC_GYRO_DPS_PER_LSB);
            state.accel[i] = clamp16(accel / SC_ACCEL_G_PER_LSB);
        }
    } else {
        state.imuTimestamp = s->frozenTimestamp;
    }
    uint8_t bytes[SC_STATE_LEN];
    SCEncodeState(&state, bytes);
    SCCoreHandleNotification(s->kind, bytes, sizeof(bytes), gNow);
}

static void simRun(Sim *s, double seconds, double hz) {
    int steps = (int)llround(seconds * hz);
    for (int i = 0; i < steps; i++) simStep(s, 1.0 / hz);
}

// Reports delivered several at a time, as BLE does: `burst` reports share one arrival time.
static void simRunBursts(Sim *s, double seconds, double hz, int burst) {
    int steps = (int)llround(seconds * hz);
    for (int i = 0; i < steps; i++) {
        if (i % burst == 0) gNow += burst / hz;
        // The controller's clock advances evenly; only the arrival is bunched.
        s->clockMicros += (uint64_t)llround(1e6 / hz);
        simStep(s, 0.0);
    }
}

static void begin(const char *name, NSDictionary<NSString *, NSString *> *config) {
    gScenario = name;
    if (getenv("VERBOSE")) printf("--- %s\n", name);
    SCCoreSetLinkReady(NO);
    gLog = [NSMutableArray array];
    gEvents = [NSMutableArray array];
    gPulses = [NSMutableArray array];
    gSets = [NSMutableArray array];
    gLogEveryLast = [NSMutableDictionary dictionary];
    gConfig = [config mutableCopy] ?: [NSMutableDictionary dictionary];
    gPushedSamples = gMaintenanceRequests = gFramesAvailable = gOverlayRequests = 0;
    memset(&gLastPushed, 0, sizeof(gLastPushed));
    gNow += 100.0;
    SCCoreInit();
    SCCoreSetInterfaceOrientation(SCOrientationPortrait);
    SCCoreSetLinkReady(YES);
}

static SCMotionSample motion(void) {
    SCMotionSample sample = { 0 };
    SCCoreCopyMotionSample(&sample);
    return sample;
}

// Turns at `dps` about raw axis `axis` for `seconds` and returns how far the reported
// gravity direction moved, in degrees. With fusionKp = 0 that is the integrated angle.
static double turnAndMeasure(Sim *s, int axis, double dps, double seconds, double hz, BOOL useGC) {
    SCMotionSample before = motion();
    s->rateDps = SCVec3Make(axis == 0 ? dps : 0, axis == 1 ? dps : 0, axis == 2 ? dps : 0);
    simRun(s, seconds, hz);
    s->rateDps = SCVec3Make(0, 0, 0);
    simRun(s, 0.02, hz);
    SCMotionSample after = motion();
    return useGC ? angleDegrees(before.gcGravity, after.gcGravity) : angleDegrees(before.cmGravity, after.cmGravity);
}

#pragma mark - Scenarios

// The IMU is off when the link comes up; the enable takes effect a moment later and the
// timestamp field jumps from a constant to the controller's running clock.
static void testImuSwitchOn(const char *name, SCReportKind kind, uint32_t frozenTimestamp, double hz) {
    begin(name, @{ @"fusionKp": @"0", @"gyroAutoCalibrate": @"0" });
    Sim s = simMake(kind);
    s.imuOn = NO;
    s.frozenTimestamp = frozenTimestamp;
    simRun(&s, 0.3, hz);
    check(!SCCoreImuIsLive(), @"not live while the timestamp is frozen");
    check(gMaintenanceRequests == 0, @"no maintenance request yet: the IMU has not been seen to stop (got %d)", gMaintenanceRequests);

    s.imuOn = YES;
    simRun(&s, 5.0, hz);
    check(SCCoreImuIsLive(), @"live after the switch-on");
    check(logHas(@"IMU is live"), @"'IMU is live' is logged");
    check(logHas(@"timestamp unit confirmed"), @"the timestamp unit is confirmed despite the jump at switch-on");
    check(!logHas(@"different unit") && !logHas(@"does not behave like a clock"), @"no false alarm about the unit");

    SCMotionSample before = motion();
    double pitched = turnAndMeasure(&s, 0, 90, 1.0, hz, NO);
    check(near(pitched, 90, 2.5), @"90 deg/s for 1 s turns CoreMotion gravity by 90 degrees (got %.1f)", pitched);
    double pitchedGC = angleDegrees(before.gcGravity, motion().gcGravity);
    check(near(pitchedGC, 90, 2.5), @"and the controller profile's gravity by the same (got %.1f)", pitchedGC);
}

static void testOtherUnit(void) {
    begin("unit16", @{ @"fusionKp": @"0", @"gyroAutoCalibrate": @"0" });
    Sim s = simMake(SCReportStateA);
    s.tickMicros = 16.0;
    simRun(&s, 3.0, 250);
    check(!logHas(@"different unit"), @"another unit is not adopted on two windows");
    simRun(&s, 8.0, 250);
    check(logHas(@"different unit"), @"a 16 us tick on layout A is recognised");
    check(!logHas(@"confirmed"), @"and not reported as confirmed");
    double pitched = turnAndMeasure(&s, 0, 90, 1.0, 250, NO);
    check(near(pitched, 90, 2.5), @"steps are scaled: 90 degrees read as 90 (got %.1f)", pitched);
}

static void testNotAClock(void) {
    begin("notclock", @{ @"fusionKp": @"0", @"gyroAutoCalibrate": @"0" });
    Sim s = simMake(SCReportStateA);
    s.tickMicros = 0.3;         // ratio 3.33: no power of two
    simRun(&s, 11.0, 250);
    check(logHas(@"does not behave like a clock"), @"an odd ratio is reported, not adopted");
    double pitched = turnAndMeasure(&s, 0, 90, 1.0, 250, NO);
    check(near(pitched, 90, 2.5), @"arrival times are used instead: 90 degrees read as 90 (got %.1f)", pitched);
}

static void testBursts(void) {
    begin("bursts", @{ @"fusionKp": @"0", @"gyroAutoCalibrate": @"0" });
    Sim s = simMake(SCReportStateA);
    simRunBursts(&s, 5.0, 240, 4);
    check(logHas(@"timestamp unit confirmed"), @"confirmed with four reports per delivery");
    SCMotionSample before = motion();
    s.rateDps = SCVec3Make(90, 0, 0);
    simRunBursts(&s, 1.0, 240, 4);
    s.rateDps = SCVec3Make(0, 0, 0);
    simRunBursts(&s, 0.05, 240, 4);
    double pitched = angleDegrees(before.cmGravity, motion().cmGravity);
    check(near(pitched, 90, 2.5), @"bunched delivery does not change the angle (got %.1f)", pitched);
}

// Before the unit is known, arrival times are used; bunched reports must not be counted twice.
static void testBurstsBeforeVerdict(void) {
    begin("bursts-early", @{ @"fusionKp": @"0", @"gyroAutoCalibrate": @"0" });
    Sim s = simMake(SCReportStateA);
    simRunBursts(&s, 0.2, 240, 8);
    SCMotionSample before = motion();
    s.rateDps = SCVec3Make(90, 0, 0);
    simRunBursts(&s, 1.0, 240, 8);
    s.rateDps = SCVec3Make(0, 0, 0);
    simRunBursts(&s, 0.05, 240, 8);
    double pitched = angleDegrees(before.cmGravity, motion().cmGravity);
    check(near(pitched, 90, 4.0), @"on arrival times, eight per delivery: 90 degrees read as about 90 (got %.1f)", pitched);
}

// Gravity on the controller's own motion profile while turning on the table.
static void testGravityWhileYawing(void) {
    begin("gc-yaw", @{ @"gyroAutoCalibrate": @"0" });
    Sim s = simMake(SCReportStateA);
    simRun(&s, 1.0, 250);
    SCMotionSample rest = motion();
    check(near(rest.gcGravity.x, 0, 0.02) && near(rest.gcGravity.y, -1, 0.02) && near(rest.gcGravity.z, 0, 0.02),
          @"flat at rest the profile's gravity is (0,-1,0) (got %.2f %.2f %.2f)", rest.gcGravity.x, rest.gcGravity.y, rest.gcGravity.z);
    check(near(rest.cmGravity.x, 0, 0.02) && near(rest.cmGravity.y, -1, 0.02) && near(rest.cmGravity.z, 0, 0.02),
          @"and CoreMotion's is (0,-1,0): the tablet stands upright (got %.2f %.2f %.2f)", rest.cmGravity.x, rest.cmGravity.y, rest.cmGravity.z);

    double worstGC = 0, worstCM = 0, worstUser = 0;
    s.rateDps = SCVec3Make(0, 0, 120);
    for (int i = 0; i < 500; i++) {
        simStep(&s, 0.004);
        SCMotionSample m = motion();
        worstGC = fmax(worstGC, angleDegrees(m.gcGravity, SCVec3Make(0, -1, 0)));
        worstCM = fmax(worstCM, angleDegrees(m.cmGravity, SCVec3Make(0, -1, 0)));
        worstUser = fmax(worstUser, SCVec3Length(m.gcUserAcceleration));
    }
    check(worstGC < 1.0, @"yawing on the table leaves the profile's gravity alone (worst %.2f degrees off)", worstGC);
    check(worstCM < 1.0, @"and CoreMotion's (worst %.2f degrees off)", worstCM);
    check(worstUser < 0.03, @"and reports no user acceleration (worst %.3f G)", worstUser);
    SCMotionSample m = motion();
    check(near(m.gcRotationRate.z, 120 * M_PI / 180, 0.01), @"the profile's rotation rate is on its z axis in rad/s (got %.3f %.3f %.3f)",
          m.gcRotationRate.x, m.gcRotationRate.y, m.gcRotationRate.z);
    check(near(m.cmRotationRate.y, 120 * M_PI / 180, 0.01), @"CoreMotion's is about the tablet's vertical, +y in portrait (got %.3f %.3f %.3f)",
          m.cmRotationRate.x, m.cmRotationRate.y, m.cmRotationRate.z);
}

// The same with the other acceleration map the spec keeps in reserve (the profile's
// acceleration frame equal to its rate frame), and with an explicit fusion map.
static void testGravityWithOtherMaps(void) {
    NSArray<NSDictionary *> *configs = @[
        @{ @"gyroAutoCalibrate": @"0", @"gcAccelMap": @"-x-y-z" },
        @{ @"gyroAutoCalibrate": @"0", @"gcAccelMap": @"-x-y-z", @"gcFusionGyroMap": @"+x+y+z" },
        @{ @"gyroAutoCalibrate": @"0", @"gcFusionGyroMap": @"+x+z-y" },
        @{ @"gyroAutoCalibrate": @"0", @"gcGyroMap": @"+x+z-y" },
        @{ @"gyroAutoCalibrate": @"0", @"gcGyroMap": @"-x-y+z", @"gcAccelMap": @"-x-y-z" },
    ];
    for (NSDictionary *config in configs) {
        begin("gc-yaw-maps", config);
        Sim s = simMake(SCReportStateA);
        simRun(&s, 1.0, 250);
        SCVec3 rest = motion().gcGravity;
        check(near(SCVec3Length(rest), 1, 0.01), @"gravity found at rest (%.2f %.2f %.2f)", rest.x, rest.y, rest.z);
        double worst = 0;
        s.rateDps = SCVec3Make(0, 0, 120);
        for (int i = 0; i < 500; i++) {
            simStep(&s, 0.004);
            worst = fmax(worst, angleDegrees(motion().gcGravity, rest));
        }
        check(worst < 1.0, @"yawing leaves it alone with %@ (worst %.2f degrees off)", config, worst);
    }
}

// The timestamp stops for a moment and carries on from where it was (the controller's IMU
// clock paused), several times while the unit is being measured.
static void testShortFreezes(void) {
    begin("short-freezes", @{ @"fusionKp": @"0", @"gyroAutoCalibrate": @"0" });
    Sim s = simMake(SCReportStateA);
    for (int round = 0; round < 8; round++) {
        simRun(&s, 0.3, 250);
        uint64_t held = s.clockMicros;
        s.imuOn = NO;
        s.frozenTimestamp = (uint32_t)held;
        simRun(&s, 0.2, 250);
        s.imuOn = YES;
        s.clockMicros = held;
    }
    simRun(&s, 5.0, 250);
    check(logHas(@"timestamp unit confirmed"), @"pauses of the IMU clock do not disturb the unit check");
    check(!logHas(@"different unit") && !logHas(@"does not behave like a clock"), @"and raise no false alarm");
    double pitched = turnAndMeasure(&s, 0, 90, 1.0, 250, NO);
    check(near(pitched, 90, 2.5), @"90 degrees read as 90 afterwards (got %.1f)", pitched);
}

// The Bluetooth queue is held up (the game is loading) and then delivers everything it
// kept at once: a long step on our clock, then many reports with none between them.
static void simHoldUp(Sim *s, double seconds, double hz) {
    int queued = (int)llround(seconds * hz);
    gNow += seconds;
    for (int i = 0; i < queued; i++) {
        s->clockMicros += (uint64_t)llround(1e6 / hz);
        simStep(s, 0.0);
    }
}

static void testHoldUps(void) {
    struct { const char *name; double before; double holdUp; int count; } cases[] = {
        { "hold-up 2 s at once", 0.5, 2.0, 1 },
        { "hold-up 0.7 s", 0.3, 0.7, 1 },
        { "hold-ups 4 x 0.15 s", 0.2, 0.15, 4 },
        { "hold-up 6 s", 1.0, 6.0, 1 },
        { "hold-up 0.3 s twice", 1.9, 0.3, 2 },
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        begin(cases[i].name, @{ @"fusionKp": @"0", @"gyroAutoCalibrate": @"0" });
        Sim s = simMake(SCReportStateA);
        for (int n = 0; n < cases[i].count; n++) {
            simRun(&s, cases[i].before, 250);
            simHoldUp(&s, cases[i].holdUp, 250);
        }
        simRun(&s, 7.0, 250);
        check(logHas(@"timestamp unit confirmed"), @"confirmed in the end");
        check(!logHas(@"different unit") && !logHas(@"does not behave like a clock"), @"no wrong unit and no false alarm");
        double pitched = turnAndMeasure(&s, 0, 90, 1.0, 250, NO);
        check(near(pitched, 90, 2.5), @"90 degrees read as 90 afterwards (got %.1f)", pitched);
    }
}

// Two hold-ups in a row, the second about twice the first: two windows that each straddle
// one of them used to agree on half the true ratio.
static void testTwoHoldUps(void) {
    begin("two hold-ups", @{ @"fusionKp": @"0", @"gyroAutoCalibrate": @"0" });
    Sim s = simMake(SCReportStateA);
    simRun(&s, 1.32, 250);
    simHoldUp(&s, 1.22, 250);
    simRun(&s, 0.25, 250);
    simHoldUp(&s, 2.60, 250);
    simRun(&s, 12.0, 250);
    check(!logHas(@"different unit") && !logHas(@"does not behave like a clock"), @"no wrong unit and no false alarm");
    check(logHas(@"timestamp unit confirmed"), @"confirmed in the end");
    double pitched = turnAndMeasure(&s, 0, 90, 1.0, 250, NO);
    check(near(pitched, 90, 2.5), @"90 degrees read as 90 afterwards (got %.1f)", pitched);
}

// The radio is blocked for 5 s; the controller keeps every report and then sends them at
// twice the rate it makes them until it has caught up. For those seconds the timestamps
// advance at exactly twice real time, which looks like another unit.
static void testSlowDrain(void) {
    begin("slow drain", @{ @"fusionKp": @"0", @"gyroAutoCalibrate": @"0" });
    Sim s = simMake(SCReportStateA);
    simRun(&s, 1.0, 200);
    gNow += 5.0;                                    // nothing arrives; 1000 reports pile up
    int backlog = 1000;
    while (backlog > 0) {                           // 6 per 15 ms event: 3 old ones gone, 3 new ones made
        gNow += 0.015;
        for (int i = 0; i < 6; i++) { s.clockMicros += 5000; simStep(&s, 0.0); }
        backlog -= 3;
    }
    simRun(&s, 12.0, 200);
    check(logHas(@"timestamp unit confirmed"), @"confirmed once the backlog is gone");
    double pitched = turnAndMeasure(&s, 0, 90, 1.0, 200, NO);
    check(near(pitched, 90, 2.5), @"90 degrees read as 90 afterwards, whatever was thought meanwhile (got %.1f)", pitched);
}

// Reports at twice the IMU rate, delivered every 60 ms: every delivery ends on a repeated
// timestamp, which is not a freeze of the IMU.
static void testReportsOutpaceImu(void) {
    begin("outpace", @{ @"fusionKp": @"0", @"gyroAutoCalibrate": @"0" });
    Sim s = simMake(SCReportStateA);
    int report = 0;
    for (int delivery = 0; delivery < 120; delivery++) {
        gNow += 0.060;
        for (int i = 0; i < 15; i++, report++) {    // 15 reports of 4 ms, the IMU ticks every 8 ms
            if (report % 2 == 0) s.clockMicros += 8000;
            simStep(&s, 0.0);
        }
    }
    check(logHas(@"timestamp unit confirmed"), @"confirmed although every delivery ends on a repeated timestamp");
    check(!logHas(@"could not be settled"), @"and without the 'could not be settled' line");
}

// A lossy start: deliveries 60 ms apart of which three in ten are missed, so the gaps are
// 60, 120 and 180 ms; the reports of a missed delivery are gone, not late.
static void testLossyLink(void) {
    begin("lossy", @{ @"fusionKp": @"0", @"gyroAutoCalibrate": @"0" });
    Sim s = simMake(SCReportStateA);
    unsigned seed = 12345;
    for (int delivery = 0; delivery < 120; delivery++) {
        seed = seed * 1103515245u + 12345u;
        BOOL lost = (seed >> 16) % 10 < 3;
        if (lost) {                                 // time passes on both clocks, nothing arrives
            gNow += 0.06;
            s.clockMicros += 60000;
            continue;
        }
        gNow += 0.06;
        for (int i = 0; i < 15; i++) {              // 15 reports of 4 ms, delivered together
            s.clockMicros += 4000;
            simStep(&s, 0.0);
        }
    }
    check(!logHas(@"different unit") && !logHas(@"does not behave like a clock"), @"a lossy start adopts no wrong unit");
    simRun(&s, 5.0, 250);
    check(logHas(@"timestamp unit confirmed"), @"and the unit is confirmed once the link is clean");
    double pitched = turnAndMeasure(&s, 0, 90, 1.0, 250, NO);
    check(near(pitched, 90, 2.5), @"90 degrees read as 90 (got %.1f)", pitched);
}

// Deliveries more than a tenth of a second apart, for good.
static void testSparseDeliveries(void) {
    begin("sparse", @{ @"fusionKp": @"0", @"gyroAutoCalibrate": @"0" });
    Sim s = simMake(SCReportStateA);
    for (int pass = 0; pass < 2; pass++) {
        SCMotionSample before = motion();
        if (pass) s.rateDps = SCVec3Make(90, 0, 0);
        int deliveries = pass ? 9 : 60;             // 9 x 110 ms is 0.99 s of turning
        for (int d = 0; d < deliveries; d++) {
            gNow += 0.110;
            for (int i = 0; i < 11; i++) {
                s.clockMicros += 10000;
                simStep(&s, 0.0);
            }
        }
        if (!pass) {
            check(logHas(@"timestamp unit confirmed"), @"the unit is confirmed with deliveries 110 ms apart");
        } else {
            double pitched = angleDegrees(before.cmGravity, motion().cmGravity);
            check(near(pitched, 89.1, 3.0), @"0.99 s at 90 deg/s reads as 89 degrees (got %.1f)", pitched);
        }
    }
}

static void testImuStops(void) {
    begin("imu-stops", @{ @"gyroAutoCalibrate": @"0", @"gyroStick": @"always" });
    Sim s = simMake(SCReportStateA);
    simRun(&s, 1.0, 250);
    SCGamepadFrame frame; BOOL followUp;
    SCCoreTakeGamepadFrame(&frame, &followUp);
    s.rateDps = SCVec3Make(0, 0, 100);
    simRun(&s, 0.5, 250);
    uint64_t indexBefore = motion().index;
    check(SCVec3Length(motion().gcRotationRate) > 1.0, @"turning: the rate is there");
    SCCoreTakeGamepadFrame(&frame, &followUp);
    check(frame.rx < -0.3f, @"and on the right stick (got %.3f)", frame.rx);

    // The controller's watchdog switches the IMU off: reports continue, the block freezes.
    s.imuOn = NO;
    s.frozenTimestamp = (uint32_t)s.clockMicros;
    [gEvents removeAllObjects];
    simRun(&s, 1.0, 250);
    SCMotionSample m = motion();
    check(!SCCoreImuIsLive() && !m.live, @"not live after the timestamp froze");
    check(m.index > indexBefore, @"a new sample was published (index %llu -> %llu)", indexBefore, m.index);
    check(SCVec3Length(m.gcRotationRate) == 0 && SCVec3Length(m.cmRotationRate) == 0, @"and it says 'not rotating'");
    check(near(SCVec3Length(m.gcGravity), 1, 0.01), @"gravity is kept");
    NSUInteger zero = [gEvents indexOfObject:@"cm zero sample"], notLive = [gEvents indexOfObject:@"cm not live"];
    check(zero != NSNotFound && notLive != NSNotFound && zero < notLive, @"CoreMotion got the zero sample, then the hand-back (%@)",
          [gEvents componentsJoinedByString:@", "]);
    check(gMaintenanceRequests > 0, @"the enable command is asked for again (%d requests)", gMaintenanceRequests);
    NSUInteger zeros = [gEvents filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF == 'cm zero sample'"]].count;
    check(zeros >= 4 && zeros <= 7, @"'not rotating' is repeated about ten times a second while the IMU is silent (%lu in 0.5 s)", (unsigned long)zeros);

    for (int poll = 0; poll < 6; poll++) {      // a game polling at 60 Hz
        simRun(&s, 1.0 / 60, 250);
        SCCoreTakeGamepadFrame(&frame, &followUp);
    }
    check(fabsf(frame.rx) < 0.01f, @"the gyro is off the right stick within a few frames (got %.3f)", frame.rx);

    // Switched on again: the timestamp jumps ahead by the second that passed.
    s.imuOn = YES;
    s.rateDps = SCVec3Make(0, 0, 0);
    simRun(&s, 0.5, 250);
    check(SCCoreImuIsLive(), @"live again");
    check(!logHas(@"different unit") && !logHas(@"does not behave like a clock"), @"the jump did not disturb the unit check");
}

static void testSilence(void) {
    begin("silence", @{ @"gyroAutoCalibrate": @"0", @"gyroStick": @"always" });
    Sim s = simMake(SCReportStateA);
    simRun(&s, 1.0, 250);
    SCGamepadFrame frame; BOOL followUp;
    SCCoreTakeGamepadFrame(&frame, &followUp);
    s.rateDps = SCVec3Make(0, 0, 100);
    s.buttons = SC_BTN_A;
    simRun(&s, 0.5, 250);
    SCCoreTakeGamepadFrame(&frame, &followUp);
    check(frame.rx < -0.3f, @"turning left holds the right stick left (got %.3f)", frame.rx);

    // Reports stop without a disconnect.
    int framesBefore = gFramesAvailable;
    uint64_t indexBefore = motion().index;
    [gEvents removeAllObjects];
    SCCoreNoteSilence(gNow + 0.3);
    check(motion().index == indexBefore && SCCoreImuIsLive(), @"0.3 s of silence changes nothing");
    SCCoreNoteSilence(gNow + 0.6);
    SCMotionSample m = motion();
    check(m.index > indexBefore && SCVec3Length(m.gcRotationRate) == 0 && !m.live, @"0.6 s of silence publishes 'not rotating'");
    check(!SCCoreImuIsLive(), @"and the IMU no longer counts as live");
    check([gEvents containsObject:@"cm not live"], @"CoreMotion is handed back (%@)", [gEvents componentsJoinedByString:@", "]);
    check(gFramesAvailable > framesBefore, @"the fake controller is asked to redraw");
    SCCoreTakeGamepadFrame(&frame, &followUp);
    check(frame.rx == 0.0f, @"the gyro is off the right stick at once (got %.3f)", frame.rx);
    check((frame.buttons & SC_BTN_A) != 0, @"the held button stays held");
    [gEvents removeAllObjects];
    SCCoreNoteSilence(gNow + 0.8);
    SCCoreNoteSilence(gNow + 1.0);
    NSSet *later = [NSSet setWithArray:gEvents];
    check([later isEqualToSet:[NSSet setWithObject:@"cm zero sample"]] && gEvents.count == 2,
          @"further ticks only repeat 'not rotating' (%@)", [gEvents componentsJoinedByString:@", "]);
    check(logHas(@"no report for"), @"the stall is logged once");

    gNow += 2.0;
    s.clockMicros += 2000000;
    simRun(&s, 0.3, 250);
    check(logHas(@"arriving again"), @"the return of reports is logged");
    check(SCCoreImuIsLive(), @"and the IMU is live again");
    SCCoreTakeGamepadFrame(&frame, &followUp);
    simRun(&s, 0.1, 250);
    SCCoreTakeGamepadFrame(&frame, &followUp);
    check(frame.rx < -0.3f, @"the stick follows the turn again (got %.3f)", frame.rx);
}

// The stream moves from one characteristic to the other (layout A to layout B).
static void testLayoutChange(void) {
    begin("layout-change", @{ @"fusionKp": @"0", @"gyroAutoCalibrate": @"0" });
    Sim a = simMake(SCReportStateA);
    simRun(&a, 0.5, 250);
    Sim b = simMake(SCReportStateB);
    simRun(&b, 5.0, 250);
    check(logHas(@"timestamp unit confirmed for report 0x47"), @"the unit is confirmed for the layout in use");
    check(!logHas(@"different unit") && !logHas(@"does not behave like a clock"), @"no false alarm from mixing the two layouts");
    double pitched = turnAndMeasure(&b, 0, 90, 1.0, 250, NO);
    check(near(pitched, 90, 2.5), @"90 degrees read as 90 on layout B, across its 16-bit wrap (got %.1f)", pitched);
}

// Steering by the vertical: the controller is held pitched up 60 degrees and the player
// turns left about the vertical.
static void testWorldSteer(void) {
    double theta = 60.0 * M_PI / 180.0;
    float local = 0, world = 0;
    for (int pass = 0; pass < 2; pass++) {
        begin(pass ? "steer-world" : "steer-yaw", @{ @"gyroAutoCalibrate": @"0", @"gyroStick": @"always", @"gyroStickSteer": pass ? @"world" : @"yaw",
                                                      @"gyroStickSmoothing": @"0" });
        Sim s = simMake(SCReportStateA);
        s.accelG = SCVec3Make(0, sin(theta), cos(theta));
        simRun(&s, 1.5, 250);
        s.rateDps = SCVec3Make(0, 100 * sin(theta), 100 * cos(theta));
        SCGamepadFrame frame; BOOL followUp;
        SCCoreTakeGamepadFrame(&frame, &followUp);
        simRun(&s, 0.2, 250);
        SCCoreTakeGamepadFrame(&frame, &followUp);
        if (pass) world = frame.rx; else local = frame.rx;
    }
    check(near(local, -(50 - 1.5) / 200.0, 0.02), @"own-axis steering sees half the turn at 60 degrees of tilt (got %.3f)", local);
    check(near(world, -(100 - 1.5) / 200.0, 0.02), @"steering by the vertical sees all of it (got %.3f)", world);
}

// By default the gyro is motion only: turning the controller leaves the right stick alone
// (a game with gyro aiming of its own takes a moving stick for the player taking over),
// while the motion data carries the turn.
static void testGyroStickOffByDefault(void) {
    begin("gyro-stick-default", @{ @"gyroAutoCalibrate": @"0" });
    Sim s = simMake(SCReportStateA);
    simRun(&s, 1.0, 250);
    SCGamepadFrame frame; BOOL followUp;
    s.rateDps = SCVec3Make(60, 0, 100);
    for (int poll = 0; poll < 30; poll++) {
        simRun(&s, 1.0 / 60, 250);
        SCCoreTakeGamepadFrame(&frame, &followUp);
        if (frame.rx != 0.0f || frame.ry != 0.0f) break;
    }
    check(frame.rx == 0.0f && frame.ry == 0.0f, @"turning moves the right stick not at all (got %.3f %.3f)", frame.rx, frame.ry);
    SCMotionSample m = motion();
    check(near(m.gcRotationRate.z, 100 * M_PI / 180, 0.01) && near(m.gcRotationRate.x, 60 * M_PI / 180, 0.01),
          @"the controller's motion profile carries the turn (%.3f %.3f %.3f rad/s)", m.gcRotationRate.x, m.gcRotationRate.y, m.gcRotationRate.z);
    check(SCVec3Length(m.cmRotationRate) > 2.0, @"and so does CoreMotion (|rate| %.3f rad/s)", SCVec3Length(m.cmRotationRate));

    begin("gyro-stick-unknown", @{ @"gyroAutoCalibrate": @"0", @"gyroStick": @"banana" });
    check(logHas(@"gyroStick = 'banana' (the test) is not understood"), @"an unknown gyroStick value is complained about");
    SCProfile *profile = SCCoreCopyProfile();
    check(profile->sets[0]->layout.behavior[SCSourceGyro] == SCBehaviorNone, @"and leaves the gyro alone");
    SCProfileFree(profile);

    // Every control that can switch it on, by the names of today and of version 0.2.0, and
    // only while it is held.
    NSDictionary<NSString *, NSNumber *> *bits = @{ @"RPadTouch": @(SC_BTN_RPAD_TOUCH), @"LPadTouch": @(SC_BTN_LPAD_TOUCH), @"RPadClick": @(SC_BTN_RPAD_CLICK), @"LPadClick": @(SC_BTN_LPAD_CLICK),
        @"RStickTouch": @(SC_BTN_RSTICK_TOUCH), @"LStickTouch": @(SC_BTN_LSTICK_TOUCH), @"RGrip": @(SC_BTN_RGRIP_TOUCH), @"LGrip": @(SC_BTN_LGRIP_TOUCH), @"LB": @(SC_BTN_LB), @"RB": @(SC_BTN_RB),
        @"L4": @(SC_BTN_L4), @"L5": @(SC_BTN_L5), @"R4": @(SC_BTN_R4), @"R5": @(SC_BTN_R5), @"LStickClick": @(SC_BTN_L3), @"RStickClick": @(SC_BTN_R3), @"A": @(SC_BTN_A), @"B": @(SC_BTN_B), @"X": @(SC_BTN_X),
        @"Y": @(SC_BTN_Y), @"QAM": @(SC_BTN_QAM), @"View": @(SC_BTN_VIEW), @"Menu": @(SC_BTN_MENU), @"Steam": @(SC_BTN_STEAM),
        @"LTSoft": @0, @"RTSoft": @0, @"LTFull": @(SC_BTN_LT_FULL), @"RTFull": @(SC_BTN_RT_FULL),
        // 0.2.0
        @"rpadTouch": @(SC_BTN_RPAD_TOUCH), @"lgrip": @(SC_BTN_LGRIP_TOUCH), @"l3": @(SC_BTN_L3), @"r3": @(SC_BTN_R3), @"qam": @(SC_BTN_QAM), @"lt": @0, @"rt": @0 };
    for (int bit = 0; bit < SC_HOLD_INPUTS; bit++) check(bits[@(SCInputName(SCHoldInput(bit)))] != nil, @"%s is tried", SCInputName(SCHoldInput(bit)));
    for (NSString *name in bits) {
        for (int pass = 0; pass < 2; pass++) {
            NSDictionary *config = pass ? @{ @"gyroStick": @"hold", @"gyroStickButton": name } : @{ @"gyro": @"camera", @"gyroButtons": name };
            NSMutableDictionary *all = [@{ @"gyroAutoCalibrate": @"0", @"rightPad": @"singleButton" } mutableCopy];
            [all addEntriesFromDictionary:config];
            begin("gyro-buttons", all);
            check(!logHas(@"is not understood"), @"%@ is known (%@)", name, gLog);
            Sim held = simMake(SCReportStateA);
            held.rateDps = SCVec3Make(0, 0, 100);
            simRun(&held, 0.3, 250);
            SCCoreTakeGamepadFrame(&frame, &followUp);
            check(frame.rx == 0, @"without %@ the gyro moves nothing (%.3f)", name, frame.rx);
            held.buttons = bits[name].unsignedIntValue;
            if ([name.lowercaseString hasPrefix:@"lt"]) held.lt = 1;
            if ([name.lowercaseString hasPrefix:@"rt"]) held.rt = 1;
            simRun(&held, 0.3, 250);
            SCCoreTakeGamepadFrame(&frame, &followUp);
            check(frame.rx < -0.3, @"with %@ it moves the stick (%.3f)", name, frame.rx);
        }
    }
}

static SCGamepadFrame take(void) {
    SCGamepadFrame frame = { 0 }; BOOL followUp;
    SCCoreTakeGamepadFrame(&frame, &followUp);
    return frame;
}

// The gyro turning the camera by what the layout says about it.
static void testGyroCamera(void) {
    NSDictionary *always = @{ @"gyroAutoCalibrate": @"0", @"gyro": @"camera", @"gyroEnable": @"always", @"gyroSmoothing": @"0", @"gyroSpeedDeadZone": @"0" };
    SCGamepadFrame (^turned)(NSDictionary *, SCVec3) = ^(NSDictionary *more, SCVec3 rate) {
        NSMutableDictionary *config = [always mutableCopy];
        [config addEntriesFromDictionary:more];
        begin("gyro camera", config);
        Sim s = simMake(SCReportStateA);
        simRun(&s, 0.5, 250);
        take();
        s.rateDps = rate;
        simRun(&s, 0.1, 250);
        return take();
    };
    SCVec3 left = SCVec3Make(0, 0, 100), leftAndUp = SCVec3Make(60, 0, 80);
    SCGamepadFrame f = turned(@{}, left);
    check(near(f.rx, -0.5, 0.01) && f.ry == 0 && f.lx == 0 && f.ly == 0, @"half of the full speed to the left is half a deflection (%.3f %.3f)", f.rx, f.ry);
    f = turned(@{ @"gyroFullSpeed": @"100" }, left);
    check(near(f.rx, -1, 0.01), @"with another full speed all of it (%.3f)", f.rx);
    f = turned(@{ @"gyroCameraOutput": @"left" }, left);
    check(near(f.lx, -0.5, 0.01) && f.rx == 0, @"it can be the left stick (%.3f %.3f)", f.lx, f.rx);
    f = turned(@{ @"gyroInvertX": @"1" }, left);
    check(near(f.rx, 0.5, 0.01), @"and turn the other way (%.3f)", f.rx);
    f = turned(@{}, leftAndUp);
    check(near(f.rx, -0.4, 0.01) && near(f.ry, 0.3, 0.01), @"both ways at once (%.3f %.3f)", f.rx, f.ry);
    f = turned(@{ @"gyroAxis": @"horizontal" }, leftAndUp);
    check(near(f.rx, -0.4, 0.01) && f.ry == 0, @"left and right only (%.3f %.3f)", f.rx, f.ry);
    f = turned(@{ @"gyroAxis": @"vertical" }, leftAndUp);
    check(f.rx == 0 && near(f.ry, 0.3, 0.01), @"up and down only (%.3f %.3f)", f.rx, f.ry);
    f = turned(@{ @"gyroAxis": @"vertical", @"gyroSteer": @"roll" }, SCVec3Make(60, 80, 0));
    check(f.rx == 0 && near(f.ry, 0.3, 0.01), @"also when it is rolling that steers (%.3f %.3f)", f.rx, f.ry);
    f = turned(@{ @"gyroSteer": @"roll" }, SCVec3Make(0, 100, 0));
    check(near(f.rx, 0.5, 0.01), @"rolled to the right (%.3f)", f.rx);
    f = turned(@{ @"gyroCurve": @"custom", @"gyroCurveExponent": @"200" }, left);
    check(near(f.rx, -0.25, 0.01), @"with a curve (%.3f)", f.rx);
    f = turned(@{ @"gyroSpeedDeadZone": @"50" }, left);
    check(logHas(@"gyroSpeedDeadZone = '50' (the test) is not understood"), @"a dead zone of 50 degrees/second is too much");
    f = turned(@{ @"gyroSpeedDeadZone": @"20" }, SCVec3Make(0, 0, 19));
    check(f.rx == 0, @"slower than the dead zone is rest (%.3f)", f.rx);
    f = turned(@{ @"gyroMinOutput": @"16384" }, SCVec3Make(0, 0, 40));
    check(near(f.rx, -(0.5 + 0.5 * 0.2), 0.01), @"the least deflection is under the rest (%.3f)", f.rx);
}

// The gyro in its other uses, from the motion sensors' bytes to the game's controller.
static void testGyroTilt(void) {
    begin("tilt", @{ @"gyroAutoCalibrate": @"0", @"gyro": @"tilt", @"gyroEnable": @"always", @"gyroTiltDeadZone": @"0", @"gyroTiltAxis": @"both" });
    Sim s = simMake(SCReportStateA);
    simRun(&s, 1.0, 250);
    check(near(take().lx, 0, 0.001) && near(take().ly, 0, 0.001), @"held level it does nothing (%.3f %.3f)", take().lx, take().ly);
    // Turned like a steering wheel, the right side 20 degrees lower: the acceleration that
    // holds it up points up, which is to its left.
    double angle = 20 * M_PI / 180;
    s.accelG = SCVec3Make(-sin(angle), 0, cos(angle));
    simRun(&s, 4.0, 250);
    SCGamepadFrame f = take();
    check(near(f.lx, 0.5, 0.03) && near(f.ly, 0, 0.03) && f.rx == 0, @"20 of 40 degrees to the right are half a deflection of the left stick (%.3f %.3f)", f.lx, f.ly);
    // The far edge 20 degrees lower: pushed away.
    s.accelG = SCVec3Make(0, -sin(angle), cos(angle));
    simRun(&s, 4.0, 250);
    f = take();
    check(near(f.lx, 0, 0.03) && near(f.ly, 0.5, 0.03), @"tilted away it goes up (%.3f %.3f)", f.lx, f.ly);
    // By turning it, which is what the gyro sees at once.
    s.accelG = SCVec3Make(0, 0, 1);
    simRun(&s, 4.0, 250);
    s.rateDps = SCVec3Make(0, 100, 0);
    for (int i = 0; i < 50; i++) {
        double now = (i + 1) * 0.4 * M_PI / 180;
        s.accelG = SCVec3Make(-sin(now), 0, cos(now));
        simStep(&s, 0.004);
    }
    f = take();
    check(near(f.lx, 0.5, 0.03), @"rolled by 20 degrees in 0.2 s it is there right away (%.3f)", f.lx);

    // The sensors stop: nobody knows how it is held.
    s.rateDps = SCVec3Make(0, 0, 0);
    s.imuOn = NO;
    s.frozenTimestamp = (uint32_t)s.clockMicros;
    simRun(&s, 1.0, 250);
    check(take().lx == 0, @"without the motion sensors the stick is in the middle (%.3f)", take().lx);
    s.imuOn = YES;
    simRun(&s, 0.5, 250);
    check(near(take().lx, 0.5, 0.05), @"and back once they are (%.3f)", take().lx);
    SCCoreNoteSilence(gNow + 0.6);
    check(take().lx == 0, @"the same when reports stop altogether (%.3f)", take().lx);

    begin("gyro swipes", @{ @"gyroAutoCalibrate": @"0", @"gyro": @"swipe", @"gyroEnable": @"always", @"mapGyroLeft": @"x", @"mapGyroUp": @"y" });
    s = simMake(SCReportStateA);
    simRun(&s, 0.5, 250);
    s.rateDps = SCVec3Make(0, 0, 400);
    simRun(&s, 0.08, 250);
    s.rateDps = SCVec3Make(0, 0, 0);
    uint32_t seen = 0;
    for (int i = 0; i < 10; i++) { simRun(&s, 0.02, 250); seen |= take().buttons; }
    check(seen == SC_BTN_X, @"a jerk to the left taps X (0x%x)", seen);
    simRun(&s, 0.3, 250);
    s.rateDps = SCVec3Make(400, 0, 0);
    simRun(&s, 0.08, 250);
    s.rateDps = SCVec3Make(0, 0, 0);
    seen = 0;
    for (int i = 0; i < 10; i++) { simRun(&s, 0.02, 250); seen |= take().buttons; }
    check(seen == SC_BTN_Y, @"and one upwards Y (0x%x)", seen);
}

// Action sets and layers, from the settings to the game's controller.
static void testSets(void) {
    begin("sets", @{ @"gyroAutoCalibrate": @"0", @"set2": @"Driving", @"mapView": @"set2", @"set2.mapView": @"set1", @"set2.mapA": @"rt", @"set2.gyro": @"camera",
                     @"set2.gyroEnable": @"always", @"set2_layer1_mapA": @"b", @"set2.mapL4": @"holdLayer1", @"set2.layer1.gyroCameraOutput": @"left" });
    check(!logHas(@"WARNING"), @"all of it is understood (%@)", gLog);
    check(logHas(@"set2 = Driving; ") && logHas(@"set2.layer1.mapA = b"), @"and in the log");
    Sim s = simMake(SCReportStateA);
    simRun(&s, 0.5, 250);
    uint8_t layers = 9;
    check(SCCoreCurrentSet(&layers) == 0 && layers == 0 && gSets.count == 0, @"it begins with the first set, and nobody makes a fuss about it");
    s.buttons = SC_BTN_A;
    s.rateDps = SCVec3Make(0, 0, 100);
    simRun(&s, 0.2, 250);
    SCGamepadFrame f = take();
    check(f.buttons == SC_BTN_A && f.rt == 0 && f.rx == 0, @"where A is A and the gyro moves nothing (0x%x %.3f)", f.buttons, f.rx);
    s.buttons = SC_BTN_VIEW;
    simRun(&s, 0.1, 250);
    check([gSets isEqualToArray:@[@1]] && SCCoreCurrentSet(NULL) == 1, @"View changes to the second set, which is said once (%@)", gSets);
    s.buttons = SC_BTN_A;
    simRun(&s, 0.4, 250);
    f = take();
    check((f.buttons & SC_BTN_A) == 0 && f.rt == 1, @"in which A is RT (0x%x %.1f)", f.buttons, f.rt);
    check(f.rx < -0.3 && f.lx == 0, @"and the gyro turns the camera (%.3f)", f.rx);
    s.buttons = 0;
    simRun(&s, 0.1, 250);
    s.buttons = SC_BTN_L4;
    simRun(&s, 0.4, 250);
    s.buttons = SC_BTN_L4 | SC_BTN_A;
    simRun(&s, 0.1, 250);
    f = take();
    check(f.buttons == SC_BTN_B && f.rt == 0 && f.lx < -0.3 && f.rx == 0, @"with L4 held the layer is on: A is B, the gyro is on the left stick (0x%x %.3f %.3f)", f.buttons, f.lx, f.rx);
    check(SCCoreCurrentSet(&layers) == 1 && layers == 1 && gSets.count == 1, @"and layers are not announced");
    s.buttons = 0;
    simRun(&s, 0.1, 250);
    check(SCCoreCurrentSet(&layers) == 1 && layers == 0, @"until L4 is let go");
    s.buttons = SC_BTN_VIEW;
    simRun(&s, 0.1, 250);
    check([gSets isEqualToArray:(@[@1, @0])], @"and back to the first (%@)", gSets);
    simRun(&s, 0.4, 250);
    take();
    check(take().rx == 0, @"which leaves nothing of the gyro on the stick (%.3f)", take().rx);

    // A set that goes away while it is in use.
    s.buttons = 0;
    simRun(&s, 0.1, 250);
    s.buttons = SC_BTN_VIEW;
    simRun(&s, 0.1, 250);
    [gConfig removeAllObjects];
    gConfig[@"mapView"] = @"set2";
    [gLog removeAllObjects];
    SCCoreReloadSettings(NO);
    check(logHas(@"mapView = 'set2' (all settings together) is not understood"), @"a command that leads nowhere is mentioned (%@)", gLog);
    simRun(&s, 0.1, 250);
    check(SCCoreCurrentSet(NULL) == 0 && [gSets.lastObject isEqual:@0], @"with its set gone it is the first one again (%@)", gSets);
    SCCoreSetLinkReady(NO);
    SCCoreSetLinkReady(YES);
    NSUInteger said = gSets.count;
    simRun(&s, 0.1, 250);
    check(gSets.count == said, @"a new link says nothing about sets");

    // The same sets with something changed go on where they are; others begin with the first.
    for (int others = 0; others < 2; others++) {
        begin("other sets", @{ @"mapView": @"set2", @"set2.mapA": @"b", @"set2.layer1.mapA": @"x", @"set2.mapB": @"addLayer1" });
        s = simMake(SCReportStateA);
        for (NSNumber *button in @[@(SC_BTN_VIEW), @(SC_BTN_B)]) {
            s.buttons = button.unsignedIntValue;
            simRun(&s, 0.1, 250);
            s.buttons = 0;
            simRun(&s, 0.1, 250);
        }
        check(SCCoreCurrentSet(&layers) == 1 && layers == 1, @"the second set with its layer");
        gConfig[@"set2.layer1.mapA"] = @"y";
        SCCoreReloadSettings(others);
        simRun(&s, 0.1, 250);
        check(SCCoreCurrentSet(&layers) == !others && layers == !others, @"in set %d with layers %d after a change of %@", SCCoreCurrentSet(NULL), layers, others ? @"everything" : @"a key");
        take();
        s.buttons = SC_BTN_A;
        simRun(&s, 0.1, 250);
        check(take().buttons == (uint32_t)(others ? SC_BTN_A : SC_BTN_Y), @"A does what it does there (0x%x)", take().buttons);
    }
}

// The test button of the flick stick's page.
static void testTurnCamera(void) {
    begin("turn", @{ @"rightPad": @"flickStick", @"rightPadTurnSpeed": @"180", @"rightPadMinOutput": @"0" });
    Sim s = simMake(SCReportStateA);
    simRun(&s, 1.0, 250);               // until the pace of the reports is known
    check(take().rx == 0, @"nothing at first");
    check(SCCoreTurnCamera(SCSourceRightPad, 90) && !SCCoreTurnCamera(SCSourceRightStick, 90), @"only the flick stick turns it");
    double turnedBy = 0;
    for (int i = 0; i < 250; i++) { simStep(&s, 0.004); turnedBy += take().rx * 180 * 0.004; }
    check(near(turnedBy, 90, 4) && take().rx == 0, @"a game that turns at 180 degrees/second has turned by 90 degrees (%.1f)", turnedBy);

    SCCoreSetLinkReady(NO);
    check(!SCCoreTurnCamera(SCSourceRightPad, 360), @"nothing turns without a controller");
    SCCoreSetLinkReady(YES);
    double most = 0;
    for (int i = 0; i < 250; i++) { simStep(&s, 0.004); most = fmax(most, fabs(take().rx)); }
    check(most == 0, @"and it is not kept for the next one (%.3f)", most);
}

// Time passing without a report, as the transport tells it: every 50 ms.
static void quiet(double seconds) {
    for (int i = 0; i < (int)llround(seconds / 0.05); i++) { gNow += 0.05; SCCoreNoteSilence(gNow); }
}

// The right trackpad, by default, moves the right stick like a mouse: while the thumb
// slides, and on a flick for a little longer.
static void testRightPadDefault(void) {
    begin("right pad", @{});
    Sim s = simMake(SCReportStateA);
    simRun(&s, 0.5, 250);
    SCGamepadFrame f = take();
    check(f.rx == 0 && f.ry == 0, @"nothing on the right stick before a touch");
    s.buttons = SC_BTN_RPAD_TOUCH;
    s.rpad[0] = 0.4; s.rpad[1] = -0.3;
    simRun(&s, 0.1, 250);
    f = take();
    check(f.rx == 0 && f.ry == 0, @"a thumb landing anywhere does not move the stick (got %.3f %.3f)", f.rx, f.ry);
    for (int i = 0; i < 25; i++) { s.rpad[0] -= 0.008; simStep(&s, 0.004); }       // 2 half-widths per second
    f = take();
    check(f.rx < -0.2 && fabs(f.ry) < 0.1, @"sliding left pushes the right stick left (got %.3f %.3f)", f.rx, f.ry);
    check(f.lx == 0 && f.ly == 0 && f.dpadX == 0, @"and nothing else");
    simRun(&s, 0.3, 250);
    f = take();
    check(f.rx == 0 && f.ry == 0, @"a thumb at rest lets go of the stick, wherever it is (got %.3f %.3f)", f.rx, f.ry);
    s.buttons |= SC_BTN_RPAD_CLICK;
    simRun(&s, 0.05, 250);
    check(take().buttons == SC_BTN_R3, @"pressing the pad clicks the right stick (buttons 0x%x)", take().buttons);
}

// Version 0.1.0's floating stick, still to be had: centred where the thumb lands.
static void testRightPadSwipe(void) {
    begin("right pad swipe", @{ @"rightPad": @"rightSwipe", @"padSwipeRadius": @"0.35" });
    Sim s = simMake(SCReportStateA);
    simRun(&s, 0.2, 250);
    SCGamepadFrame f = take();
    check(f.rx == 0 && f.ry == 0, @"nothing on the right stick before a touch");

    s.buttons = SC_BTN_RPAD_TOUCH;
    s.rpad[0] = 0.4; s.rpad[1] = -0.3;           // lands off-centre: still no deflection
    simRun(&s, 0.05, 250);
    f = take();
    check(f.rx == 0 && f.ry == 0, @"a thumb landing anywhere on the pad does not move the stick (got %.3f %.3f)", f.rx, f.ry);

    s.rpad[0] = 0.6;                              // 0.2 to the right of where it landed
    simRun(&s, 0.05, 250);
    f = take();
    double expected = (0.2 - 0.035) / (0.28 - 0.035);
    check(near(f.rx, expected, 0.01) && near(f.ry, 0, 0.01), @"sliding right by 0.2 deflects the stick by %.3f (got %.3f %.3f)", expected, f.rx, f.ry);
    check(f.lx == 0 && f.ly == 0 && f.dpadX == 0, @"and nothing else");

    s.buttons = 0;
    simRun(&s, 0.05, 250);
    f = take();
    check(f.rx == 0 && f.ry == 0, @"lifting the thumb centres the stick (got %.3f %.3f)", f.rx, f.ry);

    // The real stick still works beside it.
    s.rx = 8000;
    simRun(&s, 0.05, 250);
    f = take();
    check(f.rx > 0.1, @"the real right stick works alongside (got %.3f)", f.rx);
    s.buttons = SC_BTN_RPAD_TOUCH; s.rpad[0] = 0.02; s.rpad[1] = 0;
    simRun(&s, 0.02, 250);
    s.rpad[1] = 0.3;
    simRun(&s, 0.05, 250);
    f = take();
    check(f.rx > 0.1 && f.ry > 0.9, @"stick on x and pad on y at once (got %.3f %.3f)", f.rx, f.ry);

    // Reports stop: the pad stick lets go, and the next touch after them is a new landing.
    s.rx = 0;
    simRun(&s, 0.05, 250);
    quiet(0.3);
    f = take();
    check(f.ry > 0.9, @"a third of a second without a report changes nothing (got %.3f)", f.ry);
    quiet(0.3);
    f = take();
    check(f.ry == 0, @"a stall lets go of the pad stick (got %.3f)", f.ry);
    gNow += 1.0;
    s.rpad[0] = -0.6; s.rpad[1] = -0.2;
    simRun(&s, 0.05, 250);
    f = take();
    check(f.rx == 0 && f.ry == 0, @"and the thumb seen after it lands anew instead of lurching (got %.3f %.3f)", f.rx, f.ry);
}

// The left trackpad, by default, is a d-pad.
static void testLeftPadDpad(void) {
    begin("left pad dpad", @{});
    Sim s = simMake(SCReportStateA);
    simRun(&s, 0.2, 250);
    s.buttons = SC_BTN_LPAD_TOUCH; s.lpad[0] = 0.1; s.lpad[1] = -0.1;
    simRun(&s, 0.05, 250);
    SCGamepadFrame f = take();
    check(f.dpadX == 0 && f.dpadY == 0, @"a thumb resting near the centre presses nothing");
    s.lpad[0] = 0.6; s.lpad[1] = 0.5;
    simRun(&s, 0.05, 250);
    f = take();
    check(f.dpadX == 1 && f.dpadY == 1 && (f.buttons & SC_BTN_DPAD_RIGHT) && (f.buttons & SC_BTN_DPAD_UP),
          @"up and to the right presses the diagonal (got %.0f %.0f)", f.dpadX, f.dpadY);
    s.buttons = 0;
    simRun(&s, 0.05, 250);
    f = take();
    check(f.dpadX == 0 && f.dpadY == 0, @"lifting releases it");
    // A flick shorter than one poll is still seen.
    s.buttons = SC_BTN_LPAD_TOUCH; s.lpad[0] = 0; s.lpad[1] = -0.8;
    simStep(&s, 0.004);
    s.buttons = 0;
    simStep(&s, 0.004);
    f = take();
    check(f.dpadY == -1, @"a one-report flick down is shown once (got %.0f)", f.dpadY);
    f = take();
    check(f.dpadY == 0, @"and released on the next take");
}

static void testExtraButtons(void) {
    begin("extra buttons default", @{});
    Sim s = simMake(SCReportStateA);
    s.buttons = SC_BTN_L4 | SC_BTN_L5 | SC_BTN_R4 | SC_BTN_R5 | SC_BTN_LGRIP_TOUCH | SC_BTN_RGRIP_TOUCH;
    simRun(&s, 0.05, 250);
    SCGamepadFrame f = take();
    check(f.buttons == (SC_BTN_L4 | SC_BTN_L5 | SC_BTN_R4 | SC_BTN_R5),
          @"by default the four back buttons are their own paddle elements, and holding the grips presses nothing (0x%x)", f.buttons);
    check(logHas(@"(nothing changed)"), @"the log says that the layout is the default one");

    begin("extra buttons mapped", @{ @"mapL4": @"a", @"mapL5": @"none", @"mapR4": @"LB + RB", @"mapR5": @"up",
                                     @"mapLPadClick": @"l3", @"mapRPadClick": @"rt" });
    check(logHas(@"mapL4 = a") && logHas(@"mapR4 = lb+rb") && logHas(@"mapL5 = none"), @"the log lists what was chosen");
    s = simMake(SCReportStateA);
    s.buttons = SC_BTN_L4;
    simRun(&s, 0.05, 250);
    f = take();
    check(f.buttons == SC_BTN_A, @"L4 = a presses A and not the paddle (buttons 0x%x)", f.buttons);
    s.buttons = SC_BTN_L5 | SC_BTN_R4 | SC_BTN_R5;
    simRun(&s, 0.05, 250);
    take();
    f = take();
    check(f.buttons == (SC_BTN_LB | SC_BTN_RB | SC_BTN_DPAD_UP) && f.dpadY == 1,
          @"L5 = none, R4 = lb+rb, R5 = up (buttons 0x%x, dpadY %.0f)", f.buttons, f.dpadY);
    s.buttons = SC_BTN_RPAD_CLICK | SC_BTN_LPAD_CLICK;
    simRun(&s, 0.05, 250);
    take();
    f = take();
    check((f.buttons & SC_BTN_L3) && f.rt == 1.0f, @"pad clicks can press L3 and pull RT fully (rt %.2f)", f.rt);
    // A quick press of a remapped back button is still seen once.
    s.buttons = SC_BTN_L4;
    simStep(&s, 0.004);
    s.buttons = 0;
    simStep(&s, 0.004);
    f = take();
    check(f.buttons == SC_BTN_A, @"a one-report press of L4 shows A once (0x%x)", f.buttons);

    begin("extra buttons bad", @{ @"mapL4": @"jump", @"leftPad": @"mouse", @"stickDeadZone": @"3" });
    s = simMake(SCReportStateA);
    s.buttons = SC_BTN_L4;
    simRun(&s, 0.05, 250);
    f = take();
    check(logHas(@"mapL4 = 'jump' (the test) is not understood") && f.buttons == SC_BTN_L4, @"an unknown target leaves the default, and the log says so");
    check(logHas(@"leftPad = 'mouse' (the test) is not understood"), @"as does an unknown behavior");
    check(logHas(@"stickDeadZone = 3 is outside 0..0.9; using 0.08"), @"and a number out of its range");
    NSUInteger lines = gLog.count;
    SCCoreReloadSettings(NO);
    check(gLog.count == lines, @"reading the settings again does not repeat the complaints");

    // As far as the example says, and not further.
    NSDictionary<NSString *, NSArray<NSString *> *> *limits = @{ @"stickDeadZone": @[@"0", @"0.9", @"-0.01", @"0.91"], @"padHapticStrength": @[@"0.1", @"3", @"0.09", @"3.1"],
                                                                 @"padTickDistance": @[@"0.02", @"1", @"0.01", @"1.1"] };
    for (NSString *key in limits) {
        for (NSUInteger i = 0; i < 4; i++) {
            begin("limits", @{ key: limits[key][i] });
            check(logHas([key stringByAppendingString:@" = "]) == (i >= 2) && logHas(@"is outside") == (i >= 2), @"%@ = %@ is %@ (%@)", key, limits[key][i], i < 2 ? @"taken" : @"refused", gLog);
        }
    }

    begin("names in Chinese", @{ @"mapL4": @"press(name=换弹): a", @"mapR4": @"跳" });
    check(logHas(@"differ from the defaults: mapL4 = press(name=换弹): a"), @"the name of a command is in the log as it was given");
    check(logHas(@"mapR4 = '跳' (the test) is not understood and was left out: \"跳\" is not a button"), @"and so is what was not understood");
}

// Commands that depend on time go on although nothing is reported, and what repeats is
// marked as such.
static void testCommandsOverTime(void) {
    begin("long press in silence", @{ @"mapB": @"press(interruptable): b | long(time=300): x" });
    Sim s = simMake(SCReportStateA);
    s.imuOn = NO;                       // a controller that only reports changes
    simRun(&s, 0.1, 125);
    s.buttons = SC_BTN_B;
    simStep(&s, 0.008);
    check(take().buttons == 0, @"nothing yet: it may become a long press");
    int before = gFramesAvailable;
    quiet(0.25);
    check(take().buttons == 0 && gFramesAvailable == before, @"after a quarter of a second neither, and nobody is bothered about it");
    quiet(0.1);
    check(take().buttons == SC_BTN_X, @"X is pressed once the time is up, without a report (0x%x)", take().buttons);
    check(gFramesAvailable > before, @"and the game's controller is told");
    quiet(1.0);
    check(take().buttons == SC_BTN_X, @"and stays pressed however long the silence lasts");
    s.buttons = 0;
    simStep(&s, 0.008);
    take();
    check(take().buttons == 0, @"until the button is let go");

    begin("repeating", @{ @"mapB": @"press(repeat, interval=80): b" });
    s = simMake(SCReportStateA);
    simRun(&s, 0.1, 250);
    s.buttons = SC_BTN_B;
    int on = 0, off = 0, marked = 0;
    for (int i = 0; i < 200; i++) {
        simStep(&s, 0.004);
        SCGamepadFrame f = take();
        if (f.buttons & SC_BTN_B) on++; else off++;
        if (f.repeated & SC_BTN_B) marked++;
    }
    check(abs(on - off) < 15 && marked == 200, @"half of the time pressed, half not, and marked all along (%d on, %d off, %d marked)", on, off, marked);
    // Taken rarely: the pause is not covered by a press before it.
    int pauses = 0;
    for (int i = 0; i < 40; i++) { simRun(&s, 0.028, 250); if (!(take().buttons & SC_BTN_B)) pauses++; }
    check(pauses >= 15 && pauses <= 25, @"a game that looks rarely sees the pauses as well (%d of 40)", pauses);
}

// Settings changed while the controller is in use.
static void testReload(void) {
    begin("reload", @{ @"mapL4": @"a" });
    Sim s = simMake(SCReportStateA);
    simRun(&s, 0.2, 250);
    s.buttons = SC_BTN_L4 | SC_BTN_X;
    simRun(&s, 0.05, 250);
    check(take().buttons == (SC_BTN_A | SC_BTN_X), @"L4 presses A at first");
    gConfig[@"mapL4"] = @"b";
    gConfig[@"mapR4"] = @"y";
    SCCoreReloadSettings(NO);
    simRun(&s, 0.05, 250);
    take();
    check(take().buttons == SC_BTN_X, @"with a new command A is let go, B waits for the next press, X does not notice (0x%x)", take().buttons);
    s.buttons = SC_BTN_X;
    simRun(&s, 0.05, 250);
    s.buttons = SC_BTN_L4 | SC_BTN_R4;
    simRun(&s, 0.05, 250);
    take();
    check(take().buttons == (SC_BTN_B | SC_BTN_Y), @"then L4 presses B and R4 presses Y (0x%x)", take().buttons);
    SCProfile *profile = SCCoreCopyProfile();
    SCCommandList list;
    SCLayoutGetCommands(&profile->sets[0]->layout, SCInputL4, &list);
    check(profile->setCount == 1 && list.count == 1 && list.commands[0].targets[0] == SCTargetB, @"what is in effect can be read");
    SCProfileFree(profile);

    // The same for what is not part of the layout.
    s.buttons = 0; s.lx = 6000;
    simRun(&s, 0.05, 250);
    check(take().lx > 0.05, @"a small deflection is seen (%.3f)", take().lx);
    gConfig[@"stickDeadZone"] = @"0.3";
    gConfig[@"padHaptics"] = @"0";
    SCCoreReloadSettings(NO);
    simRun(&s, 0.05, 250);
    check(take().lx == 0, @"and is within the dead zone once that is wider (%.3f)", take().lx);
    s.buttons = SC_BTN_RPAD_TOUCH | SC_BTN_RPAD_CLICK;
    simRun(&s, 0.05, 250);
    check(gPulses.count == 0, @"haptic pulses can be switched off (%@)", gPulses);
    gConfig[@"gyroStick"] = @"always";
    SCCoreReloadSettings(NO);
    s.buttons = 0; s.lx = 0; s.rateDps = SCVec3Make(0, 0, 100);
    simRun(&s, 0.3, 250);
    check(take().rx < -0.3, @"and the gyro can be put on the stick (%.3f)", take().rx);
    [gLog removeAllObjects];
    SCCoreLogSettings();
    check(logHas(@"mapR4 = y") && logHas(@"gyro = camera; gyroEnable = always") && logHas(@"stick dead zone 0.30"), @"the log lists what is in effect when asked (%@)", gLog);
}

static void testOverlayButton(void) {
    begin("floating menu", @{});
    Sim s = simMake(SCReportStateA);
    simRun(&s, 0.1, 250);
    s.buttons = SC_BTN_QAM;
    simRun(&s, 0.3, 250);
    check(gOverlayRequests == 1 && take().buttons == 0, @"the \"...\" button asks for the menu once, and the game sees nothing (%d, 0x%x)", gOverlayRequests, take().buttons);
    s.buttons = 0;
    simRun(&s, 0.1, 250);
    SCCoreSetLinkReady(NO);
    SCCoreSetLinkReady(YES);
    simRun(&s, 0.1, 250);
    check(gOverlayRequests == 1, @"a new link is no request");
    s.buttons = SC_BTN_QAM;
    simRun(&s, 0.1, 250);
    check(gOverlayRequests == 2, @"but the next press is");

    begin("Quick Access element", @{ @"qamButton": @"home" });
    s = simMake(SCReportStateA);
    s.buttons = SC_BTN_QAM;
    simRun(&s, 0.1, 250);
    check(gOverlayRequests == 0 && take().buttons == SC_BTN_QAM, @"with qamButton the button is the game's, as in version 0.1.0 (0x%x)", take().buttons);
}

static void battery(uint8_t state, uint8_t percent, uint16_t millivolts) {
    uint8_t bytes[SC_BATTERY_LEN] = { state, percent, (uint8_t)millivolts, (uint8_t)(millivolts >> 8) };
    SCCoreHandleNotification(SCReportBattery, bytes, sizeof(bytes), gNow);
}

static void testBattery(void) {
    begin("battery", @{});
    SCCoreBattery b;
    check(!SCCoreCopyBattery(&b), @"nothing is known before the controller has said anything");
    battery(1, 82, 3950);
    check(SCCoreCopyBattery(&b) && b.percent == 82 && b.state == SCCoreBatteryDischarging && b.hostTime == gNow, @"82 %%, in use");
    check(logHas(@"battery 82%, in use"), @"and in the log");
    battery(2, 83, 4100);
    check(SCCoreCopyBattery(&b) && b.state == SCCoreBatteryCharging, @"charging");
    battery(4, 100, 4200);
    check(SCCoreCopyBattery(&b) && b.state == SCCoreBatteryFull && b.percent == 100, @"full");
    battery(3, 60, 4000);
    check(SCCoreCopyBattery(&b) && b.state == SCCoreBatteryUnknown && b.percent == 60, @"any other state is unknown, not a guess");
    battery(1, 250, 4000);
    check(SCCoreCopyBattery(&b) && b.percent == 100, @"a percentage beyond 100 is 100");
    check(gFramesAvailable == 0, @"none of that is a frame");
    battery(1, 82, 3950);
    NSUInteger lines = gLog.count;
    battery(1, 81, 3940); battery(1, 80, 3930);
    check(gLog.count == lines, @"the log is not filled with every percent");
    uint8_t shortReport[5] = { 1, 50 };
    SCCoreHandleNotification(SCReportBattery, shortReport, sizeof(shortReport), gNow);
    check(SCCoreCopyBattery(&b) && b.percent == 80, @"a report of another length is not read");
    SCCoreSetLinkReady(NO);
    check(!SCCoreCopyBattery(&b), @"and nothing is known once the link is gone");
}

// The trackpads' own haptics, which the firmware only gives in lizard mode.
static void testPadHaptics(void) {
    begin("pad haptics", @{});
    Sim s = simMake(SCReportStateA);
    simRun(&s, 0.5, 250);
    // Right pad: ticks while sliding, a click when pressed.
    s.buttons = SC_BTN_RPAD_TOUCH; s.rpad[0] = -0.5; s.rpad[1] = 0.1;
    simRun(&s, 0.02, 250);
    check(gPulses.count == 0, @"a landing thumb is not ticked (%@)", gPulses);
    for (int i = 0; i < 50; i++) { s.rpad[0] += 0.02; simStep(&s, 0.004); }   // 1.0 of travel
    NSUInteger ticks = [gPulses filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF == 'R 150'"]].count;
    check(ticks >= 9 && ticks <= 11, @"sliding 1.0 across the right pad gives about ten ticks of 150 us (%lu: %@)", (unsigned long)ticks, gPulses);
    simRun(&s, 0.1, 250);
    [gPulses removeAllObjects];
    s.buttons |= SC_BTN_RPAD_CLICK;
    simRun(&s, 0.05, 250);
    s.buttons &= ~SC_BTN_RPAD_CLICK;
    simRun(&s, 0.05, 250);
    check([gPulses isEqualToArray:@[@"R 450", @"R 250"]], @"a click is felt going down and coming up (%@)", gPulses);
    // Left pad (a d-pad by default): a tick for each new direction.
    [gPulses removeAllObjects];
    s.buttons = SC_BTN_LPAD_TOUCH; s.lpad[0] = 0.1; s.lpad[1] = 0.0;
    simRun(&s, 0.02, 250);
    s.lpad[0] = 0.7; simRun(&s, 0.02, 250);
    s.lpad[0] = 0.8; simRun(&s, 0.02, 250);
    s.lpad[1] = 0.6; simRun(&s, 0.02, 250);
    s.buttons = 0; simRun(&s, 0.02, 250);
    check([gPulses isEqualToArray:@[@"L 150", @"L 150", @"L 150"]],
          @"the left d-pad ticks on right, on up-right and on letting go, and not in between (%@)", gPulses);

    begin("pad haptics off", @{ @"padHaptics": @"0" });
    s = simMake(SCReportStateA);
    s.buttons = SC_BTN_RPAD_TOUCH | SC_BTN_RPAD_CLICK; s.rpad[0] = -0.5;
    simRun(&s, 0.05, 250);
    for (int i = 0; i < 50; i++) { s.rpad[0] += 0.02; simStep(&s, 0.004); }
    check(gPulses.count == 0, @"padHaptics = 0 sends nothing (%@)", gPulses);

    begin("pad haptics strong", @{ @"padHapticStrength": @"2" });
    s = simMake(SCReportStateA);
    s.buttons = SC_BTN_LPAD_TOUCH | SC_BTN_LPAD_CLICK;
    simRun(&s, 0.05, 250);
    check([gPulses containsObject:@"L 900"], @"padHapticStrength = 2 doubles the pulse (%@)", gPulses);

    begin("button haptics", @{ @"mapA": @"press(haptics=high): a", @"mapDpadLeft": @"press(haptics=low): left" });
    s = simMake(SCReportStateA);
    simRun(&s, 0.05, 250);
    s.buttons = SC_BTN_A;
    simRun(&s, 0.05, 250);
    check([gPulses isEqualToArray:@[@"R 600"]], @"a button can have a pulse too, on its half of the controller (%@)", gPulses);
}

// An accelerometer whose scale is off: nothing reads 1 G.
static void testAccelScaleHint(void) {
    begin("accel-scale", @{ @"gyroAutoCalibrate": @"1" });
    Sim s = simMake(SCReportStateA);
    s.accelG = SCVec3Make(0, 0, 0.5);       // what a 4 G range would look like
    simRun(&s, 3.0, 250);
    check(logHas(@"set accelScale = 2.000"), @"the log says which accelScale to set");
    SCMotionSample m = motion();
    check(near(m.gcGravity.y, -1, 0.05), @"gravity is still found from the direction (got %.2f %.2f %.2f)", m.gcGravity.x, m.gcGravity.y, m.gcGravity.z);
    double pitched = turnAndMeasure(&s, 0, 45, 1.0, 250, NO);
    check(pitched > 30, @"and the orientation follows the gyro (moved %.1f degrees)", pitched);
}

static void testBiasLogging(void) {
    begin("bias", @{});
    Sim s = simMake(SCReportStateA);
    s.rateDps = SCVec3Make(0.6, -0.4, 0.3);
    simRun(&s, 2.0, 250);
    check(logHas(@"gyro zero offset learned"), @"a small steady reading at rest is learned as the zero offset");
    check(SCVec3Length(motion().rawGyroDps) < 0.1, @"and removed (%.2f deg/s left)", SCVec3Length(motion().rawGyroDps));

    // A slow, steady pan of 8 deg/s must not be learned.
    s.rateDps = SCVec3Make(0.6, -0.4, 8.3);
    simRun(&s, 4.0, 250);
    check(near(motion().rawGyroDps.z, 8.0, 0.3), @"a steady 8 deg/s turn is still reported after 4 s (got %.2f)", motion().rawGyroDps.z);
    check(logHas(@"too much to be a zero offset"), @"and the rejected window is mentioned in the log");

    // A 2 deg/s pan is within what an offset could be: one window is not enough to believe it.
    begin("bias-slow", @{});
    Sim t = simMake(SCReportStateA);
    simRun(&t, 2.0, 250);
    t.rateDps = SCVec3Make(0, 0, 2.0);
    simRun(&t, 2.0, 250);
    check(near(motion().rawGyroDps.z, 2.0, 0.2), @"a 2 deg/s turn lasting one window is not taken for drift (got %.2f)", motion().rawGyroDps.z);
    simRun(&t, 2.0, 250);
    check(logHas(@"gyro zero offset changed"), @"a change that persists for two windows is adopted, and logged");
}

static void testDpadTap(void) {
    begin("latched", @{});
    Sim s = simMake(SCReportStateA);
    simRun(&s, 0.1, 250);
    SCGamepadFrame frame; BOOL followUp = NO;
    SCCoreTakeGamepadFrame(&frame, &followUp);
    s.buttons = SC_BTN_DPAD_UP | SC_BTN_RT_FULL;
    simStep(&s, 0.004);
    s.buttons = 0;
    simStep(&s, 0.004);
    SCCoreTakeGamepadFrame(&frame, &followUp);
    check(frame.dpadY == 1.0f && frame.rt == 1.0f && followUp, @"a one-report d-pad and full-trigger tap is shown once (dpadY %.0f rt %.2f followUp %d)",
          frame.dpadY, frame.rt, followUp);
    SCCoreTakeGamepadFrame(&frame, &followUp);
    check(frame.dpadY == 0.0f && frame.rt == 0.0f && !followUp, @"and released on the next take");
}

int main(void) {
    @autoreleasepool {
        gNow = 1000.0;
        gLog = [NSMutableArray array];
        gEvents = [NSMutableArray array];
        gLogEveryLast = [NSMutableDictionary dictionary];
        gConfig = [NSMutableDictionary dictionary];
        SCCoreInit();

        testImuSwitchOn("switch-on, zero block, layout A", SCReportStateA, 0, 250);
        testImuSwitchOn("switch-on, stale timestamp, layout A", SCReportStateA, 599000000u, 250);
        testImuSwitchOn("switch-on, zero block, layout B", SCReportStateB, 0, 250);
        testImuSwitchOn("switch-on, slow reports", SCReportStateA, 0, 66);
        testOtherUnit();
        testNotAClock();
        testBursts();
        testBurstsBeforeVerdict();
        testGravityWhileYawing();
        testGravityWithOtherMaps();
        testShortFreezes();
        testHoldUps();
        testTwoHoldUps();
        testSlowDrain();
        testReportsOutpaceImu();
        testLossyLink();
        testSparseDeliveries();
        testImuStops();
        testSilence();
        testLayoutChange();
        testWorldSteer();
        testGyroStickOffByDefault();
        testGyroCamera();
        testGyroTilt();
        testSets();
        testTurnCamera();
        testRightPadDefault();
        testRightPadSwipe();
        testLeftPadDpad();
        testExtraButtons();
        testCommandsOverTime();
        testReload();
        testOverlayButton();
        testBattery();
        testPadHaptics();
        testAccelScaleHint();
        testBiasLogging();
        testDpadTap();

        printf("%d checks, %d failed\n", gChecks, gFailed);
        return gFailed ? 1 : 0;
    }
}
