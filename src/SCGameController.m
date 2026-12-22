// SCGameController — see SCGameController.h.
//
// The game is shown a "snapshot" GCController (+[GCController controllerWithExtendedGamepad]),
// the one kind of controller whose elements an app may write. A snapshot is silent in four
// ways, and each has its own remedy here:
//
//   * the system never lists it           -> hooks on +controllers / +current, and the
//                                            connect / current notifications posted by hand
//   * writing single elements never fires -> every frame is written into a second, private
//     the profile-level handlers             snapshot and committed with
//                                            -setStateFromExtendedGamepad: / -setStateFromMotion:
//   * its GCMotion reports no capability  -> private flag setters where they exist, plus
//                                            hooks on the four has... getters
//   * it calls itself "ExtendedGamepad"   -> hooks on -vendorName / -productCategory, also
//     of category "MFi", as do its           answering for captures taken of it
//     captures
//
// All of this was only ever observed on macOS. The start-up self-test repeats the
// observations on two throw-away snapshots and writes a PASS / FAIL line per item into the
// log, so a difference on iPadOS shows up there instead of as a controller that does nothing.
//
// Threads: the two snapshots are created, published and unpublished on the main thread.
// Frames are written on the main thread too (or on the transport queue with gcPush = ble),
// always under gPushLock. The hooks run on whatever thread the game calls from (Unreal:
// its game thread) and read only atomics and values that never change after start-up.

#import "SCGameController.h"
#import "SCHaptics.h"

#import <GameController/GameController.h>
#import <dlfcn.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <pthread.h>
#import <stdatomic.h>

#import "SCConfig.h"
#import "SCCore.h"
#import "SCLog.h"

#pragma mark - Settings (read once in SCGCInstallHooks, never changed afterwards)

typedef NS_ENUM(int, SCGCNativePolicy) {
    SCGCNativePreferNative = 0,     // a native Steam Controller wins: the fake is withheld
    SCGCNativePreferFake,           // the fake wins: the native one is hidden from the game
    SCGCNativeBoth,                 // both are listed
};

static NSString *gIdentityName    = @"xbox";
static NSString *gVendorName      = @"Xbox Wireless Controller";
static NSString *gProductCategory = @"Xbox One";
static SCGCNativePolicy gNativePolicy = SCGCNativePreferNative;
static BOOL gPreferReal;            // gcCurrent = real: real pads first, +current prefers them
static BOOL gPushOnCallerThread;    // gcPush = ble
static BOOL gSwapMenuView;
static NSString *gQamElementKey;    // element the Quick Access button is delivered on, or nil
static BOOL gMotionEnabled = YES;
static BOOL gPauseHandlerEnabled;
static BOOL gSelfTestEnabled = YES;
static double gUnpublishDelay = 2.0;
static double gMinimumPress = 0.05; // gcMinPress: seconds a button stays down on the fake once it went down

// How a controller in the system's list is recognised as the OS's own support for this
// controller. The product category is the one string that is fixed by Apple's profile class.
// The name is the device's own: SDL tests for "Steam Controller", Valve's Android code says
// the Bluetooth name begins "Steam Ctrl", and what iPadOS reports is not known - hence a
// setting (nativeNamePrefix, comma-separated beginnings of the name, letter case ignored).
// "Steam" alone would be too wide: a "Steam Deck Controller" is a different pad, and the
// simulator's built-in one ("Gamepad", category MFi) must not match either.
static NSString *const kNativeSteamCategory = @"Steam Controller";
static NSString *const kNativeNamePrefixDefault = @"Steam Controller,Steam Ctrl";
enum { kNativeNamePrefixMinLength = 3 };    // anything shorter would take nearly every controller for it
static NSArray<NSString *> *gNativeNamePrefixes;

// How long after a system controller appeared its rotation rate is read for the log.
static const double kSystemMotionSampleDelay = 2.0;
// How long after launch the keyboard / mouse lists are read a second time.
static const double kKeyboardMouseSecondLook = 2.0;

#pragma mark - State

// Main thread only (frames: under gPushLock). Created once, kept for the life of the process:
// games keep the pointer across reconnects, and the profile's back pointer is weak.
static GCController *gFake;
static GCController *gStage;

// The same two objects for the hooks, which run on any thread and only compare addresses
// or hand the published object out. Written once, before anything can be published.
static _Atomic(uintptr_t) gFakeAddress;
static _Atomic(uintptr_t) gFakeMotionAddress;

static _Atomic(bool) gHooksInstalled;
static _Atomic(bool) gLinkReady;
static _Atomic(bool) gPublished;
static _Atomic(bool) gEnumeratedSincePublish;   // a game called +controllers while published
static _Atomic(bool) gFakeIsCurrent;
static _Atomic(bool) gHideNatives;              // native = preferFake, while the fake is (being) published
static _Atomic(bool) gPushPending;
static _Atomic(bool) gDelayedPushPending;
static _Atomic(bool) gLinkLossPending;          // the link dropped and the fake has not been written neutral since
static _Atomic(int)  gNativeState;              // 0 none seen, 1 fake withheld, 2 native hidden, 3 both listed

// Main thread only.
static BOOL gDebouncePending;
static uint64_t gDebounceGeneration;
static BOOL gPostingSynthetic;
static NSHashTable<GCController *> *gDismissedNatives;
static NSHashTable<GCController *> *gMotionSampled;     // system controllers whose rotation rate was logged

// Guarded by gPushLock: everything a frame write touches.
static os_unfair_lock gPushLock = OS_UNFAIR_LOCK_INIT;
enum { kMaxStageButtons = 16 };
static GCControllerButtonInput *gStageButton[kMaxStageButtons];
static uint32_t gStageButtonMask[kMaxStageButtons];
static int gStageButtonCount;
static BOOL gPushEnabled;
static uint32_t gPauseMask;
static uint32_t gShownButtons;          // the button word the fake shows now
static double gPressedAt[32];           // SCUptime() at which each bit of gShownButtons went down
static BOOL gMotionWritten;             // gLastMotionIndex / gLastRotationRateWritten describe the fake's motion
static uint64_t gLastMotionIndex;
static GCRotationRate gLastRotationRateWritten;

// What the game actually called (`frameworkCalls`: the same entry points reached from inside
// the GameController framework, which says nothing about the game). Diagnostics only.
static struct {
    _Atomic(uint64_t) controllers, current, capture, input, battery, motionFlags, frameworkCalls;
    _Atomic(uint64_t) connectObservers, currentObservers, lateDelivered, lateSkipped;
    _Atomic(uint64_t) frames, pushes, followUps, motionPushes, foreignMotionWrites;
    _Atomic(uint64_t) publishes, unpublishes, linkLossReleases;
} gCount;

static _Atomic(int) gSelfTestState;     // 0 not run, 1 running, 2 finished, 3 switched off
static _Atomic(int) gSelfTestPassed;
static _Atomic(int) gSelfTestFailed;

static void evaluate(void);
static void schedulePushAfter(double delay);

#pragma mark - Small helpers

static NSString *threadName(void) {
    return pthread_main_np() ? @"main thread" : @"background thread";
}

// File name of the image that contains `address`. `isGameController` tells whether that
// image belongs to the system's GameController framework family, i.e. whether a call from
// there is the framework talking to itself rather than the game asking.
static NSString *imageName(const void *address, BOOL *isGameController) {
    *isGameController = NO;
    Dl_info info;
    if (!address || !dladdr(address, &info) || !info.dli_fname) return @"?";
    const char *path = info.dli_fname;
    *isGameController = strstr(path, "/System/Library/") != NULL && strstr(path, "GameController") != NULL;
    const char *slash = strrchr(path, '/');
    return @(slash ? slash + 1 : path) ?: @"?";
}

// Whether the code at `caller` is the GameController framework itself. dladdr is far too
// slow for hooks an engine calls every frame, so the answer is kept per call site: the low
// bit of a cached return address holds it. Each address has two of the 64 slots to live in,
// so the handful of call sites a game has do not keep evicting one another.
static BOOL callerIsFramework(const void *caller) {
    enum { kSlots = 64 };
    static _Atomic(uintptr_t) cache[kSlots];
    uintptr_t address = (uintptr_t)caller & ~(uintptr_t)1;
    if (!address) return NO;
    unsigned home = (unsigned)(((address >> 2) ^ (address >> 8) ^ (address >> 14)) % kSlots);
    unsigned second = (home + 1) % kSlots;
    uintptr_t first = atomic_load(&cache[home]), other = atomic_load(&cache[second]);
    if ((first & ~(uintptr_t)1) == address) return (first & 1) != 0;
    if ((other & ~(uintptr_t)1) == address) return (other & 1) != 0;

    BOOL internal = NO;
    (void)imageName(caller, &internal);
    uintptr_t entry = address | (internal ? 1 : 0);
    uintptr_t empty = 0;
    if (!atomic_compare_exchange_strong(&cache[home], &empty, entry)) {
        empty = 0;
        if (!atomic_compare_exchange_strong(&cache[second], &empty, entry)) atomic_store(&cache[home], entry);
    }
    return internal;
}

// Counts one call of a hooked entry point and logs the first one with the image it came
// from (UnityFramework, the game binary, libobjc for -performSelector: ...). Calls the
// framework makes to itself - a capture reads the motion flags, for example - are counted
// apart and reported as NO: they must not be mistaken for the game using that API.
static BOOL countGameCall(_Atomic(uint64_t) *counter, const void *caller, NSString *what, NSString *note) {
    if (callerIsFramework(caller)) {
        atomic_fetch_add(&gCount.frameworkCalls, 1);
        return NO;
    }
    if (atomic_fetch_add(counter, 1) == 0) {
        BOOL ignored = NO;
        SCLogOnce([@"gc.call." stringByAppendingString:what], @"gc: engine call: %@ (first caller: %@, %@)%@",
                  what, imageName(caller, &ignored), threadName(), note ?: @"");
    }
    return YES;
}

// Captures of the fake are marked with an associated object so the identity and motion
// hooks answer for them as well. The association dies with the capture and the runtime
// serialises access, which a shared weak table would need its own lock for.
static char kOursKey;
typedef NS_ENUM(int, SCGCOwnership) {
    SCGCNotOurs = 0,
    SCGCOurs,               // the published controller, its motion, or a capture of either
    SCGCOursSelfTest,       // a self-test object: answered like ours, not counted as a game call
};

