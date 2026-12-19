// SCMotion — makes the game's CMMotionManager report the controller's IMU instead of the
// iPad's. See docs/spec/00-consolidated.md section 8.
//
// How it works
//   Every public gyro / accelerometer / device-motion method of CMMotionManager gets its
//   implementation replaced (plain ObjC runtime; the original IMP is kept and called).
//   Per manager instance an associated SCCMManagerState remembers what the game asked for.
//   While the controller is the source, pull getters build their objects from
//   SCCoreCopyMotionSample and push handlers are fed from SCCMSampleAvailable. While it is
//   not, calls go to the original implementation as without the tweak. Two answers do not
//   depend on the controller, because games ask once at start-up, before it connects: the
//   is...Available getters say YES, and +availableAttitudeReferenceFrames includes the two
//   XArbitrary frames.
//   Calls CoreMotion makes on itself always reach the original (see SCCMIsInternalCall).
//
// Modes (config key `cm`)
//   whenConnected  the controller replaces the device sensors only while its IMU is live;
//                  remembered start requests are replayed to the real manager when the
//                  controller goes away and stopped again when it comes back   (default)
//   always         the original implementations are never called
//   off            CMMotionManager is left untouched
// `cmAccel = device` (default) keeps the raw accelerometer on the iPad's own sensor, because
// games use it for screen tilt and shake; `controller` redirects it like the gyro.
//
// Threading
//   Hooked methods are called on whatever thread the game uses. Getters only read atomics.
//   Start / stop / hand-over for one manager are serialised by that manager's transition
//   lock, which getters never take and for which a start or stop waits only a bounded time
//   (SCCMLockTransition). SCCMSampleAvailable runs on the transport queue and only enqueues
//   operations on the game's NSOperationQueue.

#import "SCMotion.h"
#import "SCConfig.h"
#import "SCLog.h"

#import <CoreMotion/CoreMotion.h>
#import <TargetConditionals.h>
#import <objc/runtime.h>
#import <os/lock.h>

#include <ctype.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>

#if TARGET_OS_IOS
#import <UIKit/UIKit.h>
#endif

#pragma mark - Entry points

typedef NS_ENUM(int, SCCMKind) {
    SCCMKindAccelerometer = 0,
    SCCMKindGyro,
    SCCMKindDeviceMotion,
    SCCMKindCount
};

typedef NS_ENUM(int, SCCMMode) {
    SCCMModeOff = 0,
    SCCMModeWhenConnected,
    SCCMModeAlways
};

// The eight methods every kind has, in the order of kSCCMSelectors.
enum {
    SCCMOpAvailable = 0,
    SCCMOpActive,
    SCCMOpData,
    SCCMOpStart,
    SCCMOpStartQueue,
    SCCMOpStop,
    SCCMOpInterval,
    SCCMOpSetInterval,
    SCCMOpsPerKind
};

#define SCCM_ENTRY(kind, op) ((int)(kind) * SCCMOpsPerKind + (op))

enum {
    SCCMEntryStartFrame = SCCMKindCount * SCCMOpsPerKind,
    SCCMEntryStartFrameQueue,
    SCCMEntryFrame,
    SCCMEntryInstanceCount,
    SCCMEntryAvailableFrames = SCCMEntryInstanceCount,     // class method
    SCCMEntryAuthorization,                                // class method, iOS 27.2+
    SCCMEntryCount
};

static const char *const kSCCMSelectors[SCCMEntryCount] = {
    "isAccelerometerAvailable", "isAccelerometerActive", "accelerometerData",
    "startAccelerometerUpdates", "startAccelerometerUpdatesToQueue:withHandler:",
    "stopAccelerometerUpdates", "accelerometerUpdateInterval", "setAccelerometerUpdateInterval:",

    "isGyroAvailable", "isGyroActive", "gyroData",
    "startGyroUpdates", "startGyroUpdatesToQueue:withHandler:",
    "stopGyroUpdates", "gyroUpdateInterval", "setGyroUpdateInterval:",

    "isDeviceMotionAvailable", "isDeviceMotionActive", "deviceMotion",
    "startDeviceMotionUpdates", "startDeviceMotionUpdatesToQueue:withHandler:",
    "stopDeviceMotionUpdates", "deviceMotionUpdateInterval", "setDeviceMotionUpdateInterval:",

    "startDeviceMotionUpdatesUsingReferenceFrame:",
    "startDeviceMotionUpdatesUsingReferenceFrame:toQueue:withHandler:",
    "attitudeReferenceFrame",
    "availableAttitudeReferenceFrames",
    "authorizationStatus",
};

// Method type encodings with the stack offsets removed. A hook is only installed over a
// method of exactly this shape, so an implementation that differs from the SDK headers is
// never called with the wrong argument layout.
static const char *const kSCCMOpSignatures[SCCMOpsPerKind] = {
    "B@:", "B@:", "@@:", "v@:", "v@:@@?", "v@:", "d@:", "v@:d",
};

static const char *const kSCCMKindNames[SCCMKindCount] = { "accelerometer", "gyro", "deviceMotion" };

// CMAttitudeReferenceFrameXArbitraryZVertical: what CMMotionManager reports while device
// motion is not running, and the frame of the argument-less start methods.
static const NSUInteger kSCCMDefaultFrame = 1;
// XArbitraryZVertical | XArbitraryCorrectedZVertical: the frames a gyro + accelerometer
// fusion without a compass can honestly serve.
static const NSUInteger kSCCMControllerFrames = 1 | 2;
static const NSInteger kSCCMAuthorized = 3;                 // CMAuthorizationStatusAuthorized
// Update interval of a manager nobody configured, for `cm = always` where the real value is
// never asked. 10 ms is what the unhooked class reports on macOS; the iOS value is unknown.
static const double kSCCMDefaultInterval = 0.01;
// Operations the game's queue may already hold before samples are dropped instead of queued.
static const NSUInteger kSCCMMaxQueuedOperations = 32;

static SCCMMode gMode = SCCMModeOff;            // written once, before the first hook is installed
static BOOL gKindEnabled[SCCMKindCount];        // this kind is redirected (never set when cm = off)
static NSString *gModeName = @"off";
static NSString *gAccelName = @"device";
static NSString *gInstallFailure;               // why nothing is hooked although the config asked for it
static _Atomic(bool) gControllerLive;

static SEL gSelector[SCCMEntryCount];
static IMP gOriginal[SCCMEntryCount];
static int gHookCount;

static _Atomic(bool) gSeen[SCCMEntryCount];
static _Atomic(uint32_t) gCalls[SCCMEntryCount];
static _Atomic(uint32_t) gLiveChanges;
static _Atomic(uint64_t) gPushed[SCCMKindCount];
static _Atomic(uint64_t) gDropped[SCCMKindCount];
static _Atomic(int) gManagerCount;
static _Atomic(int) gOrientation;               // SCOrientation last reported to SCCore, 0 = none yet

static BOOL SCCMOverriding(SCCMKind kind) {
    if (!gKindEnabled[kind]) return NO;
    return gMode == SCCMModeAlways || atomic_load_explicit(&gControllerLive, memory_order_relaxed);
}

static NSString *SCCMSourceName(SCCMKind kind) {
    if (!gKindEnabled[kind]) return @"device (pass-through)";
    return SCCMOverriding(kind) ? @"controller" : @"device (controller not live)";
}

// Counts a call made by the game and returns YES the first time an entry point is used, so
// that its arguments are logged exactly once.
static BOOL SCCMNoteCall(int entry) {
    atomic_fetch_add_explicit(&gCalls[entry], 1, memory_order_relaxed);
    if (atomic_load_explicit(&gSeen[entry], memory_order_relaxed)) return NO;
    return !atomic_exchange(&gSeen[entry], true);
}

static const char *SCCMThreadName(void) {
    return [NSThread isMainThread] ? "main" : "background";
}

static NSString *SCCMQueueName(NSOperationQueue *queue) {
    if (!queue) return @"nil";
    if (queue == [NSOperationQueue mainQueue]) return @"mainQueue";
    return [NSString stringWithFormat:@"%@(max %ld)", queue.name ?: @"unnamed", (long)queue.maxConcurrentOperationCount];
}

#pragma mark - Calling the original implementations

// CoreMotion messages its own public methods. Two ways are known:
//   - nested: an original implementation calls another public method on the same thread;
//   - from "com.apple.CoreMotion.MotionThread", the private thread on which the framework
//     does its real work while the caller waits (seen on macOS: releasing a manager makes
//     that thread ask isAccelerometerAvailable and isDeviceMotionAvailable).
// Such calls must reach the original implementation untouched: answering them from the
// controller's state, recording them as requests of the game, or waiting for a lock the
// blocked caller holds would all be wrong. A game never runs on CoreMotion's private thread
// (its handlers run on the NSOperationQueue it passed), so the thread name is a safe test.
//
// The nesting depth lives in a pthread key rather than a thread-local variable so that
// nothing depends on dyld's TLV support for a dylib that LiveContainer loads late.
static pthread_key_t gDepthKey;
static _Atomic(bool) gInternalSeen[SCCMEntryCount];
static _Atomic(uint32_t) gInternalCalls;

// YES if this call of `entry` comes from CoreMotion itself. Logged once per entry point,
// because which methods the iOS implementation calls on itself is not known in advance.
static BOOL SCCMIsInternalCall(int entry) {
    const char *origin = NULL;
    if (pthread_getspecific(gDepthKey) != NULL) {
        origin = "nested inside another CMMotionManager method";
    } else {
        char name[64];
        if (pthread_getname_np(pthread_self(), name, sizeof name) == 0 && strcmp(name, "com.apple.CoreMotion.MotionThread") == 0) {
            origin = "on CoreMotion's own thread";
        }
    }
    if (!origin) return NO;
    atomic_fetch_add_explicit(&gInternalCalls, 1, memory_order_relaxed);
    if (!atomic_load_explicit(&gInternalSeen[entry], memory_order_relaxed) && !atomic_exchange(&gInternalSeen[entry], true)) {
        SCLog(@"cm: CoreMotion itself calls %s %s; such calls go straight to the original", kSCCMSelectors[entry], origin);
    }
    return YES;
}

