// SCMath — the numeric part of the tweak: axis maps, stick/trigger normalisation,
// gravity/attitude fusion, gyro bias tracking and the gyro-to-right-stick mapper.
//
// Plain C and free of global state, so every piece is unit-tested on the Mac.

#ifndef SC_MATH_H
#define SC_MATH_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct { double x, y, z; } SCVec3;
typedef struct { double x, y, z, w; } SCQuat;

static inline SCVec3 SCVec3Make(double x, double y, double z) { SCVec3 v = { x, y, z }; return v; }
double SCVec3Length(SCVec3 v);

#pragma mark - Axis maps

// A signed permutation of the axes, written like "+x+z-y": output x = +input x,
// output y = +input z, output z = -input y.
typedef struct {
    int8_t index[3];    // which input axis feeds output axis i (0, 1, 2)
    int8_t sign[3];     // +1 or -1
} SCAxisMap;

// Parses "+x-z+y" (case-insensitive, signs required). Returns false and leaves `out`
// untouched if the text is not a signed permutation of x, y, z.
bool SCAxisMapParse(const char *text, SCAxisMap *out);
SCVec3 SCAxisMapApply(SCAxisMap map, SCVec3 v);

// +1 if the map is a rotation, -1 if it also mirrors (an odd number of sign flips on top
// of a rotation). An acceleration map mirrors when it also changes the sign convention
// ("points down at rest" against "points up at rest").
int SCAxisMapDeterminant(SCAxisMap map);

// How a rotation rate transforms under a map that was written for ordinary vectors: the
// same axes, with the mirroring taken out.
SCVec3 SCAxisMapApplyToRate(SCAxisMap map, SCVec3 rate);

// Interface orientation of the host screen, in UIInterfaceOrientation numbering.
// (Note the UIKit quirk: LandscapeRight is 3 and LandscapeLeft is 4.)
typedef enum {
    SCOrientationPortrait           = 1,
    SCOrientationPortraitUpsideDown = 2,
    SCOrientationLandscapeRight     = 3,    // home indicator on the right, device top points left
    SCOrientationLandscapeLeft      = 4,    // home indicator on the left, device top points right
} SCOrientation;

// Rotates a vector from the "virtual screen" frame (x right, y up, z towards the player,
// as the player sees the screen) into the portrait device frame that CoreMotion reports in.
SCVec3 SCScreenToDevice(SCVec3 screen, SCOrientation orientation);

#pragma mark - Sticks and triggers

// Radial dead zone with rescale. Inputs are raw s16; outputs are -1..1.
void SCNormalizeStick(int16_t rawX, int16_t rawY, double deadZone, float *outX, float *outY);

// 0..1, snapped to 0 below `floor`, forced to 1 when `fullyPulled`.
float SCNormalizeTrigger(int16_t raw, bool fullyPulled, double floor);

#pragma mark - Fusion

// Complementary filter that tracks gravity and attitude from gyro + accelerometer.
// Yaw is free (it drifts), which is what CMAttitudeReferenceFrameXArbitraryZVertical means.
typedef struct {
    SCQuat q;           // body-to-reference rotation
    bool   initialised;
    double waited;      // seconds spent waiting for a usable accelerometer reading
} SCFusion;

void SCFusionReset(SCFusion *fusion);

// `rate` in rad/s and `accel` in G, both in the body frame the caller wants results in.
// `accel` follows the CoreMotion sign convention: a device at rest reads -gravity direction
// times 1 G, i.e. the vector points DOWN. `kp` is the accelerometer correction gain.
//
// The filter starts from the first accelerometer reading of about 1 G. If none comes within
// half a second (a mis-scaled accelerometer), it starts from the direction of whatever the
// accelerometer reads, or level if that is nearly zero, and integrates the gyro alone.
void SCFusionUpdate(SCFusion *fusion, SCVec3 rate, SCVec3 accel, double dt, double kp);

// Unit vector pointing down, in the body frame. (0, 0, -1) before the first update.
SCVec3 SCFusionGravity(const SCFusion *fusion);

#pragma mark - Gyro bias