static void markAsOurs(id object, BOOL selfTest) {
    if (object) objc_setAssociatedObject(object, &kOursKey, selfTest ? @NO : @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static SCGCOwnership ownershipOf(id object) {
    uintptr_t address = (uintptr_t)(__bridge void *)object;
    if (!address) return SCGCNotOurs;
    if (address == atomic_load(&gFakeAddress) || address == atomic_load(&gFakeMotionAddress)) return SCGCOurs;
    NSNumber *mark = objc_getAssociatedObject(object, &kOursKey);
    if (!mark) return SCGCNotOurs;
    return mark.boolValue ? SCGCOurs : SCGCOursSelfTest;
}

static GCController *publishedFake(void) {
    return (__bridge GCController *)(void *)atomic_load(&gFakeAddress);
}

static BOOL isUnitQuaternion(SCQuat q) {
    double norm = q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w;
    return isfinite(norm) && norm > 0.5 && norm < 1.5;
}

static double finiteOrZero(double value) {
    return isfinite(value) ? value : 0.0;
}

static float clampUnit(float value) {
    return isfinite(value) ? fminf(1.0f, fmaxf(0.0f, value)) : 0.0f;
}

static float clampSigned(float value) {
    return isfinite(value) ? fminf(1.0f, fmaxf(-1.0f, value)) : 0.0f;
}

#pragma mark - Original implementations

static NSArray<GCController *> *(*gOrigControllers)(id, SEL);
static GCController *(*gOrigCurrent)(id, SEL);
static NSString *(*gOrigVendorName)(id, SEL);
static NSString *(*gOrigProductCategory)(id, SEL);
static GCController *(*gOrigCapture)(id, SEL);
static id (*gOrigInput)(id, SEL);
static BOOL (*gOrigHasRotationRate)(id, SEL);
static BOOL (*gOrigHasAttitude)(id, SEL);
static BOOL (*gOrigHasGravityAndUserAcceleration)(id, SEL);
static BOOL (*gOrigHasAttitudeAndRotationRate)(id, SEL);
static void (*gOrigAddObserverSelector)(id, SEL, id, SEL, NSNotificationName, id);
static id (*gOrigAddObserverBlock)(id, SEL, NSNotificationName, id, NSOperationQueue *, void (^)(NSNotification *));

static NSNotificationCenter *gDefaultCenter;

// What the system itself lists, without the fake and without counting as a game call.
static NSArray<GCController *> *systemControllers(void) {
    NSArray<GCController *> *list = gOrigControllers ? gOrigControllers([GCController class], @selector(controllers)) : nil;
    return list ?: @[];
}

static GCController *systemCurrent(void) {
    return gOrigCurrent ? gOrigCurrent([GCController class], @selector(current)) : nil;
}

static NSString *systemVendorName(GCController *controller) {
    return gOrigVendorName ? gOrigVendorName(controller, @selector(vendorName)) : controller.vendorName;
}

static NSString *systemProductCategory(GCController *controller) {
    return gOrigProductCategory ? gOrigProductCategory(controller, @selector(productCategory)) : controller.productCategory;
}

// One of GCMotion's public has... getters as the system answers it. Where the hook could
// not be installed there is no original to call, and the plain getter is the system's.
static BOOL systemFlag(BOOL (*original)(id, SEL), GCMotion *motion, const char *selectorName) {
    SEL selector = sel_registerName(selectorName);
    if (original) return original(motion, selector);
    return [motion respondsToSelector:selector] ? ((BOOL (*)(id, SEL))objc_msgSend)(motion, selector) : NO;
}

typedef NS_ENUM(int, SCGCNativeMatch) {
    SCGCNativeNoMatch = 0,
    SCGCNativeMatchCategory,        // productCategory is "Steam Controller"
    SCGCNativeMatchName,            // vendorName begins with an entry of nativeNamePrefix
    SCGCNativeMatchBoth,
};

static NSString *matchingNamePrefix(NSString *name) {
    for (NSString *prefix in gNativeNamePrefixes) {
        if ([name rangeOfString:prefix options:NSCaseInsensitiveSearch | NSAnchoredSearch].location != NSNotFound) return prefix;
    }
    return nil;
}

// Whether a controller is the OS's own Steam Controller, and by which of the two tests.
// Both read the system's answers, not the identity the hooks give out; the fake and its
// captures are never it, whatever identity they were given (identity = steam).
static SCGCNativeMatch nativeMatch(GCController *controller, NSString *__autoreleasing *matchedPrefix) {
    if (matchedPrefix) *matchedPrefix = nil;
    if (!controller || ownershipOf(controller) != SCGCNotOurs) return SCGCNativeNoMatch;
    BOOL byCategory = [systemProductCategory(controller) isEqualToString:kNativeSteamCategory];
    // The hooks ask on every +controllers call while a native pad is hidden, and one hit is enough for them.
    if (byCategory && !matchedPrefix) return SCGCNativeMatchCategory;
    NSString *name = systemVendorName(controller);
    NSString *prefix = [name isKindOfClass:[NSString class]] ? matchingNamePrefix(name) : nil;
    if (matchedPrefix) *matchedPrefix = prefix;
    if (byCategory) return prefix ? SCGCNativeMatchBoth : SCGCNativeMatchCategory;
    return prefix ? SCGCNativeMatchName : SCGCNativeNoMatch;
}

static BOOL isNativeSteamController(GCController *controller) {
    return nativeMatch(controller, NULL) != SCGCNativeNoMatch;
}

static NSString *nativeNamePrefixList(void) {
    return [NSString stringWithFormat:@"'%@'", [gNativeNamePrefixes componentsJoinedByString:@"', '"]];
}

// For the log, about every system controller: which test made it the OS's own Steam
// Controller, or that none did - with the setting to change if that verdict is wrong.
static NSString *describeNativeMatch(GCController *controller) {
    NSString *prefix = nil;
    switch (nativeMatch(controller, &prefix)) {
        case SCGCNativeMatchBoth:
            return [NSString stringWithFormat:@"<- the OS's own Steam Controller: productCategory is '%@', and vendorName begins with '%@' (nativeNamePrefix)",
                    kNativeSteamCategory, prefix];
        case SCGCNativeMatchCategory:
            return [NSString stringWithFormat:@"<- the OS's own Steam Controller: productCategory is '%@' (vendorName begins with none of %@)",
                    kNativeSteamCategory, nativeNamePrefixList()];
        case SCGCNativeMatchName:
            return [NSString stringWithFormat:@"<- the OS's own Steam Controller: vendorName begins with '%@' (nativeNamePrefix; productCategory is not '%@')",
                    prefix, kNativeSteamCategory];
        case SCGCNativeNoMatch:
            break;
    }
    return [NSString stringWithFormat:@"- not taken for the OS's own Steam Controller: productCategory is not '%@' and vendorName begins with none of %@ "
            @"(if this IS the Steam Controller, put the beginning of its name into nativeNamePrefix)", kNativeSteamCategory, nativeNamePrefixList()];
}

static NSString *describe(GCController *controller) {
    if (!controller) return @"(none)";
    return [NSString stringWithFormat:@"'%@' / '%@' (%p)", systemVendorName(controller), systemProductCategory(controller), controller];
}

// What a system controller's GCMotion says about itself, through the unhooked getters.
// Strictly reading: sensorsActive belongs to the game, and is never set here on a
// controller that is not ours.
static NSString *describeSystemMotion(GCController *controller) {
    GCMotion *motion = controller.motion;
    if (!motion) return @"motion=0";
    return [NSString stringWithFormat:@"motion=1 hasRotationRate=%d hasAttitude=%d hasGravityAndUserAcceleration=%d sensorsRequireManualActivation=%d sensorsActive=%d",
            systemFlag(gOrigHasRotationRate, motion, "hasRotationRate"), systemFlag(gOrigHasAttitude, motion, "hasAttitude"),
            systemFlag(gOrigHasGravityAndUserAcceleration, motion, "hasGravityAndUserAcceleration"),
            motion.sensorsRequireManualActivation, motion.sensorsActive];
}

#pragma mark - Hooks G1, G2: +controllers, +current

static NSArray<GCController *> *hookControllers(id self, SEL _cmd) {
    void *caller = __builtin_extract_return_addr(__builtin_return_address(0));
    NSArray<GCController *> *real = gOrigControllers ? gOrigControllers(self, _cmd) : nil;
    if (!real) real = @[];

    BOOL published = atomic_load(&gPublished);
    if (countGameCall(&gCount.controllers, caller, @"+[GCController controllers]", nil) &&
        published && !atomic_exchange(&gEnumeratedSincePublish, true)) {
        // From here on the game knows the controller by enumeration. (The framework reading
        // its own list would not count: it must not cancel what a late observer is owed.)
        BOOL ignored = NO;
        SCLog(@"gc: +controllers enumerated by %@ since publish; observers registering from now on are not sent a second announcement",
              imageName(caller, &ignored));
    }
    BOOL hideNatives = atomic_load(&gHideNatives);
    if (!published && !hideNatives) return real;

    GCController *fake = publishedFake();
    NSMutableArray<GCController *> *list = [NSMutableArray arrayWithCapacity:real.count + 1];
    if (published && !gPreferReal) [list addObject:fake];
    for (GCController *controller in real) {
        if (controller == fake) continue;
        if (hideNatives && isNativeSteamController(controller)) continue;
        [list addObject:controller];
    }
    if (published && gPreferReal) [list addObject:fake];
    return [list copy];
}

static GCController *hookCurrent(id self, SEL _cmd) {
    void *caller = __builtin_extract_return_addr(__builtin_return_address(0));
    GCController *real = gOrigCurrent ? gOrigCurrent(self, _cmd) : nil;
    countGameCall(&gCount.current, caller, @"+[GCController current]", nil);
    if (real && atomic_load(&gHideNatives) && isNativeSteamController(real)) real = nil;
    if (!atomic_load(&gPublished) || (gPreferReal && real)) return real;
    return publishedFake();
}

#pragma mark - Hooks G3, G4: identity, captures, controller.input

// The fake's haptics drive the real controller's rumble motors (SCHaptics.m). A snapshot
// has none of its own.
static id (*gOrigHaptics)(id, SEL);
static id hookHaptics(id self, SEL _cmd) {
    if (ownershipOf(self) != SCGCNotOurs) {
        id haptics = SCHapticsDeviceHaptics();
        if (haptics) return haptics;
    }
    return gOrigHaptics ? gOrigHaptics(self, _cmd) : nil;
}

// The real controller's battery, as SCCore heard it last. GCDeviceBattery cannot be made by
// an app, but its two properties are all there is to it, so a subclass answers them.
@interface SCDeviceBattery : GCDeviceBattery
@end

@implementation SCDeviceBattery
- (float)batteryLevel {
    SCCoreBattery battery;
    return SCCoreCopyBattery(&battery) ? (float)battery.percent / 100.0f : 0.0f;
}
- (GCDeviceBatteryState)batteryState {
    SCCoreBattery battery;
    if (!SCCoreCopyBattery(&battery)) return GCDeviceBatteryStateUnknown;
    switch (battery.state) {
        case SCCoreBatteryDischarging: return GCDeviceBatteryStateDischarging;
        case SCCoreBatteryCharging:    return GCDeviceBatteryStateCharging;
        case SCCoreBatteryFull:        return GCDeviceBatteryStateFull;
        case SCCoreBatteryUnknown:     break;
    }
    return GCDeviceBatteryStateUnknown;
}
// The controller's `battery` is declared as a copy, so a game may well make one.
- (id)copyWithZone:(NSZone *)zone { return self; }
@end

static GCDeviceBattery *gBattery;   // written once, before its hook is installed

// Always the same object, also while nothing is known: a game asks for it once, when the
// controller connects, and reads its level later.
static id (*gOrigBattery)(id, SEL);
static id hookBattery(id self, SEL _cmd) {
    void *caller = __builtin_extract_return_addr(__builtin_return_address(0));
    SCGCOwnership ownership = ownershipOf(self);
    if (ownership == SCGCNotOurs) return gOrigBattery ? gOrigBattery(self, _cmd) : nil;
    if (ownership == SCGCOurs) countGameCall(&gCount.battery, caller, @"-[GCController battery] on the fake", nil);
    return gBattery;
}

static NSString *hookVendorName(id self, SEL _cmd) {
    if (ownershipOf(self) != SCGCNotOurs) return gVendorName;
    return gOrigVendorName ? gOrigVendorName(self, _cmd) : nil;
}

static NSString *hookProductCategory(id self, SEL _cmd) {
    if (ownershipOf(self) != SCGCNotOurs) return gProductCategory;
    return gOrigProductCategory ? gOrigProductCategory(self, _cmd) : nil;
}

// A capture is a plain snapshot again: named "ExtendedGamepad", category "MFi", and
// without the motion capability the hooks add. Unreal reads the controller through a
// fresh capture every tick, so captures of the fake have to keep answering like the fake.
static GCController *hookCapture(id self, SEL _cmd) {
    void *caller = __builtin_extract_return_addr(__builtin_return_address(0));
    GCController *copy = gOrigCapture ? gOrigCapture(self, _cmd) : nil;
    SCGCOwnership ownership = ownershipOf(self);
    if (ownership == SCGCNotOurs || !copy) return copy;

    if (ownership == SCGCOurs) {
        countGameCall(&gCount.capture, caller, @"-[GCController capture] on the fake", @"; captures keep its identity and motion flags");
    }
    BOOL selfTest = ownership == SCGCOursSelfTest;
    markAsOurs(copy, selfTest);
    markAsOurs(copy.motion, selfTest);
    SEL setVendorName = sel_registerName("setVendorName:");
    if ([copy respondsToSelector:setVendorName]) {
        ((void (*)(id, SEL, id))objc_msgSend)(copy, setVendorName, gVendorName);
    }
    return copy;
}

// iOS 17's GCControllerLiveInput of a snapshot is empty and never updates. Nothing can be
// done about that here, but a game that reads it explains a "connected but dead" report.
static id hookInput(id self, SEL _cmd) {
    void *caller = __builtin_extract_return_addr(__builtin_return_address(0));
    if (ownershipOf(self) == SCGCOurs) {
        countGameCall(&gCount.input, caller, @"-[GCController input] on the fake",
                      @". A snapshot's live input has no elements: a game that reads only this API gets nothing from the fake controller");
    }
    return gOrigInput ? gOrigInput(self, _cmd) : nil;
}

#pragma mark - Hook G5: motion capability flags

// A snapshot's GCMotion stores whatever is written to it but claims to have nothing, and
// SDL offers controller gyro only if hasRotationRate says YES. For the fake's motion and
// the motion of its captures the answer is therefore ours: YES, or NO for all four with
// gcMotion = 0 (a capture would otherwise still claim a rotation rate that is never fed).

#define SC_GC_MOTION_FLAG_HOOK(function, original, selectorName)                \
    static BOOL function(id self, SEL _cmd) {                                   \
        void *caller = __builtin_extract_return_addr(__builtin_return_address(0)); \
        SCGCOwnership ownership = ownershipOf(self);                            \
        if (ownership == SCGCNotOurs) return original ? original(self, _cmd) : NO;  \
        if (ownership == SCGCOurs) {                                            \
            countGameCall(&gCount.motionFlags, caller, @"-[GCMotion has...] capability flag on the fake", @" (" selectorName ")"); \
        }                                                                       \
        return gMotionEnabled;                                                  \
    }

SC_GC_MOTION_FLAG_HOOK(hookHasRotationRate, gOrigHasRotationRate, "hasRotationRate")
SC_GC_MOTION_FLAG_HOOK(hookHasAttitude, gOrigHasAttitude, "hasAttitude")
SC_GC_MOTION_FLAG_HOOK(hookHasGravityAndUserAcceleration, gOrigHasGravityAndUserAcceleration, "hasGravityAndUserAcceleration")
SC_GC_MOTION_FLAG_HOOK(hookHasAttitudeAndRotationRate, gOrigHasAttitudeAndRotationRate, "hasAttitudeAndRotationRate")

#pragma mark - Hook G6: observers that register after the controller was announced

// A real controller that is already paired at launch is announced by notification a moment
// after the process starts, and engines are written around that: Unreal only listens, Unity's
// legacy input only polls +controllers, SDL does both. The fake may be published before an
// engine has registered, so an observer that arrives late is sent the announcement on its
// own - unless the game has enumerated +controllers since, in which case it already knows
// the controller and a second announcement could occupy a second player slot.

typedef NS_ENUM(int, SCGCAnnouncement) {
    SCGCAnnouncementNone = 0,
    SCGCAnnouncementConnect,
    SCGCAnnouncementCurrent,
    SCGCAnnouncementKinds,
};

// Each time the fake is announced as connected, or as current, that announcement gets the
// next serial number of its kind. The number travels with the notification object posted
// for it, as an associated object, where the game does not see it.
static _Atomic(uint64_t) gAnnouncementSerial[SCGCAnnouncementKinds];
static char kAnnouncementSerialKey;

static NSNotificationName announcementName(SCGCAnnouncement kind) {
    return kind == SCGCAnnouncementConnect ? GCControllerDidConnectNotification : GCControllerDidBecomeCurrentNotification;
}

// Main thread. The notification to post for a new announcement of `kind`.
static NSNotification *newAnnouncement(SCGCAnnouncement kind) {
    uint64_t serial = atomic_fetch_add(&gAnnouncementSerial[kind], 1) + 1;
    NSNotification *note = [NSNotification notificationWithName:announcementName(kind) object:gFake];
    objc_setAssociatedObject(note, &kAnnouncementSerialKey, @(serial), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return note;
}

// What one block observer has been told. An engine may register on its own thread (Unreal:
// the game thread) at the very moment the main thread publishes, and then nothing can tell
// whether the regular post still reached the new observer. Both ways of reaching it - the
// post and the announcement made to it alone - therefore claim the announcement here first,
// and only the first claim is delivered.
@interface SCGCObserverRecord : NSObject
- (BOOL)claim:(uint64_t)serial;
@end

@implementation SCGCObserverRecord {
    _Atomic(uint64_t) _told;    // serial of the newest announcement this observer received
}

- (BOOL)claim:(uint64_t)serial {
    uint64_t told = atomic_load(&_told);
    while (told < serial) {
        if (atomic_compare_exchange_weak(&_told, &told, serial)) return YES;
    }
    return NO;
}

@end

static SCGCAnnouncement announcementFor(id center, NSNotificationName name, id object) {
    if (!name || center != gDefaultCenter) return SCGCAnnouncementNone;
    SCGCAnnouncement kind = SCGCAnnouncementNone;
    if ([GCControllerDidConnectNotification isEqual:name]) kind = SCGCAnnouncementConnect;
    else if ([GCControllerDidBecomeCurrentNotification isEqual:name]) kind = SCGCAnnouncementCurrent;
    if (kind == SCGCAnnouncementNone) return kind;
    // An observer filtered to some other controller is not waiting for ours.
    if (object && (uintptr_t)(__bridge void *)object != atomic_load(&gFakeAddress)) return SCGCAnnouncementNone;
    return kind;
}

static BOOL announcementStillTrue(SCGCAnnouncement kind) {
    if (!atomic_load(&gPublished)) return NO;
    return kind == SCGCAnnouncementConnect || atomic_load(&gFakeIsCurrent);
}

// Records the registration and decides whether this observer has to be told on its own.
// Called after the observer was really added: published + not yet added means the regular
// post will reach it, so the decision must not be taken earlier.
static BOOL recordObserver(SCGCAnnouncement kind, NSString *style) {
    atomic_fetch_add(kind == SCGCAnnouncementConnect ? &gCount.connectObservers : &gCount.currentObservers, 1);
    NSNotificationName name = announcementName(kind);
    BOOL published = atomic_load(&gPublished);
    BOOL enumerated = atomic_load(&gEnumeratedSincePublish);
    SCLogOnce([NSString stringWithFormat:@"gc.observer.%d.%@", (int)kind, style],
              @"gc: engine call: observer for %@ registered (%@, %@; published=%d)", name, style, threadName(), published);
    if (!announcementStillTrue(kind)) return NO;

    if (enumerated) {
        if (atomic_fetch_add(&gCount.lateSkipped, 1) < 16) {
            SCLog(@"gc: late observer for %@ (%@): +controllers was enumerated since publish, so it is not announced again", name, style);
        }
        return NO;
    }
    if (atomic_fetch_add(&gCount.lateDelivered, 1) < 16) {
        SCLog(@"gc: late observer for %@ (%@): registered after publish and nothing enumerated +controllers, announcing to it alone", name, style);
    }
    return YES;
}

// Selector observers are called by the notification center directly, so the regular post
// cannot be seen from here. One that registers on another thread while the main thread is
// inside that very post may be told twice; registering on the main thread, where native
// code does it, is exact.
static void hookAddObserverSelector(id self, SEL _cmd, id observer, SEL selector, NSNotificationName name, id object) {
    if (gOrigAddObserverSelector) gOrigAddObserverSelector(self, _cmd, observer, selector, name, object);
    SCGCAnnouncement kind = announcementFor(self, name, object);
    if (kind == SCGCAnnouncementNone || !observer || !selector) return;
    if (!recordObserver(kind, @"selector")) return;

    // The observer must not be kept alive for this, and forming a weak reference to an
    // object that refuses it (or is being deallocated) is a fatal error in the runtime.
    SEL allowsWeakReference = sel_registerName("allowsWeakReference");
    if ([observer respondsToSelector:allowsWeakReference] && !((BOOL (*)(id, SEL))objc_msgSend)(observer, allowsWeakReference)) {
        SCLogOnce(@"gc.observer.noweak", @"gc: late observer of class %s cannot be referenced weakly; it is not announced to on its own",
                  object_getClassName(observer));
        return;
    }
    __weak id weakObserver = observer;
    dispatch_async(dispatch_get_main_queue(), ^{
        id target = weakObserver;
        if (!target || !announcementStillTrue(kind)) return;
        NSMethodSignature *signature = [target methodSignatureForSelector:selector];
        NSNotification *note = [NSNotification notificationWithName:announcementName(kind) object:publishedFake()];
        if (signature.numberOfArguments == 3) ((void (*)(id, SEL, id))objc_msgSend)(target, selector, note);
        else if (signature.numberOfArguments == 2) ((void (*)(id, SEL))objc_msgSend)(target, selector);
    });
}

static id hookAddObserverBlock(id self, SEL _cmd, NSNotificationName name, id object, NSOperationQueue *queue, void (^block)(NSNotification *)) {
    if (!gOrigAddObserverBlock) return nil;
    SCGCAnnouncement kind = announcementFor(self, name, object);
    if (kind == SCGCAnnouncementNone || !block) return gOrigAddObserverBlock(self, _cmd, name, object, queue, block);

    // The game's block is registered inside one of ours, which passes every notification on
    // unchanged except a second delivery of the same announcement of the fake.
    void (^handler)(NSNotification *) = [block copy];
    SCGCObserverRecord *record = [SCGCObserverRecord new];
    id token = gOrigAddObserverBlock(self, _cmd, name, object, queue, ^(NSNotification *note) {
        NSNumber *serial = note ? objc_getAssociatedObject(note, &kAnnouncementSerialKey) : nil;
        if (serial && ![record claim:serial.unsignedLongLongValue]) return;
        handler(note);
    });
    if (!recordObserver(kind, @"block")) return token;

    // queue == nil means "on the posting thread", and the announcements are posted on main.
    [(queue ?: [NSOperationQueue mainQueue]) addOperationWithBlock:^{
        if (!announcementStillTrue(kind) || ![record claim:atomic_load(&gAnnouncementSerial[kind])]) return;
        handler([NSNotification notificationWithName:announcementName(kind) object:publishedFake()]);
    }];
    return token;
}

#pragma mark - Installing the hooks

static const char *skipTypeQualifiers(const char *types) {
    while (*types && strchr("rnNoORV", *types)) types++;
    return types;
}

// Replaces one method implementation and stores the previous one in `originalSlot`.
// A method that the class only inherits gets an override on the class itself, so the
// superclass and its other subclasses are left alone. The return type is compared with
// what the replacement returns: a selector whose shape changed in some OS release is
// reported and left untouched rather than called through the wrong prototype.
static void installHook(Class cls, BOOL classMethod, const char *selectorName, IMP replacement, void *originalSlot,
                        const char *returnTypes, NSMutableArray<NSString *> *report) {
    NSString *label = [NSString stringWithFormat:@"%c%s", classMethod ? '+' : '-', selectorName];
    SEL selector = sel_registerName(selectorName);
    Class target = classMethod ? object_getClass(cls) : cls;
    Method method = target ? class_getInstanceMethod(target, selector) : NULL;
    if (!method) {
        [report addObject:[label stringByAppendingString:@" MISSING"]];
        return;
    }
    const char *types = method_getTypeEncoding(method);
    const char *returnType = types ? skipTypeQualifiers(types) : "";
    if (!*returnType || !strchr(returnTypes, *returnType)) {
        [report addObject:[NSString stringWithFormat:@"%@ SKIPPED (unexpected signature %s)", label, types ?: "?"]];
        return;
    }
    // The original is in place before the replacement can be reached from another thread.
    IMP *slot = (IMP *)originalSlot;
    IMP original = method_getImplementation(method);
    *slot = original;
    if (!class_addMethod(target, selector, replacement, types)) {
        IMP previous = method_setImplementation(method, replacement);
        if (previous != original) *slot = previous;
    }
    [report addObject:label];
}

static NSString *configToken(NSString *key, NSString *defaultValue) {
    NSString *value = SCConfigString(key, defaultValue).lowercaseString;
    for (NSString *noise in @[@" ", @"_", @"-"]) value = [value stringByReplacingOccurrencesOfString:noise withString:@""];
    return value;
}

// nativeNamePrefix: beginnings of a name, separated by commas. Quotes and blanks around an
// entry are dropped and empty entries skipped; an entry with fewer than three letters or
// digits cannot mean one particular controller and goes into `rejected`.
//
// The file is typed on the iPad, whose keyboard turns a typed quote into a curly one and, in
// a Chinese or Japanese layout, types a full-width or ideographic comma. A list written that
// way would otherwise be one entry that begins with a quote and matches no controller, with
// nothing in the log calling it wrong - so those characters count as what was meant, and a
// semicolon separates too.
static NSArray<NSString *> *parseNamePrefixes(NSString *text, NSMutableArray<NSString *> *rejected) {
    NSMutableArray<NSString *> *prefixes = [NSMutableArray array];
    NSCharacterSet *separators = [NSCharacterSet characterSetWithCharactersInString:@",;\uFF0C\u3001\uFF1B"];
    NSMutableCharacterSet *padding = [[NSCharacterSet whitespaceAndNewlineCharacterSet] mutableCopy];
    [padding addCharactersInString:@"\"'\u201C\u201D\u2018\u2019\uFF02\uFF07"];
    NSCharacterSet *alphanumerics = [NSCharacterSet alphanumericCharacterSet];
    for (NSString *part in [text componentsSeparatedByCharactersInSet:separators]) {
        NSString *prefix = [part stringByTrimmingCharactersInSet:padding];
        if (!prefix.length) continue;
        NSUInteger meaningful = 0;
        for (NSUInteger i = 0; i < prefix.length; i++) meaningful += [alphanumerics characterIsMember:[prefix characterAtIndex:i]];
        if (meaningful < kNativeNamePrefixMinLength) [rejected addObject:prefix];
        else if (![prefixes containsObject:prefix]) [prefixes addObject:prefix];
    }
    return prefixes;
}

static void readSettings(void) {
    NSString *identity = configToken(@"identity", @"xbox");
    if ([identity isEqualToString:@"steam"]) {
        gVendorName = @"Steam Controller";
        gProductCategory = @"Steam Controller";
    } else if ([identity isEqualToString:@"dualsense"]) {
        gVendorName = @"DualSense Wireless Controller";
        gProductCategory = @"DualSense";
    } else if ([identity isEqualToString:@"mfi"]) {
        gVendorName = @"Steam Controller (MFi)";
        gProductCategory = @"MFi";
    } else {
        if (![identity isEqualToString:@"xbox"]) {
            SCLog(@"gc: config identity = '%@' unknown (xbox|steam|dualsense|mfi); using xbox", identity);
        }
        identity = @"xbox";
    }
    gIdentityName = identity;

    NSString *native = configToken(@"native", @"preferNative");
    if ([native isEqualToString:@"preferfake"]) gNativePolicy = SCGCNativePreferFake;
    else if ([native isEqualToString:@"both"]) gNativePolicy = SCGCNativeBoth;
    else if (![native isEqualToString:@"prefernative"]) {
        SCLog(@"gc: config native = '%@' unknown (preferFake|preferNative|both); using preferNative", native);
    }

    NSString *prefixText = SCConfigString(@"nativeNamePrefix", kNativeNamePrefixDefault);
    NSMutableArray<NSString *> *rejected = [NSMutableArray array];
    NSArray<NSString *> *prefixes = parseNamePrefixes(prefixText, rejected);
    if (prefixes.count == 0) {
        SCLog(@"gc: config nativeNamePrefix = '%@' holds no usable beginning of a controller name (a comma-separated list, each entry "
              @"with at least %d letters or digits); using %@", prefixText, (int)kNativeNamePrefixMinLength, kNativeNamePrefixDefault);
        prefixes = parseNamePrefixes(kNativeNamePrefixDefault, [NSMutableArray array]);
    } else if (rejected.count) {
        SCLog(@"gc: config nativeNamePrefix: ignoring '%@' (an entry with fewer than %d letters or digits would take nearly every "
              @"controller for the OS's own Steam Controller); using '%@'", [rejected componentsJoinedByString:@"', '"],
              (int)kNativeNamePrefixMinLength, [prefixes componentsJoinedByString:@"', '"]);
    }
    gNativeNamePrefixes = [prefixes copy];

    NSString *current = configToken(@"gcCurrent", @"fake");
    gPreferReal = [current isEqualToString:@"real"];
    if (!gPreferReal && ![current isEqualToString:@"fake"]) {
        SCLog(@"gc: config gcCurrent = '%@' unknown (fake|real); using fake", current);
    }

    NSString *push = configToken(@"gcPush", @"main");
    gPushOnCallerThread = [push isEqualToString:@"ble"];
    if (!gPushOnCallerThread && ![push isEqualToString:@"main"]) {
        SCLog(@"gc: config gcPush = '%@' unknown (main|ble); using main", push);
    }

    NSString *qam = configToken(@"qamButton", @"none");
    if ([qam isEqualToString:@"home"]) gQamElementKey = GCInputButtonHome;
    else if ([qam isEqualToString:@"leftbumper"]) gQamElementKey = @"Left Bumper";
    else if ([qam isEqualToString:@"rightbumper"]) gQamElementKey = @"Right Bumper";
    else if (![qam isEqualToString:@"none"]) {
        SCLog(@"gc: config qamButton = '%@' unknown (none|home|leftBumper|rightBumper); leaving Quick Access unmapped", qam);
    }

    gSwapMenuView        = SCConfigBool(@"swapMenuView", NO);
    gMotionEnabled       = SCConfigBool(@"gcMotion", YES);
    gPauseHandlerEnabled = SCConfigBool(@"pauseHandler", NO);
    gSelfTestEnabled     = SCConfigBool(@"gcSelfTest", YES);
    gUnpublishDelay      = fmin(60.0, fmax(0.0, finiteOrZero(SCConfigDouble(@"gcUnpublishDelay", 2.0))));
    gMinimumPress        = fmin(1.0, fmax(0.0, finiteOrZero(SCConfigDouble(@"gcMinPress", 0.05))));
}

void SCGCInstallHooks(void) {
    if (atomic_exchange(&gHooksInstalled, true)) return;
    readSettings();
    gDefaultCenter = [NSNotificationCenter defaultCenter];

    NSMutableArray<NSString *> *report = [NSMutableArray array];
    Class controller = [GCController class];
    Class motion = [GCMotion class];
    // The class the default center really is, in case that is a subclass with its own
    // implementations: only this one instance matters.
    Class center = object_getClass(gDefaultCenter);
    installHook(controller, YES, "controllers", (IMP)hookControllers, &gOrigControllers, "@", report);
    installHook(controller, YES, "current", (IMP)hookCurrent, &gOrigCurrent, "@", report);
    installHook(controller, NO, "vendorName", (IMP)hookVendorName, &gOrigVendorName, "@", report);
    installHook(controller, NO, "productCategory", (IMP)hookProductCategory, &gOrigProductCategory, "@", report);
    installHook(controller, NO, "capture", (IMP)hookCapture, &gOrigCapture, "@", report);
    installHook(controller, NO, "input", (IMP)hookInput, &gOrigInput, "@", report);
    installHook(controller, NO, "haptics", (IMP)hookHaptics, &gOrigHaptics, "@", report);
    // The public initialiser is marked unavailable; NSObject's is all it needs here.
    gBattery = ((id (*)(id, SEL))objc_msgSend)([SCDeviceBattery alloc], @selector(init));
    installHook(controller, NO, "battery", (IMP)hookBattery, &gOrigBattery, "@", report);
    installHook(motion, NO, "hasRotationRate", (IMP)hookHasRotationRate, &gOrigHasRotationRate, "Bc", report);
    installHook(motion, NO, "hasAttitude", (IMP)hookHasAttitude, &gOrigHasAttitude, "Bc", report);
    installHook(motion, NO, "hasGravityAndUserAcceleration", (IMP)hookHasGravityAndUserAcceleration, &gOrigHasGravityAndUserAcceleration, "Bc", report);
    installHook(motion, NO, "hasAttitudeAndRotationRate", (IMP)hookHasAttitudeAndRotationRate, &gOrigHasAttitudeAndRotationRate, "Bc", report);
    installHook(center, NO, "addObserver:selector:name:object:", (IMP)hookAddObserverSelector, &gOrigAddObserverSelector, "v", report);
    installHook(center, NO, "addObserverForName:object:queue:usingBlock:", (IMP)hookAddObserverBlock, &gOrigAddObserverBlock, "@", report);

    SCLog(@"gc: hooks: %@ (observer hooks on class %s)", [report componentsJoinedByString:@", "], class_getName(center));
    SCLog(@"gc: identity %@ = vendorName '%@', productCategory '%@'; native=%@ (a system controller counts as the OS's own Steam "
          @"Controller if its productCategory is '%@' or its vendorName begins with one of nativeNamePrefix: %@) "
          @"gcCurrent=%@ gcPush=%@ swapMenuView=%d qamButton=%@ "
          @"gcMotion=%d pauseHandler=%d gcUnpublishDelay=%.1f s gcMinPress=%.3f s",
          gIdentityName, gVendorName, gProductCategory,
          gNativePolicy == SCGCNativePreferFake ? @"preferFake" : gNativePolicy == SCGCNativeBoth ? @"both" : @"preferNative",
          kNativeSteamCategory, nativeNamePrefixList(),
          gPreferReal ? @"real" : @"fake", gPushOnCallerThread ? @"ble" : @"main", gSwapMenuView,
          gQamElementKey ?: @"none", gMotionEnabled, gPauseHandlerEnabled, gUnpublishDelay, gMinimumPress);
    if (!gOrigControllers) {
        SCLog(@"gc: +[GCController controllers] could not be hooked: the fake controller cannot be listed, only notification-driven games will see it");
    }
}

#pragma mark - Frames

// Writes the complete gamepad state into the staging snapshot and commits it. The commit is
// a full copy - whatever the staging snapshot does not hold is reset on the fake - and it is
// the only public write that fires GCExtendedGamepad.valueChangedHandler and
// valueDidChangeHandler in addition to the per-element handlers.
static void writeGamepadLocked(const SCGamepadFrame *frame) {
    GCExtendedGamepad *stage = gStage.extendedGamepad;
    uint32_t buttons = frame->buttons;
    for (int i = 0; i < gStageButtonCount; i++) {
        [gStageButton[i] setValue:(buttons & gStageButtonMask[i]) ? 1.0f : 0.0f];
    }

    // The d-pad and a fully pulled trigger are in the frame twice: as values describing this
    // instant, and as bits in `buttons`. Only the bits remember a tap that was over before
    // this push (SCCore's latch, and the minimum press time below), so a bit fills in
    // wherever the value shows nothing.
    float leftTrigger = (buttons & SC_BTN_LT_FULL) ? 1.0f : clampUnit(frame->lt);
    float rightTrigger = (buttons & SC_BTN_RT_FULL) ? 1.0f : clampUnit(frame->rt);
    float dpadX = clampSigned(frame->dpadX), dpadY = clampSigned(frame->dpadY);
    if (dpadX == 0.0f) dpadX = (float)(((buttons & SC_BTN_DPAD_RIGHT) != 0) - ((buttons & SC_BTN_DPAD_LEFT) != 0));
    if (dpadY == 0.0f) dpadY = (float)(((buttons & SC_BTN_DPAD_UP) != 0) - ((buttons & SC_BTN_DPAD_DOWN) != 0));

    [stage.leftTrigger setValue:leftTrigger];
    [stage.rightTrigger setValue:rightTrigger];
    // GCControllerDirectionPad is +y up, like the controller's own report: no negation.
    [stage.leftThumbstick setValueForXAxis:clampSigned(frame->lx) yAxis:clampSigned(frame->ly)];
    [stage.rightThumbstick setValueForXAxis:clampSigned(frame->rx) yAxis:clampSigned(frame->ry)];
    [stage.dpad setValueForXAxis:dpadX yAxis:dpadY];
    [gFake.extendedGamepad setStateFromExtendedGamepad:stage];
}

// Engines that poll once per frame (Unity's legacy input, SDL) see a press only if it is
// still there at their next poll, and a tap can be over sooner - above all one that SCCore
// latched because it began and ended between two pushes. So a button that went down on the
// fake stays down for at least gMinimumPress. `*buttons` is what the frame asks for and
// becomes what is shown; the result is how long the earliest such hold still has to last,
// 0 if nothing is being held. Buttons in `repeated` are left alone: their pauses are meant,
// and holding the presses would fill them.
static double holdShortPressesLocked(uint32_t *buttons, uint32_t repeated, double now) {
    uint32_t wanted = *buttons, shown = wanted;
    double remaining = 0.0;
    for (uint32_t changed = wanted ^ gShownButtons; changed; changed &= changed - 1) {
        int bit = __builtin_ctz(changed);
        uint32_t mask = 1u << bit;
        if (wanted & mask) {
            gPressedAt[bit] = now;
            continue;
        }
        double left = gPressedAt[bit] + gMinimumPress - now;
        if (left <= 0.0 || (repeated & mask)) continue;
        shown |= mask;
        if (remaining == 0.0 || left < remaining) remaining = left;
    }
    gShownButtons = shown;
    *buttons = shown;
    return remaining;
}

// Everything released and centred, and the gyro at rest: a controller that went silent must
// not keep a button held or keep turning the camera at its last rate. Gravity and attitude
// stay as they were, there is no better guess for them.
static void writeNeutralLocked(void) {
    SCGamepadFrame neutral = {0};
    writeGamepadLocked(&neutral);
    gShownButtons = 0;

    if (!gMotionWritten) return;
    GCMotion *stage = gStage.motion;
    [stage setRotationRate:(GCRotationRate){ 0, 0, 0 }];
    [stage setUserAcceleration:(GCAcceleration){ 0, 0, 0 }];
    [stage setAcceleration:stage.gravity];
    [gFake.motion setStateFromMotion:stage];
    // The next sample is written whatever its index is.
    gMotionWritten = NO;
}

// GCMotion's has... flags and handler behave like the gamepad's: only the commit from a
// second snapshot fires valueChangedHandler. `acceleration` is stored separately from
// gravity and userAcceleration, and it is the one SDL reads, so all of them are written.
//
// A sample is written because its index is new, whatever its `live` says: when the IMU goes
// silent SCCore publishes one more sample, "not rotating" and not live, under a new index,
// and that is exactly what the game has to be shown then.
static void writeMotionLocked(void) {
    GCMotion *fakeMotion = gFake.motion;
    SCMotionSample sample;
    if (!fakeMotion || !SCCoreCopyMotionSample(&sample)) return;
    if (gMotionWritten && sample.index == gLastMotionIndex) return;

    if (gMotionWritten) {
        // Nobody but this file writes the fake's motion. If the value differs from what
        // was written last, the OS is feeding the snapshot from the iPad's own sensors
        // (legacy behaviour for form-fitting MFi pads) and the two sources are fighting.
        GCRotationRate now = fakeMotion.rotationRate;
        GCRotationRate was = gLastRotationRateWritten;
        if (fabs(now.x - was.x) + fabs(now.y - was.y) + fabs(now.z - was.z) > 1e-4) {
            atomic_fetch_add(&gCount.foreignMotionWrites, 1);
            SCLogEvery(@"gc.motion.foreign", 30.0,
                       @"gc: WARNING the fake controller's rotationRate changed behind our back (wrote %.4f %.4f %.4f, read %.4f %.4f %.4f): "
                       @"something else is writing its GCMotion, expect jittery controller gyro (gcMotion = 0 turns the fake's motion off)",
                       was.x, was.y, was.z, now.x, now.y, now.z);
        }
    }

    GCMotion *stage = gStage.motion;
    GCRotationRate rate = { finiteOrZero(sample.gcRotationRate.x), finiteOrZero(sample.gcRotationRate.y), finiteOrZero(sample.gcRotationRate.z) };
    [stage setRotationRate:rate];
    [stage setAcceleration:(GCAcceleration){ finiteOrZero(sample.gcAcceleration.x), finiteOrZero(sample.gcAcceleration.y), finiteOrZero(sample.gcAcceleration.z) }];
    [stage setGravity:(GCAcceleration){ finiteOrZero(sample.gcGravity.x), finiteOrZero(sample.gcGravity.y), finiteOrZero(sample.gcGravity.z) }];
    [stage setUserAcceleration:(GCAcceleration){ finiteOrZero(sample.gcUserAcceleration.x), finiteOrZero(sample.gcUserAcceleration.y), finiteOrZero(sample.gcUserAcceleration.z) }];
    SCQuat q = sample.gcAttitude;
    [stage setAttitude:isUnitQuaternion(q) ? (GCQuaternion){ q.x, q.y, q.z, q.w } : (GCQuaternion){ 0, 0, 0, 1 }];
    [fakeMotion setStateFromMotion:stage];

    gMotionWritten = YES;
    gLastMotionIndex = sample.index;
    gLastRotationRateWritten = rate;
    atomic_fetch_add(&gCount.motionPushes, 1);
}

// Whatever the fake shows from before a link loss is released by the first writer that comes
// along after it - a push, or evaluate() - also if the link is ready again by then: the
// loss and the recovery may both be over before the main queue gets a turn, and without a
// report after them nothing else would ever let go of what was held when the link dropped.
// Returns whether there was such a loss; the neutral state is on the fake then.
static BOOL releaseAfterLinkLossLocked(void) {
    // Cleared before the write: a loss that arrives during it is released once more.
    if (!atomic_exchange(&gLinkLossPending, false)) return NO;
    writeNeutralLocked();
    atomic_fetch_add(&gCount.linkLossReleases, 1);
    return YES;
}

// Shows the newest state on the fake controller. Main thread, or the transport queue with
// gcPush = ble.
static void pushFrame(void) {
    BOOL followUp = NO;
    BOOL menuPressed = NO;
    double holdRemaining = 0.0;

    os_unfair_lock_lock(&gPushLock);
    // Before the frame: with gcPush = ble the first report of a new link may get here ahead
    // of evaluate(), and the release must not land on top of it.
    if (gPushEnabled) (void)releaseAfterLinkLossLocked();
    if (gPushEnabled && atomic_load(&gLinkReady)) {
        SCGamepadFrame frame;
        if (SCCoreTakeGamepadFrame(&frame, &followUp)) {
            uint32_t shownBefore = gShownButtons;
            holdRemaining = holdShortPressesLocked(&frame.buttons, frame.repeated, SCUptime());
            writeGamepadLocked(&frame);
            menuPressed = (frame.buttons & gPauseMask) && !(shownBefore & gPauseMask);
            atomic_fetch_add(&gCount.pushes, 1);
        } else {
            followUp = NO;
        }
        if (gMotionEnabled) writeMotionLocked();
    }
    os_unfair_lock_unlock(&gPushLock);

    // The fake now shows something the controller no longer does: a press SCCore latched
    // (followUp) or one that is being held for its minimum time. No report is owed for
    // that, so the push that shows the release is scheduled here. It comes only after the
    // minimum press time; straight away, a polling engine would never get to see the press.
    if (followUp) atomic_fetch_add(&gCount.followUps, 1);
    if (holdRemaining > 0.0) schedulePushAfter(holdRemaining);
    else if (followUp) schedulePushAfter(gMinimumPress);

    if (menuPressed && gPauseHandlerEnabled) {
        // The framework never calls the deprecated pause handler for a snapshot; very old
        // Unity trampolines learn about the pause button in no other way.
        GCController *fake = publishedFake();
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        void (^handler)(GCController *) = fake.controllerPausedHandler;
#pragma clang diagnostic pop
        if (handler) dispatch_async(fake.handlerQueue ?: dispatch_get_main_queue(), ^{ handler(fake); });
    }
}

// At most one push is ever waiting on the main queue, however many reports arrive.
static void schedulePush(void) {
    if (atomic_exchange(&gPushPending, true)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        atomic_store(&gPushPending, false);
        pushFrame();
    });
}

// One more push after `delay` seconds, on the main queue. A single one is kept waiting; if
// it turns out to be early for what it finds, it schedules its successor.
static void schedulePushAfter(double delay) {
    if (delay <= 0.0) {
        schedulePush();
        return;
    }
    if (atomic_exchange(&gDelayedPushPending, true)) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        atomic_store(&gDelayedPushPending, false);
        pushFrame();
    });
}

