// SCMath — see SCMath.h.

#include "SCMath.h"
#include "SCProtocol.h"

#include <ctype.h>
#include <math.h>
#include <stddef.h>
#include <string.h>

static inline double clampd(double v, double lo, double hi) { return v < lo ? lo : (v > hi ? hi : v); }

double SCVec3Length(SCVec3 v) { return sqrt(v.x * v.x + v.y * v.y + v.z * v.z); }

static inline SCVec3 cross(SCVec3 a, SCVec3 b) {
    return SCVec3Make(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x);
}

#pragma mark - Axis maps

bool SCAxisMapParse(const char *text, SCAxisMap *out) {
    if (!text || !out || strlen(text) != 6) return false;
    SCAxisMap map;
    bool used[3] = { false, false, false };
    for (int i = 0; i < 3; i++) {
        char sign = text[2 * i];
        int axis = tolower((unsigned char)text[2 * i + 1]) - 'x';
        if ((sign != '+' && sign != '-') || axis < 0 || axis > 2 || used[axis]) return false;
        used[axis] = true;
        map.index[i] = (int8_t)axis;
        map.sign[i] = sign == '+' ? 1 : -1;
    }
    *out = map;
    return true;
}

SCVec3 SCAxisMapApply(SCAxisMap map, SCVec3 v) {
    const double in[3] = { v.x, v.y, v.z };
    return SCVec3Make(map.sign[0] * in[map.index[0]],
                      map.sign[1] * in[map.index[1]],
                      map.sign[2] * in[map.index[2]]);
}

SCVec3 SCScreenToDevice(SCVec3 s, SCOrientation orientation) {
    // The device frame is fixed to the hardware (x towards the portrait right edge, y towards
    // the portrait top). Each case expresses the screen axes in that frame.
    switch (orientation) {
        case SCOrientationPortraitUpsideDown: return SCVec3Make(-s.x, -s.y, s.z);
        case SCOrientationLandscapeRight:     return SCVec3Make( s.y, -s.x, s.z);
        case SCOrientationLandscapeLeft:      return SCVec3Make(-s.y,  s.x, s.z);
        case SCOrientationPortrait:
        default:                              return s;
    }
}

int SCAxisMapDeterminant(SCAxisMap map) {
    // The three cyclic orders are the even permutations.
    bool even = (map.index[0] + 1) % 3 == map.index[1];
    return (even ? 1 : -1) * map.sign[0] * map.sign[1] * map.sign[2];
}

SCVec3 SCAxisMapApplyToRate(SCAxisMap map, SCVec3 rate) {
    SCVec3 v = SCAxisMapApply(map, rate);
    double d = SCAxisMapDeterminant(map);
    return SCVec3Make(d * v.x, d * v.y, d * v.z);
}

#pragma mark - Sticks and triggers

void SCNormalizeStick(int16_t rawX, int16_t rawY, double deadZone, float *outX, float *outY) {
    double x = clampd(rawX / 32767.0, -1.0, 1.0);
    double y = clampd(rawY / 32767.0, -1.0, 1.0);
    double magnitude = sqrt(x * x + y * y);
    deadZone = clampd(deadZone, 0.0, 0.9);

    if (magnitude <= deadZone || magnitude == 0.0) {
        *outX = 0; *outY = 0;
        return;
    }
    // Rescale so the output starts at zero at the edge of the dead zone instead of jumping.
    double scale = (magnitude - deadZone) / (1.0 - deadZone) / magnitude;
    *outX = (float)clampd(x * scale, -1.0, 1.0);
    *outY = (float)clampd(y * scale, -1.0, 1.0);
}

float SCNormalizeTrigger(int16_t raw, bool fullyPulled, double floor) {
    if (fullyPulled) return 1.0f;
    double v = clampd(raw / 32767.0, 0.0, 1.0);
    return v < floor ? 0.0f : (float)v;
}

#pragma mark - Fusion

// q is (x, y, z, w). The third row of its rotation matrix is the reference "up" axis
// expressed in the body frame.
static SCVec3 upInBody(SCQuat q) {
    return SCVec3Make(2.0 * (q.x * q.z - q.w * q.y),
                      2.0 * (q.y * q.z + q.w * q.x),
                      1.0 - 2.0 * (q.x * q.x + q.y * q.y));
}

static SCQuat normalizeQuat(SCQuat q) {
    double n = sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w);
    if (n < 1e-12) { SCQuat identity = { 0, 0, 0, 1 }; return identity; }
    SCQuat r = { q.x / n, q.y / n, q.z / n, q.w / n };
    return r;
}