// Learns the gyro's zero offset while the controller is lying still.
typedef struct {
    SCVec3 bias;            // deg/s, subtract from readings
    bool   hasBias;
    // Window of consecutive "still" samples being averaged.
    SCVec3 reference;       // first sample of the window
    SCVec3 referenceAccel;  // and the accelerometer reading that went with it
    SCVec3 sum;
    double stillSeconds;
    int    samples;
    // A later window that disagrees with the learned bias is only believed when the next
    // window says the same: a slow steady turn rarely lasts two windows.
    SCVec3 candidate;
    bool   hasCandidate;
    // The value in force before the last such change (zero before the first). Going back
    // to it needs one window only: that is how a wrongly learned pan is undone.
    SCVec3 previous;
    // For the log.
    int    learnCount;      // times `bias` was set or changed
    int    rejectedCount;   // still windows whose mean was too large to be a zero offset
    SCVec3 lastRejected;
} SCGyroBias;

void SCGyroBiasReset(SCGyroBias *state);

// Feed every sample (deg/s, accelerometer in G in the same frame). Returns the
// bias-corrected rate. "Still" means the rate is steady, the accelerometer reads about 1 G
// and its direction does not move: a slow tilt changes the direction even when the gyro
// reading stays perfectly constant.
SCVec3 SCGyroBiasUpdate(SCGyroBias *state, SCVec3 rateDps, SCVec3 accelG, double dt);

#pragma mark - Gyro to right stick

// Turns angular velocity into a stick deflection: games treat the right stick as a turn
// rate, so deflection proportional to gyro rate makes the camera follow the controller.
typedef struct {
    double fullScaleDps;    // rate that produces full deflection
    double deadZoneDps;     // rates below this produce nothing
    double minOutput;       // deflection added once the rate is past the dead zone, to get
                            // past the game's own stick dead zone (0..1). It is ramped in
                            // over the first few deg/s so a trembling hand does not twitch.
    double curve;           // exponent applied to the normalised rate (1 = linear)
    double smoothing;       // 0 = none .. <1, exponential smoothing factor per output
    bool   invertX, invertY;
    bool   useRollForYaw;   // steer with roll (tilt) instead of yaw (turn)
} SCGyroStickConfig;

typedef struct {
    double yawDegrees, pitchDegrees;    // rotation accumulated since the last output
    double seconds;                     // time accumulated since the last output
    double lastX, lastY;                // previous output, for smoothing
} SCGyroStick;

void SCGyroStickReset(SCGyroStick *state);

// Accumulates one IMU sample. `rateDps` is in the raw controller frame:
// x = pitch (far edge rising is positive), y = roll, z = yaw (turning left is positive).
// When `active` is false the sample counts as no rotation, so the output falls to zero.
void SCGyroStickAccumulate(SCGyroStick *state, const SCGyroStickConfig *config,
                           SCVec3 rateDps, double dt, bool active);

// Produces the deflection for everything accumulated since the previous call and clears the
// accumulator; if nothing was accumulated it repeats the previous output. Averaging over the
// interval keeps the total rotation the same whatever rate the caller polls at.
// Outputs are -1..1, +x right, +y up. Turning the controller left gives -x, raising its far
// edge gives +y.
void SCGyroStickOutput(SCGyroStick *state, const SCGyroStickConfig *config, float *outX, float *outY);

#pragma mark - Trackpads

// A trackpad used as a stick that floats: the stick's centre is wherever the thumb lands,
// and once the thumb has moved further than `radius` from it the centre is dragged along,
// so that reversing direction answers at once instead of first travelling back across the
// pad. Deflection rises from 0 at a tenth of the radius to full at eight tenths. This is
// the right-stick model of nxnative's touch controls (the source NX2Apple derives from),
// applied to the controller's trackpad instead of the screen.
typedef struct {
    bool   active;          // a touch is being followed
    double cx, cy;          // the stick's centre, in pad units
    double lastX, lastY;    // the thumb's last position
    int    lostReports;     // reports since the touch was lost (0 while touching)
} SCPadSwipe;

void SCPadSwipeReset(SCPadSwipe *state);