void SCGCFrameAvailable(void) {
    atomic_fetch_add(&gCount.frames, 1);
    if (!atomic_load(&gPublished)) return;
    if (gPushOnCallerThread) pushFrame();
    else schedulePush();
}

#pragma mark - Diagnostics: a system controller's gyro, keyboards and mice

// Whether the OS's own controller support brings a gyro decides between leaving the game to
// it and native = preferFake, and the flags alone do not tell: a rotation rate is only
// delivered while sensorsActive is YES, which is the game's to set. So some time after a
// system controller appeared, its rate is read once and logged with the two sensor flags.
// Any thread; the reading and the "once" are done on the main thread.
static void scheduleMotionSample(GCController *controller) {
    if (!controller || ownershipOf(controller) != SCGCNotOurs) return;
    if (!controller.motion && !isNativeSteamController(controller)) return;    // nothing to learn from it
    __weak GCController *weakController = controller;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSystemMotionSampleDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        GCController *target = weakController;
        if (!target || [gMotionSampled containsObject:target]) return;
        // Gone again already: if it comes back, its connect notification asks anew.
        if (![systemControllers() containsObject:target]) return;
        if (!gMotionSampled) gMotionSampled = [NSHashTable weakObjectsHashTable];
        [gMotionSampled addObject:target];

        NSString *who = isNativeSteamController(target) ? @"the OS's own Steam Controller" : @"system controller";
        GCMotion *motion = target.motion;
        if (!motion) {
            SCLog(@"gc: motion sample: %@ %@ still has no GCMotion %.0f s after it appeared: the OS offers no gyro for it through "
                  @"GameController. Controller gyro then needs the tweak's own controller (native = preferFake).",
                  who, describe(target), kSystemMotionSampleDelay);
            return;
        }
        GCRotationRate rate = motion.rotationRate;
        BOOL manual = motion.sensorsRequireManualActivation, active = motion.sensorsActive;
        BOOL moving = fabs(rate.x) + fabs(rate.y) + fabs(rate.z) > 1e-6;
        SCLog(@"gc: motion sample: %@ %@ %.0f s after it appeared: rotationRate (%.4f %.4f %.4f) rad/s, hasRotationRate=%d "
              @"sensorsRequireManualActivation=%d sensorsActive=%d. %@", who, describe(target), kSystemMotionSampleDelay,
              rate.x, rate.y, rate.z, systemFlag(gOrigHasRotationRate, motion, "hasRotationRate"), manual, active,
              moving ? @"The OS delivers a rotation rate for this controller: a game that reads GCMotion gets its gyro without the tweak."
              : manual && !active ? @"Its sensors are switched off until a game sets sensorsActive = YES (this tweak never does that on a "
                                    @"controller it does not own), so the zeros say nothing about whether the OS has a gyro for it."
              : @"All zero although nothing has the sensors switched off: either the controller lay perfectly still, or the OS "
                @"delivers no gyro for it. Move the controller while the game starts and compare this line.");
    });
}