// The rotation with the smallest angle whose "up in body" equals `up` (a unit vector).
static SCQuat quatFromUp(SCVec3 up) {
    if (up.z < -0.999999) { SCQuat flipped = { 1, 0, 0, 0 }; return flipped; }
    SCQuat q = { up.y, -up.x, 0.0, 1.0 + up.z };
    return normalizeQuat(q);
}

static const double kFusionStartGraceSeconds = 0.5;
static const double kFusionMinDirectionG     = 0.2;

void SCFusionReset(SCFusion *fusion) {
    SCQuat identity = { 0, 0, 0, 1 };
    fusion->q = identity;
    fusion->initialised = false;
    fusion->waited = 0.0;
}

SCVec3 SCFusionGravity(const SCFusion *fusion) {
    SCVec3 up = upInBody(fusion->q);
    return SCVec3Make(-up.x, -up.y, -up.z);
}

void SCFusionUpdate(SCFusion *fusion, SCVec3 rate, SCVec3 accel, double dt, double kp) {
    double accelMagnitude = SCVec3Length(accel);
    // Only trust the accelerometer as a gravity reference when it reads about 1 G, i.e. the
    // controller is not being shaken.
    bool accelUsable = accelMagnitude > 0.7 && accelMagnitude < 1.3;

    if (!fusion->initialised) {
        if (!accelUsable) {
            // Do not wait for ever: with a mis-scaled accelerometer no reading would ever
            // qualify and the orientation would stay frozen. Its direction is still right
            // whatever its scale, so start from that.
            fusion->waited += dt > 0.0 ? dt : 0.0;
            if (fusion->waited < kFusionStartGraceSeconds) return;
            if (accelMagnitude < kFusionMinDirectionG) {
                fusion->initialised = true;     // nothing to go by: level, gyro only
                return;
            }
        }
        SCVec3 down = SCVec3Make(accel.x / accelMagnitude, accel.y / accelMagnitude, accel.z / accelMagnitude);
        fusion->q = quatFromUp(SCVec3Make(-down.x, -down.y, -down.z));
        fusion->initialised = true;
        return;
    }
    if (dt <= 0.0) return;

    SCVec3 w = rate;
    if (accelUsable && kp > 0.0) {
        SCVec3 measuredDown = SCVec3Make(accel.x / accelMagnitude, accel.y / accelMagnitude, accel.z / accelMagnitude);
        SCVec3 error = cross(measuredDown, SCFusionGravity(fusion));
        w.x += kp * error.x; w.y += kp * error.y; w.z += kp * error.z;
    }

    // q += 0.5 * dt * (q * (w, 0)), Hamilton product.
    SCQuat q = fusion->q;
    SCQuat dq = {
        q.w * w.x + q.y * w.z - q.z * w.y,
        q.w * w.y + q.z * w.x - q.x * w.z,
        q.w * w.z + q.x * w.y - q.y * w.x,
        -q.x * w.x - q.y * w.y - q.z * w.z,
    };
    q.x += 0.5 * dt * dq.x; q.y += 0.5 * dt * dq.y; q.z += 0.5 * dt * dq.z; q.w += 0.5 * dt * dq.w;
    fusion->q = normalizeQuat(q);
}

#pragma mark - Gyro bias

// A window counts as "still" while every sample stays within this many deg/s of the first
// one and the accelerometer reads 1 G within the tolerance below.
static const double kStillRateToleranceDps = 1.0;
static const double kStillAccelToleranceG  = 0.15;  // wide: the direction test below does the real work
static const double kStillWindowSeconds    = 1.5;
// ... and its direction stays within this of the window's first reading. A tilt of 2 deg/s
// moves it by 0.05 G over a window; sensor noise is a few thousandths.
static const double kStillAccelDriftG      = 0.03;
// A real zero offset is a few deg/s at most on any one axis; anything larger is a steady rotation.
static const double kMaxPlausibleBiasDps   = 5.0;
// A new estimate this close to the current one is accepted at once (ordinary drift).
static const double kBiasAgreeDps          = 1.0;

void SCGyroBiasReset(SCGyroBias *state) { memset(state, 0, sizeof(*state)); }

static double distance(SCVec3 a, SCVec3 b) {
    return SCVec3Length(SCVec3Make(a.x - b.x, a.y - b.y, a.z - b.z));
}

