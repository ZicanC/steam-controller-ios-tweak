// SCTweak — entry point. LiveContainer's TweakLoader dlopen()s this dylib inside the guest
// app's process before the app's main() runs.
//
// The constructor may only do things that are safe at that point: read the config, open the
// log and install the hooks. Bluetooth and everything that touches UIKit start after the
// app has finished launching.

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdatomic.h>
#import <sys/sysctl.h>

#import "SCBLE.h"
#import "SCConfig.h"
#import "SCCore.h"
#import "SCEmbeddedSettings.h"
#import "SCGameController.h"
#import "SCLog.h"
#import "SCMotion.h"
#import "SCHaptics.h"
#import "SCOverlay.h"
#import "SCSynthetic.h"

#define SC_VERSION "0.2.0"

#pragma mark - Settings built into this copy

// See SCEmbeddedSettings.h. Not static and not const, so that the compiler cannot assume
// the block keeps its initial contents and fold reads of it away; read through a volatile
// pointer for the same reason.
__attribute__((used, visibility("hidden"), section("__DATA,__sct_settings")))
char SCEmbeddedSettingsBlock[SC_EMBEDDED_CAPACITY] = SC_EMBEDDED_MAGIC;

static NSString *embeddedSettings(void) {
    const size_t start = sizeof(SC_EMBEDDED_MAGIC) - 1;
    const volatile char *block = SCEmbeddedSettingsBlock;
    size_t length = 0;
    while (start + length < SC_EMBEDDED_CAPACITY - 1 && block[start + length] != 0) length++;
    if (length == 0) return nil;
    NSMutableData *text = [NSMutableData dataWithLength:length];
    char *bytes = text.mutableBytes;
    for (size_t i = 0; i < length; i++) bytes[i] = block[start + i];
    return [[NSString alloc] initWithData:text encoding:NSUTF8StringEncoding];
}
#define SC_BUILD SC_VERSION " (built " __DATE__ " " __TIME__ ")"

static NSString *const kDidFinishLaunching = @"UIApplicationDidFinishLaunchingNotification";
// How long to wait for that notification before starting without it. Long enough for a
// slow game to reach UIApplicationMain, short enough that the owner is still watching.
static const double kLaunchWaitSeconds = 10;
// After that, how long the main queue gets to run the start before the log says it is stuck.
static const double kMainQueueWaitSeconds = 5;

static dispatch_source_t gStatusTimer;
static atomic_bool gStarted;
static atomic_bool gLaunchNotified;   // the launch notification was seen (its start may still be queued)
static double gLoadedAt;           // SCUptime() in the constructor
static id gLaunchObserver;

// Path this dylib was loaded from. dladdr rather than the dyld image list, which
// LiveContainer rewrites.
static NSString *ownPath(void) {
    Dl_info info;
    if (!dladdr((const void *)&ownPath, &info) || !info.dli_fname) return nil;
    return @(info.dli_fname);
}

#pragma mark - LiveContainer

// LiveContainer adds class methods to NSUserDefaults that describe the guest. They are
// looked up by name so that the dylib also loads where they do not exist, and the return
// type is checked before the call: calling through the wrong prototype is how a diagnostic
// line turns into a crash.
static BOOL liveContainerHas(NSString *selectorName, BOOL returnsObject) {
    SEL selector = NSSelectorFromString(selectorName);
    if (![NSUserDefaults respondsToSelector:selector]) return NO;
    Method method = class_getClassMethod([NSUserDefaults class], selector);
    if (!method) return NO;
    char type[8] = "";
    method_getReturnType(method, type, sizeof type);
    return returnsObject ? type[0] == '@' : (type[0] == 'B' || type[0] == 'c');
}

static id liveContainerValue(NSString *selectorName) {
    if (!liveContainerHas(selectorName, YES)) return nil;
    return ((id (*)(id, SEL))objc_msgSend)([NSUserDefaults class], NSSelectorFromString(selectorName));
}

// The predicates return a C bool.
static NSString *liveContainerFlag(NSString *selectorName) {
    if (!liveContainerHas(selectorName, NO)) return @"n/a";
    return ((BOOL (*)(id, SEL))objc_msgSend)([NSUserDefaults class], NSSelectorFromString(selectorName)) ? @"yes" : @"no";
}