// One GCKeyboard / GCMouse for the log, by the names every GCDevice has.
static NSString *describeDevice(id device) {
    SEL vendorName = sel_registerName("vendorName"), productCategory = sel_registerName("productCategory");
    id name = [device respondsToSelector:vendorName] ? ((id (*)(id, SEL))objc_msgSend)(device, vendorName) : nil;
    id category = [device respondsToSelector:productCategory] ? ((id (*)(id, SEL))objc_msgSend)(device, productCategory) : nil;
    return [NSString stringWithFormat:@"'%@' / '%@'", name, category];
}

// While the controller is in the keyboard mode its firmware starts in, the OS takes it for a
// keyboard and a mouse, and GameController offers those to the game like any other. Whether
// that is the case is only written down here - nothing about keyboards or mice is hooked
// or hidden. Main thread. `explain` adds what the line means; it is left out when the fake
// is published again, where only a change is of interest. `early` marks the reading taken
// during launch: the system may fill in its device lists only some time after it is first
// asked (as apps are told to expect of +controllers, which is why they listen for the
// connect notification), so an empty answer then is no finding, and the line says so.
static void logKeyboardAndMouse(NSString *when, BOOL explain, BOOL early) {
    Class keyboardClass = NSClassFromString(@"GCKeyboard"), mouseClass = NSClassFromString(@"GCMouse");
    SEL coalescedKeyboard = sel_registerName("coalescedKeyboard"), mice = sel_registerName("mice");
    BOOL canAskKeyboard = [keyboardClass respondsToSelector:coalescedKeyboard], canAskMice = [mouseClass respondsToSelector:mice];
    if (!canAskKeyboard && !canAskMice) {
        SCLog(@"gc: keyboard / mouse %@: this OS has neither GCKeyboard.coalescedKeyboard nor GCMouse.mice (iOS 14 brought them), nothing to report", when);
        return;
    }
    id keyboard = canAskKeyboard ? ((id (*)(id, SEL))objc_msgSend)(keyboardClass, coalescedKeyboard) : nil;
    id listed = canAskMice ? ((id (*)(id, SEL))objc_msgSend)(mouseClass, mice) : nil;
    NSArray *mouseList = [listed isKindOfClass:[NSArray class]] ? listed : @[];

    NSMutableString *mouseNames = [NSMutableString string];
    NSUInteger named = 0;
    for (id mouse in mouseList) {
        if (named++ == 4) {
            [mouseNames appendString:@", ..."];
            break;
        }
        [mouseNames appendFormat:@"%@%@", mouseNames.length ? @", " : @": ", describeDevice(mouse)];
    }
    SCLog(@"gc: keyboard / mouse %@: GCKeyboard.coalescedKeyboard is %@, GCMouse.mice lists %lu%@.%@%@",
          when, !canAskKeyboard ? @"not available on this OS" : keyboard ? [@"PRESENT " stringByAppendingString:describeDevice(keyboard)] : @"nil (no keyboard)",
          (unsigned long)mouseList.count, canAskMice ? mouseNames : @" (GCMouse is not available on this OS)",
          !explain ? @"" :
          @" A keyboard or mouse listed here may be the controller itself in keyboard mode (it types keys and moves the pointer, and a "
          @"game that reads GCKeyboard or GCMouse sees that) and should disappear from the player's point of view once the "
          @"maintenance message is accepted; this is only reported, nothing about keyboards or mice is hooked or hidden.",
          !early ? @"" : [NSString stringWithFormat:@" This early the system may not have filled in its lists yet: go by the line "
                          @"\"%.0f s after launch\" and the one at publish.", kKeyboardMouseSecondLook]);
}

