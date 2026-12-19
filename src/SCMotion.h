// SCMotion — makes the game's CMMotionManager report the controller's gyro instead of
// the iPad's. This is what a game's own "gyro aiming" option reads.

#import <Foundation/Foundation.h>
#import "SCCore.h"

NS_ASSUME_NONNULL_BEGIN

// Installs the CMMotionManager hooks. Call from the dylib constructor (games sample
// isGyroAvailable once at start-up): no UIKit, no waiting on other threads.
void SCCMInstallHooks(void);

// Starts tracking the interface orientation and reports it to SCCore. Main thread, after
// the app finished launching.
void SCCMAppDidFinishLaunching(void);

// The controller's IMU started or stopped delivering fresh samples. Any thread.
void SCCMSetControllerLive(BOOL live);

// A fresh IMU sample was processed. Called on the transport queue for every sample; feeds
// the push handlers games registered. Must return quickly.
void SCCMSampleAvailable(const SCMotionSample *sample);

// One-line summary (overriding?, which start variants games called). Any thread.
NSString *SCCMStatusLine(void);

NS_ASSUME_NONNULL_END