// One trackpad report. `x`, `y` in -1..1 (+y up), meaningful only while `touching`.
// `radius` in the same units (the pad is 2 wide). Outputs -1..1, +y up; 0 when not touching.
// A touch that disappears for one or two reports and comes back near where it was is the
// same touch (the sensor can drop a report): the stick reads 0 meanwhile and then carries
// on from its old centre instead of landing anew. A first touching report at exactly
// (0, 0) is taken for a placeholder and the next one becomes the landing point.
void SCPadSwipeUpdate(SCPadSwipe *state, bool touching, double x, double y, double radius,
                      float *outX, float *outY);

// A trackpad used as a stick by position: the centre of the pad is the stick's centre.
// Positions within `deadZone` of the centre on both axes read 0.
void SCPadAbsolute(bool touching, double x, double y, double deadZone, float *outX, float *outY);

// A trackpad used as a d-pad: nothing within `threshold` of the centre, beyond it one of
// eight 45-degree sectors (four directions, four diagonals). Returns SC_BTN_DPAD_* bits.
uint32_t SCPadDpad(bool touching, double x, double y, double threshold);

// Of a stick's own value and a second source, per axis the one further from centre.
float SCStronger(float a, float b);

#pragma mark - Trackpad feel

// The firmware gives the trackpads their own haptics (a click when pressed, ticks while a
// thumb slides) only in lizard mode, which the tweak switches off. This decides when to
// send those pulses instead, from one trackpad's reports.
typedef enum {
    SCPadFeelNone,
    SCPadFeelTick,          // the thumb slid another `tickDistance`, or a d-pad direction turned on or off
    SCPadFeelPress,         // the pad was clicked down
    SCPadFeelRelease,       // and let go
} SCPadFeelEvent;

typedef struct {
    bool   touching, clicked, hasPosition;
    double lastX, lastY;
    double travelled;       // since the last tick
    uint32_t dpad;          // the d-pad directions last reported for this pad
} SCPadFeel;

void SCPadFeelReset(SCPadFeel *state);

// One report for one pad. `ticks` is whether movement ticks are wanted (the pad is a stick
// or a swipe stick); `dpad` the directions this pad presses in d-pad mode (0 otherwise).
SCPadFeelEvent SCPadFeelUpdate(SCPadFeel *state, bool touching, bool clicked, double x, double y,
                               bool ticks, uint32_t dpad, double tickDistance);

#pragma mark - Haptic patterns

// What a CoreHaptics pattern asks for, reduced to what two rumble motors can do. Times in
// seconds from the pattern's start; intensity and sharpness 0..1.
typedef struct {
    double time, duration;  // a transient's duration is SC_HAPTIC_TRANSIENT_SECONDS
    double intensity, sharpness;
} SCHapticEvent;

#define SC_HAPTIC_TRANSIENT_SECONDS 0.06

typedef struct { double time, value; } SCHapticPoint;

// Intensity and sharpness at `t`: the strongest event playing then, scaled by the intensity
// control (a step or curve of multipliers, default 1) and shifted by the sharpness control
// (default 0). `intensityControl` and `sharpnessControl` are sorted by time and may be
// empty; between points the value is interpolated linearly, before the first point it is
// the default and after the last point it stays.
void SCHapticSample(const SCHapticEvent *events, int eventCount,
                    const SCHapticPoint *intensityControl, int intensityCount,
                    const SCHapticPoint *sharpnessControl, int sharpnessCount,
                    double t, double *intensity, double *sharpness);

// When the last event has ended.
double SCHapticPatternDuration(const SCHapticEvent *events, int eventCount);

// Two motor strengths 0..1 for an intensity and sharpness: the left motor is the heavy
// one and takes the dull part, the right the sharp part.
void SCHapticMotors(double intensity, double sharpness, double *left, double *right);

#pragma mark - Button remapping

// One extra control (a back button, a trackpad click) and what it presses instead.
typedef struct {
    uint32_t source;        // SC_BTN_* bit
    uint32_t target;        // SC_BTN_* bits to press instead (0 = nothing)
    bool     keepSource;    // also keep the source bit (the control's own element)
} SCButtonRemap;

uint32_t SCRemapButtons(uint32_t buttons, const SCButtonRemap *remaps, int count);

#ifdef __cplusplus
}
#endif

#endif