SCVec3 SCGyroBiasUpdate(SCGyroBias *state, SCVec3 r, SCVec3 accel, double dt) {
    bool still = fabs(SCVec3Length(accel) - 1.0) < kStillAccelToleranceG;
    if (still && state->samples > 0) {
        still = fabs(r.x - state->reference.x) < kStillRateToleranceDps &&
                fabs(r.y - state->reference.y) < kStillRateToleranceDps &&
                fabs(r.z - state->reference.z) < kStillRateToleranceDps &&
                distance(accel, state->referenceAccel) < kStillAccelDriftG;
    }

    if (!still) {
        state->samples = 0;
        state->stillSeconds = 0;
        state->hasCandidate = false;    // "two windows in a row" means without movement between
    } else {
        if (state->samples == 0) {
            state->reference = r;
            state->referenceAccel = accel;
            state->sum = SCVec3Make(0, 0, 0);
        }
        state->sum.x += r.x; state->sum.y += r.y; state->sum.z += r.z;
        state->samples++;
        state->stillSeconds += dt > 0 ? dt : 0;

        if (state->stillSeconds >= kStillWindowSeconds) {
            SCVec3 mean = SCVec3Make(state->sum.x / state->samples, state->sum.y / state->samples,
                                     state->sum.z / state->samples);
            bool tooLarge = fabs(mean.x) >= kMaxPlausibleBiasDps || fabs(mean.y) >= kMaxPlausibleBiasDps ||
                            fabs(mean.z) >= kMaxPlausibleBiasDps;
            // How much proof a window needs depends on what it claims. A small first value,
            // a small change, or a return to the value that was in force before the last
            // jump is what drift and correction look like. A large first value or a jump
            // away from the known one is what a slow steady turn looks like, and is
            // believed only if the next window says the same.
            bool nearCurrent = state->hasBias && distance(mean, state->bias) < kBiasAgreeDps;
            bool nearPrevious = distance(mean, state->previous) < kBiasAgreeDps;
            if (tooLarge) {
                state->rejectedCount++;
                state->lastRejected = mean;
                state->hasCandidate = false;
            } else if (nearCurrent || nearPrevious) {
                state->bias = mean;
                state->hasBias = true;
                state->hasCandidate = false;
                state->learnCount++;
            } else if (state->hasCandidate && distance(mean, state->candidate) < kBiasAgreeDps) {
                if (state->hasBias) state->previous = state->bias;
                state->bias = mean;
                state->hasBias = true;
                state->hasCandidate = false;
                state->learnCount++;
            } else {
                state->candidate = mean;
                state->hasCandidate = true;
            }
            state->samples = 0;     // start the next window so the estimate keeps tracking
            state->stillSeconds = 0;
        }
    }
    return SCVec3Make(r.x - state->bias.x, r.y - state->bias.y, r.z - state->bias.z);
}

#pragma mark - Gyro to right stick

// The minimum output reaches its full value this many deg/s above the dead zone.
static const double kMinOutputRampDps = 4.0;

void SCGyroStickReset(SCGyroStick *state) { memset(state, 0, sizeof(*state)); }

void SCGyroStickAccumulate(SCGyroStick *state, const SCGyroStickConfig *config,
                           SCVec3 rateDps, double dt, bool active) {
    if (dt <= 0.0) return;
    state->seconds += dt;
    if (!active) return;
    double steer = config->useRollForYaw ? -rateDps.y : rateDps.z;
    state->yawDegrees   += steer * dt;
    state->pitchDegrees += rateDps.x * dt;
}

void SCGyroStickOutput(SCGyroStick *state, const SCGyroStickConfig *config, float *outX, float *outY) {
    if (state->seconds <= 0.0) {
        *outX = (float)state->lastX;
        *outY = (float)state->lastY;
        return;
    }

    double yawRate   = state->yawDegrees / state->seconds;
    double pitchRate = state->pitchDegrees / state->seconds;
    state->yawDegrees = state->pitchDegrees = state->seconds = 0.0;

    double x = 0.0, y = 0.0;
    double magnitude = sqrt(yawRate * yawRate + pitchRate * pitchRate);
    double deadZone = config->deadZoneDps > 0 ? config->deadZoneDps : 0.0;
    double fullScale = config->fullScaleDps > 1.0 ? config->fullScaleDps : 1.0;

    if (magnitude > deadZone) {
        double n = clampd((magnitude - deadZone) / fullScale, 0.0, 1.0);
        if (config->curve > 0.0 && config->curve != 1.0) n = pow(n, config->curve);
        double minOutput = clampd(config->minOutput, 0.0, 0.95);
        double ramp = clampd((magnitude - deadZone) / kMinOutputRampDps, 0.0, 1.0);
        double deflection = minOutput * ramp + (1.0 - minOutput) * n;
        // Turning left (positive yaw) pushes the stick left; raising the far edge pushes it up.
        x = -yawRate / magnitude * deflection;
        y =  pitchRate / magnitude * deflection;
    }
    if (config->invertX) x = -x;
    if (config->invertY) y = -y;

    double s = clampd(config->smoothing, 0.0, 0.95);
    x = state->lastX * s + x * (1.0 - s);
    y = state->lastY * s + y * (1.0 - s);
    if (fabs(x) < 1e-4) x = 0.0;
    if (fabs(y) < 1e-4) y = 0.0;
    state->lastX = x;
    state->lastY = y;
    *outX = (float)clampd(x, -1.0, 1.0);
    *outY = (float)clampd(y, -1.0, 1.0);
}