static intptr_t SCCMOriginalEnter(void) {
    intptr_t depth = (intptr_t)pthread_getspecific(gDepthKey);
    pthread_setspecific(gDepthKey, (void *)(depth + 1));
    return depth;
}

static void SCCMOriginalLeave(intptr_t depth) {
    pthread_setspecific(gDepthKey, (void *)depth);
}

static BOOL SCCMOriginalBool(int entry, id target) {
    IMP imp = gOriginal[entry];
    if (!imp) return NO;
    intptr_t depth = SCCMOriginalEnter();
    BOOL result = ((BOOL (*)(id, SEL))imp)(target, gSelector[entry]);
    SCCMOriginalLeave(depth);
    return result;
}

static id SCCMOriginalObject(int entry, id target) {
    IMP imp = gOriginal[entry];
    if (!imp) return nil;
    intptr_t depth = SCCMOriginalEnter();
    id result = ((id (*)(id, SEL))imp)(target, gSelector[entry]);
    SCCMOriginalLeave(depth);
    return result;
}

static void SCCMOriginalVoid(int entry, id target) {
    IMP imp = gOriginal[entry];
    if (!imp) return;
    intptr_t depth = SCCMOriginalEnter();
    ((void (*)(id, SEL))imp)(target, gSelector[entry]);
    SCCMOriginalLeave(depth);
}

static double SCCMOriginalDouble(int entry, id target) {
    IMP imp = gOriginal[entry];
    if (!imp) return kSCCMDefaultInterval;
    intptr_t depth = SCCMOriginalEnter();
    double result = ((double (*)(id, SEL))imp)(target, gSelector[entry]);
    SCCMOriginalLeave(depth);
    return result;
}

static void SCCMOriginalSetDouble(int entry, id target, double value) {
    IMP imp = gOriginal[entry];
    if (!imp) return;
    intptr_t depth = SCCMOriginalEnter();
    ((void (*)(id, SEL, double))imp)(target, gSelector[entry], value);
    SCCMOriginalLeave(depth);
}

// Also used for the NSInteger-returning +authorizationStatus: same register, same width.
static NSUInteger SCCMOriginalUnsigned(int entry, id target) {
    IMP imp = gOriginal[entry];
    if (!imp) return 0;
    intptr_t depth = SCCMOriginalEnter();
    NSUInteger result = ((NSUInteger (*)(id, SEL))imp)(target, gSelector[entry]);
    SCCMOriginalLeave(depth);
    return result;
}

// Calls whichever of the start variants `entry` names with the arguments the game gave.
static void SCCMOriginalStart(int entry, id manager, NSUInteger frame, NSOperationQueue *queue, id handler) {
    IMP imp = gOriginal[entry];
    if (!imp) return;
    SEL selector = gSelector[entry];
    intptr_t depth = SCCMOriginalEnter();
    if (entry == SCCMEntryStartFrame) {
        ((void (*)(id, SEL, NSUInteger))imp)(manager, selector, frame);
    } else if (entry == SCCMEntryStartFrameQueue) {
        ((void (*)(id, SEL, NSUInteger, id, id))imp)(manager, selector, frame, queue, handler);
    } else if (entry % SCCMOpsPerKind == SCCMOpStartQueue) {
        ((void (*)(id, SEL, id, id))imp)(manager, selector, queue, handler);
    } else {
        ((void (*)(id, SEL))imp)(manager, selector);
    }
    SCCMOriginalLeave(depth);
}

#pragma mark - Data objects

// The stock classes keep their values in a private object that only CoreMotion can create;
// a plain alloc/init leaves it nil and every stock getter then crashes. These subclasses
// therefore carry their own values and override everything that would touch the private
// object: all getters, copying, comparison, description and archiving.

static NSUInteger SCCMHashDouble(double value) {
    uint64_t bits;
    memcpy(&bits, &value, sizeof bits);
    return (NSUInteger)(bits ^ (bits >> 32));
}

@interface SCCMGyroData : CMGyroData {
@public
    CMRotationRate _rate;
    NSTimeInterval _stamp;
}
@end

@implementation SCCMGyroData

- (CMRotationRate)rotationRate { return _rate; }
- (NSTimeInterval)timestamp { return _stamp; }

- (id)copyWithZone:(NSZone *)zone {
    SCCMGyroData *copy = [[[self class] allocWithZone:zone] init];
    copy->_rate = _rate;
    copy->_stamp = _stamp;
    return copy;
}

- (BOOL)isEqual:(id)object {
    if (object == self) return YES;
    if (![object isKindOfClass:[SCCMGyroData class]]) return NO;
    SCCMGyroData *other = object;
    return other->_stamp == _stamp && other->_rate.x == _rate.x && other->_rate.y == _rate.y && other->_rate.z == _rate.z;
}

- (NSUInteger)hash { return SCCMHashDouble(_stamp); }

- (NSString *)description {
    return [NSString stringWithFormat:@"x %f y %f z %f @ %f", _rate.x, _rate.y, _rate.z, _stamp];
}

+ (BOOL)supportsSecureCoding { return YES; }

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeDouble:_rate.x forKey:@"x"];
    [coder encodeDouble:_rate.y forKey:@"y"];
    [coder encodeDouble:_rate.z forKey:@"z"];
    [coder encodeDouble:_stamp forKey:@"timestamp"];
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    if ((self = [super init])) {
        _rate.x = [coder decodeDoubleForKey:@"x"];
        _rate.y = [coder decodeDoubleForKey:@"y"];
        _rate.z = [coder decodeDoubleForKey:@"z"];
        _stamp = [coder decodeDoubleForKey:@"timestamp"];
    }
    return self;
}

@end

@interface SCCMAccelerometerData : CMAccelerometerData {
@public
    CMAcceleration _acceleration;
    NSTimeInterval _stamp;
}
@end

@implementation SCCMAccelerometerData

- (CMAcceleration)acceleration { return _acceleration; }
- (NSTimeInterval)timestamp { return _stamp; }

- (id)copyWithZone:(NSZone *)zone {
    SCCMAccelerometerData *copy = [[[self class] allocWithZone:zone] init];
    copy->_acceleration = _acceleration;
    copy->_stamp = _stamp;
    return copy;
}

- (BOOL)isEqual:(id)object {
    if (object == self) return YES;
    if (![object isKindOfClass:[SCCMAccelerometerData class]]) return NO;
    SCCMAccelerometerData *other = object;
    return other->_stamp == _stamp && other->_acceleration.x == _acceleration.x
        && other->_acceleration.y == _acceleration.y && other->_acceleration.z == _acceleration.z;
}

- (NSUInteger)hash { return SCCMHashDouble(_stamp); }

- (NSString *)description {
    return [NSString stringWithFormat:@"x %f y %f z %f @ %f", _acceleration.x, _acceleration.y, _acceleration.z, _stamp];
}

+ (BOOL)supportsSecureCoding { return YES; }

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeDouble:_acceleration.x forKey:@"x"];
    [coder encodeDouble:_acceleration.y forKey:@"y"];
    [coder encodeDouble:_acceleration.z forKey:@"z"];
    [coder encodeDouble:_stamp forKey:@"timestamp"];
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    if ((self = [super init])) {
        _acceleration.x = [coder decodeDoubleForKey:@"x"];
        _acceleration.y = [coder decodeDoubleForKey:@"y"];
        _acceleration.z = [coder decodeDoubleForKey:@"z"];
        _stamp = [coder decodeDoubleForKey:@"timestamp"];
    }
    return self;
}

@end

// Stand-in for CMAttitude, used only when the private initialiser of the stock class is
// missing or fails its self-check. Formulas match the stock class (docs/spec/07 section 8.3).
// One limitation remains: a stock CMAttitude that is sent multiplyByInverseOfAttitude: with
// one of these as the argument reads the argument's private storage and crashes. That needs
// a game to keep an attitude from the iPad's own sensor across a hand-over.
@interface SCCMAttitude : CMAttitude {
@public
    CMQuaternion _quaternion;       // public order: x, y, z, w
}
@end

@implementation SCCMAttitude

- (CMQuaternion)quaternion { return _quaternion; }

- (CMRotationMatrix)rotationMatrix {
    double x = _quaternion.x, y = _quaternion.y, z = _quaternion.z, w = _quaternion.w;
    CMRotationMatrix m;
    m.m11 = 1 - 2 * (y * y + z * z); m.m12 = 2 * (x * y + w * z);     m.m13 = 2 * (x * z - w * y);
    m.m21 = 2 * (x * y - w * z);     m.m22 = 1 - 2 * (x * x + z * z); m.m23 = 2 * (y * z + w * x);
    m.m31 = 2 * (x * z + w * y);     m.m32 = 2 * (y * z - w * x);     m.m33 = 1 - 2 * (x * x + y * y);
    return m;
}

- (double)roll {
    double x = _quaternion.x, y = _quaternion.y, z = _quaternion.z, w = _quaternion.w;
    return atan2(2 * (w * y - x * z), 1 - 2 * (x * x + y * y));
}

- (double)pitch {
    double x = _quaternion.x, y = _quaternion.y, z = _quaternion.z, w = _quaternion.w;
    return asin(fmax(-1.0, fmin(1.0, 2 * (w * x + y * z))));
}

- (double)yaw {
    double x = _quaternion.x, y = _quaternion.y, z = _quaternion.z, w = _quaternion.w;
    return atan2(2 * (w * z - x * y), 1 - 2 * (x * x + z * z));
}

// self = conjugate(other) * self (Hamilton product), which is what the stock class computes.
- (void)multiplyByInverseOfAttitude:(CMAttitude *)attitude {
    CMQuaternion a = _quaternion, b = attitude.quaternion, r;
    b.x = -b.x; b.y = -b.y; b.z = -b.z;
    r.w = b.w * a.w - b.x * a.x - b.y * a.y - b.z * a.z;
    r.x = b.w * a.x + b.x * a.w + b.y * a.z - b.z * a.y;
    r.y = b.w * a.y - b.x * a.z + b.y * a.w + b.z * a.x;
    r.z = b.w * a.z + b.x * a.y - b.y * a.x + b.z * a.w;
    _quaternion = r;
}

