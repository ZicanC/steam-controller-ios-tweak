// SCTweak — entry point. LiveContainer's TweakLoader dlopen()s this dylib inside the guest
// app's process before the app's main() runs.
//
// The constructor may only do things that are safe at that point: read the config, open the
// log and install the hooks. Bluetooth and everything that touches UIKit start after the
// app has finished launching.

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <sys/utsname.h>

#import "SCBLE.h"
#import "SCConfig.h"
#import "SCCore.h"
#import "SCGameController.h"
#import "SCLog.h"
#import "SCMotion.h"
#import "SCSynthetic.h"

#define SC_VERSION "0.1.0"

static NSString *const kDidFinishLaunching = @"UIApplicationDidFinishLaunchingNotification";

static dispatch_source_t gStatusTimer;
static BOOL gStarted;

// Directory this dylib was loaded from. dladdr rather than the dyld image list, which
// LiveContainer rewrites.
static NSString *ownDirectory(void) {
    Dl_info info;
    if (!dladdr((const void *)&ownDirectory, &info) || !info.dli_fname) return nil;
    return [@(info.dli_fname) stringByDeletingLastPathComponent];
}

// LiveContainer adds class methods to NSUserDefaults that describe the guest.
static id liveContainerValue(NSString *selectorName) {
    SEL selector = NSSelectorFromString(selectorName);
    if (![NSUserDefaults respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)([NSUserDefaults class], selector);
}

static NSString *liveContainerFlag(NSString *selectorName) {
    SEL selector = NSSelectorFromString(selectorName);
    if (![NSUserDefaults respondsToSelector:selector]) return @"n/a";
    return ((BOOL (*)(id, SEL))objc_msgSend)([NSUserDefaults class], selector) ? @"yes" : @"no";
}

static void logEnvironment(NSString *dylibDirectory) {
    struct utsname machine;
    uname(&machine);
    NSProcessInfo *process = [NSProcessInfo processInfo];
    SCLog(@"==== SCTweak %s (built %s %s) ====", SC_VERSION, __DATE__, __TIME__);
    SCLog(@"process %@  bundle %@  OS %@  machine %s", process.processName,
          [NSBundle mainBundle].bundleIdentifier, process.operatingSystemVersionString, machine.machine);
    SCLog(@"dylib directory %@", dylibDirectory);
    SCLog(@"log file %@", SCLogPath());
    SCLog(@"LiveContainer: guest app id %@, multitask (LiveProcess) %@",
          liveContainerValue(@"lcGuestAppId") ?: @"(not running under LiveContainer)",
          liveContainerFlag(@"isLiveProcess"));
}

static void startAfterLaunch(void) {
    if (gStarted) return;
    gStarted = YES;

    SCGCAppDidFinishLaunching();
    SCCMAppDidFinishLaunching();

    NSString *source = SCConfigString(@"source", @"ble").lowercaseString;
    if ([source isEqualToString:@"synthetic"] || [source isEqualToString:@"replay"]) SCSyntheticStart();
    else SCBLEStart();

    // By now every module has read its settings, so the dump is complete.
    SCLog(@"%@", SCConfigDescription());

    // A status line every few seconds is the heartbeat of the log: frequent at first, when
    // someone is watching a connection attempt, then sparse.
    __block int ticks = 0;
    gStatusTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                          dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(gStatusTimer, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC),
                              3 * NSEC_PER_SEC, NSEC_PER_SEC);
    dispatch_source_set_event_handler(gStatusTimer, ^{
        ticks++;
        if (ticks > 20 && ticks % 10 != 0) return;   // every 3 s for a minute, then every 30 s
        SCLog(@"status | %@ | %@ | %@ | %@", SCBLEStatusLine(), SCCoreStatusLine(), SCGCStatusLine(), SCCMStatusLine());
    });
    dispatch_resume(gStatusTimer);
}

__attribute__((constructor))
static void SCTweakInit(void) {
    @autoreleasepool {
        // TweakLoader also loads global tweaks into LiveContainer's own launcher UI, where
        // there is no guest app. LiveContainer marks that case with a nil guest id.
        if ([NSUserDefaults respondsToSelector:NSSelectorFromString(@"lcGuestAppId")] &&
            !liveContainerValue(@"lcGuestAppId")) {
            return;
        }

        NSString *directory = ownDirectory();
        SCLogOpen(directory);

        // The config sits next to the dylib; if the user put it beside the log instead
        // (the fallback location when the tweak folder is read-only), use that.
        NSString *nextToDylib = [directory stringByAppendingPathComponent:@"SCTweak.conf"];
        BOOL hasConfigNextToDylib = directory && [[NSFileManager defaultManager] fileExistsAtPath:nextToDylib];
        SCConfigLoad(hasConfigNextToDylib ? directory : SCLogDirectory());

        logEnvironment(directory);
        if (!SCConfigBool(@"enabled", YES)) {
            SCLog(@"disabled by config (enabled = 0); doing nothing");
            return;
        }

        SCCoreInit();
        SCGCInstallHooks();
        SCCMInstallHooks();

        // If the app is already up (the dylib was loaded late) there will be no launch
        // notification to wait for.
        Class application = NSClassFromString(@"UIApplication");
        BOOL alreadyLaunched = application &&
            ((id (*)(id, SEL))objc_msgSend)(application, NSSelectorFromString(@"sharedApplication")) != nil;
        if (alreadyLaunched || !application) {
            dispatch_async(dispatch_get_main_queue(), ^{ startAfterLaunch(); });
            return;
        }
        [[NSNotificationCenter defaultCenter] addObserverForName:kDidFinishLaunching object:nil queue:nil
                                                      usingBlock:^(NSNotification *note) {
            // One main-queue turn later, so the app delegate's own launch work is done.
            dispatch_async(dispatch_get_main_queue(), ^{ startAfterLaunch(); });
        }];
    }
}