#pragma mark - Trackpads

static const double kSwipeDeadFraction = 0.1;   // of the radius
static const double kSwipeFullFraction = 0.8;   // full tilt here; the thumb may still go to the radius
static const double kSwipeDeadFloor    = 0.03;  // pad units: never smaller than this

void SCPadSwipeReset(SCPadSwipe *state) { memset(state, 0, sizeof(*state)); }

static const int kSwipeLostReportsKept = 2;     // a touch gone for this many reports may still be the same one

void SCPadSwipeUpdate(SCPadSwipe *state, bool touching, double x, double y, double radius,
                      float *outX, float *outY) {
    *outX = 0; *outY = 0;
    if (!(radius > 1e-6)) radius = 1e-6;
    if (touching && (!isfinite(x) || !isfinite(y))) { SCPadSwipeReset(state); return; }
    if (!touching) {
        if (state->active && ++state->lostReports > kSwipeLostReportsKept) SCPadSwipeReset(state);
        return;
    }
    if (state->active && state->lostReports > 0) {
        // Back after a short gap: the same touch only if the thumb is still near.
        double gx = x - state->lastX, gy = y - state->lastY;
        if (sqrt(gx * gx + gy * gy) > radius) SCPadSwipeReset(state);
        else state->lostReports = 0;
    }
    if (!state->active) {                       // the thumb just landed: that is the centre
        if (x == 0.0 && y == 0.0) return;       // ...unless this is a placeholder before the first real sample
        state->active = true;
        state->cx = x; state->cy = y;
        state->lastX = x; state->lastY = y;
        state->lostReports = 0;
        return;
    }
    state->lastX = x; state->lastY = y;
    double dx = x - state->cx, dy = y - state->cy, d = sqrt(dx * dx + dy * dy);
    if (d > radius) {                           // drag the centre along behind the thumb
        state->cx = x - dx * radius / d;
        state->cy = y - dy * radius / d;
        dx = x - state->cx; dy = y - state->cy; d = radius;
    }
    // The dead zone has a floor, so that a small radius does not turn a resting thumb's
    // jitter into flicks of the stick.
    double dz = fmax(radius * kSwipeDeadFraction, kSwipeDeadFloor), full = fmax(radius * kSwipeFullFraction, dz * 2);
    if (d <= dz) return;
    double m = fmin((d - dz) / (full - dz), 1.0) / d;
    *outX = (float)clampd(dx * m, -1.0, 1.0);
    *outY = (float)clampd(dy * m, -1.0, 1.0);
}

void SCPadAbsolute(bool touching, double x, double y, double deadZone, float *outX, float *outY) {
    *outX = 0; *outY = 0;
    if (!touching || !isfinite(x) || !isfinite(y)) return;
    if (fabs(x) < deadZone && fabs(y) < deadZone) return;
    *outX = (float)clampd(x, -1.0, 1.0);
    *outY = (float)clampd(y, -1.0, 1.0);
}

uint32_t SCPadDpad(bool touching, double x, double y, double threshold) {
    if (!touching || !isfinite(x) || !isfinite(y)) return 0;
    if (sqrt(x * x + y * y) <= threshold) return 0;
    // Eight sectors of 45 degrees, as nxnative's touch d-pad does: a direction is pressed
    // within 22.5 degrees of its axis, a diagonal in between, at any distance from the centre.
    static const uint32_t sectors[8] = {
        SC_BTN_DPAD_RIGHT, SC_BTN_DPAD_RIGHT | SC_BTN_DPAD_UP, SC_BTN_DPAD_UP, SC_BTN_DPAD_UP | SC_BTN_DPAD_LEFT,
        SC_BTN_DPAD_LEFT, SC_BTN_DPAD_LEFT | SC_BTN_DPAD_DOWN, SC_BTN_DPAD_DOWN, SC_BTN_DPAD_DOWN | SC_BTN_DPAD_RIGHT,
    };
    int sector = (int)lround(atan2(y, x) / (M_PI / 4.0));
    return sectors[((sector % 8) + 8) % 8];
}