- (id)copyWithZone:(NSZone *)zone {
    SCCMAttitude *copy = [[[self class] allocWithZone:zone] init];
    copy->_quaternion = _quaternion;
    return copy;
}

- (BOOL)isEqual:(id)object {
    if (object == self) return YES;
    if (![object isKindOfClass:[CMAttitude class]]) return NO;
    CMQuaternion other = ((CMAttitude *)object).quaternion;
    return other.x == _quaternion.x && other.y == _quaternion.y && other.z == _quaternion.z && other.w == _quaternion.w;
}

- (NSUInteger)hash { return SCCMHashDouble(_quaternion.w) ^ SCCMHashDouble(_quaternion.x); }

- (NSString *)description {
    const double degrees = 180.0 / M_PI;    // the stock description prints degrees as well
    return [NSString stringWithFormat:@"SCCMAttitude Pitch: %f, Roll: %f, Yaw: %f",
            self.pitch * degrees, self.roll * degrees, self.yaw * degrees];
}

+ (BOOL)supportsSecureCoding { return YES; }

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeDouble:_quaternion.x forKey:@"x"];
    [coder encodeDouble:_quaternion.y forKey:@"y"];
    [coder encodeDouble:_quaternion.z forKey:@"z"];
    [coder encodeDouble:_quaternion.w forKey:@"w"];
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    if ((self = [super init])) {
        _quaternion.x = [coder decodeDoubleForKey:@"x"];
        _quaternion.y = [coder decodeDoubleForKey:@"y"];
        _quaternion.z = [coder decodeDoubleForKey:@"z"];
        _quaternion.w = [coder decodeDoubleForKey:@"w"];
    }
    return self;
}

@end

@interface SCCMDeviceMotion : CMDeviceMotion {
@public
    CMAttitude *_attitude;
    CMRotationRate _rate;
    CMAcceleration _gravity;
    CMAcceleration _userAcceleration;
    NSTimeInterval _stamp;
}
@end

@implementation SCCMDeviceMotion

- (CMAttitude *)attitude { return _attitude; }
- (CMRotationRate)rotationRate { return _rate; }
- (CMAcceleration)gravity { return _gravity; }
- (CMAcceleration)userAcceleration { return _userAcceleration; }
- (NSTimeInterval)timestamp { return _stamp; }

// The controller has no magnetometer: report "uncalibrated" and "no heading", the values
// the real class documents for the XArbitrary reference frames.
- (CMCalibratedMagneticField)magneticField {
    CMCalibratedMagneticField field = { { 0, 0, 0 }, CMMagneticFieldCalibrationAccuracyUncalibrated };
    return field;
}
- (double)heading { return -1.0; }
- (double)headingAccuracy { return -1.0; }
- (CMDeviceMotionSensorLocation)sensorLocation { return CMDeviceMotionSensorLocationDefault; }

- (id)copyWithZone:(NSZone *)zone {
    SCCMDeviceMotion *copy = [[[self class] allocWithZone:zone] init];
    copy->_attitude = [_attitude copy];
    copy->_rate = _rate;
    copy->_gravity = _gravity;
    copy->_userAcceleration = _userAcceleration;
    copy->_stamp = _stamp;
    return copy;
}

- (BOOL)isEqual:(id)object {
    if (object == self) return YES;
    if (![object isKindOfClass:[SCCMDeviceMotion class]]) return NO;
    SCCMDeviceMotion *other = object;
    CMQuaternion a = _attitude.quaternion, b = other->_attitude.quaternion;
    return other->_stamp == _stamp
        && other->_rate.x == _rate.x && other->_rate.y == _rate.y && other->_rate.z == _rate.z
        && other->_gravity.x == _gravity.x && other->_gravity.y == _gravity.y && other->_gravity.z == _gravity.z
        && other->_userAcceleration.x == _userAcceleration.x && other->_userAcceleration.y == _userAcceleration.y
        && other->_userAcceleration.z == _userAcceleration.z
        && a.x == b.x && a.y == b.y && a.z == b.z && a.w == b.w;
}

- (NSUInteger)hash { return SCCMHashDouble(_stamp); }

- (NSString *)description {
    CMQuaternion q = _attitude.quaternion;
    return [NSString stringWithFormat:@"SCCMDeviceMotion rotationRate (%f, %f, %f) gravity (%f, %f, %f) "
            @"userAcceleration (%f, %f, %f) quaternion (x %f, y %f, z %f, w %f) @ %f",
            _rate.x, _rate.y, _rate.z, _gravity.x, _gravity.y, _gravity.z,
            _userAcceleration.x, _userAcceleration.y, _userAcceleration.z, q.x, q.y, q.z, q.w, _stamp];
}

+ (BOOL)supportsSecureCoding { return YES; }

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:_attitude forKey:@"attitude"];
    [coder encodeDouble:_rate.x forKey:@"rate.x"];
    [coder encodeDouble:_rate.y forKey:@"rate.y"];
    [coder encodeDouble:_rate.z forKey:@"rate.z"];
    [coder encodeDouble:_gravity.x forKey:@"gravity.x"];
    [coder encodeDouble:_gravity.y forKey:@"gravity.y"];
    [coder encodeDouble:_gravity.z forKey:@"gravity.z"];
    [coder encodeDouble:_userAcceleration.x forKey:@"user.x"];
    [coder encodeDouble:_userAcceleration.y forKey:@"user.y"];
    [coder encodeDouble:_userAcceleration.z forKey:@"user.z"];
    [coder encodeDouble:_stamp forKey:@"timestamp"];
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    if ((self = [super init])) {
        _attitude = [coder decodeObjectOfClass:[CMAttitude class] forKey:@"attitude"];
        _rate.x = [coder decodeDoubleForKey:@"rate.x"];
        _rate.y = [coder decodeDoubleForKey:@"rate.y"];
        _rate.z = [coder decodeDoubleForKey:@"rate.z"];
        _gravity.x = [coder decodeDoubleForKey:@"gravity.x"];
        _gravity.y = [coder decodeDoubleForKey:@"gravity.y"];
        _gravity.z = [coder decodeDoubleForKey:@"gravity.z"];
        _userAcceleration.x = [coder decodeDoubleForKey:@"user.x"];
        _userAcceleration.y = [coder decodeDoubleForKey:@"user.y"];
        _userAcceleration.z = [coder decodeDoubleForKey:@"user.z"];
        _stamp = [coder decodeDoubleForKey:@"timestamp"];
    }
    return self;
}

@end

// -[CMAttitude initWithQuaternion:] is private. Its argument is laid out (w, x, y, z), not
// in the (x, y, z, w) order of the public CMQuaternion.
typedef struct { double w, x, y, z; } SCCMQuaternionWXYZ;

@interface CMAttitude (SCCMPrivateInitialiser)
- (instancetype)initWithQuaternion:(SCCMQuaternionWXYZ)quaternion;
@end

static BOOL gStockAttitudeUsable;

// Decides once whether real CMAttitude objects can be built. The argument order of the
// private initialiser was only ever observed on macOS, so it is not trusted: a known
// quaternion is written and read back through the public getter, and the result is logged.
static void SCCMProbeAttitude(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SEL selector = @selector(initWithQuaternion:);
        Method method = class_getInstanceMethod([CMAttitude class], selector);
        const char *encoding = method ? method_getTypeEncoding(method) : NULL;
        if (!method || ![CMAttitude instancesRespondToSelector:selector]) {
            SCLog(@"cm: CMAttitude has no -initWithQuaternion:, attitudes are SCCMAttitude objects");
            return;
        }
        if (!encoding || !strstr(encoding, "dddd}")) {
            SCLog(@"cm: -[CMAttitude initWithQuaternion:] has the unexpected encoding %s, attitudes are SCCMAttitude objects",
                  encoding ?: "(none)");
            return;
        }
        const SCCMQuaternionWXYZ probe = { 0.5, 0.1, 0.2, sqrt(1.0 - 0.25 - 0.01 - 0.04) };
        CMAttitude *attitude = [[CMAttitude alloc] initWithQuaternion:probe];
        CMQuaternion q = attitude.quaternion;
        gStockAttitudeUsable = attitude != nil && fabs(q.w - probe.w) < 1e-6 && fabs(q.x - probe.x) < 1e-6
            && fabs(q.y - probe.y) < 1e-6 && fabs(q.z - probe.z) < 1e-6;
        SCLog(@"cm: attitude self-check %@: wrote (w %.4f, x %.4f, y %.4f, z %.4f), read (w %.4f, x %.4f, y %.4f, z %.4f); attitudes are %@ objects",
              gStockAttitudeUsable ? @"PASS" : @"FAIL", probe.w, probe.x, probe.y, probe.z, q.w, q.x, q.y, q.z,
              gStockAttitudeUsable ? @"real CMAttitude" : @"SCCMAttitude");
    });
}

// A new object every time: games call -multiplyByInverseOfAttitude:, which changes the receiver.
static CMAttitude *SCCMMakeAttitude(SCQuat q) {
    double norm = sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w);
    if (!isfinite(norm) || norm < 1e-9) {
        // The fusion has not produced an orientation yet; a zero quaternion would turn into NaN angles.
        q.x = q.y = q.z = 0;
        q.w = norm = 1;
    }
    q.x /= norm; q.y /= norm; q.z /= norm; q.w /= norm;
    SCCMProbeAttitude();
    if (gStockAttitudeUsable) {
        SCCMQuaternionWXYZ value = { q.w, q.x, q.y, q.z };
        return [[CMAttitude alloc] initWithQuaternion:value];
    }
    SCCMAttitude *attitude = [[SCCMAttitude alloc] init];
    attitude->_quaternion.x = q.x; attitude->_quaternion.y = q.y; attitude->_quaternion.z = q.z; attitude->_quaternion.w = q.w;
    return attitude;
}