static NSString *liveContainerString(NSString *selectorName) {
    id value = liveContainerValue(selectorName);
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

static NSString *environmentValue(const char *name) {
    const char *value = getenv(name);
    return value ? (@(value) ?: @"(not text)") : @"(not set)";
}

static void logLiveContainer(void) {
    if (![NSUserDefaults respondsToSelector:NSSelectorFromString(@"lcGuestAppId")]) {
        SCLog(@"LiveContainer: not detected (NSUserDefaults has no +lcGuestAppId); the dylib was loaded some other way");
        return;
    }

    // LiveContainer's own bundle: the app in Run mode, the LiveProcess extension in
    // multitask mode. Its version is what a bug report about LiveContainer needs.
    NSString *host = @"n/a";
    id bundle = liveContainerValue(@"lcMainBundle");
    if ([bundle isKindOfClass:[NSBundle class]]) {
        NSBundle *hostBundle = bundle;
        NSDictionary *info = hostBundle.infoDictionary;
        host = [NSString stringWithFormat:@"%@ version %@ (build %@), %@", hostBundle.bundleIdentifier ?: @"(no bundle id)",
                                          info[@"CFBundleShortVersionString"] ?: @"?", info[@"CFBundleVersion"] ?: @"?",
                                          hostBundle.bundlePath.lastPathComponent];
    }
    SCLog(@"LiveContainer: guest app id %@; host bundle %@; url scheme %@",
          liveContainerString(@"lcGuestAppId") ?: @"n/a", host, liveContainerString(@"lcAppUrlScheme") ?: @"n/a");
    SCLog(@"LiveContainer: multitask (LiveProcess) %@, shared app %@, SideStore build %@",
          liveContainerFlag(@"isLiveProcess"), liveContainerFlag(@"isSharedApp"), liveContainerFlag(@"isSideStore"));

    // The folder TweakLoader was told to load for this app, to compare with where this
    // dylib actually is (a copy left in the top-level Tweaks folder loads for every app).
    id appInfo = liveContainerValue(@"guestAppInfo");
    id folder = [appInfo isKindOfClass:[NSDictionary class]] ? ((NSDictionary *)appInfo)[@"LCTweakFolder"] : nil;
    SCLog(@"LiveContainer: tweak folder selected for this app \"%@\"; LC_HOME_PATH %@; LP_HOME_PATH %@",
          [folder isKindOfClass:[NSString class]] ? folder : @"(none or n/a)",
          environmentValue("LC_HOME_PATH"), environmentValue("LP_HOME_PATH"));
}

#pragma mark - One copy per process

// The same dylib in LiveContainer's top-level Tweaks folder and in the app's tweak folder
// is loaded twice, as two images that share no globals; unchecked, both would install
// hooks, publish a controller and talk to the real one.
//
// The mark that says "a copy is already running" is an Objective-C class registered under
// a fixed name, with the first copy's details attached as an associated object:
//  - the class table belongs to the process, so every image sees it;
//  - objc_allocateClassPair returns Nil when the name is taken, which makes claiming it one
//    atomic step inside the runtime;
//  - it does not change the environment (setenv is not safe against a getenv on another
//    thread, and SCTWEAK_* names are config keys) and does not depend on which thread runs
//    the constructor, as a thread dictionary would.
// The key of the associated object is a selector, because selectors with the same name are
// the same pointer in every image.
static const char *const kMarkerClassName = "SCTweakRunningCopyMarker";

static const void *markerKey(void) { return sel_registerName("sctweak_runningCopyInfo"); }

// What the running copy leaves for a later one: @[dylib path, version, log path, a block
// that writes a line to the running copy's log]. nil when no copy is running.
static NSArray *runningCopy(void) {
    Class marker = objc_lookUpClass(kMarkerClassName);
    if (!marker) return nil;
    id info = objc_getAssociatedObject(marker, markerKey());
    if ([info isKindOfClass:[NSArray class]] && [info count] >= 3 && [info[0] isKindOfClass:[NSString class]] &&
        [info[1] isKindOfClass:[NSString class]] && [info[2] isKindOfClass:[NSString class]]) {
        return info;
    }
    return @[@"(unknown path)", @"(unknown version)", @"(unknown)"];
}

// Makes this copy the running one. NO when another copy got there first.
static BOOL claimProcess(NSString *dylibPath) {
    Class marker = objc_allocateClassPair([NSObject class], kMarkerClassName, 0);
    if (!marker) return NO;
    objc_registerClassPair(marker);
    // The block lets a second copy leave a line in this copy's log as well, which is the
    // log that gets sent. A block is an object, so it can cross from one image to the other.
    void (^logHere)(NSString *) = ^(NSString *message) { SCLog(@"%@", message); };
    objc_setAssociatedObject(marker, markerKey(),
                             @[dylibPath ?: @"(unknown path)", @SC_BUILD, SCLogPath() ?: @"(no log file)", [logHere copy]],
                             OBJC_ASSOCIATION_RETAIN);
    return YES;
}

static NSString *folderOf(NSString *path) {
    return path.stringByDeletingLastPathComponent.stringByStandardizingPath;
}

static void logSecondCopy(NSString *dylibPath, NSArray *first) {
    NSString *ownPathText = dylibPath ?: @"(unknown path)";
    NSString *firstPath = first[0];
    NSString *firstLog = first[2];
    // The usual case is one copy at the top level of Tweaks and one in the app's folder,
    // each with its own log. But two files in one folder share a log, and so do two copies
    // whose folders are both read-only (both fall back to Documents); the line must not
    // send the reader away from the file they are looking at then.
    BOOL sameFolder = dylibPath && [folderOf(dylibPath) isEqualToString:folderOf(firstPath)];
    BOOL sameLog = SCLogPath() && [SCLogPath().stringByStandardizingPath isEqualToString:firstLog.stringByStandardizingPath];
    BOOL firstLogIsNextToFirst = [folderOf(firstLog) isEqualToString:folderOf(firstPath)];

    NSString *why = sameFolder
        ? @"Both files are in the same folder, and LiveContainer loads every dylib it finds in a tweak folder: delete one of the two files."
        : @"LiveContainer loads every dylib at the top level of its Tweaks folder into every app and then the dylibs in the app's own tweak folder, "
          @"so the same dylib in both places is loaded twice: delete one of the two files.";
    NSString *whichLog;
    if (sameLog) {
        whichLog = [NSString stringWithFormat:@"Both copies write to the same log file, %@, so the log of this session is this file", firstLog];
    } else if (firstLogIsNextToFirst) {
        whichLog = [NSString stringWithFormat:@"The log of this session is NOT this file; it is next to the first copy: %@", firstLog];
    } else {
        whichLog = [NSString stringWithFormat:@"The log of this session is NOT this file; it is the one the first copy writes: %@", firstLog];
    }
    NSString *whichConfig = sameFolder ? @""
        : @" (and an SCTweak.conf next to this second copy is not read: the first copy's log says which one is in use)";
    SCLog(@"SCTweak is loaded TWICE in this process, and this copy does nothing. This copy: %@, version %s. "
          @"The copy that is running was loaded first, from %@, version %@. %@ %@%@.",
          ownPathText, SC_BUILD, firstPath, first[1], why, whichLog, whichConfig);

    // Called only if it really is a block: another build of the tweak may have left
    // something else in that place. Not when both write to one file: the line above is
    // already in it.
    Class blockClass = NSClassFromString(@"NSBlock");
    if (!sameLog && first.count >= 4 && blockClass && [first[3] isKindOfClass:blockClass]) {
        void (^logThere)(NSString *) = first[3];
        logThere([NSString stringWithFormat:@"a SECOND copy of the tweak was loaded into this process from %@, version %s. It does nothing; this copy keeps running. %@",
                                            ownPathText, SC_BUILD, why]);
    }
}

#pragma mark - Log header

static NSString *systemString(const char *name) {
    char text[128] = "";
    size_t size = sizeof text - 1;
    if (sysctlbyname(name, text, &size, NULL, 0) != 0) return @"?";
    return @(text) ?: @"?";
}

// Everything about this launch that someone reading the log weeks later, without the
// iPad, needs in order to know what they are looking at.
static void logEnvironment(NSString *dylibPath) {
    NSProcessInfo *process = [NSProcessInfo processInfo];
    NSBundle *bundle = [NSBundle mainBundle];
    NSDictionary *info = bundle.infoDictionary;
    SCLog(@"==== SCTweak %s ====", SC_BUILD);
    SCLog(@"session started %@", SCLogDateString());
    SCLog(@"process %@ (pid %d)  bundle %@ version %@ (build %@)", process.processName, process.processIdentifier,
          bundle.bundleIdentifier ?: @"(no bundle id)", info[@"CFBundleShortVersionString"] ?: @"?", info[@"CFBundleVersion"] ?: @"?");
    // hw.machine is the model ("iPad13,4") on a device; in the simulator it is the Mac's
    // architecture and the simulated model is in the environment.
    const char *simulated = getenv("SIMULATOR_MODEL_IDENTIFIER");
    SCLog(@"OS %@  device %@ (hw.model %@)%@", process.operatingSystemVersionString, systemString("hw.machine"),
          systemString("hw.model"), simulated ? [NSString stringWithFormat:@", simulating %s", simulated] : @"");
    SCLog(@"dylib %@", dylibPath ?: @"(dladdr could not tell where this dylib was loaded from)");
    SCLog(@"log file %@ (%@)", SCLogPath(), SCLogOpenReport());
    logLiveContainer();
}

#pragma mark - Start

// Main queue only.
static void startAfterLaunch(NSString *reason) {
    if (atomic_exchange(&gStarted, true)) return;
    SCLog(@"%@, starting (%.1f s after the tweak was loaded)", reason, SCUptime() - gLoadedAt);
    if (gLaunchObserver) [[NSNotificationCenter defaultCenter] removeObserver:gLaunchObserver];
    gLaunchObserver = nil;

    SCGCAppDidFinishLaunching();
    SCCMAppDidFinishLaunching();

    NSString *source = SCConfigString(@"source", @"ble").lowercaseString;
    if ([source isEqualToString:@"synthetic"] || [source isEqualToString:@"replay"]) {
        SCSyntheticStart();
    } else {
        if (![source isEqualToString:@"ble"]) SCLog(@"config source = '%@' unknown (ble|synthetic|replay); using ble", source);
        SCBLEStart();
    }

    SCOverlayStart();

    // By now every module has read its settings, so the dump is complete and a key in the
    // file that nobody asked for is a key nobody will ask for.
    SCLog(@"%@", SCConfigLoadReport());
    SCLog(@"%@", SCConfigDescription());
    NSString *unused = SCConfigUnusedReport();
    if (unused) SCLog(@"%@", unused);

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
        SCLog(@"status | %@ | %@ | %@ | %@ | %@ | %@", SCBLEStatusLine(), SCCoreStatusLine(), SCGCStatusLine(), SCCMStatusLine(),
              SCHapticsStatusLine(), SCOverlayStatusLine());
    });
    dispatch_resume(gStatusTimer);
}