float SCStronger(float a, float b) { return fabsf(b) > fabsf(a) ? b : a; }

#pragma mark - Trackpad feel

void SCPadFeelReset(SCPadFeel *state) { memset(state, 0, sizeof(*state)); }

SCPadFeelEvent SCPadFeelUpdate(SCPadFeel *state, bool touching, bool clicked, double x, double y,
                               bool ticks, uint32_t dpad, double tickDistance) {
    SCPadFeelEvent event = SCPadFeelNone;
    // A click is what the thumb feels most: it wins over a tick in the same report.
    if (clicked != state->clicked) {
        event = clicked ? SCPadFeelPress : SCPadFeelRelease;
        state->clicked = clicked;
    }
    if (!touching || !isfinite(x) || !isfinite(y)) {
        if (state->dpad && event == SCPadFeelNone) event = SCPadFeelTick;     // a direction let go
        state->touching = false;
        state->hasPosition = false;
        state->travelled = 0;
        state->dpad = 0;
        return event;
    }
    // A tick whenever a direction turns on or off, as Steam's d-pad does ("Haptics are sent
    // when the input turns on or off"): into a diagonal, back out of it, and letting go.
    if (dpad != state->dpad && event == SCPadFeelNone) event = SCPadFeelTick;
    state->dpad = dpad;
    // (0, 0) on a touch-down is the placeholder some reports carry (see SCPadSwipeUpdate).
    bool placeholder = !state->hasPosition && x == 0.0 && y == 0.0;
    if (state->hasPosition && ticks && tickDistance > 0) {
        double dx = x - state->lastX, dy = y - state->lastY;
        state->travelled += sqrt(dx * dx + dy * dy);
        if (state->travelled >= tickDistance) {
            if (event == SCPadFeelNone) event = SCPadFeelTick;
            // One tick per report at most; a fast swipe does not queue a burst.
            state->travelled = fmod(state->travelled, tickDistance);
        }
    }
    if (!placeholder) {
        state->lastX = x; state->lastY = y;
        state->hasPosition = true;
    }
    state->touching = true;
    return event;
}

#pragma mark - Haptic patterns

static double controlAt(const SCHapticPoint *points, int count, double t, double fallback) {
    if (count <= 0 || t < points[0].time) return fallback;
    for (int i = 1; i < count; i++) {
        if (t < points[i].time) {
            double span = points[i].time - points[i - 1].time;
            double f = span > 0 ? (t - points[i - 1].time) / span : 1.0;
            return points[i - 1].value + (points[i].value - points[i - 1].value) * f;
        }
    }
    return points[count - 1].value;
}

void SCHapticSample(const SCHapticEvent *events, int eventCount,
                    const SCHapticPoint *intensityControl, int intensityCount,
                    const SCHapticPoint *sharpnessControl, int sharpnessCount,
                    double t, double *intensity, double *sharpness) {
    double best = 0, bestSharpness = 0;
    for (int i = 0; i < eventCount; i++) {
        const SCHapticEvent *e = &events[i];
        if (t < e->time || t >= e->time + e->duration) continue;
        if (e->intensity > best) { best = e->intensity; bestSharpness = e->sharpness; }
    }
    double scale = clampd(controlAt(intensityControl, intensityCount, t, 1.0), 0.0, 1.0);
    double shift = controlAt(sharpnessControl, sharpnessCount, t, 0.0);
    *intensity = clampd(best * scale, 0.0, 1.0);
    *sharpness = clampd(bestSharpness + shift, 0.0, 1.0);
}

double SCHapticPatternDuration(const SCHapticEvent *events, int eventCount) {
    double end = 0;
    for (int i = 0; i < eventCount; i++) end = fmax(end, events[i].time + events[i].duration);
    return end;
}

void SCHapticMotors(double intensity, double sharpness, double *left, double *right) {
    intensity = clampd(intensity, 0.0, 1.0);
    sharpness = clampd(sharpness, 0.0, 1.0);
    *left  = intensity * (1.0 - 0.5 * sharpness);
    *right = intensity * (0.5 + 0.5 * sharpness);
}

#pragma mark - Button remapping

uint32_t SCRemapButtons(uint32_t buttons, const SCButtonRemap *remaps, int count) {
    uint32_t cleared = 0, added = 0;
    for (int i = 0; i < count; i++) {
        if (!(buttons & remaps[i].source)) continue;
        if (!remaps[i].keepSource) cleared |= remaps[i].source;
        added |= remaps[i].target;
    }
    return (buttons & ~cleared) | added;
}