// Builds the object a client of `kind` gets for one sample. The sample's cm* vectors are
// already in the device frame and in CoreMotion units; the timestamp is the arrival time on
// the uptime clock, the clock CMLogItem.timestamp uses.
static id SCCMMakeData(SCCMKind kind, const SCMotionSample *sample) {
    switch (kind) {
        case SCCMKindGyro: {
            SCCMGyroData *data = [[SCCMGyroData alloc] init];
            data->_rate = (CMRotationRate){ sample->cmRotationRate.x, sample->cmRotationRate.y, sample->cmRotationRate.z };
            data->_stamp = sample->hostTime;
            return data;
        }
        case SCCMKindAccelerometer: {
            SCCMAccelerometerData *data = [[SCCMAccelerometerData alloc] init];
            data->_acceleration = (CMAcceleration){ sample->cmAcceleration.x, sample->cmAcceleration.y, sample->cmAcceleration.z };
            data->_stamp = sample->hostTime;
            return data;
        }
        default: {
            SCCMDeviceMotion *data = [[SCCMDeviceMotion alloc] init];
            data->_attitude = SCCMMakeAttitude(sample->cmAttitude);
            data->_rate = (CMRotationRate){ sample->cmRotationRate.x, sample->cmRotationRate.y, sample->cmRotationRate.z };
            data->_gravity = (CMAcceleration){ sample->cmGravity.x, sample->cmGravity.y, sample->cmGravity.z };
            data->_userAcceleration = (CMAcceleration){ sample->cmUserAcceleration.x, sample->cmUserAcceleration.y, sample->cmUserAcceleration.z };
            data->_stamp = sample->hostTime;
            return data;
        }
    }
}

#pragma mark - Per-manager state

typedef NS_ENUM(int, SCCMStyle) {
    SCCMStyleNone = 0,      // not started
    SCCMStylePull,          // started without a handler; the game reads the data property
    SCCMStylePush           // started with a queue and a handler
};

// What getters and the sample feed need to know about one kind of one manager. It is a
// separate object so that queued deliveries can check the generation without keeping the
// manager's state alive.
@interface SCCMChannel : NSObject {
@public
    _Atomic(uint64_t) generation;   // bumped by every start and stop; deliveries of older generations are dropped
    _Atomic(double) interval;       // seconds between push deliveries, 0 = every sample
    _Atomic(int) style;             // SCCMStyle
}
@end

@implementation SCCMChannel
@end

// One start call the game made and has not stopped: everything needed to feed it from the
// controller or to repeat it on the real manager.
@interface SCCMRequest : NSObject {
@public
    SCCMKind kind;
    int entry;                      // which start variant, for the replay
    NSUInteger frame;               // reference frame of the UsingReferenceFrame variants
    NSOperationQueue *queue;        // nil for pull
    id handler;                     // copied block, nil for pull
    SCCMChannel *channel;
    uint64_t generation;            // value of channel->generation that belongs to this request
    _Atomic(bool) forwarded;        // the real manager is currently running this request
    double nextDue;                 // push decimation; guarded by gFeedLock
}
@end

@implementation SCCMRequest
@end

static os_unfair_lock gFeedLock = OS_UNFAIR_LOCK_INIT;
static NSMutableArray<SCCMRequest *> *gFeed;        // every push request; guarded by gFeedLock
static _Atomic(int) gFeedCount;
static double gFeedLastSampleTime;                  // guarded by gFeedLock
static double gFeedSamplePeriod;                    // smoothed time between samples; guarded by gFeedLock

// Callers keep their own reference to `previous`, so nothing is deallocated (and no game
// code runs from a block's destructor) while the lock is held.
static void SCCMFeedReplace(SCCMRequest *previous, SCCMRequest *request) {
    os_unfair_lock_lock(&gFeedLock);
    if (previous) [gFeed removeObjectIdenticalTo:previous];
    if (request && request->queue && request->handler) [gFeed addObject:request];
    atomic_store(&gFeedCount, (int)gFeed.count);
    os_unfair_lock_unlock(&gFeedLock);
}

@interface SCCMManagerState : NSObject {
@public
    __weak id manager;
    NSRecursiveLock *transition;                // serialises start, stop and hand-over, including the calls into the real manager
    SCCMChannel *channel[SCCMKindCount];
    SCCMRequest *request[SCCMKindCount];        // guarded by `transition`
    _Atomic(unsigned long) frame;               // what attitudeReferenceFrame reports while the controller is the source
    _Atomic(bool) retired;                      // the manager is gone
}
- (instancetype)initWithManager:(id)manager;
- (void)retire;
@end

@implementation SCCMManagerState

- (instancetype)initWithManager:(id)owner {
    if ((self = [super init])) {
        manager = owner;
        transition = [[NSRecursiveLock alloc] init];
        atomic_init(&frame, kSCCMDefaultFrame);
        for (int kind = 0; kind < SCCMKindCount; kind++) {
            channel[kind] = [[SCCMChannel alloc] init];
            // In whenConnected mode the real manager stays the reference for anything the game
            // did not set itself, so start from the interval it reports.
            double interval = (gMode == SCCMModeWhenConnected && gKindEnabled[kind])
                ? SCCMOriginalDouble(SCCM_ENTRY(kind, SCCMOpInterval), owner) : kSCCMDefaultInterval;
            atomic_init(&channel[kind]->interval, interval);
        }
    }
    return self;
}

// The manager went away. Pending deliveries are invalidated and the feed forgets the
// requests; the real manager cleans up its own sensors in its own dealloc.
- (void)retire {
    if (atomic_exchange(&retired, true)) return;
    // Released after the lock: destroying a request destroys the game's handler block.
    __attribute__((objc_precise_lifetime)) SCCMRequest *dropped[SCCMKindCount] = { nil };
    [transition lock];
    for (int kind = 0; kind < SCCMKindCount; kind++) {
        atomic_fetch_add(&channel[kind]->generation, 1);
        atomic_store(&channel[kind]->style, SCCMStyleNone);
        dropped[kind] = request[kind];
        request[kind] = nil;
        if (dropped[kind]) SCCMFeedReplace(dropped[kind], nil);
    }
    [transition unlock];
    atomic_fetch_sub(&gManagerCount, 1);
}

@end

// What is actually associated with the manager. A state can outlive its manager for a while
// (a hand-over pass or the status line holds on to the states it is looking at); the tether
// cannot. It is destroyed with the manager, and that is the moment from which none of the
// manager's handlers may be called any more.
@interface SCCMManagerTether : NSObject {
@public
    SCCMManagerState *state;
}
@end

@implementation SCCMManagerTether

- (void)dealloc {
    [state retire];
}

@end

static char gStateKey;
static os_unfair_lock gStatesLock = OS_UNFAIR_LOCK_INIT;
static NSHashTable<SCCMManagerState *> *gStates;    // weak references; guarded by gStatesLock

// Never creates: used by getters and stops, which a manager may also call from its own
// dealloc, where a weak reference to it can no longer be formed.
static SCCMManagerState *SCCMExistingState(id manager) {
    SCCMManagerTether *tether = objc_getAssociatedObject(manager, &gStateKey);
    return tether ? tether->state : nil;
}

// Creates on first use. Only reached from start methods and interval setters.
static SCCMManagerState *SCCMState(id manager) {
    SCCMManagerState *state = SCCMExistingState(manager);
    if (state) return state;
    SCCMManagerState *fresh = [[SCCMManagerState alloc] initWithManager:manager];
    SCCMManagerTether *tether = [[SCCMManagerTether alloc] init];
    os_unfair_lock_lock(&gStatesLock);
    state = SCCMExistingState(manager);
    if (!state) {
        state = fresh;
        tether->state = fresh;
        objc_setAssociatedObject(manager, &gStateKey, tether, OBJC_ASSOCIATION_RETAIN);
        [gStates addObject:state];
        atomic_fetch_add(&gManagerCount, 1);
    }
    os_unfair_lock_unlock(&gStatesLock);
    return state;       // a `fresh` that lost the race was never visible to anyone and just goes away
}

static NSArray<SCCMManagerState *> *SCCMAllStates(void) {
    os_unfair_lock_lock(&gStatesLock);
    NSArray<SCCMManagerState *> *states = gStates.allObjects;
    os_unfair_lock_unlock(&gStatesLock);
    return states;
}

// How long a hooked start or stop waits for its manager's transition lock, and how long once
// that wait has failed before (the diagnosis is in the log by then; no need to stall again).
static const NSTimeInterval kSCCMLockPatience = 2.0;
static const NSTimeInterval kSCCMLockPatienceAfterTimeout = 0.05;
static _Atomic(uint32_t) gLockTimeouts;

// Takes the transition lock for a start or stop the game made. Returns NO if the lock stayed
// taken, in which case the caller hands the call to the original implementation untouched.
//
// In whenConnected mode the lock is held across calls into the real CMMotionManager. Should
// CoreMotion, inside such a call, message a hooked start or stop from a thread that
// SCCMIsInternalCall does not recognise while the calling thread waits for it, an
// unconditional lock here would hang both threads for good, with nothing in the log.
// Which threads the iOS implementation uses cannot be known without hardware, so the wait is
// bounded and the outcome is logged: the price of the unknown case is a stall, not a hang.
static BOOL SCCMLockTransition(SCCMManagerState *state, int entry, id manager) {
    // In always mode nothing but this file's own bookkeeping runs under the lock.
    if (gMode != SCCMModeWhenConnected) {
        [state->transition lock];
        return YES;
    }
    if ([state->transition tryLock]) return YES;
    double began = SCUptime();
    NSTimeInterval patience = atomic_load(&gLockTimeouts) ? kSCCMLockPatienceAfterTimeout : kSCCMLockPatience;
    if ([state->transition lockBeforeDate:[NSDate dateWithTimeIntervalSinceNow:patience]]) return YES;
    uint32_t count = atomic_fetch_add(&gLockTimeouts, 1) + 1;
    char name[64] = "";
    pthread_getname_np(pthread_self(), name, sizeof name);
    SCLogEvery([NSString stringWithFormat:@"cm.lock.%d", entry], 10.0,
               @"cm: -%s on thread '%s' (%s) waited %.2f s for manager %p while another thread was inside a start, stop or "
               @"hand-over of it (time-out %u). Assuming CoreMotion made this call itself from a thread of its own while "
               @"that other call waits for it: passed to the original, not recorded as the game's",
               kSCCMSelectors[entry], name, SCCMThreadName(), SCUptime() - began, manager, count);
    return NO;
}