#pragma mark - Publish / unpublish

static void post(NSNotificationName name, GCController *controller) {
    [[NSNotificationCenter defaultCenter] postNotificationName:name object:controller];
}

// The fake is "current" while it is published, unless gcCurrent = real and the system has a
// current controller of its own. Posts the matching notification when that changes.
static void updateCurrent(void) {
    BOOL shouldBeCurrent = NO;
    if (atomic_load(&gPublished)) {
        GCController *real = gPreferReal ? systemCurrent() : nil;
        if (real && atomic_load(&gHideNatives) && isNativeSteamController(real)) real = nil;
        shouldBeCurrent = real == nil;
    }
    if (atomic_load(&gFakeIsCurrent) == shouldBeCurrent) return;    // this thread is the only writer
    if (shouldBeCurrent) {
        NSNotification *announcement = newAnnouncement(SCGCAnnouncementCurrent);
        atomic_store(&gFakeIsCurrent, true);
        [[NSNotificationCenter defaultCenter] postNotification:announcement];
    } else {
        atomic_store(&gFakeIsCurrent, false);
        post(GCControllerDidStopBeingCurrentNotification, gFake);
    }
}

// Order matters: the list contains the controller before the notification goes out,
// because observers read +controllers and the controller's profile inside the callback.
static void publish(void) {
    os_unfair_lock_lock(&gPushLock);
    // Presses latched while nothing was published are old news; a button that is still
    // held shows up again with the first real push.
    SCGamepadFrame stale;
    BOOL ignored = NO;
    (void)SCCoreTakeGamepadFrame(&stale, &ignored);
    atomic_store(&gLinkLossPending, false);     // whatever was lost before, the fake starts out neutral
    writeNeutralLocked();
    gPushEnabled = YES;
    os_unfair_lock_unlock(&gPushLock);

    uint64_t count = atomic_fetch_add(&gCount.publishes, 1) + 1;
    SCLog(@"gc: PUBLISH #%llu: listing the fake controller %p '%@' / '%@' and posting %@ (observers recorded so far: connect %llu, current %llu)",
          (unsigned long long)count, gFake, gVendorName, gProductCategory, GCControllerDidConnectNotification,
          (unsigned long long)atomic_load(&gCount.connectObservers), (unsigned long long)atomic_load(&gCount.currentObservers));

    // Nothing slow between the flag and the post - no logging in particular: a selector
    // observer that registers on another thread in between is announced to twice.
    NSNotification *announcement = newAnnouncement(SCGCAnnouncementConnect);
    atomic_store(&gEnumeratedSincePublish, false);
    atomic_store(&gPublished, true);
    [[NSNotificationCenter defaultCenter] postNotification:announcement];
    updateCurrent();
    SCLog(@"gc: published; current=%d, +controllers enumerated during the announcement=%d",
          atomic_load(&gFakeIsCurrent), atomic_load(&gEnumeratedSincePublish));
    logKeyboardAndMouse([NSString stringWithFormat:@"at publish #%llu", (unsigned long long)count], count == 1, NO);
    schedulePush();
}

static void unpublish(NSString *reason) {
    os_unfair_lock_lock(&gPushLock);
    gPushEnabled = NO;
    atomic_store(&gLinkLossPending, false);
    writeNeutralLocked();   // releases every held button through the game's handlers
    os_unfair_lock_unlock(&gPushLock);

    if (atomic_exchange(&gFakeIsCurrent, false)) post(GCControllerDidStopBeingCurrentNotification, gFake);
    atomic_store(&gPublished, false);
    atomic_store(&gHideNatives, false);
    uint64_t count = atomic_fetch_add(&gCount.unpublishes, 1) + 1;
    SCLog(@"gc: UNPUBLISH #%llu (%@): fake controller removed from the list; posting %@",
          (unsigned long long)count, reason, GCControllerDidDisconnectNotification);
    post(GCControllerDidDisconnectNotification, gFake);
}

#pragma mark - A natively supported Steam Controller

static GCController *findNativeSteamController(void) {
    for (GCController *controller in systemControllers()) {
        if (isNativeSteamController(controller)) return controller;
    }
    return nil;
}

// native = preferFake: the game is told that the native controller left, and gets it back
// when the fake goes away. The hooks keep it out of +controllers / +current meanwhile.
// Whether a game copes with a controller the OS still drives being announced as gone can
// only be seen on hardware that has native support, hence the explicit log lines.
static void dismissNatives(void) {
    for (GCController *controller in systemControllers()) {
        if (!isNativeSteamController(controller) || [gDismissedNatives containsObject:controller]) continue;
        if (!gDismissedNatives) gDismissedNatives = [NSHashTable weakObjectsHashTable];
        [gDismissedNatives addObject:controller];
        SCLog(@"gc: native = preferFake: hiding the native controller %@ and posting %@ for it",
              describe(controller), GCControllerDidDisconnectNotification);
        gPostingSynthetic = YES;
        post(GCControllerDidDisconnectNotification, controller);
        gPostingSynthetic = NO;
    }
}

static void restoreNatives(void) {
    if (gDismissedNatives.count == 0) return;
    NSArray<GCController *> *stillConnected = systemControllers();
    for (GCController *controller in gDismissedNatives.allObjects) {
        if (![stillConnected containsObject:controller]) continue;
        SCLog(@"gc: native = preferFake: the fake is gone, handing the native controller %@ back with %@",
              describe(controller), GCControllerDidConnectNotification);
        gPostingSynthetic = YES;
        post(GCControllerDidConnectNotification, controller);
        gPostingSynthetic = NO;
    }
    [gDismissedNatives removeAllObjects];
}