// nil when there is no UIKit in the process. Main queue only.
static NSString *sharedApplicationState(void) {
    Class application = NSClassFromString(@"UIApplication");
    SEL shared = NSSelectorFromString(@"sharedApplication");
    if (!application || ![application respondsToSelector:shared]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(application, shared) ? @"exists" : @"is nil";
}

// The launch notification is the normal signal to start, but nothing guarantees it inside
// LiveContainer (in multitask mode UIApplicationMain is LiveContainer's own). Without this
// the log would simply end after the hook lines and the controller would never appear.
static void armLaunchWatchdog(void) {
    // Timed on a background queue so that the log can also tell "the notification never
    // came" from "the main thread never ran anything". Nothing runs before the delay, so
    // this starts no thread while the constructor is still inside dyld.
    dispatch_queue_t background = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kLaunchWaitSeconds * NSEC_PER_SEC)), background, ^{
        if (atomic_load(&gStarted)) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            // A game that spends longer than the wait inside its launch gets here just
            // before the start that its notification queued; that is not a missing
            // notification, and that start is next in the queue.
            if (atomic_load(&gStarted) || atomic_load(&gLaunchNotified)) return;
            NSString *state = sharedApplicationState();
            SCLog(@"%@ has not arrived %.1f s after the tweak was loaded (UIApplication.sharedApplication %@). Not waiting any longer.",
                  kDidFinishLaunching, SCUptime() - gLoadedAt, state ?: @"cannot be asked, there is no UIKit");
            startAfterLaunch(@"no launch notification");
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kMainQueueWaitSeconds * NSEC_PER_SEC)), background, ^{
            if (atomic_load(&gStarted)) return;
            SCLog(@"%.1f s after the tweak was loaded the app's main queue has still not run the start (the launch notification %@): "
                  @"the main thread is busy or blocked, or its run loop never started. Nothing of the tweak beyond the hooks is active until it does; "
                  @"it starts by itself as soon as the main queue runs.",
                  SCUptime() - gLoadedAt, atomic_load(&gLaunchNotified) ? @"has arrived" : @"has not arrived either");
        });
    });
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

        gLoadedAt = SCUptime();
        NSString *dylibPath = ownPath();
        NSString *directory = dylibPath.stringByDeletingLastPathComponent;

        // A second copy says so in its own log, because that may be the log the owner
        // opens, and touches nothing else.
        NSArray *first = runningCopy();
        if (first) {
            SCLogOpen(directory);
            logSecondCopy(dylibPath, first);
            return;
        }

        SCLogOpen(directory);

        // The config sits next to the dylib; if the user put it beside the log instead
        // (the fallback location when the tweak folder is read-only), use that.
        NSMutableArray<NSString *> *configDirectories = [NSMutableArray array];
        if (directory.length) [configDirectories addObject:directory];
        NSString *logDirectory = SCLogDirectory();
        if (logDirectory.length && ![configDirectories containsObject:logDirectory]) [configDirectories addObject:logDirectory];
        SCConfigSetEmbedded(embeddedSettings());
        // What is changed in the floating menu is kept per app. Inside LiveContainer every
        // app runs in LiveContainer's process, which knows the app's own identifier.
        SCConfigSetAppIdentifier(liveContainerString(@"lcGuestAppId") ?: [NSBundle mainBundle].bundleIdentifier);
        SCConfigLoadFromDirectories(configDirectories);

        logEnvironment(dylibPath);
        // Said here as well as after the start: `enabled` is read next, and if the process
        // dies before the start this is the only place the log says which file was used.
        SCLog(@"%@", SCConfigLoadReport());
        if (!SCConfigBool(@"enabled", YES)) {
            SCLog(@"disabled by config (enabled = 0); doing nothing");
            // Shows whether that came from the file or from the environment.
            SCLog(@"%@", SCConfigDescription());
            return;
        }
        // A disabled copy returned above without the mark, so it does not stop another copy.
        if (!claimProcess(dylibPath)) {
            logSecondCopy(dylibPath, runningCopy() ?: @[@"(unknown path)", @"(unknown version)", @"(unknown)"]);
            return;
        }

        // One line before each step: if a step takes the process down, the last line of
        // the log names it.
        SCLog(@"init: core");
        SCCoreInit();
        SCLog(@"init: GameController hooks");
        SCGCInstallHooks();
        SCLog(@"init: CoreMotion hooks");
        SCCMInstallHooks();
        SCLog(@"init: rumble");
        SCHapticsInit();

        // If the app is already up (the dylib was loaded late) there will be no launch
        // notification to wait for.
        Class application = NSClassFromString(@"UIApplication");
        BOOL alreadyLaunched = application &&
            ((id (*)(id, SEL))objc_msgSend)(application, NSSelectorFromString(@"sharedApplication")) != nil;
        if (alreadyLaunched || !application) {
            NSString *reason = application ? @"the app was already running when the tweak was loaded" : @"there is no UIKit in this process";
            SCLog(@"init: done; %@, so not waiting for a launch notification: starting on the next turn of the main queue", reason);
            dispatch_async(dispatch_get_main_queue(), ^{ startAfterLaunch(reason); });
        } else {
            gLaunchObserver = [[NSNotificationCenter defaultCenter] addObserverForName:kDidFinishLaunching object:nil queue:nil
                                                                            usingBlock:^(NSNotification *note) {
                atomic_store(&gLaunchNotified, true);
                // One main-queue turn later, so the app delegate's own launch work is done.
                dispatch_async(dispatch_get_main_queue(), ^{ startAfterLaunch(@"app finished launching"); });
            }];
            SCLog(@"init: done; waiting for the app to finish launching (%@). Bluetooth and the controller start then.", kDidFinishLaunching);
        }
        armLaunchWatchdog();
    }
}