#pragma mark - Hand-over between the device sensors and the controller

static dispatch_queue_t gHandoverQueue;

// Hand-overs are rare when the link is healthy and worth a line each. A controller whose IMU
// keeps dropping out would fill the log, so later ones are thinned out.
static void SCCMLogHandover(NSString *text) {
    static _Atomic(uint32_t) lines;
    if (atomic_fetch_add(&lines, 1) < 40) SCLog(@"cm: hand-over %@", text);
    else SCLogEvery(@"cm.handover", 30.0, @"cm: hand-over %@ (%u so far)", text, atomic_load(&lines));
}

// Brings the real manager in line with who is the source right now: running the game's
// remembered request while the device is, stopped while the controller is.
static void SCCMReconcileState(SCCMManagerState *state) {
    // Strong for the whole function, and released only after the lock is: if this happens to
    // be the last reference, the manager's dealloc runs here, and CoreMotion's teardown must
    // not find the transition lock taken.
    __attribute__((objc_precise_lifetime)) id manager = state->manager;     // nil once the manager started deallocating
    if (!manager) return;
    [state->transition lock];
    for (int kind = 0; kind < SCCMKindCount; kind++) {
        SCCMRequest *request = state->request[kind];
        if (!request) continue;
        BOOL wantDevice = !SCCMOverriding((SCCMKind)kind);
        BOOL forwarded = atomic_load(&request->forwarded);
        if (wantDevice && !forwarded) {
            // Mark first: controller samples still queued for the game are then dropped
            // instead of arriving between device samples.
            atomic_store(&request->forwarded, true);
            SCCMOriginalStart(request->entry, manager, request->frame, request->queue, request->handler);
            SCCMLogHandover([NSString stringWithFormat:@"to the device: replayed -%s on manager %p (queue %@)",
                             kSCCMSelectors[request->entry], manager, SCCMQueueName(request->queue)]);
        } else if (!wantDevice && forwarded) {
            SCCMOriginalVoid(SCCM_ENTRY(kind, SCCMOpStop), manager);
            atomic_store(&request->forwarded, false);
            SCCMLogHandover([NSString stringWithFormat:@"to the controller: stopped the device %s updates of manager %p, %@",
                             kSCCMKindNames[kind], manager, request->queue ? @"its handler is now fed from the controller"
                                                                           : @"its data property now reads the controller"]);
        }
    }
    [state->transition unlock];
}

void SCCMSetControllerLive(BOOL live) {
    if (atomic_exchange(&gControllerLive, (bool)live) == (bool)live) return;
    uint32_t count = atomic_fetch_add(&gLiveChanges, 1) + 1;
    NSString *effect = gMode == SCCMModeWhenConnected
        ? (live ? @"CMMotionManager now reads the controller" : @"CMMotionManager is handed back to the device sensors")
        : (gMode == SCCMModeAlways ? @"no hand-over, cm=always" : @"CMMotionManager is not hooked");
    if (count <= 16) {
        SCLog(@"cm: controller IMU %@ (change %u): %@", live ? @"live" : @"not live", count, effect);
    } else {
        SCLogEvery(@"cm.live", 30.0, @"cm: controller IMU %@ (change %u): %@", live ? @"live" : @"not live", count, effect);
    }
    if (gMode != SCCMModeWhenConnected) return;
    // The calls into the real CMMotionManager are made off the caller's thread: this is
    // usually the transport queue, which must never wait for another framework.
    dispatch_async(gHandoverQueue, ^{
        // An explicit pool: a dispatch worker thread drains its own at no particular time, and
        // the states (with the managers a pass looks at) must not linger until then.
        @autoreleasepool {
            for (SCCMManagerState *state in SCCMAllStates()) SCCMReconcileState(state);
        }
    });
}

#pragma mark - Push delivery

// Decides whether a push client gets this sample. Due times advance by whole intervals, so
// the average rate matches the request although samples arrive on the controller's clock and
// in bursts; the client gets the sample nearest to each due time.
static BOOL SCCMRequestIsDue(SCCMRequest *request, double now, double samplePeriod) {
    double interval = atomic_load_explicit(&request->channel->interval, memory_order_relaxed);
    if (!(interval > 0)) return YES;        // 0 = every sample (old Unity starts with 0.0)
    // A due time far from this sample belongs to another schedule: the first sample of a
    // request, a hand-over, an interval the game has shortened since, or sample times that
    // jumped. Start a new schedule here instead of waiting for (or catching up with) the old
    // one. In steady state the due time is never more than interval + slack ahead.
    if (now - request->nextDue > interval || request->nextDue - now > 2 * interval) {
        request->nextDue = now + interval;
        return YES;
    }
    double slack = fmin(0.5 * samplePeriod, 0.25 * interval);
    if (now < request->nextDue - slack) return NO;
    request->nextDue += interval;
    return YES;
}

void SCCMSampleAvailable(const SCMotionSample *sample) {
    if (atomic_load_explicit(&gFeedCount, memory_order_relaxed) == 0) return;

    NSMutableArray<SCCMRequest *> *due = nil;
    os_unfair_lock_lock(&gFeedLock);
    double delta = sample->hostTime - gFeedLastSampleTime;
    gFeedLastSampleTime = sample->hostTime;
    if (delta > 0 && delta < 0.1) {
        gFeedSamplePeriod = gFeedSamplePeriod > 0 ? 0.95 * gFeedSamplePeriod + 0.05 * delta : delta;
    }
    for (SCCMRequest *request in gFeed) {
        // A request the real manager is still running is fed by the device until the
        // hand-over has stopped it; never both at once.
        if (!SCCMOverriding(request->kind) || atomic_load(&request->forwarded)) continue;
        if (!SCCMRequestIsDue(request, sample->hostTime, gFeedSamplePeriod)) continue;
        if (!due) due = [NSMutableArray array];
        [due addObject:request];
    }
    os_unfair_lock_unlock(&gFeedLock);
    if (!due) return;

    @autoreleasepool {
        for (SCCMRequest *request in due) {
            SCCMKind kind = request->kind;
            if (request->queue.operationCount > kSCCMMaxQueuedOperations) {
                // The game's queue is not being drained (paused, suspended, blocked). Dropping
                // keeps memory bounded and the next delivery fresh.
                uint64_t dropped = atomic_fetch_add(&gDropped[kind], 1) + 1;
                SCLogEvery([NSString stringWithFormat:@"cm.backlog.%d", (int)kind], 10.0,
                           @"cm: %s handler queue %@ holds more than %lu operations, dropping samples (%llu so far)",
                           kSCCMKindNames[kind], SCCMQueueName(request->queue),
                           (unsigned long)kSCCMMaxQueuedOperations, (unsigned long long)dropped);
                continue;
            }
            id data = SCCMMakeData(kind, sample);
            SCCMChannel *channel = request->channel;
            uint64_t generation = request->generation;
            void (^handler)(id, NSError *) = request->handler;
            [request->queue addOperationWithBlock:^{
                // Nothing may arrive after stop, a restart, or a hand-back to the device.
                if (atomic_load(&channel->generation) != generation || atomic_load(&request->forwarded)) return;
                handler(data, nil);
            }];
            if (atomic_fetch_add(&gPushed[kind], 1) == 0) {
                SCLog(@"cm: first %s sample pushed to queue %@: %@", kSCCMKindNames[kind], SCCMQueueName(request->queue), data);
            }
        }
    }
}

#pragma mark - Hook bodies

static BOOL SCCMAvailable(id manager, SCCMKind kind) {
    int entry = SCCM_ENTRY(kind, SCCMOpAvailable);
    if (SCCMIsInternalCall(entry)) return SCCMOriginalBool(entry, manager);
    BOOL first = SCCMNoteCall(entry);
    if (!gKindEnabled[kind]) {
        BOOL result = SCCMOriginalBool(entry, manager);
        if (first) SCLog(@"cm: first -%s manager=%p thread=%s -> %d; source: %@", kSCCMSelectors[entry], manager, SCCMThreadName(), result, SCCMSourceName(kind));
        return result;
    }
    // Games ask once at start-up, long before the controller connects, so the answer cannot
    // depend on the link.
    if (first) {
        SCLog(@"cm: first -%s manager=%p thread=%s -> YES (the device itself says %d); source now: %@",
              kSCCMSelectors[entry], manager, SCCMThreadName(), SCCMOriginalBool(entry, manager), SCCMSourceName(kind));
    }
    return YES;
}

static BOOL SCCMActive(id manager, SCCMKind kind) {
    int entry = SCCM_ENTRY(kind, SCCMOpActive);
    if (SCCMIsInternalCall(entry)) return SCCMOriginalBool(entry, manager);
    BOOL first = SCCMNoteCall(entry);
    BOOL result;
    if (SCCMOverriding(kind)) {
        SCCMManagerState *state = SCCMExistingState(manager);
        result = state != nil && atomic_load(&state->channel[kind]->style) != SCCMStyleNone;
    } else {
        result = SCCMOriginalBool(entry, manager);
    }
    if (first) SCLog(@"cm: first -%s manager=%p thread=%s -> %d; source: %@", kSCCMSelectors[entry], manager, SCCMThreadName(), result, SCCMSourceName(kind));
    return result;
}

