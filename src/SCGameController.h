// SCGameController — makes the game see a controller.
//
// Publishes a writable snapshot GCController through hooks on +[GCController controllers]
// and +current, posts the connect / disconnect notifications, and copies each gamepad
// frame from SCCore into it.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Installs the hooks. Call from the dylib constructor: no UIKit, no waiting on other
// threads, and the fake controller is not created yet.
void SCGCInstallHooks(void);

// Creates the fake controller and runs the snapshot self-test. Main thread, after the app
// finished launching.
void SCGCAppDidFinishLaunching(void);

// The controller link came up or went down. Publishes the fake controller, or unpublishes
// it after a short debounce. Any thread.
void SCGCSetLinkReady(BOOL ready);

// A new report was processed. Schedules a push on the main thread (at most one immediate
// and one delayed, the latter to release a short press after its minimum time), which
// pulls SCCoreTakeGamepadFrame and SCCoreCopyMotionSample. Any thread; cheap.
void SCGCFrameAvailable(void);

// One-line summary (published?, pushes, which engine calls were seen). Any thread.
NSString *SCGCStatusLine(void);

NS_ASSUME_NONNULL_END
