// Unit tests for the platform-independent parts: wire format and numerics.
// Built and run on the Mac by `make test`.
//
// Report bytes are written out by hand from the offsets in docs/spec/00-consolidated.md
// rather than produced with SCEncodeState, so a mistake shared by the encoder and the
// parser cannot hide.

#include <math.h>
#include <stdio.h>
#include <string.h>

#include "SCMath.h"
#include "SCProtocol.h"

static int gChecks, gFailures;

#define CHECK(cond) do { \
    gChecks++; \
    if (!(cond)) { gFailures++; printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond); } \
} while (0)

#define CHECK_NEAR(a, b, tol) do { \
    gChecks++; \
    double _a = (a), _b = (b); \
    if (fabs(_a - _b) > (tol)) { gFailures++; printf("FAIL %s:%d  %s = %g, expected %g\n", __FILE__, __LINE__, #a, _a, _b); } \
} while (0)

static void put16(uint8_t *p, int v) { p[0] = (uint8_t)(v & 0xff); p[1] = (uint8_t)((v >> 8) & 0xff); }
static void put32(uint8_t *p, uint32_t v) { put16(p, (int)(v & 0xffff)); put16(p + 2, (int)(v >> 16)); }

#pragma mark - Protocol

static void testParseLayoutA(void) {
    uint8_t r[SC_STATE_LEN] = { 0 };
    r[0] = 0x7f;
    put32(r + 1, SC_BTN_A | SC_BTN_LB | SC_BTN_MENU);
    put16(r + 5, 1000);    put16(r + 7, 32767);
    put16(r + 9, -32768);  put16(r + 11, 12345);
    put16(r + 13, 300);    put16(r + 15, -400);
    put16(r + 17, 11);     put16(r + 19, -12);  put16(r + 21, 1300);
    put16(r + 23, 21);     put16(r + 25, -22);  put16(r + 27, 2300);
    put32(r + 29, 0x12345678);
    put16(r + 33, 1);      put16(r + 35, -2);   put16(r + 37, 16384);
    put16(r + 39, 100);    put16(r + 41, -200); put16(r + 43, 300);

    SCRawState s;
    CHECK(SCParseState(SCReportStateA, r, sizeof(r), &s));
    CHECK(s.kind == SCReportStateA);
    CHECK(s.seq == 0x7f);
    CHECK(s.buttons == 0x00080041);
    CHECK(s.trigL == 1000 && s.trigR == 32767);
    CHECK(s.lx == -32768 && s.ly == 12345 && s.rx == 300 && s.ry == -400);
    CHECK(s.lpadX == 11 && s.lpadY == -12 && s.lpadPressure == 1300);
    CHECK(s.rpadX == 21 && s.rpadY == -22 && s.rpadPressure == 2300);
    CHECK(s.imuTimestamp == 0x12345678);
    CHECK(s.accel[0] == 1 && s.accel[1] == -2 && s.accel[2] == 16384);
    CHECK(s.gyro[0] == 100 && s.gyro[1] == -200 && s.gyro[2] == 300);
}

static void testParseLayoutB(void) {
    uint8_t r[SC_STATE_LEN] = { 0 };
    r[0] = 3;
    put32(r + 1, SC_BTN_STEAM);
    put16(r + 9, 5);  put16(r + 15, -6);
    put16(r + 17, 0xbeef);                          // trackpad timestamp, ignored
    put16(r + 19, 11); put16(r + 21, -12); put16(r + 23, 1300);
    put16(r + 25, 21); put16(r + 27, -22); put16(r + 29, 2300);
    put16(r + 31, 0xfff0);                          // 16-bit IMU timestamp
    put16(r + 33, 7);  put16(r + 37, -16384);
    put16(r + 39, -1); put16(r + 43, 32767);

    SCRawState s;
    CHECK(SCParseState(SCReportStateB, r, sizeof(r), &s));
    CHECK(s.buttons == SC_BTN_STEAM);
    CHECK(s.lx == 5 && s.ry == -6);
    CHECK(s.lpadX == 11 && s.lpadY == -12 && s.lpadPressure == 1300);
    CHECK(s.rpadX == 21 && s.rpadY == -22 && s.rpadPressure == 2300);
    CHECK(s.imuTimestamp == 0xfff0);
    CHECK(s.accel[0] == 7 && s.accel[2] == -16384);
    CHECK(s.gyro[0] == -1 && s.gyro[2] == 32767);
}

static void testParseRejects(void) {
    uint8_t r[64] = { 0 };
    SCRawState s;
    CHECK(!SCParseState(SCReportStateA, r, 44, &s));
    CHECK(!SCParseState(SCReportStateA, r, 46, &s));
    CHECK(!SCParseState(SCReportStateA, r, 20, &s));
    CHECK(!SCParseState(SCReportBattery, r, SC_STATE_LEN, &s));
    CHECK(!SCParseState(SCReportUnknown, r, SC_STATE_LEN, &s));
    CHECK(!SCParseState(SCReportStateA, NULL, SC_STATE_LEN, &s));
}

static void testEncodeRoundTrip(void) {
    for (int layout = 0; layout < 2; layout++) {
        SCRawState in = { 0 };
        in.kind = layout ? SCReportStateB : SCReportStateA;
        in.seq = 200; in.buttons = 0x2ABCDEF1;
        in.trigL = 123; in.trigR = 32000;
        in.lx = -1; in.ly = 2; in.rx = -32768; in.ry = 32767;
        in.lpadX = -5; in.lpadY = 6; in.lpadPressure = 65535;
        in.rpadX = 7; in.rpadY = -8; in.rpadPressure = 1;
        in.imuTimestamp = layout ? 0xABCD : 0xDEADBEEF;
        in.accel[0] = -3; in.accel[1] = 4; in.accel[2] = -5;
        in.gyro[0] = 6; in.gyro[1] = -7; in.gyro[2] = 8;

        uint8_t bytes[SC_STATE_LEN];
        SCEncodeState(&in, bytes);
        SCRawState out;
        CHECK(SCParseState(in.kind, bytes, sizeof(bytes), &out));
        CHECK(memcmp(&in, &out, sizeof(in)) == 0);
    }
}

static void testTimestampDelta(void) {
    CHECK(SCImuTimestampDeltaMicros(SCReportStateA, 1000, 5032) == 4032);
    CHECK(SCImuTimestampDeltaMicros(SCReportStateA, 0xFFFFFF00u, 0x00000100u) == 0x200);
    CHECK(SCImuTimestampDeltaMicros(SCReportStateB, 100, 226) == 126 * 32);
    CHECK(SCImuTimestampDeltaMicros(SCReportStateB, 0xFFF0, 0x0010) == 0x20 * 32);
}

static void checkFeature(SCFeatureMessage message, const uint8_t *expected, size_t expectedLength) {
    uint8_t out[SC_FEATURE_LEN];
    memset(out, 0xAA, sizeof(out));
    size_t length = SCBuildFeature(message, out);
    CHECK(length == expectedLength);
    CHECK(memcmp(out, expected, expectedLength) == 0);
    for (size_t i = expectedLength; i < SC_FEATURE_LEN; i++) CHECK(out[i] == 0);
}

static void testFeatures(void) {
    const uint8_t maintenance[] = { 0x87, 0x06, 0x09, 0x00, 0x00, 0x30, 0x18, 0x00 };
    const uint8_t lizardOff[]   = { 0x87, 0x03, 0x09, 0x00, 0x00 };
    const uint8_t imuOff[]      = { 0x87, 0x03, 0x30, 0x00, 0x00 };
    const uint8_t watchdogOff[] = { 0x87, 0x06, 0x09, 0x00, 0x00, 0x47, 0x00, 0x00 };
    const uint8_t clear[]       = { 0x81, 0x00 };
    const uint8_t defaults[]    = { 0x85, 0x00 };
    const uint8_t loadDefault[] = { 0x8E, 0x00 };
    checkFeature(SCFeatureMaintenance, maintenance, sizeof(maintenance));
    checkFeature(SCFeatureLizardOff, lizardOff, sizeof(lizardOff));
    checkFeature(SCFeatureImuOff, imuOff, sizeof(imuOff));
    checkFeature(SCFeatureLizardOffWatchdogOff, watchdogOff, sizeof(watchdogOff));
    checkFeature(SCFeatureClearDigitalMappings, clear, sizeof(clear));
    checkFeature(SCFeatureSetDefaultMappings, defaults, sizeof(defaults));
    checkFeature(SCFeatureLoadDefaultSettings, loadDefault, sizeof(loadDefault));

    uint8_t out[SC_FEATURE_LEN];
    CHECK(SCBuildFeature(SCFeatureCount, out) == 0);
}

static void testRumbleAndBattery(void) {
    // Trackpad pulse: Linux's steam_haptic_pulse(steam, STEAM_PAD_RIGHT, 0x190, 0, 1, 0)
    // goes out as 81 00 90 01 00 00 01 00 (report id, side 0 = right on the wire).
    {
        uint8_t p[SC_PULSE_LEN];
        SCBuildPadPulse(SCPadRight, 0x190, 0, 1, p);
        CHECK(p[0] == 0 && p[1] == 0x90 && p[2] == 0x01 && p[3] == 0 && p[4] == 0 && p[5] == 1 && p[6] == 0);
        SCBuildPadPulse(SCPadLeft, 0x14D, 0x14D, 0x2D, p);
        CHECK(p[0] == 1 && p[1] == 0x4D && p[2] == 0x01 && p[3] == 0x4D && p[4] == 0x01 && p[5] == 0x2D && p[6] == 0);
        SCBuildPadPulse(SCPadBoth, 100, 0, 1, p);
        CHECK(p[0] == 2);
    }

    uint8_t rumble[SC_RUMBLE_LEN];
    SCBuildRumble(0x1234, 0xABCD, rumble);
    const uint8_t expected[] = { 0x00, 0x00, 0x00, 0x34, 0x12, 0x00, 0xCD, 0xAB, 0x00 };
    CHECK(memcmp(rumble, expected, sizeof(expected)) == 0);

    uint8_t b[SC_BATTERY_LEN] = { 2, 87, 0x10, 0x0F };
    SCBattery battery;
    CHECK(SCParseBattery(b, sizeof(b), &battery));
    CHECK(battery.chargeState == 2 && battery.percent == 87 && battery.batteryMillivolts == 0x0F10);
    CHECK(!SCParseBattery(b, 13, &battery));
}

static void testScale(void) {
    CHECK_NEAR(32768 * SC_GYRO_DPS_PER_LSB, 2000.0, 1e-9);
    CHECK_NEAR(32768 * SC_GYRO_RAD_PER_LSB, 2000.0 * M_PI / 180.0, 1e-9);
    CHECK_NEAR(16384 * SC_ACCEL_G_PER_LSB, 1.0, 1e-12);
}

#pragma mark - Axis maps

static void testAxisMaps(void) {
    SCAxisMap map;
    CHECK(SCAxisMapParse("+x+z-y", &map));
    SCVec3 v = SCAxisMapApply(map, SCVec3Make(1, 2, 3));
    CHECK_NEAR(v.x, 1, 0); CHECK_NEAR(v.y, 3, 0); CHECK_NEAR(v.z, -2, 0);

    CHECK(SCAxisMapParse("-X-Z+Y", &map));
    v = SCAxisMapApply(map, SCVec3Make(1, 2, 3));
    CHECK_NEAR(v.x, -1, 0); CHECK_NEAR(v.y, -3, 0); CHECK_NEAR(v.z, 2, 0);

    CHECK(!SCAxisMapParse("+x+x+y", &map));     // not a permutation
    CHECK(!SCAxisMapParse("xyz", &map));
    CHECK(!SCAxisMapParse("+x+y", &map));
    CHECK(!SCAxisMapParse("+x+y+w", &map));
    CHECK(!SCAxisMapParse("*x+y+z", &map));
    CHECK(!SCAxisMapParse(NULL, &map));

    // The controller lying flat reads +1 G on its raw z axis; through the default
    // CoreMotion map that must look like a tablet standing upright: gravity along -y.
    CHECK(SCAxisMapParse("-x-z+y", &map));
    v = SCAxisMapApply(map, SCVec3Make(0, 0, 1));
    CHECK_NEAR(v.x, 0, 0); CHECK_NEAR(v.y, -1, 0); CHECK_NEAR(v.z, 0, 0);
}

static void testScreenToDevice(void) {
    SCVec3 s = SCVec3Make(1, 2, 3), d;
    d = SCScreenToDevice(s, SCOrientationPortrait);
    CHECK(d.x == 1 && d.y == 2 && d.z == 3);
    d = SCScreenToDevice(s, SCOrientationPortraitUpsideDown);
    CHECK(d.x == -1 && d.y == -2 && d.z == 3);
    d = SCScreenToDevice(s, SCOrientationLandscapeRight);
    CHECK(d.x == 2 && d.y == -1 && d.z == 3);
    d = SCScreenToDevice(s, SCOrientationLandscapeLeft);
    CHECK(d.x == -2 && d.y == 1 && d.z == 3);

    // Screen "down" in LandscapeRight (device top pointing left) is the device's -x.
    d = SCScreenToDevice(SCVec3Make(0, -1, 0), SCOrientationLandscapeRight);
    CHECK(d.x == -1 && d.y == 0);
    // UIKit numbering.
    CHECK(SCOrientationLandscapeRight == 3 && SCOrientationLandscapeLeft == 4);
}

#pragma mark - Sticks and triggers

static void testSticks(void) {
    float x, y;
    SCNormalizeStick(0, 0, 0.08, &x, &y);
    CHECK(x == 0 && y == 0);
    SCNormalizeStick(1500, -1500, 0.08, &x, &y);        // 6.5 % deflection: inside the dead zone
    CHECK(x == 0 && y == 0);
    SCNormalizeStick(32767, 0, 0.08, &x, &y);
    CHECK_NEAR(x, 1.0, 1e-6); CHECK(y == 0);
    SCNormalizeStick(-32768, 0, 0.08, &x, &y);
    CHECK_NEAR(x, -1.0, 1e-6);
    SCNormalizeStick(0, 32767, 0.08, &x, &y);            // up stays positive
    CHECK_NEAR(y, 1.0, 1e-6);
    SCNormalizeStick(32767, 32767, 0.08, &x, &y);        // corners clamp per axis
    CHECK(x <= 1.0f && y <= 1.0f && x > 0.99f && y > 0.99f);

    // Just outside the dead zone the output is small, not a jump.
    SCNormalizeStick((int16_t)(32767 * 0.09), 0, 0.08, &x, &y);
    CHECK(x > 0 && x < 0.02);
    // Half deflection, rescaled: (0.5 - 0.08) / 0.92.
    SCNormalizeStick(16384, 0, 0.08, &x, &y);
    CHECK_NEAR(x, (16384 / 32767.0 - 0.08) / 0.92, 1e-5);
}

static void testTriggers(void) {
    CHECK(SCNormalizeTrigger(0, false, 0.02) == 0);
    CHECK(SCNormalizeTrigger(300, false, 0.02) == 0);            // below the floor
    CHECK_NEAR(SCNormalizeTrigger(16384, false, 0.02), 0.5, 1e-4);
    CHECK_NEAR(SCNormalizeTrigger(32767, false, 0.02), 1.0, 1e-6);
    CHECK(SCNormalizeTrigger(-5, false, 0.02) == 0);
    CHECK(SCNormalizeTrigger(20000, true, 0.02) == 1.0f);        // the "fully pulled" switch wins
}

#pragma mark - Fusion

static void testFusion(void) {
    SCFusion f;
    SCFusionReset(&f);
    SCVec3 g = SCFusionGravity(&f);
    CHECK_NEAR(g.z, -1, 1e-12);

    // First usable sample sets the attitude outright.
    SCFusionUpdate(&f, SCVec3Make(0, 0, 0), SCVec3Make(0, -1, 0), 0.004, 1.0);
    CHECK(f.initialised);
    g = SCFusionGravity(&f);
    CHECK_NEAR(g.x, 0, 1e-9); CHECK_NEAR(g.y, -1, 1e-9); CHECK_NEAR(g.z, 0, 1e-9);

    // Pure gyro integration: +1 rad/s about x for a quarter turn takes gravity from -z to -y.
    SCFusionReset(&f);
    SCFusionUpdate(&f, SCVec3Make(0, 0, 0), SCVec3Make(0, 0, -1), 0.001, 0.0);
    for (int i = 0; i < 1571; i++) SCFusionUpdate(&f, SCVec3Make(1, 0, 0), SCVec3Make(0, 0, 0), 0.001, 0.0);
    g = SCFusionGravity(&f);
    CHECK_NEAR(g.x, 0, 1e-3); CHECK_NEAR(g.y, -1, 1e-3); CHECK_NEAR(g.z, 0, 2e-3);
    CHECK_NEAR(f.q.x, 0.7071, 1e-3); CHECK_NEAR(f.q.w, 0.7071, 1e-3);

    // The accelerometer pulls a wrong estimate back to the measured direction.
    SCFusionReset(&f);
    SCFusionUpdate(&f, SCVec3Make(0, 0, 0), SCVec3Make(0, 0, -1), 0.004, 1.0);
    SCVec3 tilted = SCVec3Make(0.6, 0, -0.8);
    for (int i = 0; i < 5000; i++) SCFusionUpdate(&f, SCVec3Make(0, 0, 0), tilted, 0.004, 1.0);
    g = SCFusionGravity(&f);
    CHECK_NEAR(g.x, 0.6, 1e-3); CHECK_NEAR(g.z, -0.8, 1e-3);

    // A shaken controller (not ~1 G) is ignored as a gravity reference.
    SCFusionReset(&f);
    SCFusionUpdate(&f, SCVec3Make(0, 0, 0), SCVec3Make(0, 0, -3), 0.004, 1.0);
    CHECK(!f.initialised);

    // ... but not for ever: an accelerometer with the wrong scale never reads 1 G, and its
    // direction is right all the same. After half a second the filter starts from that.
    SCFusionReset(&f);
    for (int i = 0; i < 100; i++) SCFusionUpdate(&f, SCVec3Make(0, 0, 0), SCVec3Make(0, -0.5, 0), 0.004, 1.0);
    CHECK(!f.initialised);                                      // 0.4 s: still waiting
    for (int i = 0; i < 50; i++) SCFusionUpdate(&f, SCVec3Make(0, 0, 0), SCVec3Make(0, -0.5, 0), 0.004, 1.0);
    CHECK(f.initialised);
    g = SCFusionGravity(&f);
    CHECK_NEAR(g.x, 0, 1e-9); CHECK_NEAR(g.y, -1, 1e-9); CHECK_NEAR(g.z, 0, 1e-9);
    // ... and the gyro is integrated from there although the accelerometer is never trusted.
    for (int i = 0; i < 1571; i++) SCFusionUpdate(&f, SCVec3Make(0, 0, 1), SCVec3Make(0, -0.5, 0), 0.001, 1.0);
    g = SCFusionGravity(&f);
    CHECK_NEAR(g.x, -1, 2e-3); CHECK_NEAR(g.y, 0, 2e-3);

    // No accelerometer at all: level, gyro only.
    SCFusionReset(&f);
    for (int i = 0; i < 200; i++) SCFusionUpdate(&f, SCVec3Make(0, 0, 0), SCVec3Make(0, 0, 0), 0.004, 1.0);
    CHECK(f.initialised);
    g = SCFusionGravity(&f);
    CHECK_NEAR(g.z, -1, 1e-9);

    // The quaternion stays normalised under long integration.
    SCFusionReset(&f);
    SCFusionUpdate(&f, SCVec3Make(0, 0, 0), SCVec3Make(0, 0, -1), 0.004, 1.0);
    for (int i = 0; i < 100000; i++) SCFusionUpdate(&f, SCVec3Make(3, -2, 5), SCVec3Make(0, 0, -1), 0.004, 1.0);
    CHECK_NEAR(f.q.x * f.q.x + f.q.y * f.q.y + f.q.z * f.q.z + f.q.w * f.q.w, 1.0, 1e-9);
}

#pragma mark - Axis maps applied to rotation rates

static void testAxisMapRates(void) {
    SCAxisMap m;
    SCVec3 v;
    CHECK(SCAxisMapParse("+x+y+z", &m) && SCAxisMapDeterminant(m) == 1);
    CHECK(SCAxisMapParse("+y+z+x", &m) && SCAxisMapDeterminant(m) == 1);
    CHECK(SCAxisMapParse("+z+x+y", &m) && SCAxisMapDeterminant(m) == 1);
    CHECK(SCAxisMapParse("+x+z-y", &m) && SCAxisMapDeterminant(m) == 1);     // a quarter turn about x
    CHECK(SCAxisMapParse("-x-y+z", &m) && SCAxisMapDeterminant(m) == 1);     // a half turn about z
    CHECK(SCAxisMapParse("-x-y-z", &m) && SCAxisMapDeterminant(m) == -1);    // point mirror
    CHECK(SCAxisMapParse("+x+z+y", &m) && SCAxisMapDeterminant(m) == -1);    // swap
    CHECK(SCAxisMapParse("-x-z+y", &m) && SCAxisMapDeterminant(m) == -1);    // the acceleration default

    // The acceleration default is "a quarter turn about x, and the sign convention
    // flipped". A rotation rate goes through the quarter turn only.
    v = SCAxisMapApplyToRate(m, SCVec3Make(1, 2, 3));
    CHECK_NEAR(v.x, 1, 1e-12); CHECK_NEAR(v.y, 3, 1e-12); CHECK_NEAR(v.z, -2, 1e-12);
    // A pure rotation treats rates like any vector.
    CHECK(SCAxisMapParse("+x+z-y", &m));
    v = SCAxisMapApplyToRate(m, SCVec3Make(1, 2, 3));
    CHECK_NEAR(v.x, 1, 1e-12); CHECK_NEAR(v.y, 3, 1e-12); CHECK_NEAR(v.z, -2, 1e-12);
    // The point mirror leaves rates alone.
    CHECK(SCAxisMapParse("-x-y-z", &m));
    v = SCAxisMapApplyToRate(m, SCVec3Make(1, 2, 3));
    CHECK_NEAR(v.x, 1, 1e-12); CHECK_NEAR(v.y, 2, 1e-12); CHECK_NEAR(v.z, 3, 1e-12);
}

#pragma mark - Trackpads

static void testPadSwipe(void) {
    SCPadSwipe p; float x, y;
    SCPadSwipeReset(&p);
    const double R = 0.35;

    // Landing is the centre: no deflection, wherever the thumb lands.
    SCPadSwipeUpdate(&p, true, 0.6, -0.4, R, &x, &y);
    CHECK(x == 0 && y == 0 && p.active);
    // Inside a tenth of the radius: nothing.
    SCPadSwipeUpdate(&p, true, 0.6 + 0.03, -0.4, R, &x, &y);
    CHECK(x == 0 && y == 0);
    // Half way between the dead zone and full tilt.
    double dz = 0.1 * R, full = 0.8 * R, d = dz + (full - dz) / 2;
    SCPadSwipeUpdate(&p, true, 0.6 + d, -0.4, R, &x, &y);
    CHECK_NEAR(x, 0.5, 1e-6); CHECK_NEAR(y, 0, 1e-6);
    // Up is up.
    SCPadSwipeUpdate(&p, true, 0.6, -0.4 + full, R, &x, &y);
    CHECK_NEAR(x, 0, 1e-6); CHECK_NEAR(y, 1, 1e-6);
    // Further than the radius drags the centre along: still full, and turning back answers
    // at once (the centre is now R behind the thumb, not at the landing point).
    SCPadSwipeUpdate(&p, true, 0.6 + 0.9, -0.4, R, &x, &y);
    CHECK_NEAR(x, 1, 1e-6);
    CHECK_NEAR(p.cx, 0.6 + 0.9 - R, 1e-9);
    SCPadSwipeUpdate(&p, true, 0.6 + 0.9 - R - full, -0.4, R, &x, &y);    // back past the centre
    CHECK_NEAR(x, -1, 1e-6);
    // Lifting the thumb: zero, and after a few reports without it the next touch is a new centre.
    SCPadSwipeUpdate(&p, false, 0, 0, R, &x, &y);
    CHECK(x == 0 && y == 0);
    SCPadSwipeUpdate(&p, false, 0, 0, R, &x, &y);
    SCPadSwipeUpdate(&p, false, 0, 0, R, &x, &y);
    CHECK(!p.active);
    SCPadSwipeUpdate(&p, true, -0.8, 0.8, R, &x, &y);
    CHECK(x == 0 && y == 0 && p.cx == -0.8);

    // A touch lost for one report and back where it was is the same touch: the deflection
    // returns instead of the stick landing anew at the thumb.
    SCPadSwipeUpdate(&p, true, -0.8 + full, 0.8, R, &x, &y);
    CHECK_NEAR(x, 1, 1e-6);
    SCPadSwipeUpdate(&p, false, 0, 0, R, &x, &y);
    CHECK(x == 0 && p.active);
    SCPadSwipeUpdate(&p, true, -0.8 + full, 0.8, R, &x, &y);
    CHECK_NEAR(x, 1, 1e-6);
    // ...but not when it comes back somewhere else: that is a new landing.
    SCPadSwipeUpdate(&p, false, 0, 0, R, &x, &y);
    SCPadSwipeUpdate(&p, true, 0.5, -0.5, R, &x, &y);
    CHECK(x == 0 && y == 0 && p.cx == 0.5);

    // With a small radius, a resting thumb's jitter stays inside the dead zone's floor.
    SCPadSwipeReset(&p);
    SCPadSwipeUpdate(&p, true, 0.4, 0.4, 0.05, &x, &y);
    SCPadSwipeUpdate(&p, true, 0.42, 0.39, 0.05, &x, &y);
    CHECK(x == 0 && y == 0);
    SCPadSwipeUpdate(&p, true, 0.48, 0.4, 0.05, &x, &y);
    CHECK(x > 0.5);

    // A first touching report at exactly (0, 0) is a placeholder: the next one lands.
    SCPadSwipeReset(&p);
    SCPadSwipeUpdate(&p, true, 0, 0, R, &x, &y);
    CHECK(!p.active);
    SCPadSwipeUpdate(&p, true, 0.6, 0.4, R, &x, &y);
    CHECK(x == 0 && y == 0 && p.active && p.cx == 0.6);
    // Garbage does not stick.
    SCPadSwipeUpdate(&p, true, NAN, 0, R, &x, &y);
    CHECK(x == 0 && y == 0 && !p.active);
    // A diagonal keeps its direction and saturates on the circle, not the square.
    SCPadSwipeReset(&p);
    SCPadSwipeUpdate(&p, true, 0.01, 0, R, &x, &y);
    SCPadSwipeUpdate(&p, true, 0.31, 0.3, R, &x, &y);
    CHECK_NEAR(x, sqrt(0.5), 1e-6); CHECK_NEAR(y, sqrt(0.5), 1e-6);
}

static void testPadOther(void) {
    float x, y;
    SCPadAbsolute(true, 0.05, -0.1, 0.125, &x, &y);
    CHECK(x == 0 && y == 0);
    SCPadAbsolute(true, 0.05, -0.5, 0.125, &x, &y);
    CHECK_NEAR(x, 0.05, 1e-6); CHECK_NEAR(y, -0.5, 1e-6);
    SCPadAbsolute(false, 0.9, 0.9, 0.125, &x, &y);
    CHECK(x == 0 && y == 0);

    CHECK(SCPadDpad(true, 0.1, 0.2, 0.24) == 0);
    CHECK(SCPadDpad(true, 0.5, 0.0, 0.25) == SC_BTN_DPAD_RIGHT);
    CHECK(SCPadDpad(true, -0.5, 0.6, 0.25) == (SC_BTN_DPAD_LEFT | SC_BTN_DPAD_UP));
    CHECK(SCPadDpad(true, 0.0, -0.9, 0.25) == SC_BTN_DPAD_DOWN);
    CHECK(SCPadDpad(false, 0.9, 0.9, 0.25) == 0);
    // Sectors, not a square: pressing right near the rim a little off axis is still right,
    // and a diagonal is a diagonal near the middle too.
    CHECK(SCPadDpad(true, 0.89, 0.32, 0.25) == SC_BTN_DPAD_RIGHT);           // 20 degrees
    CHECK(SCPadDpad(true, 0.3, 0.3, 0.25) == (SC_BTN_DPAD_RIGHT | SC_BTN_DPAD_UP));
    CHECK(SCPadDpad(true, -0.2, -0.2, 0.25) == (SC_BTN_DPAD_LEFT | SC_BTN_DPAD_DOWN));
    CHECK(SCPadDpad(true, -0.9, 0.0, 0.25) == SC_BTN_DPAD_LEFT);
    CHECK(SCPadDpad(true, 0.1, 0.1, 0.25) == 0);

    CHECK(SCStronger(0.2f, -0.5f) == -0.5f);
    CHECK(SCStronger(-0.7f, 0.5f) == -0.7f);
    CHECK(SCStronger(0.0f, 0.0f) == 0.0f);
}

static void testRemap(void) {
    SCButtonRemap r[] = {
        { SC_BTN_L4, SC_BTN_A, false },                 // L4 presses A instead
        { SC_BTN_R4, 0, true },                         // R4 stays a paddle
        { SC_BTN_L5, 0, false },                        // L5 does nothing
        { SC_BTN_R5, SC_BTN_DPAD_UP | SC_BTN_LB, false },
    };
    CHECK(SCRemapButtons(SC_BTN_L4, r, 4) == SC_BTN_A);
    CHECK(SCRemapButtons(SC_BTN_L4 | SC_BTN_A, r, 4) == SC_BTN_A);
    CHECK(SCRemapButtons(SC_BTN_R4, r, 4) == SC_BTN_R4);
    CHECK(SCRemapButtons(SC_BTN_L5 | SC_BTN_B, r, 4) == SC_BTN_B);
    CHECK(SCRemapButtons(SC_BTN_R5, r, 4) == (SC_BTN_DPAD_UP | SC_BTN_LB));
    CHECK(SCRemapButtons(SC_BTN_X | SC_BTN_Y, r, 4) == (SC_BTN_X | SC_BTN_Y));
    // A target that is itself a source is not remapped again.
    SCButtonRemap chain[] = { { SC_BTN_L4, SC_BTN_R4, false }, { SC_BTN_R4, SC_BTN_A, false } };
    CHECK(SCRemapButtons(SC_BTN_L4, chain, 2) == SC_BTN_R4);
}

#pragma mark - Trackpad feel and haptic patterns

static void testPadFeel(void) {
    SCPadFeel f;
    SCPadFeelReset(&f);
    CHECK(SCPadFeelUpdate(&f, true, false, 0.2, 0.2, true, 0, 0.1) == SCPadFeelNone);     // landing: nothing
    CHECK(SCPadFeelUpdate(&f, true, false, 0.25, 0.2, true, 0, 0.1) == SCPadFeelNone);    // 0.05 travelled
    CHECK(SCPadFeelUpdate(&f, true, false, 0.32, 0.2, true, 0, 0.1) == SCPadFeelTick);    // 0.12: a tick
    CHECK(SCPadFeelUpdate(&f, true, false, 0.33, 0.2, true, 0, 0.1) == SCPadFeelNone);
    CHECK(SCPadFeelUpdate(&f, true, false, 0.9, 0.2, true, 0, 0.1) == SCPadFeelTick);     // a long jump: one tick
    CHECK(SCPadFeelUpdate(&f, true, false, 0.9, 0.2, true, 0, 0.1) == SCPadFeelNone);     // ...not a burst
    CHECK(SCPadFeelUpdate(&f, true, true, 0.9, 0.2, true, 0, 0.1) == SCPadFeelPress);
    CHECK(SCPadFeelUpdate(&f, true, true, 0.9, 0.2, true, 0, 0.1) == SCPadFeelNone);
    CHECK(SCPadFeelUpdate(&f, true, false, 0.9, 0.2, true, 0, 0.1) == SCPadFeelRelease);
    // No ticks when not wanted, but clicks always.
    SCPadFeelReset(&f);
    SCPadFeelUpdate(&f, true, false, 0.0, 0.5, false, 0, 0.1);
    CHECK(SCPadFeelUpdate(&f, true, false, 0.9, 0.5, false, 0, 0.1) == SCPadFeelNone);
    CHECK(SCPadFeelUpdate(&f, true, true, 0.9, 0.5, false, 0, 0.1) == SCPadFeelPress);
    // D-pad: a tick whenever a direction turns on or off (as Steam does), none for staying.
    SCPadFeelReset(&f);
    CHECK(SCPadFeelUpdate(&f, true, false, 0.6, 0, false, SC_BTN_DPAD_RIGHT, 0.1) == SCPadFeelTick);
    CHECK(SCPadFeelUpdate(&f, true, false, 0.7, 0, false, SC_BTN_DPAD_RIGHT, 0.1) == SCPadFeelNone);
    CHECK(SCPadFeelUpdate(&f, true, false, 0.5, 0.5, false, SC_BTN_DPAD_RIGHT | SC_BTN_DPAD_UP, 0.1) == SCPadFeelTick);
    CHECK(SCPadFeelUpdate(&f, true, false, 0.6, 0.1, false, SC_BTN_DPAD_RIGHT, 0.1) == SCPadFeelTick);   // up turned off
    CHECK(SCPadFeelUpdate(&f, true, false, 0.1, 0.1, false, 0, 0.1) == SCPadFeelTick);                   // right turned off
    CHECK(SCPadFeelUpdate(&f, true, false, 0.6, 0, false, SC_BTN_DPAD_RIGHT, 0.1) == SCPadFeelTick);
    CHECK(SCPadFeelUpdate(&f, false, false, 0, 0, false, 0, 0.1) == SCPadFeelTick);                      // lifted while pressing
    // Lifting forgets the position: the next touch is a landing again.
    SCPadFeelReset(&f);
    SCPadFeelUpdate(&f, true, false, 0.0, 0.5, true, 0, 0.1);
    SCPadFeelUpdate(&f, false, false, 0, 0, true, 0, 0.1);
    CHECK(SCPadFeelUpdate(&f, true, false, 0.9, -0.5, true, 0, 0.1) == SCPadFeelNone);
    // A (0, 0) placeholder on touch-down is not a position.
    SCPadFeelReset(&f);
    SCPadFeelUpdate(&f, true, false, 0.0, 0.0, true, 0, 0.1);
    CHECK(SCPadFeelUpdate(&f, true, false, 0.8, 0.0, true, 0, 0.1) == SCPadFeelNone);
}

static void testHapticPatterns(void) {
    double i, s, l, r;
    // One continuous event 0.1..0.6 s at 0.8, and a transient at 1.0 s at 0.5.
    SCHapticEvent e[] = { { 0.1, 0.5, 0.8, 0.3 }, { 1.0, SC_HAPTIC_TRANSIENT_SECONDS, 0.5, 1.0 } };
    SCHapticSample(e, 2, NULL, 0, NULL, 0, 0.05, &i, &s);
    CHECK(i == 0);
    SCHapticSample(e, 2, NULL, 0, NULL, 0, 0.3, &i, &s);
    CHECK_NEAR(i, 0.8, 1e-12); CHECK_NEAR(s, 0.3, 1e-12);
    SCHapticSample(e, 2, NULL, 0, NULL, 0, 0.7, &i, &s);
    CHECK(i == 0);
    SCHapticSample(e, 2, NULL, 0, NULL, 0, 1.03, &i, &s);
    CHECK_NEAR(i, 0.5, 1e-12); CHECK_NEAR(s, 1.0, 1e-12);
    CHECK_NEAR(SCHapticPatternDuration(e, 2), 1.0 + SC_HAPTIC_TRANSIENT_SECONDS, 1e-12);
    // An intensity control curve fading 1 -> 0 over 0.2..0.4 s, and a sharpness shift.
    SCHapticPoint fade[] = { { 0.2, 1.0 }, { 0.4, 0.0 } };
    SCHapticPoint sharper[] = { { 0.0, 0.5 } };
    SCHapticSample(e, 2, fade, 2, sharper, 1, 0.3, &i, &s);
    CHECK_NEAR(i, 0.4, 1e-12); CHECK_NEAR(s, 0.8, 1e-12);
    SCHapticSample(e, 2, fade, 2, NULL, 0, 0.5, &i, &s);
    CHECK(i == 0);                                          // after the curve's last point it stays at 0
    SCHapticSample(e, 2, fade, 2, NULL, 0, 0.15, &i, &s);
    CHECK_NEAR(i, 0.8, 1e-12);                              // before its first point: the default, 1
    // Overlapping events: the stronger one.
    SCHapticEvent both[] = { { 0, 1, 0.3, 0 }, { 0.5, 1, 0.9, 1 } };
    SCHapticSample(both, 2, NULL, 0, NULL, 0, 0.7, &i, &s);
    CHECK_NEAR(i, 0.9, 1e-12); CHECK_NEAR(s, 1.0, 1e-12);
    // Motors: dull goes left, sharp goes right, full strength stays within 1.
    SCHapticMotors(1.0, 0.0, &l, &r); CHECK_NEAR(l, 1.0, 1e-12); CHECK_NEAR(r, 0.5, 1e-12);
    SCHapticMotors(1.0, 1.0, &l, &r); CHECK_NEAR(l, 0.5, 1e-12); CHECK_NEAR(r, 1.0, 1e-12);
    SCHapticMotors(0.0, 0.5, &l, &r); CHECK(l == 0 && r == 0);
    SCHapticMotors(2.0, -1.0, &l, &r); CHECK(l <= 1.0 && r <= 1.0);
}

#pragma mark - Gyro bias

// What a hand cannot be told apart from: a slow, perfectly steady turn.
static void testGyroBiasSteadyTurn(void) {
    SCGyroBias b;
    SCVec3 out;

    // 8 deg/s is more than any zero offset: never learned, and counted for the log.
    SCGyroBiasReset(&b);
    for (int i = 0; i < 2000; i++) out = SCGyroBiasUpdate(&b, SCVec3Make(0, 0, 8), SCVec3Make(0, 0, 1.0), 0.004);
    CHECK(!b.hasBias);
    CHECK(b.rejectedCount >= 4);
    CHECK_NEAR(out.z, 8, 1e-9);

    // 2 deg/s could be an offset, or a slow pan. As a first value it is believed only when
    // a second window agrees; a small first value (under 1 deg/s) is taken at once.
    SCGyroBiasReset(&b);
    for (int i = 0; i < 400; i++) out = SCGyroBiasUpdate(&b, SCVec3Make(0, 0, 2), SCVec3Make(0, 0, 1.0), 0.004);
    CHECK(!b.hasBias);
    for (int i = 0; i < 400; i++) out = SCGyroBiasUpdate(&b, SCVec3Make(0, 0, 2), SCVec3Make(0, 0, 1.0), 0.004);
    CHECK(b.hasBias && b.learnCount == 1);
    SCGyroBiasReset(&b);
    for (int i = 0; i < 400; i++) out = SCGyroBiasUpdate(&b, SCVec3Make(0.5, -0.4, 0.3), SCVec3Make(0, 0, 1.0), 0.004);
    CHECK(b.hasBias && b.learnCount == 1);

    // A move back towards zero needs one window only: that is how a wrongly learned pan
    // is undone when the pan stops.
    for (int i = 0; i < 800; i++) out = SCGyroBiasUpdate(&b, SCVec3Make(0.5, -0.4, 3.3), SCVec3Make(0, 0, 1.0), 0.004);
    CHECK_NEAR(b.bias.z, 3.3, 1e-6);
    for (int i = 0; i < 400; i++) out = SCGyroBiasUpdate(&b, SCVec3Make(0.5, -0.4, 0.3), SCVec3Make(0, 0, 1.0), 0.004);
    CHECK_NEAR(b.bias.z, 0.3, 0.05);

    // The cap is per axis: 3 deg/s on every axis is a possible unit, 6 on one is not.
    SCGyroBiasReset(&b);
    for (int i = 0; i < 800; i++) out = SCGyroBiasUpdate(&b, SCVec3Make(3, 3, 3), SCVec3Make(0, 0, 1.0), 0.004);
    CHECK(b.hasBias);
    SCGyroBiasReset(&b);
    for (int i = 0; i < 800; i++) out = SCGyroBiasUpdate(&b, SCVec3Make(0, 6, 0), SCVec3Make(0, 0, 1.0), 0.004);
    CHECK(!b.hasBias && b.rejectedCount > 0);

    // Once an offset is known, one further from zero must persist for two windows.
    SCGyroBiasReset(&b);
    for (int i = 0; i < 400; i++) SCGyroBiasUpdate(&b, SCVec3Make(0.3, 0, 0), SCVec3Make(0, 0, 1.0), 0.004);
    CHECK(b.hasBias && b.learnCount == 1);
    for (int i = 0; i < 400; i++) out = SCGyroBiasUpdate(&b, SCVec3Make(0.3, 0, 2), SCVec3Make(0, 0, 1.0), 0.004);    // 1.6 s: one window
    CHECK_NEAR(b.bias.z, 0, 1e-9);
    CHECK_NEAR(out.z, 2, 1e-9);
    for (int i = 0; i < 400; i++) out = SCGyroBiasUpdate(&b, SCVec3Make(0.3, 0, 2), SCVec3Make(0, 0, 1.0), 0.004);    // the second
    CHECK_NEAR(b.bias.z, 2, 1e-6);
    CHECK(b.learnCount == 2);

    // Movement between the two windows starts the count again.
    SCGyroBiasReset(&b);
    for (int i = 0; i < 400; i++) SCGyroBiasUpdate(&b, SCVec3Make(0.3, 0, 0), SCVec3Make(0, 0, 1.0), 0.004);
    for (int i = 0; i < 400; i++) SCGyroBiasUpdate(&b, SCVec3Make(0.3, 0, 2), SCVec3Make(0, 0, 1.0), 0.004);
    SCGyroBiasUpdate(&b, SCVec3Make(60, 0, 0), SCVec3Make(0, 0, 1.0), 0.004);
    for (int i = 0; i < 400; i++) SCGyroBiasUpdate(&b, SCVec3Make(0.3, 0, 2), SCVec3Make(0, 0, 1.0), 0.004);
    CHECK_NEAR(b.bias.z, 0, 1e-9);

    // A slow tilt keeps the gyro reading constant but moves the accelerometer's direction:
    // not still, whatever the rate.
    SCGyroBiasReset(&b);
    for (int i = 0; i < 1000; i++) {
        double angle = 2.0 * (M_PI / 180.0) * i * 0.004;      // 2 deg/s about x
        SCGyroBiasUpdate(&b, SCVec3Make(2, 0, 0), SCVec3Make(0, sin(angle), cos(angle)), 0.004);
    }
    CHECK(!b.hasBias);

    // Ordinary drift (within 1 deg/s of the known value) is followed at once.
    SCGyroBiasReset(&b);
    for (int i = 0; i < 400; i++) SCGyroBiasUpdate(&b, SCVec3Make(0.3, 0, 0), SCVec3Make(0, 0, 1.0), 0.004);
    for (int i = 0; i < 400; i++) SCGyroBiasUpdate(&b, SCVec3Make(0.9, 0, 0), SCVec3Make(0, 0, 1.0), 0.004);
    CHECK_NEAR(b.bias.x, 0.9, 0.05);    // the window that was open at the change averages both
}

static void testGyroBias(void) {
    SCGyroBias b;
    SCGyroBiasReset(&b);
    SCVec3 offset = SCVec3Make(0.5, -0.3, 0.2), out = offset;
    for (int i = 0; i < 500; i++) out = SCGyroBiasUpdate(&b, offset, SCVec3Make(0, 0, 1.0), 0.004);   // 2 s still
    CHECK(b.hasBias);
    CHECK_NEAR(out.x, 0, 1e-9); CHECK_NEAR(out.y, 0, 1e-9); CHECK_NEAR(out.z, 0, 1e-9);

    // Real motion is passed through with only the offset removed.
    out = SCGyroBiasUpdate(&b, SCVec3Make(100.5, -0.3, 0.2), SCVec3Make(0, 0, 1.0), 0.004);
    CHECK_NEAR(out.x, 100, 1e-9);

    // Steady rotation is not mistaken for an offset.
    SCGyroBiasReset(&b);
    for (int i = 0; i < 1000; i++) SCGyroBiasUpdate(&b, SCVec3Make(50, 0, 0), SCVec3Make(0, 0, 1.0), 0.004);
    CHECK(!b.hasBias);

    // Nor is a still gyro while the accelerometer says the controller is being moved.
    SCGyroBiasReset(&b);
    for (int i = 0; i < 1000; i++) SCGyroBiasUpdate(&b, offset, SCVec3Make(0, 0, 1.4), 0.004);
    CHECK(!b.hasBias);

    // Jitter larger than the tolerance keeps restarting the window.
    SCGyroBiasReset(&b);
    for (int i = 0; i < 1000; i++) SCGyroBiasUpdate(&b, SCVec3Make(i % 2 ? 3.0 : 0.0, 0, 0), SCVec3Make(0, 0, 1.0), 0.004);
    CHECK(!b.hasBias);
}

#pragma mark - Gyro stick

static SCGyroStickConfig plainStick(void) {
    SCGyroStickConfig c = { 0 };
    c.fullScaleDps = 200; c.deadZoneDps = 0; c.minOutput = 0; c.curve = 1; c.smoothing = 0;
    return c;
}

static void runStick(SCGyroStick *s, const SCGyroStickConfig *c, SCVec3 rate, int samples, bool active) {
    for (int i = 0; i < samples; i++) SCGyroStickAccumulate(s, c, rate, 0.004, active);
}

static void testGyroStick(void) {
    SCGyroStickConfig c = plainStick();
    SCGyroStick s;
    float x, y;

    SCGyroStickReset(&s);
    runStick(&s, &c, SCVec3Make(0, 0, 100), 4, true);       // turning left at 100 deg/s
    SCGyroStickOutput(&s, &c, &x, &y);
    CHECK_NEAR(x, -0.5, 1e-6); CHECK_NEAR(y, 0, 1e-6);

    runStick(&s, &c, SCVec3Make(100, 0, 0), 4, true);       // far edge rising
    SCGyroStickOutput(&s, &c, &x, &y);
    CHECK_NEAR(x, 0, 1e-6); CHECK_NEAR(y, 0.5, 1e-6);

    runStick(&s, &c, SCVec3Make(0, 0, -1000), 4, true);     // saturates
    SCGyroStickOutput(&s, &c, &x, &y);
    CHECK_NEAR(x, 1.0, 1e-6);

    // Nothing new since the last output: repeat it, do not drop to zero.
    SCGyroStickOutput(&s, &c, &x, &y);
    CHECK_NEAR(x, 1.0, 1e-6);

    // Inactive samples count as no rotation.
    runStick(&s, &c, SCVec3Make(0, 0, 100), 4, false);
    SCGyroStickOutput(&s, &c, &x, &y);
    CHECK_NEAR(x, 0, 1e-6); CHECK_NEAR(y, 0, 1e-6);

    // The poll rate must not change how far the camera turns: the same 0.4 s of motion read
    // in one go or in ten pieces integrates to the same total.
    SCGyroStick a, b;
    SCGyroStickReset(&a); SCGyroStickReset(&b);
    runStick(&a, &c, SCVec3Make(0, 0, 60), 100, true);
    SCGyroStickOutput(&a, &c, &x, &y);
    double totalOnce = x * 0.4, totalPieces = 0;
    for (int i = 0; i < 10; i++) {
        runStick(&b, &c, SCVec3Make(0, 0, 60), 10, true);
        SCGyroStickOutput(&b, &c, &x, &y);
        totalPieces += x * 0.04;
    }
    CHECK_NEAR(totalOnce, totalPieces, 1e-6);

    // Dead zone, minimum output, inversion, roll steering.
    c = plainStick(); c.deadZoneDps = 5;
    SCGyroStickReset(&s);
    runStick(&s, &c, SCVec3Make(0, 0, 4), 4, true);
    SCGyroStickOutput(&s, &c, &x, &y);
    CHECK(x == 0 && y == 0);

    c = plainStick(); c.minOutput = 0.2;
    SCGyroStickReset(&s);
    runStick(&s, &c, SCVec3Make(0, 0, 20), 4, true);        // n = 0.1 -> 0.2 + 0.8 * 0.1
    SCGyroStickOutput(&s, &c, &x, &y);
    CHECK_NEAR(x, -0.28, 1e-6);

    // The minimum output is ramped in over the first 4 deg/s past the dead zone, so a hand
    // that is barely moving does not jump to it.
    c = plainStick(); c.minOutput = 0.2; c.deadZoneDps = 2;
    SCGyroStickReset(&s);
    runStick(&s, &c, SCVec3Make(0, 0, 3), 4, true);         // 1 deg/s past: a quarter of it
    SCGyroStickOutput(&s, &c, &x, &y);
    CHECK_NEAR(x, -(0.2 * 0.25 + 0.8 * (1.0 / 200)), 1e-6);
    SCGyroStickReset(&s);
    runStick(&s, &c, SCVec3Make(0, 0, 2.001), 4, true);     // just past: nearly nothing
    SCGyroStickOutput(&s, &c, &x, &y);
    CHECK(x <= 0 && x > -0.001);

    c = plainStick(); c.invertX = true; c.invertY = true;
    SCGyroStickReset(&s);
    runStick(&s, &c, SCVec3Make(100, 0, 100), 4, true);
    SCGyroStickOutput(&s, &c, &x, &y);
    CHECK(x > 0 && y < 0);

    c = plainStick(); c.useRollForYaw = true;
    SCGyroStickReset(&s);
    runStick(&s, &c, SCVec3Make(0, 100, 50), 4, true);      // yaw ignored, roll steers
    SCGyroStickOutput(&s, &c, &x, &y);
    CHECK_NEAR(x, 0.5, 1e-6);

    // Smoothing approaches the target without overshoot.
    c = plainStick(); c.smoothing = 0.5;
    SCGyroStickReset(&s);
    double previous = 0;
    for (int i = 0; i < 20; i++) {
        runStick(&s, &c, SCVec3Make(0, 0, -100), 2, true);
        SCGyroStickOutput(&s, &c, &x, &y);
        CHECK(x >= previous - 1e-9 && x <= 0.5 + 1e-6);
        previous = x;
    }
    CHECK_NEAR(x, 0.5, 1e-3);
}

int main(void) {
    testParseLayoutA();
    testParseLayoutB();
    testParseRejects();
    testEncodeRoundTrip();
    testTimestampDelta();
    testFeatures();
    testRumbleAndBattery();
    testScale();
    testAxisMaps();
    testAxisMapRates();
    testScreenToDevice();
    testSticks();
    testTriggers();
    testFusion();
    testGyroBias();
    testPadSwipe();
    testPadOther();
    testRemap();
    testPadFeel();
    testHapticPatterns();
    testGyroBiasSteadyTurn();
    testGyroStick();
    printf("%d checks, %d failed\n", gChecks, gFailures);
    return gFailures ? 1 : 0;
}