static id SCCMData(id manager, SCCMKind kind) {
    static _Atomic(bool) loggedFirstObject[SCCMKindCount];
    int entry = SCCM_ENTRY(kind, SCCMOpData);
    if (SCCMIsInternalCall(entry)) return SCCMOriginalObject(entry, manager);
    BOOL first = SCCMNoteCall(entry);
    id result = nil;
    if (SCCMOverriding(kind)) {
        // Like the real property: nil until updates were started and a sample exists.
        SCCMManagerState *state = SCCMExistingState(manager);
        SCMotionSample sample;
        if (state && atomic_load(&state->channel[kind]->style) != SCCMStyleNone && SCCoreCopyMotionSample(&sample)) {
            result = SCCMMakeData(kind, &sample);
            if (!atomic_exchange(&loggedFirstObject[kind], true)) {
                SCLog(@"cm: first controller object returned by -%s: %@", kSCCMSelectors[entry], result);
            }
        }
    } else {
        result = SCCMOriginalObject(entry, manager);
    }
    if (first) {
        SCLog(@"cm: first -%s manager=%p thread=%s -> %@; source: %@", kSCCMSelectors[entry], manager, SCCMThreadName(),
              result ? NSStringFromClass([result class]) : @"nil", SCCMSourceName(kind));
    }
    return result;
}

static void SCCMStart(id manager, SCCMKind kind, int entry, NSUInteger frame, NSOperationQueue *queue, id handler) {
    if (SCCMIsInternalCall(entry)) {
        SCCMOriginalStart(entry, manager, frame, queue, handler);
        return;
    }
    BOOL first = SCCMNoteCall(entry);
    BOOL usesFrame = entry == SCCMEntryStartFrame || entry == SCCMEntryStartFrameQueue;
    if (!gKindEnabled[kind]) {
        if (first) {
            SCLog(@"cm: first -%s manager=%p thread=%s queue=%@ handler=%@; source: %@", kSCCMSelectors[entry], manager,
                  SCCMThreadName(), SCCMQueueName(queue), handler ? @"yes" : @"none", SCCMSourceName(kind));
        }
        SCCMOriginalStart(entry, manager, frame, queue, handler);
        return;
    }

    SCCMManagerState *state = SCCMState(manager);
    SCCMChannel *channel = state->channel[kind];
    SCCMRequest *request = [[SCCMRequest alloc] init];
    request->kind = kind;
    request->entry = entry;
    request->frame = usesFrame ? frame : kSCCMDefaultFrame;
    request->queue = queue;
    request->handler = [handler copy];
    request->channel = channel;

    // Released only after the lock is: dropping the last reference to a request destroys the
    // game's handler block, and whatever that block captured may call back into CMMotionManager.
    __attribute__((objc_precise_lifetime)) SCCMRequest *previous = nil;
    if (!SCCMLockTransition(state, entry, manager)) {
        SCCMOriginalStart(entry, manager, frame, queue, handler);
        return;
    }
    previous = state->request[kind];
    request->generation = atomic_fetch_add(&channel->generation, 1) + 1;    // deliveries queued for `previous` die here
    // Who serves this request is settled before the sample feed can see it, so it is never
    // fed from both sides. A hand-over that happens right now is caught up by the reconcile
    // pass SCCMSetControllerLive schedules, which waits for this lock.
    BOOL controller = SCCMOverriding(kind);
    atomic_store(&request->forwarded, !controller);
    state->request[kind] = request;
    atomic_store(&channel->style, queue && handler ? SCCMStylePush : SCCMStylePull);
    if (kind == SCCMKindDeviceMotion) atomic_store(&state->frame, (unsigned long)request->frame);
    SCCMFeedReplace(previous, request);
    if (!controller) {
        SCCMOriginalStart(entry, manager, frame, queue, handler);
    } else if (previous && atomic_load(&previous->forwarded)) {
        // The device sensors stay off; this was a restart in the middle of a hand-over, with
        // the previous request still running on the real manager.
        SCCMOriginalVoid(SCCM_ENTRY(kind, SCCMOpStop), manager);
    }
    [state->transition unlock];

    if (first) {
        NSString *frameText = usesFrame ? [NSString stringWithFormat:@" referenceFrame=%lu", (unsigned long)frame] : @"";
        SCLog(@"cm: first -%s manager=%p thread=%s%@ queue=%@ handler=%@ interval=%g s; source: %@",
              kSCCMSelectors[entry], manager, SCCMThreadName(), frameText, SCCMQueueName(queue), handler ? @"yes" : @"none",
              atomic_load(&channel->interval), controller ? @"controller (device sensors not started)" : @"device (controller not live)");
    }
}

static void SCCMStop(id manager, SCCMKind kind) {
    int entry = SCCM_ENTRY(kind, SCCMOpStop);
    if (SCCMIsInternalCall(entry)) {
        SCCMOriginalVoid(entry, manager);
        return;
    }
    BOOL first = SCCMNoteCall(entry);
    if (first) SCLog(@"cm: first -%s manager=%p thread=%s; source: %@", kSCCMSelectors[entry], manager, SCCMThreadName(), SCCMSourceName(kind));
    if (!gKindEnabled[kind]) {
        SCCMOriginalVoid(entry, manager);
        return;
    }
    SCCMManagerState *state = SCCMExistingState(manager);
    if (!state) {
        // Nothing was ever started through the hooks on this manager.
        if (gMode == SCCMModeWhenConnected) SCCMOriginalVoid(entry, manager);
        return;
    }
    __attribute__((objc_precise_lifetime)) SCCMRequest *previous = nil;     // released after the lock, see SCCMStart
    if (!SCCMLockTransition(state, entry, manager)) {
        SCCMOriginalVoid(entry, manager);
        return;
    }
    previous = state->request[kind];
    state->request[kind] = nil;
    atomic_fetch_add(&state->channel[kind]->generation, 1);     // nothing queued may be delivered after this returns
    atomic_store(&state->channel[kind]->style, SCCMStyleNone);
    if (kind == SCCMKindDeviceMotion) atomic_store(&state->frame, (unsigned long)kSCCMDefaultFrame);
    SCCMFeedReplace(previous, nil);
    // The real manager is told whenever it may be running: always while the device is the
    // source (plain pass-through), otherwise only if a hand-over has not stopped it yet.
    BOOL forwarded = previous && atomic_load(&previous->forwarded);
    if (gMode == SCCMModeWhenConnected && (forwarded || !SCCMOverriding(kind))) SCCMOriginalVoid(entry, manager);
    [state->transition unlock];
}

static double SCCMInterval(id manager, SCCMKind kind) {
    int entry = SCCM_ENTRY(kind, SCCMOpInterval);
    if (SCCMIsInternalCall(entry)) return SCCMOriginalDouble(entry, manager);
    BOOL first = SCCMNoteCall(entry);
    double result;
    if (SCCMOverriding(kind)) {
        SCCMManagerState *state = SCCMExistingState(manager);
        if (state) result = atomic_load(&state->channel[kind]->interval);
        else result = gMode == SCCMModeWhenConnected ? SCCMOriginalDouble(entry, manager) : kSCCMDefaultInterval;
    } else {
        result = SCCMOriginalDouble(entry, manager);
    }
    if (first) SCLog(@"cm: first -%s manager=%p thread=%s -> %g s; source: %@", kSCCMSelectors[entry], manager, SCCMThreadName(), result, SCCMSourceName(kind));
    return result;
}

static void SCCMSetInterval(id manager, SCCMKind kind, double interval) {
    static _Atomic(double) lastLogged[SCCMKindCount];
    static _Atomic(uint32_t) changesLogged[SCCMKindCount];
    int entry = SCCM_ENTRY(kind, SCCMOpSetInterval);
    if (SCCMIsInternalCall(entry)) {
        SCCMOriginalSetDouble(entry, manager, interval);
        return;
    }
    // Engines set the interval more than once (old Unity: 0.0 first, the real one later), so
    // changes are logged too, a few times.
    BOOL first = SCCMNoteCall(entry);
    BOOL changed = atomic_exchange(&lastLogged[kind], interval) != interval;
    if (first || (changed && atomic_fetch_add(&changesLogged[kind], 1) < 8)) {
        SCLog(@"cm: -%s%g manager=%p thread=%s; source: %@%@", kSCCMSelectors[entry], interval, manager, SCCMThreadName(), SCCMSourceName(kind),
              interval > 0 ? @"" : @" (0 = every controller sample)");
    }
    if (!gKindEnabled[kind]) {
        SCCMOriginalSetDouble(entry, manager, interval);
        return;
    }
    atomic_store(&SCCMState(manager)->channel[kind]->interval, interval);
    // Keep the real manager configured too, so that a later replay runs at the rate the game asked for.
    if (gMode == SCCMModeWhenConnected) SCCMOriginalSetDouble(entry, manager, interval);
}

#define SCCM_DEFINE_KIND_HOOKS(Name, kind) \
    static BOOL SCCMHook##Name##Available(id self, SEL _cmd) { return SCCMAvailable(self, kind); } \
    static BOOL SCCMHook##Name##Active(id self, SEL _cmd) { return SCCMActive(self, kind); } \
    static id SCCMHook##Name##Data(id self, SEL _cmd) { return SCCMData(self, kind); } \
    static void SCCMHook##Name##Start(id self, SEL _cmd) { SCCMStart(self, kind, SCCM_ENTRY(kind, SCCMOpStart), 0, nil, nil); } \
    static void SCCMHook##Name##StartQueue(id self, SEL _cmd, NSOperationQueue *queue, id handler) { \
        SCCMStart(self, kind, SCCM_ENTRY(kind, SCCMOpStartQueue), 0, queue, handler); } \
    static void SCCMHook##Name##Stop(id self, SEL _cmd) { SCCMStop(self, kind); } \
    static double SCCMHook##Name##Interval(id self, SEL _cmd) { return SCCMInterval(self, kind); } \
    static void SCCMHook##Name##SetInterval(id self, SEL _cmd, double interval) { SCCMSetInterval(self, kind, interval); }

SCCM_DEFINE_KIND_HOOKS(Accelerometer, SCCMKindAccelerometer)
SCCM_DEFINE_KIND_HOOKS(Gyro, SCCMKindGyro)
SCCM_DEFINE_KIND_HOOKS(DeviceMotion, SCCMKindDeviceMotion)

