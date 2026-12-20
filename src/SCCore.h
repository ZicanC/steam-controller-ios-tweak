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
// every 200 ms while its link is ready (more often does no harm), so that reports which
// stop without a disconnect do not leave the last rotation acting on the game: after half
// a second of silence the gyro contribution is taken off the stick and the motion data
// reads "no rotation". Buttons and sticks are left as they are, because a controller that
// only reports changes looks the same as a stall.
void SCCoreNoteSilence(double hostTime);

#pragma mark - Out: gamepad

// What the fake GCController should show. Sticks and triggers are already normalised and
// the right stick already includes the gyro contribution.
typedef struct {
    float    lx, ly, rx, ry;    // -1..1, +y up
    float    lt, rt;            // 0..1
    float    dpadX, dpadY;      // -1, 0, 1; +y up (latched presses included, as in buttons)
    uint32_t buttons;           // SC_BTN_*, including presses latched since the last take
    uint64_t reportCount;       // state reports processed so far
} SCGamepadFrame;

// Returns the frame to show now. A button pressed and released between two calls is still
// reported as pressed once; `followUp` is then set so the caller schedules another take to
// deliver the release. Returns NO if no report has arrived yet.
BOOL SCCoreTakeGamepadFrame(SCGamepadFrame *frame, BOOL *followUp);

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

#pragma mark - Out: status

BOOL SCCoreLinkIsReady(void);
BOOL SCCoreImuIsLive(void);

// One-line summary of counters and rates for the periodic log line.
NSString *SCCoreStatusLine(void);

NS_ASSUME_NONNULL_END
