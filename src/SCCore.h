// SCCore — the hub. Transports push raw notifications in; the GameController and CoreMotion
// layers pull processed state out.
//
//   SCBLE / SCSynthetic ──raw bytes──▶ SCCore ──▶ SCGameController (fake GCController)
//                                             └─▶ SCMotion        (CMMotionManager)
//
// The "In" functions (SCCoreHandleNotification, SCCoreSetLinkReady, SCCoreNoteSilence) must
// all be called from ONE serial queue, the transport's: the core passes link and IMU state
// changes on to the other layers in the order it is told about them. Everything under
// "Out" is callable from any thread.

#import <Foundation/Foundation.h>
#include "SCMath.h"
#include "SCProfile.h"
#include "SCProtocol.h"

NS_ASSUME_NONNULL_BEGIN

#pragma mark - In: from a transport

// Reads the config. Call once from the constructor, after SCConfigLoad.
void SCCoreInit(void);

// One GATT notification, as received. `kind` is decided by the characteristic.
// `hostTime` is SCUptime() at arrival.
void SCCoreHandleNotification(SCReportKind kind, const uint8_t *bytes, size_t length, double hostTime);

// The link reached READY (first state report seen) or was lost.
void SCCoreSetLinkReady(BOOL ready);

// Tells the core what time it is when no report arrives. A transport calls this about
// every 50 ms while its link is ready (more often does no harm). Two things depend on it:
//   * what the layout does over time - long presses, repeats, delays - goes on while the
//     controller has nothing new to report
//   * reports which stop without a disconnect do not leave the last rotation acting on the
//     game: after half a second of silence the gyro's part is taken off the sticks and the
//     motion data reads "no rotation". Buttons and sticks are left as they are, because a
//     controller that only reports changes looks the same as a stall.
void SCCoreNoteSilence(double hostTime);

#pragma mark - What the controls do, and what else may change while the game runs

// Reads the action sets, the stick dead zone and the trackpad haptics again, after
// SCConfigSetInGame. In effect with the next report. If these are other sets altogether
// (`startOver`), and not the same ones with something changed, it begins with the first.
// Any thread.
void SCCoreReloadSettings(BOOL startOver);

// Writes them into the log. The floating menu does that when it is closed, rather than for
// every step of a slider.
void SCCoreLogSettings(void);

// The action sets and layers in effect; SCProfileFree it. Any thread.
SCProfile *_Nullable SCCoreCopyProfile(void);

// The action set in use, counted from 0, and which of its layers are on (bit 0 is the first).
int SCCoreCurrentSet(uint8_t *_Nullable layers);

// Has a flick stick turn the camera by so many degrees to the right, as its settings say:
// SCEngineTurnCamera. NO also while there is no controller. Any thread.
BOOL SCCoreTurnCamera(SCSource source, double degrees);

#pragma mark - Out: gamepad

// What the fake GCController should show: the controller as the layout has it, with what the
// gyro adds to a stick.
typedef struct {
    float    lx, ly, rx, ry;    // -1..1, +y up
    float    lt, rt;            // 0..1
    float    dpadX, dpadY;      // -1, 0, 1; +y up (latched presses included, as in buttons)
    uint32_t buttons;           // SC_BTN_*, including presses latched since the last take
    uint32_t repeated;          // those being pressed again and again: not to be held any longer than `buttons` says
    uint64_t reportCount;       // state reports processed so far
} SCGamepadFrame;

// Returns the frame to show now. A button pressed and released between two calls is still
// reported as pressed once; `followUp` is then set so the caller schedules another take to
// deliver the release. Returns NO if no report has arrived yet.
BOOL SCCoreTakeGamepadFrame(SCGamepadFrame *frame, BOOL *followUp);

// The controls as the controller reported them last, before the layout makes anything of
// them. NO while there is no link. For the pictures in the floating menu.
BOOL SCCoreCopyControls(SCRawState *state);

#pragma mark - Out: motion

typedef struct {
    uint64_t index;             // increments once per fresh IMU sample
    double   hostTime;          // SCUptime() when the sample arrived
    BOOL     live;              // the IMU timestamp is advancing

    // GCMotion conventions (controller frame): rad/s and G.
    SCVec3 gcRotationRate, gcAcceleration, gcGravity, gcUserAcceleration;
    SCQuat gcAttitude;

    // CoreMotion conventions, in the portrait device frame for the current interface
    // orientation: rad/s and G. `cmAcceleration` is what CMAccelerometerData reports.
    SCVec3 cmRotationRate, cmAcceleration, cmGravity, cmUserAcceleration;
    SCQuat cmAttitude;

    // Raw controller frame after scaling and bias removal, for the log.
    SCVec3 rawGyroDps, rawAccelG;
} SCMotionSample;

// Copies the newest IMU sample. Returns NO if none has arrived since the link came up.
BOOL SCCoreCopyMotionSample(SCMotionSample *sample);

// The CoreMotion layer reports the host interface orientation here (main thread reads
// UIKit, any thread may call this).
void SCCoreSetInterfaceOrientation(SCOrientation orientation);

#pragma mark - Out: battery

typedef NS_ENUM(NSInteger, SCCoreBatteryState) {
    SCCoreBatteryUnknown,
    SCCoreBatteryDischarging,
    SCCoreBatteryCharging,
    SCCoreBatteryFull,          // charged, and on external power
};

typedef struct {
    int percent;                // 0..100 as reported; other drivers found it stuck at 100 while charging
    SCCoreBatteryState state;
    double hostTime;            // when it was reported
} SCCoreBattery;

// What the controller said last about its battery. NO if it has said nothing since the link
// came up. Any thread.
BOOL SCCoreCopyBattery(SCCoreBattery *_Nullable battery);

#pragma mark - Out: status

BOOL SCCoreLinkIsReady(void);
BOOL SCCoreImuIsLive(void);

// One-line summary of counters and rates for the periodic log line.
NSString *SCCoreStatusLine(void);

NS_ASSUME_NONNULL_END