static void SCCMHookStartFrame(id self, SEL _cmd, NSUInteger frame) {
    SCCMStart(self, SCCMKindDeviceMotion, SCCMEntryStartFrame, frame, nil, nil);
}

static void SCCMHookStartFrameQueue(id self, SEL _cmd, NSUInteger frame, NSOperationQueue *queue, id handler) {
    SCCMStart(self, SCCMKindDeviceMotion, SCCMEntryStartFrameQueue, frame, queue, handler);
}

static NSUInteger SCCMHookFrame(id self, SEL _cmd) {
    if (SCCMIsInternalCall(SCCMEntryFrame)) return SCCMOriginalUnsigned(SCCMEntryFrame, self);
    BOOL first = SCCMNoteCall(SCCMEntryFrame);
    NSUInteger result;
    if (SCCMOverriding(SCCMKindDeviceMotion)) {
        // The frame of the running request. The controller has no compass, so every frame
        // gets the same gyro + accelerometer attitude with an arbitrary yaw origin.
        SCCMManagerState *state = SCCMExistingState(self);
        result = state ? atomic_load(&state->frame) : kSCCMDefaultFrame;
    } else {
        result = SCCMOriginalUnsigned(SCCMEntryFrame, self);
    }
    if (first) {
        SCLog(@"cm: first -%s manager=%p thread=%s -> %lu; source: %@", kSCCMSelectors[SCCMEntryFrame], self, SCCMThreadName(),
              (unsigned long)result, SCCMSourceName(SCCMKindDeviceMotion));
    }
    return result;
}

static NSUInteger SCCMHookAvailableFrames(id self, SEL _cmd) {
    NSUInteger original = SCCMOriginalUnsigned(SCCMEntryAvailableFrames, self);
    if (SCCMIsInternalCall(SCCMEntryAvailableFrames)) return original;
    NSUInteger result = original | kSCCMControllerFrames;
    if (SCCMNoteCall(SCCMEntryAvailableFrames)) {
        SCLog(@"cm: first +%s thread=%s -> %lu (the device itself says %lu)", kSCCMSelectors[SCCMEntryAvailableFrames],
              SCCMThreadName(), (unsigned long)result, (unsigned long)original);
    }
    return result;
}

static NSInteger SCCMHookAuthorization(id self, SEL _cmd) {
    NSInteger original = (NSInteger)SCCMOriginalUnsigned(SCCMEntryAuthorization, self);
    if (SCCMIsInternalCall(SCCMEntryAuthorization)) return original;
    // No permission is involved in reading the controller, so a game must not refuse to
    // start motion updates because the user never allowed the iPad's own sensors.
    NSInteger result = SCCMOverriding(SCCMKindGyro) ? kSCCMAuthorized : original;
    if (SCCMNoteCall(SCCMEntryAuthorization)) {
        SCLog(@"cm: first +%s thread=%s -> %ld (the device itself says %ld); source: %@", kSCCMSelectors[SCCMEntryAuthorization],
              SCCMThreadName(), (long)result, (long)original, SCCMSourceName(SCCMKindGyro));
    }
    return result;
}

#pragma mark - Installation

// Type codes that are passed and returned the same way count as one: BOOL is a signed char
// on some ABIs, and whether a 64-bit integer was declared signed is of no consequence here.
// A hook must not be refused, and with it the whole redirection, over such a difference.
static char SCCMTypeClass(char code) {
    switch (code) {
        case 'c': case 'C': case 'B': return 'B';
        case 'q': case 'Q': return 'q';
        default: return code;
    }
}

// "B16@0:8" matches "B@:". Returns NO if the method does not have the expected shape.
static BOOL SCCMSignatureMatches(Method method, const char *expected) {
    const char *p = method_getTypeEncoding(method);
    if (!p) return NO;
    for (; *p; p++) {
        if (isdigit((unsigned char)*p)) continue;       // stack offsets
        if (SCCMTypeClass(*p) != SCCMTypeClass(*expected)) return NO;
        expected++;
    }
    return *expected == '\0';
}

static const char *SCCMExpectedSignature(int entry) {
    switch (entry) {
        case SCCMEntryStartFrame:      return "v@:Q";
        case SCCMEntryStartFrameQueue: return "v@:Q@@?";
        case SCCMEntryFrame:           return "Q@:";
        case SCCMEntryAvailableFrames: return "Q@:";
        case SCCMEntryAuthorization:   return "q@:";
        default:                       return kSCCMOpSignatures[entry % SCCMOpsPerKind];
    }
}

static void SCCMInstallHooksOnce(void) {
    static const IMP hooks[SCCMEntryCount] = {
        (IMP)SCCMHookAccelerometerAvailable, (IMP)SCCMHookAccelerometerActive, (IMP)SCCMHookAccelerometerData,
        (IMP)SCCMHookAccelerometerStart, (IMP)SCCMHookAccelerometerStartQueue, (IMP)SCCMHookAccelerometerStop,
        (IMP)SCCMHookAccelerometerInterval, (IMP)SCCMHookAccelerometerSetInterval,

        (IMP)SCCMHookGyroAvailable, (IMP)SCCMHookGyroActive, (IMP)SCCMHookGyroData,
        (IMP)SCCMHookGyroStart, (IMP)SCCMHookGyroStartQueue, (IMP)SCCMHookGyroStop,
        (IMP)SCCMHookGyroInterval, (IMP)SCCMHookGyroSetInterval,

        (IMP)SCCMHookDeviceMotionAvailable, (IMP)SCCMHookDeviceMotionActive, (IMP)SCCMHookDeviceMotionData,
        (IMP)SCCMHookDeviceMotionStart, (IMP)SCCMHookDeviceMotionStartQueue, (IMP)SCCMHookDeviceMotionStop,
        (IMP)SCCMHookDeviceMotionInterval, (IMP)SCCMHookDeviceMotionSetInterval,

        (IMP)SCCMHookStartFrame, (IMP)SCCMHookStartFrameQueue, (IMP)SCCMHookFrame,
        (IMP)SCCMHookAvailableFrames, (IMP)SCCMHookAuthorization,
    };

    NSString *mode = [[SCConfigString(@"cm", @"whenConnected") stringByTrimmingCharactersInSet:
                       [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    SCCMMode wanted = SCCMModeWhenConnected;
    if ([mode isEqualToString:@"always"]) wanted = SCCMModeAlways;
    else if ([mode isEqualToString:@"off"]) wanted = SCCMModeOff;
    else if (![mode isEqualToString:@"whenconnected"]) SCLog(@"cm: unknown value cm=%@, using whenConnected", mode);

    NSString *accel = [[SCConfigString(@"cmAccel", @"device") stringByTrimmingCharactersInSet:
                        [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    BOOL accelFromController = [accel isEqualToString:@"controller"];
    if (!accelFromController && ![accel isEqualToString:@"device"]) SCLog(@"cm: unknown value cmAccel=%@, using device", accel);
    gAccelName = accelFromController ? @"controller" : @"device";

    if (wanted == SCCMModeOff) {
        SCLog(@"cm: cm=off, CMMotionManager is left untouched");
        return;
    }

    Class managerClass = objc_getClass("CMMotionManager");
    if (!managerClass) {
        gInstallFailure = @"class CMMotionManager not found";
        SCLog(@"cm: class CMMotionManager not found (CoreMotion not loaded); nothing hooked");
        return;
    }

    // Resolve and check everything before touching anything: a manager with only some of its
    // methods replaced would start updates on one side and read them on the other.
    Method methods[SCCMEntryCount] = { NULL };
    BOOL complete = YES;
    for (int entry = 0; entry < SCCMEntryCount; entry++) {
        BOOL classMethod = entry >= SCCMEntryInstanceCount;
        gSelector[entry] = sel_registerName(kSCCMSelectors[entry]);
        Method method = classMethod ? class_getClassMethod(managerClass, gSelector[entry])
                                    : class_getInstanceMethod(managerClass, gSelector[entry]);
        if (!method) {
            if (classMethod) {
                SCLog(@"cm: +[CMMotionManager %s] does not exist on this OS, not hooked", kSCCMSelectors[entry]);
            } else {
                SCLog(@"cm: -[CMMotionManager %s] is missing", kSCCMSelectors[entry]);
                complete = NO;
            }
            continue;
        }
        if (!SCCMSignatureMatches(method, SCCMExpectedSignature(entry))) {
            SCLog(@"cm: %c[CMMotionManager %s] has the encoding %s, expected the shape %s", classMethod ? '+' : '-',
                  kSCCMSelectors[entry], method_getTypeEncoding(method) ?: "(none)", SCCMExpectedSignature(entry));
            if (!classMethod) complete = NO;
            continue;
        }
        methods[entry] = method;
    }
    if (!complete) {
        gInstallFailure = @"CMMotionManager methods missing or of another shape";
        SCLog(@"cm: CMMotionManager does not look as expected; nothing hooked, the game keeps the device sensors");
        return;
    }
    if (pthread_key_create(&gDepthKey, NULL) != 0) {
        gInstallFailure = @"no thread-specific key";
        SCLog(@"cm: no thread-specific key available; nothing hooked, the game keeps the device sensors");
        return;
    }

    gFeed = [NSMutableArray array];
    gStates = [NSHashTable weakObjectsHashTable];
    gHandoverQueue = dispatch_queue_create("sctweak.coremotion.handover", DISPATCH_QUEUE_SERIAL);
    gMode = wanted;
    gModeName = wanted == SCCMModeAlways ? @"always" : @"whenConnected";
    gKindEnabled[SCCMKindGyro] = YES;
    gKindEnabled[SCCMKindDeviceMotion] = YES;
    gKindEnabled[SCCMKindAccelerometer] = accelFromController;

    // All originals are on record before the first hook goes in: a hook reaches for the
    // originals of other entry points too (a start may have to stop, a hand-over replays).
    for (int entry = 0; entry < SCCMEntryCount; entry++) {
        if (methods[entry]) gOriginal[entry] = method_getImplementation(methods[entry]);
    }
    for (int entry = 0; entry < SCCMEntryCount; entry++) {
        if (!methods[entry]) continue;
        method_setImplementation(methods[entry], hooks[entry]);
        gHookCount++;
    }
    SCLog(@"cm: hooked %d of %d CMMotionManager methods; cm=%@ cmAccel=%@ (accelerometer calls are %@)", gHookCount,
          (int)SCCMEntryCount, gModeName, gAccelName, accelFromController ? @"redirected like the gyro" : @"logged and passed through");
}

void SCCMInstallHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ SCCMInstallHooksOnce(); });
}

#pragma mark - Interface orientation

static NSString *SCCMOrientationName(int orientation) {
    switch (orientation) {
        case SCOrientationPortrait:           return @"portrait";
        case SCOrientationPortraitUpsideDown: return @"upsideDown";
        case SCOrientationLandscapeLeft:      return @"landscapeLeft";
        case SCOrientationLandscapeRight:     return @"landscapeRight";
        default:                              return @"unknown";
    }
}

static void SCCMReportOrientation(SCOrientation orientation, NSString *source) {
    if (atomic_exchange(&gOrientation, (int)orientation) == (int)orientation) return;
    SCCoreSetInterfaceOrientation(orientation);
    SCLog(@"cm: interface orientation %@ (%@)", SCCMOrientationName(orientation), source);
}

#if TARGET_OS_IOS

// Main thread. Reads the orientation of the scene the player is looking at. UIKit's values
// are translated by name, so nothing depends on the two enums sharing numbers.
static void SCCMRefreshOrientation(NSString *reason) {
    UIInterfaceOrientation found = UIInterfaceOrientationUnknown;
    NSInteger foundRank = 0;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        UIInterfaceOrientation orientation;
        if (@available(iOS 16.0, *)) {
            orientation = windowScene.effectiveGeometry.interfaceOrientation;
        } else {
            orientation = windowScene.interfaceOrientation;
        }
        if (orientation == UIInterfaceOrientationUnknown) continue;
        NSInteger rank = scene.activationState == UISceneActivationStateForegroundActive ? 3
                       : scene.activationState == UISceneActivationStateForegroundInactive ? 2 : 1;
        if (rank > foundRank) {
            foundRank = rank;
            found = orientation;
        }
    }
    SCOrientation orientation;
    switch (found) {
        case UIInterfaceOrientationPortrait:           orientation = SCOrientationPortrait; break;
        case UIInterfaceOrientationPortraitUpsideDown: orientation = SCOrientationPortraitUpsideDown; break;
        case UIInterfaceOrientationLandscapeLeft:      orientation = SCOrientationLandscapeLeft; break;
        case UIInterfaceOrientationLandscapeRight:     orientation = SCOrientationLandscapeRight; break;
        default:
            SCLogOnce(@"cm.orientation.unknown", @"cm: no window scene with a known interface orientation yet (%@); keeping %@",
                      reason, atomic_load(&gOrientation) ? SCCMOrientationName(atomic_load(&gOrientation)) : @"SCCore's default");
            return;
    }
    if ((int)orientation == atomic_load(&gOrientation)) return;
    SCCMReportOrientation(orientation, [NSString stringWithFormat:@"%@, %@ scene", reason,
                                        foundRank == 3 ? @"active" : foundRank == 2 ? @"inactive foreground" : @"background"]);
}

static void SCCMStartOrientationTracking(void) {
    static NSMutableArray *observers;       // tokens stay registered for the life of the process
    observers = [NSMutableArray array];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    void (^observe)(NSString *) = ^(NSString *name) {
        id token = [center addObserverForName:name object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            SCCMRefreshOrientation(name);
        }];
        [observers addObject:token];
    };
    observe(UISceneDidActivateNotification);
    observe(UISceneWillEnterForegroundNotification);
    observe(UIApplicationDidBecomeActiveNotification);
    // Deprecated since iOS 13 but still posted by some app life cycles; named by string so
    // that no deprecated symbol is referenced.
    observe(@"UIApplicationDidChangeStatusBarOrientationNotification");
    // The device turning is only a hint: the interface follows after its rotation animation,
    // or not at all if the game locks its orientation. Look now and again shortly after.
    id token = [center addObserverForName:UIDeviceOrientationDidChangeNotification object:nil queue:[NSOperationQueue mainQueue]
                               usingBlock:^(NSNotification *note) {
        SCCMRefreshOrientation(@"device rotated");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            SCCMRefreshOrientation(@"after device rotation");
        });
    }];
    [observers addObject:token];

    // Safety net: UIKit has no notification that covers every way a scene can change its
    // orientation on every supported iOS version.
    NSTimer *timer = [NSTimer timerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *t) {
        SCCMRefreshOrientation(@"periodic check");
    }];
    timer.tolerance = 0.5;
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];

    SCCMRefreshOrientation(@"launch");
}