// The one place that decides whether the fake is listed. Main thread; called whenever the
// link state or the set of system controllers changed.
static void evaluate(void) {
    if (!gFake) return;     // the app has not finished launching yet
    BOOL ready = atomic_load(&gLinkReady);
    GCController *native = findNativeSteamController();
    BOOL withheld = native && gNativePolicy == SCGCNativePreferNative;

    int nativeState = !native ? 0 : gNativePolicy == SCGCNativePreferNative ? 1 : gNativePolicy == SCGCNativePreferFake ? 2 : 3;
    if (atomic_exchange(&gNativeState, nativeState) != nativeState) {
        if (nativeState == 0) {
            SCLog(@"gc: no native Steam Controller in the system's list any more");
        } else if (nativeState == 1) {
            SCLog(@"gc: *** NATIVE STEAM CONTROLLER PRESENT: %@ %@. The OS supports this controller itself, so the fake controller is NOT "
                  @"published (native = preferNative): buttons and sticks come from the OS, this tweak only redirects CoreMotion. "
                  @"Nothing of the layout (mappings, trackpads, the gyro on a stick) is applied in this mode, because it only exists on the "
                  @"fake controller. \"native = preferFake\" in SCTweak.conf switches to the tweak's own controller (and hides the OS's one "
                  @"from the game); native = both lists the two side by side. ***", describe(native), describeNativeMatch(native));
        } else {
            SCLog(@"gc: *** NATIVE STEAM CONTROLLER PRESENT: %@ %@; native = %@, so the fake controller is published %@. ***",
                  describe(native), describeNativeMatch(native), nativeState == 2 ? @"preferFake" : @"both",
                  nativeState == 2 ? @"and the native one is hidden from the game" : @"next to it (expect doubled input in games that read every controller)");
        }
    }

    // A link loss since the fake was last written: let go of everything now, wherever the
    // link stands by this time. (Unpublished, the fake is written neutral when it is listed.)
    BOOL released = NO;
    if (atomic_load(&gPublished)) {
        os_unfair_lock_lock(&gPushLock);
        released = releaseAfterLinkLossLocked();
        os_unfair_lock_unlock(&gPushLock);
    }

    if (ready && !withheld) {
        if (gDebouncePending) {
            gDebouncePending = NO;
            gDebounceGeneration++;
            SCLog(@"gc: link is back before the unpublish delay ran out; the fake controller stays published");
            schedulePush();
        } else if (released) {
            // Down and up again before the main thread saw either. The fake is neutral now
            // and stays so until the new link's first report; nothing is unpublished.
            SCLogEvery(@"gc.droppedAndBack", 5.0, @"gc: the link dropped and was back before the main thread got to it; inputs "
                       @"released, the fake controller stays published and shows the controller again with its next report");
            schedulePush();
        }
        if (!atomic_load(&gPublished)) {
            if (gNativePolicy == SCGCNativePreferFake) {
                // The native controller leaves before the fake arrives, so the game never
                // holds both.
                atomic_store(&gHideNatives, true);
                dismissNatives();
            }
            publish();
        }
    } else if (atomic_load(&gPublished)) {
        if (withheld) {
            gDebouncePending = NO;
            gDebounceGeneration++;
            unpublish(@"a native Steam Controller appeared");
        } else if (!gDebouncePending) {
            // The link dropped. Let go of everything at once so nothing stays held in the
            // game, but keep the controller listed for a moment: a short radio drop-out
            // should not look like unplugging it.
            gDebouncePending = YES;
            uint64_t generation = ++gDebounceGeneration;
            if (!released) {
                // A push got to the release first, or the link was never seen dropping.
                os_unfair_lock_lock(&gPushLock);
                writeNeutralLocked();
                os_unfair_lock_unlock(&gPushLock);
            }
            SCLog(@"gc: link lost; inputs released, unpublishing in %.1f s unless it comes back", gUnpublishDelay);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(gUnpublishDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (!gDebouncePending || generation != gDebounceGeneration) return;
                gDebouncePending = NO;
                if (atomic_load(&gLinkReady) || !atomic_load(&gPublished)) return;
                unpublish([NSString stringWithFormat:@"link down for %.1f s", gUnpublishDelay]);
                restoreNatives();
            });
        }
    }

    if (gNativePolicy == SCGCNativePreferFake) {
        BOOL published = atomic_load(&gPublished);
        atomic_store(&gHideNatives, published);
        if (published) dismissNatives();
        else restoreNatives();
    }
    updateCurrent();
}

void SCGCSetLinkReady(BOOL ready) {
    atomic_store(&gLinkReady, ready);
    // After the state, so that a push which sees the mark also sees the link down.
    if (!ready) atomic_store(&gLinkLossPending, true);
    dispatch_async(dispatch_get_main_queue(), ^{ evaluate(); });
}

#pragma mark - Watching the system's own controllers

// Real controllers coming and going decide two things here: whether a native Steam
// Controller makes the fake redundant, and who is "current" with gcCurrent = real. Their
// identity strings also answer the first question to ask on new hardware - does iPadOS
// already support this controller - so each one is written to the log.
@interface SCGCSystemObserver : NSObject
@end

@implementation SCGCSystemObserver

- (void)controllerEvent:(NSNotification *)note {
    GCController *controller = [note.object isKindOfClass:[GCController class]] ? note.object : nil;
    if (!controller || ownershipOf(controller) != SCGCNotOurs) return;
    if (pthread_main_np() && gPostingSynthetic) return;     // our own stand-in announcement for a hidden native pad
    if ([note.name isEqualToString:GCControllerDidConnectNotification]) {
        SCLog(@"gc: system controller connected: %@ extendedGamepad=%d %@ %@", describe(controller),
              controller.extendedGamepad != nil, describeSystemMotion(controller), describeNativeMatch(controller));
        scheduleMotionSample(controller);
    } else if ([note.name isEqualToString:GCControllerDidDisconnectNotification]) {
        SCLog(@"gc: system controller disconnected: %@", describe(controller));
    }
    dispatch_async(dispatch_get_main_queue(), ^{ evaluate(); });
}

@end

static SCGCSystemObserver *gSystemObserver;

static void observeSystemControllers(void) {
    gSystemObserver = [SCGCSystemObserver new];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    SEL add = @selector(addObserver:selector:name:object:);
    for (NSNotificationName name in @[GCControllerDidConnectNotification, GCControllerDidDisconnectNotification,
                                      GCControllerDidBecomeCurrentNotification, GCControllerDidStopBeingCurrentNotification]) {
        // Through the original implementation, so this registration is not itself recorded
        // as a game observer.
        if (gOrigAddObserverSelector) gOrigAddObserverSelector(center, add, gSystemObserver, @selector(controllerEvent:), name, nil);
        else [center addObserver:gSystemObserver selector:@selector(controllerEvent:) name:name object:nil];
    }
}

#pragma mark - Start-up self-test

// Every assumption about snapshots that this file is built on, checked on two snapshots
// nobody else ever sees. PASS / FAIL is for what the design depends on; INFO lines record
// behaviour that is merely interesting when comparing an iPad log with the macOS findings.

static struct {
    _Atomic(int) buttonValue, buttonPressed, stick, profile, didChange, motion, offMain;
} gProbe;

typedef struct {
    int buttonValue, buttonPressed, stick, profile, didChange, motion;
} SCGCProbeCounts;

static SCGCProbeCounts probeCounts(void) {
    SCGCProbeCounts counts = {
        atomic_load(&gProbe.buttonValue), atomic_load(&gProbe.buttonPressed), atomic_load(&gProbe.stick),
        atomic_load(&gProbe.profile), atomic_load(&gProbe.didChange), atomic_load(&gProbe.motion),
    };
    return counts;
}

static void probeFired(_Atomic(int) *counter) {
    atomic_fetch_add(counter, 1);
    if (!pthread_main_np()) atomic_fetch_add(&gProbe.offMain, 1);
}

static void selfTestCheck(BOOL passed, NSString *item, NSString *format, ...) NS_FORMAT_FUNCTION(3, 4);
static void selfTestCheck(BOOL passed, NSString *item, NSString *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    NSString *detail = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    atomic_fetch_add(passed ? &gSelfTestPassed : &gSelfTestFailed, 1);
    SCLog(@"gc: selftest %@ %@: %@", passed ? @"PASS" : @"FAIL", item, detail);
}

static void selfTestInfo(NSString *item, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);
static void selfTestInfo(NSString *item, NSString *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    NSString *detail = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    SCLog(@"gc: selftest INFO %@: %@", item, detail);
}

static BOOL nearly(double a, double b) {
    return fabs(a - b) < 1e-4;
}

static NSArray<NSString *> *paddleKeys(void) {
    return @[@"Back Right Button 0", @"Back Right Button 1", @"Back Left Button 0", @"Back Left Button 1"];
}

static void selfTestFinish(void) {
    int failed = atomic_load(&gSelfTestFailed);
    SCLog(@"gc: selftest finished: %d passed, %d failed%@", atomic_load(&gSelfTestPassed), failed,
          failed ? @" - each FAIL line above names an assumption that does not hold on this OS; the feature built on it will misbehave" : @"");
    atomic_store(&gSelfTestState, 2);
}

// Third step: a commit made on another thread. gcPush = ble relies on it.
static void selfTestBackgroundWrite(GCController *target, GCController *source) {
    GCExtendedGamepad *targetPad = target.extendedGamepad, *sourcePad = source.extendedGamepad;
    SCGCProbeCounts before = probeCounts();
    dispatch_block_t verdict = ^{
        SCGCProbeCounts after = probeCounts();
        selfTestCheck(targetPad.buttonY.value == 1.0f, @"F4 commit from a background thread",
                      @"Button Y reads %.2f afterwards, profile handler calls %d (gcPush = ble depends on this)",
                      targetPad.buttonY.value, after.profile - before.profile);
        int offMain = atomic_load(&gProbe.offMain);
        selfTestInfo(@"F4 handler thread", @"%@", offMain == 0 ? @"every handler ran on the main thread (the default handlerQueue)"
                     : [NSString stringWithFormat:@"%d handler calls arrived off the main thread", offMain]);

        // The rate committed in the second step has been sitting there for a while now.
        // Only this test writes the snapshot, so any other value was put there by the OS -
        // which is what the legacy behaviour for form-fitting MFi pads would look like.
        if (target.motion) {
            GCRotationRate rate = target.motion.rotationRate;
            BOOL untouched = nearly(rate.x, 1.0) && nearly(rate.y, 2.0) && nearly(rate.z, 3.0);
            selfTestCheck(untouched, @"F7 nothing else writes a snapshot's motion",
                          @"rotationRate reads (%.3f %.3f %.3f) some time after (1 2 3) was committed%@", rate.x, rate.y, rate.z,
                          untouched ? @"" : @": the OS feeds a snapshot's GCMotion itself, controller gyro through GameController will jitter");
        }

        targetPad.buttonX.valueChangedHandler = nil;
        targetPad.buttonX.pressedChangedHandler = nil;
        targetPad.rightThumbstick.valueChangedHandler = nil;
        targetPad.valueChangedHandler = nil;
        if (@available(iOS 16.0, macOS 13.0, tvOS 16.0, *)) target.physicalInputProfile.valueDidChangeHandler = nil;
        target.motion.valueChangedHandler = nil;
        selfTestFinish();
    };
    // The verdict is timed from the write itself: during launch the background queue may
    // take a while to get to it.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [sourcePad.buttonY setValue:1.0f];
        [targetPad setStateFromExtendedGamepad:sourcePad];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), verdict);
    });
}

// Second step: the same kind of change, committed from the second snapshot. This is the
// path every frame takes, and all six handler kinds have to fire for it.
static void selfTestCommit(GCController *target, GCController *source, SCGCProbeCounts direct) {
    GCExtendedGamepad *targetPad = target.extendedGamepad, *sourcePad = source.extendedGamepad;
    selfTestInfo(@"F2 single-element writes", @"handler calls: button value %d, button pressed %d, stick %d | profile %d, valueDidChange %d, motion %d "
                 @"(macOS: the first three fire, the last three stay 0 - which is why frames are committed from a staging snapshot)",
                 direct.buttonValue, direct.buttonPressed, direct.stick, direct.profile, direct.didChange, direct.motion);

    [sourcePad.buttonX setValue:0.0f];
    [sourcePad.rightThumbstick setValueForXAxis:-0.5f yAxis:0.25f];
    [targetPad setStateFromExtendedGamepad:sourcePad];
    [source.motion setRotationRate:(GCRotationRate){ 1.0, 2.0, 3.0 }];
    [target.motion setStateFromMotion:source.motion];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SCGCProbeCounts now = probeCounts();
        int buttonValue = now.buttonValue - direct.buttonValue, buttonPressed = now.buttonPressed - direct.buttonPressed;
        int stick = now.stick - direct.stick, profile = now.profile - direct.profile;
        int didChange = now.didChange - direct.didChange, motion = now.motion - direct.motion;
        selfTestCheck(buttonValue > 0 && buttonPressed > 0 && stick > 0, @"F2 element handlers on commit",
                      @"button valueChanged %d, pressedChanged %d, stick valueChanged %d (handler-driven games need all three)",
                      buttonValue, buttonPressed, stick);
        selfTestCheck(profile > 0, @"F2 GCExtendedGamepad.valueChangedHandler on commit", @"%d calls", profile);
        if (@available(iOS 16.0, macOS 13.0, tvOS 16.0, *)) {
            selfTestCheck(didChange > 0, @"F2 valueDidChangeHandler on commit", @"%d calls", didChange);
        } else {
            selfTestInfo(@"F2 valueDidChangeHandler", @"not available before iOS 16");
        }
        selfTestCheck(motion > 0, @"F7 GCMotion.valueChangedHandler on setStateFromMotion:", @"%d calls", motion);
        selfTestBackgroundWrite(target, source);
    });
}

// First step of the handler matrix: single-element writes straight onto the target.
static void selfTestHandlers(GCController *target, GCController *source) {
    GCExtendedGamepad *targetPad = target.extendedGamepad;
    targetPad.buttonX.valueChangedHandler = ^(GCControllerButtonInput *button, float value, BOOL pressed) { probeFired(&gProbe.buttonValue); };
    targetPad.buttonX.pressedChangedHandler = ^(GCControllerButtonInput *button, float value, BOOL pressed) { probeFired(&gProbe.buttonPressed); };
    targetPad.rightThumbstick.valueChangedHandler = ^(GCControllerDirectionPad *dpad, float x, float y) { probeFired(&gProbe.stick); };
    targetPad.valueChangedHandler = ^(GCExtendedGamepad *gamepad, GCControllerElement *element) { probeFired(&gProbe.profile); };
    if (@available(iOS 16.0, macOS 13.0, tvOS 16.0, *)) {
        target.physicalInputProfile.valueDidChangeHandler = ^(GCPhysicalInputProfile *profile, GCControllerElement *element) { probeFired(&gProbe.didChange); };
    }
    target.motion.valueChangedHandler = ^(GCMotion *motion) { probeFired(&gProbe.motion); };

    [targetPad.buttonX setValue:1.0f];
    [targetPad.rightThumbstick setValueForXAxis:0.3f yAxis:0.6f];
    [target.motion setRotationRate:(GCRotationRate){ 9.0, 9.0, 9.0 }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        selfTestCommit(target, source, probeCounts());
    });
}