#endif

void SCCMAppDidFinishLaunching(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Run the attitude self-check now so that its verdict is in the log even if the game
        // never asks for device motion.
        if (gMode != SCCMModeOff) SCCMProbeAttitude();

        NSString *setting = [[SCConfigString(@"cmOrient", @"auto") stringByTrimmingCharactersInSet:
                              [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
        int fixed = [setting isEqualToString:@"portrait"] ? SCOrientationPortrait
                  : [setting isEqualToString:@"upsidedown"] ? SCOrientationPortraitUpsideDown
                  : [setting isEqualToString:@"landscapeleft"] ? SCOrientationLandscapeLeft
                  : [setting isEqualToString:@"landscaperight"] ? SCOrientationLandscapeRight : 0;
        if (fixed) {
            SCCMReportOrientation((SCOrientation)fixed, @"fixed by config cmOrient");
            return;
        }
        if (![setting isEqualToString:@"auto"]) SCLog(@"cm: unknown value cmOrient=%@, using auto", setting);
#if TARGET_OS_IOS
        SCCMStartOrientationTracking();
#else
        SCCMReportOrientation(SCOrientationPortrait, @"this platform has no interface orientation");
#endif
    });
}

#pragma mark - Status

static BOOL SCCMEntryIsStart(int entry) {
    if (entry == SCCMEntryStartFrame || entry == SCCMEntryStartFrameQueue) return YES;
    if (entry >= SCCMKindCount * SCCMOpsPerKind) return NO;
    return entry % SCCMOpsPerKind == SCCMOpStart || entry % SCCMOpsPerKind == SCCMOpStartQueue;
}

NSString *SCCMStatusLine(void) {
    NSString *orientation = SCCMOrientationName(atomic_load(&gOrientation));
    if (gMode == SCCMModeOff) {
        // "off" by config and "asked for but not installed" must not look alike in the log.
        if (gInstallFailure) return [NSString stringWithFormat:@"cm=NOT HOOKED (%@) orient=%@", gInstallFailure, orientation];
        return [NSString stringWithFormat:@"cm=off orient=%@", orientation];
    }

    NSMutableString *line = [NSMutableString stringWithFormat:@"cm=%@ accel=%@ live=%d source=%@ hooks=%d managers=%d active[",
                             gModeName, gAccelName, (int)atomic_load(&gControllerLive),
                             SCCMOverriding(SCCMKindGyro) ? @"controller" : @"device", gHookCount, atomic_load(&gManagerCount)];
    // What the games' managers are running right now, e.g. "gyro pull 1, deviceMotion push 1".
    int pull[SCCMKindCount] = { 0 }, push[SCCMKindCount] = { 0 };
    for (SCCMManagerState *state in SCCMAllStates()) {
        for (int kind = 0; kind < SCCMKindCount; kind++) {
            int style = atomic_load(&state->channel[kind]->style);
            if (style == SCCMStylePull) pull[kind]++;
            else if (style == SCCMStylePush) push[kind]++;
        }
    }
    BOOL any = NO;
    for (int kind = 0; kind < SCCMKindCount; kind++) {
        if (pull[kind]) [line appendFormat:@"%s%s pull %d", any ? ", " : "", kSCCMKindNames[kind], pull[kind]];
        any = any || pull[kind];
        if (push[kind]) [line appendFormat:@"%s%s push %d", any ? ", " : "", kSCCMKindNames[kind], push[kind]];
        any = any || push[kind];
    }
    if (!any) [line appendString:@"none"];

    uint64_t dropped = atomic_load(&gDropped[SCCMKindAccelerometer]) + atomic_load(&gDropped[SCCMKindGyro])
                     + atomic_load(&gDropped[SCCMKindDeviceMotion]);
    [line appendFormat:@"] pulls a/g/dm=%u/%u/%u pushed a/g/dm=%llu/%llu/%llu dropped=%llu liveChanges=%u internalCalls=%u lockTimeouts=%u orient=%@ starts[",
     atomic_load(&gCalls[SCCM_ENTRY(SCCMKindAccelerometer, SCCMOpData)]), atomic_load(&gCalls[SCCM_ENTRY(SCCMKindGyro, SCCMOpData)]),
     atomic_load(&gCalls[SCCM_ENTRY(SCCMKindDeviceMotion, SCCMOpData)]),
     (unsigned long long)atomic_load(&gPushed[SCCMKindAccelerometer]), (unsigned long long)atomic_load(&gPushed[SCCMKindGyro]),
     (unsigned long long)atomic_load(&gPushed[SCCMKindDeviceMotion]), (unsigned long long)dropped,
     atomic_load(&gLiveChanges), atomic_load(&gInternalCalls), atomic_load(&gLockTimeouts), orientation];
    // Which start variants the game has used, with call counts.
    any = NO;
    for (int entry = 0; entry < SCCMEntryCount; entry++) {
        uint32_t calls = atomic_load(&gCalls[entry]);
        if (!calls || !SCCMEntryIsStart(entry)) continue;
        [line appendFormat:@"%s%s=%u", any ? " " : "", kSCCMSelectors[entry], calls];
        any = YES;
    }
    [line appendString:any ? @"]" : @"none]"];
    return line;
}