static void selfTestMotion(GCController *target, GCController *source) {
    GCMotion *targetMotion = target.motion, *sourceMotion = source.motion;
    selfTestCheck(targetMotion && sourceMotion, @"F7 snapshot has GCMotion", @"%@", targetMotion ? @"present" : @"nil: no controller gyro through GameController");
    if (!targetMotion || !sourceMotion) return;

    GCQuaternion fresh = targetMotion.attitude;
    selfTestInfo(@"F7 fresh motion", @"hasRotationRate=%d hasAttitude=%d hasGravityAndUserAcceleration=%d sensorsRequireManualActivation=%d "
                 @"attitude=(%.1f %.1f %.1f %.1f) (macOS: flags 0 0 0, attitude all zero)",
                 systemFlag(gOrigHasRotationRate, targetMotion, "hasRotationRate"), systemFlag(gOrigHasAttitude, targetMotion, "hasAttitude"),
                 systemFlag(gOrigHasGravityAndUserAcceleration, targetMotion, "hasGravityAndUserAcceleration"),
                 targetMotion.sensorsRequireManualActivation, fresh.x, fresh.y, fresh.z, fresh.w);
    selfTestCheck(targetMotion.sensorsActive, @"F7 sensorsActive", @"%d (SDL reads a controller's motion only while this is YES)", targetMotion.sensorsActive);

    [sourceMotion setRotationRate:(GCRotationRate){ 1.5, -2.5, 3.5 }];
    [sourceMotion setAcceleration:(GCAcceleration){ 7.0, 8.0, 9.0 }];
    [sourceMotion setGravity:(GCAcceleration){ 0.1, -0.9, 0.2 }];
    [sourceMotion setUserAcceleration:(GCAcceleration){ 0.3, 0.4, 0.5 }];
    [sourceMotion setAttitude:(GCQuaternion){ 0.1, 0.2, 0.3, 0.9 }];
    [targetMotion setStateFromMotion:sourceMotion];
    GCRotationRate rate = targetMotion.rotationRate;
    GCAcceleration total = targetMotion.acceleration, gravity = targetMotion.gravity, user = targetMotion.userAcceleration;
    GCQuaternion attitude = targetMotion.attitude;
    selfTestCheck(nearly(rate.x, 1.5) && nearly(rate.y, -2.5) && nearly(rate.z, 3.5) && nearly(total.x, 7.0) && nearly(total.z, 9.0) &&
                  nearly(gravity.y, -0.9) && nearly(user.z, 0.5) && nearly(attitude.x, 0.1) && nearly(attitude.w, 0.9),
                  @"F7 setStateFromMotion: copies every value",
                  @"rotationRate=(%.2f %.2f %.2f) acceleration=(%.2f %.2f %.2f) gravity=(%.2f %.2f %.2f) userAcceleration=(%.2f %.2f %.2f) attitude.w=%.2f",
                  rate.x, rate.y, rate.z, total.x, total.y, total.z, gravity.x, gravity.y, gravity.z, user.x, user.y, user.z, attitude.w);

    SEL setHasRotationRate = sel_registerName("_setHasRotationRate:"), setHasAttitude = sel_registerName("_setHasAttitude:");
    BOOL canSetRotationRate = [targetMotion respondsToSelector:setHasRotationRate], canSetAttitude = [targetMotion respondsToSelector:setHasAttitude];
    selfTestInfo(@"private selectors", @"-[GCController setVendorName:]=%d -[GCMotion _setHasRotationRate:]=%d -[GCMotion _setHasAttitude:]=%d "
                 @"(each has a getter hook as fallback)",
                 [target respondsToSelector:sel_registerName("setVendorName:")], canSetRotationRate, canSetAttitude);
    if (canSetRotationRate && canSetAttitude) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(targetMotion, setHasRotationRate, YES);
        ((void (*)(id, SEL, BOOL))objc_msgSend)(targetMotion, setHasAttitude, YES);
        BOOL hasRotationRate = systemFlag(gOrigHasRotationRate, targetMotion, "hasRotationRate");
        BOOL hasAttitude = systemFlag(gOrigHasAttitude, targetMotion, "hasAttitude");
        selfTestCheck(hasRotationRate && hasAttitude, @"F7 private flag setters take effect",
                      @"unhooked hasRotationRate=%d hasAttitude=%d", hasRotationRate, hasAttitude);
    }
}

static void selfTestHooks(GCController *target) {
    SEL setVendorName = sel_registerName("setVendorName:");
    if ([target respondsToSelector:setVendorName]) {
        ((void (*)(id, SEL, id))objc_msgSend)(target, setVendorName, @"SCSelfTest");
        selfTestCheck([systemVendorName(target) isEqualToString:@"SCSelfTest"], @"F6 private setVendorName: takes effect",
                      @"unhooked vendorName reads '%@'", systemVendorName(target));
    }

    // From here on the target counts as ours, as the published controller will.
    markAsOurs(target, YES);
    markAsOurs(target.motion, YES);
    selfTestCheck([target.vendorName isEqualToString:gVendorName] && [target.productCategory isEqualToString:gProductCategory],
                  @"G3 identity hooks", @"vendorName='%@' productCategory='%@' (want '%@' / '%@')",
                  target.vendorName, target.productCategory, gVendorName, gProductCategory);
    if (gMotionEnabled && target.motion) {
        GCMotion *motion = target.motion;
        SEL both = sel_registerName("hasAttitudeAndRotationRate");
        BOOL deprecatedFlag = [motion respondsToSelector:both] ? ((BOOL (*)(id, SEL))objc_msgSend)(motion, both) : YES;
        selfTestCheck(motion.hasRotationRate && motion.hasAttitude && motion.hasGravityAndUserAcceleration && deprecatedFlag, @"G5 motion flag hooks",
                      @"hasRotationRate=%d hasAttitude=%d hasGravityAndUserAcceleration=%d hasAttitudeAndRotationRate=%d (SDL offers gyro only if the first is YES)",
                      motion.hasRotationRate, motion.hasAttitude, motion.hasGravityAndUserAcceleration, deprecatedFlag);
    }

    GCDeviceBattery *battery = target.battery;
    selfTestCheck([battery isKindOfClass:[GCDeviceBattery class]] && battery.batteryLevel >= 0.0f && battery.batteryLevel <= 1.0f &&
                  [[battery copy] isKindOfClass:[GCDeviceBattery class]], @"G15 battery hook",
                  @"%@ level=%.2f state=%ld (-1 unknown, 0 in use, 1 charging, 2 full)", battery ? NSStringFromClass([battery class]) : @"nil",
                  battery.batteryLevel, (long)battery.batteryState);

    GCController *capture = [target capture];
    selfTestCheck(capture && capture != target && capture.extendedGamepad.buttonA.value == 1.0f, @"F6 capture carries the element state",
                  @"capture=%@ Button A=%.2f", capture ? @"made" : @"nil", capture.extendedGamepad.buttonA.value);
    selfTestCheck([capture.vendorName isEqualToString:gVendorName] && [capture.productCategory isEqualToString:gProductCategory],
                  @"G4 capture keeps the identity", @"vendorName='%@' productCategory='%@' (unhooked: '%@' / '%@')",
                  capture.vendorName, capture.productCategory, capture ? systemVendorName(capture) : nil, capture ? systemProductCategory(capture) : nil);
    if (gMotionEnabled && capture.motion) {
        GCRotationRate rate = capture.motion.rotationRate;
        selfTestCheck(capture.motion.hasRotationRate && nearly(rate.x, 1.5), @"G4 capture keeps motion",
                      @"hasRotationRate=%d rotationRate.x=%.2f (want 1.50)", capture.motion.hasRotationRate, rate.x);
    }

    if (gOrigInput) {
        id input = gOrigInput(target, sel_registerName("input"));
        selfTestInfo(@"F8 controller.input", @"%@ (macOS: 0 buttons, 0 axes, 0 dpads - games that read only this API get nothing)", input);
    } else {
        selfTestInfo(@"F8 controller.input", @"not available on this OS (iOS 17+)");
    }
}

static void runSelfTest(void) {
    atomic_store(&gSelfTestState, 1);
    GCController *target = [GCController controllerWithExtendedGamepad];
    GCController *source = [GCController controllerWithExtendedGamepad];
    GCExtendedGamepad *targetPad = target.extendedGamepad, *sourcePad = source.extendedGamepad;
    selfTestCheck(targetPad && sourcePad && target != source, @"F1 controllerWithExtendedGamepad", @"%@",
                  targetPad && sourcePad ? @"two snapshots with an extended gamepad profile" : @"no snapshot or no profile: nothing can be published");
    if (!targetPad || !sourcePad) {
        selfTestFinish();
        return;
    }

    selfTestCheck(target.isSnapshot, @"F1 isSnapshot", @"%d (the framework drops every write to a controller that says NO)", target.isSnapshot);
    selfTestInfo(@"F1 defaults", @"vendorName='%@' productCategory='%@' playerIndex=%ld profile=%@ elements=%lu buttons=%lu axes=%lu dpads=%lu "
                 @"(macOS: 'ExtendedGamepad' 'MFi' 0, 44 element keys)",
                 systemVendorName(target), systemProductCategory(target), (long)target.playerIndex, NSStringFromClass([targetPad class]),
                 (unsigned long)targetPad.elements.count, (unsigned long)targetPad.buttons.count,
                 (unsigned long)targetPad.axes.count, (unsigned long)targetPad.dpads.count);
    target.playerIndex = GCControllerPlayerIndexUnset;
    selfTestCheck(target.playerIndex == GCControllerPlayerIndexUnset, @"F1 playerIndex setter", @"reads %ld after setting unset (-1)", (long)target.playerIndex);
    selfTestCheck(![systemControllers() containsObject:target] && systemCurrent() != target, @"F1 the system does not list a snapshot",
                  @"system +controllers has %lu entries (which is why +controllers and +current are hooked)", (unsigned long)systemControllers().count);

    NSMutableArray<NSString *> *missing = [NSMutableArray array];
    for (NSString *key in [@[GCInputButtonOptions, GCInputButtonHome, GCInputLeftThumbstickButton, GCInputRightThumbstickButton,
                             @"Left Bumper", @"Right Bumper"] arrayByAddingObjectsFromArray:paddleKeys()]) {
        if (!targetPad.buttons[key]) [missing addObject:key];
    }
    selfTestCheck(missing.count == 0, @"F1 optional elements", @"%@",
                  missing.count ? [NSString stringWithFormat:@"missing on this OS: %@ - the controls mapped to them are not delivered", [missing componentsJoinedByString:@", "]]
                                : @"View, Steam, stick clicks, four back buttons and both bumpers exist");

    [targetPad.buttonA setValue:1.0f];
    selfTestCheck(targetPad.buttonA.value == 1.0f && targetPad.buttonA.isPressed, @"F2 button setValue:",
                  @"value=%.2f pressed=%d", targetPad.buttonA.value, targetPad.buttonA.isPressed);
    [targetPad.leftTrigger setValue:0.02f];
    selfTestInfo(@"trigger threshold", @"a trigger at 0.02 reads pressed=%d (a trigger's range, which cuts off what lies below it, has been applied before values get here)",
                 targetPad.leftTrigger.isPressed);
    GCControllerDirectionPad *stick = targetPad.leftThumbstick;
    [stick setValueForXAxis:0.5f yAxis:-0.25f];
    selfTestCheck(nearly(stick.xAxis.value, 0.5) && nearly(stick.yAxis.value, -0.25) && nearly(stick.down.value, 0.25) &&
                  nearly(stick.right.value, 0.5) && stick.up.value == 0.0f,
                  @"F2 stick setValueForXAxis:yAxis: (+y is up)", @"x=%.2f y=%.2f up=%.2f down=%.2f right=%.2f",
                  stick.xAxis.value, stick.yAxis.value, stick.up.value, stick.down.value, stick.right.value);

    [targetPad.buttonB setValue:1.0f];
    [sourcePad.buttonA setValue:1.0f];
    [sourcePad.rightTrigger setValue:0.4f];
    [sourcePad.dpad setValueForXAxis:-1.0f yAxis:1.0f];
    for (NSString *key in paddleKeys()) [sourcePad.buttons[key] setValue:1.0f];
    [targetPad setStateFromExtendedGamepad:sourcePad];
    selfTestCheck(targetPad.buttonA.value == 1.0f && nearly(targetPad.rightTrigger.value, 0.4) && targetPad.dpad.left.isPressed && targetPad.dpad.up.isPressed,
                  @"F3 setStateFromExtendedGamepad: copies", @"A=%.2f RT=%.2f dpad=(%.0f %.0f)",
                  targetPad.buttonA.value, targetPad.rightTrigger.value, targetPad.dpad.xAxis.value, targetPad.dpad.yAxis.value);
    selfTestCheck(targetPad.buttonB.value == 0.0f && stick.xAxis.value == 0.0f && targetPad.leftTrigger.value == 0.0f,
                  @"F3 the copy is complete", @"elements absent from the source were reset: B=%.2f LT=%.2f left stick x=%.2f",
                  targetPad.buttonB.value, targetPad.leftTrigger.value, stick.xAxis.value);
    int paddlesCopied = 0;
    for (NSString *key in paddleKeys()) paddlesCopied += targetPad.buttons[key].value == 1.0f;
    selfTestCheck(paddlesCopied == 4, @"F3 back buttons survive the copy", @"%d of 4", paddlesCopied);

    GCControllerButtonInput *home = targetPad.buttonHome;
    BOOL boundBefore = home.isBoundToSystemGesture;
    home.preferredSystemGestureState = GCSystemGestureStateDisabled;
    selfTestInfo(@"Steam button gestures", @"Button Home isBoundToSystemGesture=%d, preferredSystemGestureState after disabling=%ld (2 = disabled)",
                 boundBefore, (long)home.preferredSystemGestureState);

    selfTestMotion(target, source);
    selfTestHooks(target);
    // Handler calls are delivered asynchronously and the handler is looked up on delivery,
    // so the handler matrix starts only after the calls owed for the writes above are gone.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        selfTestHandlers(target, source);
    });
}

#pragma mark - Creating the two snapshots

static GCControllerButtonInput *firstButton(GCExtendedGamepad *pad, NSArray<NSString *> *keys) {
    for (NSString *key in keys) {
        GCControllerButtonInput *button = pad.buttons[key];
        if (button) return button;
    }
    return nil;
}

// Adds one row to the table the frame writer walks. Two controls may share an element
// (Steam and Quick Access with qamButton = home): their masks are merged.
static void mapButton(uint32_t mask, GCControllerButtonInput *element, NSString *control, NSMutableArray<NSString *> *missing) {
    if (!element) {
        [missing addObject:control];
        return;
    }
    for (int i = 0; i < gStageButtonCount; i++) {
        if (gStageButton[i] == element) {
            gStageButtonMask[i] |= mask;
            return;
        }
    }
    if (gStageButtonCount == kMaxStageButtons) {
        [missing addObject:control];
        return;
    }
    gStageButton[gStageButtonCount] = element;
    gStageButtonMask[gStageButtonCount] = mask;
    gStageButtonCount++;
}

// The element each control is delivered on. This is the mapping Apple's own profile for
// this controller uses (L4 / R4 / L5 / R5 on the "Back ... Button" elements, which are the
// same objects as "Paddle 3 / 1 / 4 / 2"). Elements are looked up by name on the staging
// snapshot because older iOS releases may not have all of them.
static void buildButtonMap(GCExtendedGamepad *stage) {
    NSMutableArray<NSString *> *missing = [NSMutableArray array];
    GCControllerButtonInput *menu = stage.buttonMenu, *options = stage.buttonOptions;
    mapButton(SC_BTN_A, stage.buttonA, @"A", missing);
    mapButton(SC_BTN_B, stage.buttonB, @"B", missing);
    mapButton(SC_BTN_X, stage.buttonX, @"X", missing);
    mapButton(SC_BTN_Y, stage.buttonY, @"Y", missing);
    mapButton(SC_BTN_LB, stage.leftShoulder, @"LB", missing);
    mapButton(SC_BTN_RB, stage.rightShoulder, @"RB", missing);
    mapButton(SC_BTN_L3, stage.leftThumbstickButton, @"L3", missing);
    mapButton(SC_BTN_R3, stage.rightThumbstickButton, @"R3", missing);
    mapButton(SC_BTN_MENU, gSwapMenuView ? options : menu, @"Menu", missing);
    mapButton(SC_BTN_VIEW, gSwapMenuView ? menu : options, @"View", missing);
    mapButton(SC_BTN_STEAM, stage.buttonHome, @"Steam", missing);
    mapButton(SC_BTN_R4, firstButton(stage, @[@"Back Right Button 0", GCInputXboxPaddleOne]), @"R4", missing);
    mapButton(SC_BTN_R5, firstButton(stage, @[@"Back Right Button 1", GCInputXboxPaddleTwo]), @"R5", missing);
    mapButton(SC_BTN_L4, firstButton(stage, @[@"Back Left Button 0", GCInputXboxPaddleThree]), @"L4", missing);
    mapButton(SC_BTN_L5, firstButton(stage, @[@"Back Left Button 1", GCInputXboxPaddleFour]), @"L5", missing);
    if (gQamElementKey) mapButton(SC_BTN_QAM, stage.buttons[gQamElementKey], @"Quick Access", missing);

    // The deprecated pause handler belongs to whatever sits on the Menu element.
    gPauseMask = 0;
    for (int i = 0; i < gStageButtonCount; i++) {
        if (gStageButton[i] == menu) gPauseMask = gStageButtonMask[i];
    }

    SCLog(@"gc: button map: %d elements; Menu (0x40) -> %@, View (0x4000) -> %@, Quick Access -> %@; triggers, sticks and d-pad on their own elements",
          gStageButtonCount, gSwapMenuView ? @"Button Options" : @"Button Menu", gSwapMenuView ? @"Button Menu" : @"Button Options",
          gQamElementKey ?: @"unmapped");
    if (missing.count) {
        SCLog(@"gc: WARNING no element on this OS for: %@. Those controls are not delivered through GameController.", [missing componentsJoinedByString:@", "]);
    }
}

static BOOL createSnapshots(void) {
    GCController *fake = [GCController controllerWithExtendedGamepad];
    GCController *stage = [GCController controllerWithExtendedGamepad];
    if (!fake.extendedGamepad || !stage.extendedGamepad) {
        SCLog(@"gc: ERROR +[GCController controllerWithExtendedGamepad] gave no usable snapshot (%@ / %@): no controller will be published", fake, stage);
        return NO;
    }

    // A fresh snapshot claims player 1; a real controller starts out unassigned.
    fake.playerIndex = GCControllerPlayerIndexUnset;

    // The getter hooks answer for the fake either way. Setting the name as well keeps
    // whatever the framework derives from it internally (descriptions, captures) in line.
    SEL setVendorName = sel_registerName("setVendorName:");
    BOOL nameSet = [fake respondsToSelector:setVendorName];
    if (nameSet) ((void (*)(id, SEL, id))objc_msgSend)(fake, setVendorName, gVendorName);

    // Menu, Options and Home may be tied to system gestures (long press, double press),
    // which would delay or swallow them. SDL switches that off on real controllers too.
    GCExtendedGamepad *pad = fake.extendedGamepad;
    pad.buttonMenu.preferredSystemGestureState = GCSystemGestureStateDisabled;
    pad.buttonOptions.preferredSystemGestureState = GCSystemGestureStateDisabled;
    pad.buttonHome.preferredSystemGestureState = GCSystemGestureStateDisabled;

    BOOL flagsSet = NO;
    if (gMotionEnabled) {
        SEL setHasRotationRate = sel_registerName("_setHasRotationRate:"), setHasAttitude = sel_registerName("_setHasAttitude:");
        flagsSet = [fake.motion respondsToSelector:setHasRotationRate] && [fake.motion respondsToSelector:setHasAttitude];
        if (flagsSet) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(fake.motion, setHasRotationRate, YES);
            ((void (*)(id, SEL, BOOL))objc_msgSend)(fake.motion, setHasAttitude, YES);
        }
        // A fresh snapshot's attitude is (0,0,0,0), which is not a rotation.
        [stage.motion setAttitude:(GCQuaternion){ 0, 0, 0, 1 }];
        [fake.motion setStateFromMotion:stage.motion];
    }

    os_unfair_lock_lock(&gPushLock);
    buildButtonMap(stage.extendedGamepad);
    gStage = stage;
    gFake = fake;
    os_unfair_lock_unlock(&gPushLock);
    atomic_store(&gFakeMotionAddress, (uintptr_t)(__bridge void *)fake.motion);
    atomic_store(&gFakeAddress, (uintptr_t)(__bridge void *)fake);

    SCLog(@"gc: fake controller %p created: vendorName '%@' (%@), productCategory '%@' (getter hook), %lu elements, motion %@",
          fake, gVendorName, nameSet ? @"private setVendorName: + getter hook" : @"getter hook only, setVendorName: is missing",
          gProductCategory, (unsigned long)fake.extendedGamepad.elements.count,
          !gMotionEnabled ? @"off (gcMotion = 0)" : !fake.motion ? @"MISSING" :
          flagsSet ? @"flags by private setters + getter hooks" : @"flags by getter hooks only, the private setters are missing");
    return YES;
}

// Whether `cls` or one of its superclasses has the class method `selector`, found by reading
// the method lists. class_getClassMethod and respondsToSelector: would be shorter, but when
// the method is missing both make the runtime send the class +resolveClassMethod:, and that
// first message runs its +initialize - in a private class of the OS which the game may
// otherwise never touch.
static BOOL classMethodIsListed(Class cls, SEL selector) {
    for (Class current = cls; current; current = class_getSuperclass(current)) {
        unsigned int count = 0;
        Method *methods = class_copyMethodList(object_getClass(current), &count);
        BOOL found = NO;
        for (unsigned int i = 0; i < count && !found; i++) found = sel_isEqual(method_getName(methods[i]), selector);
        free(methods);
        if (found) return YES;
    }
    return NO;
}

// What there is to know before anything is published: whether the OS might already support
// this controller, and whether the game brought SDL's own Bluetooth path for it.
static void logStartUpProbe(void) {
    SEL supportsHID = sel_registerName("supportsHIDDevice:");
    // Only looked up in the runtime, never called and the class never messaged. On macOS 27
    // Apple's profile for a pad with a gyro (DualSense) has this factory method and the
    // Steam Controller's has not.
    SEL motionFactory = sel_registerName("logicalDevice:makeControllerMotionWithIdentifier:");
    Class steamProfile = NSClassFromString(@"_GCSteam2ControllerProfile");
    BOOL steamProfileMakesMotion = steamProfile && classMethodIsListed(steamProfile, motionFactory);
    SCLog(@"gc: probe: _GCSteam2ControllerProfile class (the OS's own Steam Controller profile) %@; +[GCController supportsHIDDevice:] %@; "
          @"HIDBLEManager class (SDL's own Bluetooth driver for Steam Controllers inside this game) %@",
          !steamProfile ? @"absent" : steamProfileMakesMotion
              ? @"PRESENT, with a GCMotion factory method: the OS's own support may deliver the gyro itself"
              : @"PRESENT, without a GCMotion factory method (on macOS Apple's DualSense profile has one): the OS's own support probably has no gyro",
          [GCController respondsToSelector:supportsHID] ? @"responds" : @"absent",
          NSClassFromString(@"HIDBLEManager") ? @"PRESENT - two Bluetooth centrals may be configuring the same controller" : @"absent");
    NSArray<GCController *> *listed = systemControllers();
    SCLog(@"gc: probe: the system lists %lu controller(s) at launch, current %@%@", (unsigned long)listed.count, describe(systemCurrent()),
          listed.count ? @"" : @" (a Steam Controller that the iPad takes for a keyboard is not in this list; see the keyboard / mouse line below)");
    for (GCController *controller in listed) {
        SCLog(@"gc: probe:   %@ extendedGamepad=%d %@ %@", describe(controller), controller.extendedGamepad != nil,
              describeSystemMotion(controller), describeNativeMatch(controller));
        scheduleMotionSample(controller);
    }
    logKeyboardAndMouse(@"at launch", YES, YES);
    // Once more when the system has had time to list its devices. Without this the only
    // other reading is the one at publish, and in a session where the link never comes up
    // (the very case in which "does the iPad hold the controller as a keyboard" is the
    // question) nothing is published.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kKeyboardMouseSecondLook * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        logKeyboardAndMouse([NSString stringWithFormat:@"%.0f s after launch", kKeyboardMouseSecondLook], NO, NO);
    });
}

#pragma mark - Entry points

void SCGCAppDidFinishLaunching(void) {
    if (!pthread_main_np()) {
        dispatch_async(dispatch_get_main_queue(), ^{ SCGCAppDidFinishLaunching(); });
        return;
    }
    if (gFake) return;
    SCGCInstallHooks();     // no-op when the constructor already did it

    logStartUpProbe();
    if (!createSnapshots()) return;
    observeSystemControllers();
    if (gSelfTestEnabled) {
        runSelfTest();
    } else {
        atomic_store(&gSelfTestState, 3);
        SCLog(@"gc: selftest switched off (gcSelfTest = 0)");
    }
    evaluate();     // the link may already be up
}

NSString *SCGCStatusLine(void) {
#define SC_GC_COUNT(field) ((unsigned long long)atomic_load(&gCount.field))
    static NSString *const nativeNames[] = { @"none", @"withholdsFake", @"hidden", @"both" };
    int selfTestState = atomic_load(&gSelfTestState);
    NSString *selfTest = selfTestState == 0 ? @"notRun" : selfTestState == 3 ? @"off" :
        [NSString stringWithFormat:@"%d/%d%@", atomic_load(&gSelfTestPassed), atomic_load(&gSelfTestPassed) + atomic_load(&gSelfTestFailed),
         selfTestState == 1 ? @"..." : @""];
    return [NSString stringWithFormat:
            @"gc %@ pub=%d cur=%d link=%d native=%@ enum=%d frames=%llu push=%llu follow=%llu motion=%llu foreign=%llu pubs=%llu/%llu lossReleases=%llu "
            @"calls[controllers=%llu current=%llu capture=%llu input=%llu battery=%llu motionFlags=%llu framework=%llu] "
            @"observers[connect=%llu current=%llu late=%llu skipped=%llu] selftest=%@",
            gIdentityName, atomic_load(&gPublished), atomic_load(&gFakeIsCurrent), atomic_load(&gLinkReady),
            nativeNames[atomic_load(&gNativeState) & 3], atomic_load(&gEnumeratedSincePublish),
            SC_GC_COUNT(frames), SC_GC_COUNT(pushes), SC_GC_COUNT(followUps), SC_GC_COUNT(motionPushes), SC_GC_COUNT(foreignMotionWrites),
            SC_GC_COUNT(publishes), SC_GC_COUNT(unpublishes), SC_GC_COUNT(linkLossReleases),
            SC_GC_COUNT(controllers), SC_GC_COUNT(current), SC_GC_COUNT(capture), SC_GC_COUNT(input), SC_GC_COUNT(battery), SC_GC_COUNT(motionFlags),
            SC_GC_COUNT(frameworkCalls),
            SC_GC_COUNT(connectObservers), SC_GC_COUNT(currentObservers), SC_GC_COUNT(lateDelivered), SC_GC_COUNT(lateSkipped), selfTest];
#undef SC_GC_COUNT
}
