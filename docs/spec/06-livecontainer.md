# 06 - LiveContainer: how tweaks are loaded, and every constraint on our dylib

Source read: `refs/LiveContainer` at git HEAD `8db91242de6e8aba139bbb97dcd897dc7ea6294b` (commit date 2026-12-19),
host app version `CFBundleShortVersionString = 3.8.16` (`LiveContainer/Info.plist:38-39`).
All `file:line` citations are relative to `refs/LiveContainer/`.

Marking convention: plain statements are read directly from the cited code. `INFERRED` = my reasoning
(usually from dyld / iOS behaviour that is not in this repo). `UNKNOWN` = could not be determined from the sources.

Files read completely: `TweakLoader/*.m` (5 files), `LiveContainer/LCBootstrap.m`, `LiveContainer/main.c`,
`LiveContainer/LCMachOUtils.m`, `LiveContainer/LCSharedUtils.m`, `LiveContainer/dyld_bypass_validation.m`,
`LiveContainer/Tweaks/{Dyld.m,NSUserDefaults.m,NSFileManager+GuestHooks.m,Dead10ccFix.m,NSBundle+FixCydiaSubstrate.m,Tweaks.h}`,
`LiveContainer/utils.h`, `LiveProcess/{main.m,LivePlugIn.m,Info.plist,LiveProcess.entitlements}`,
`LiveContainerSwiftUI/Views/LCTweaksView.swift`, `LiveContainerSwiftUI/Utilities/{LCUtils.m,LCUtilsExtensions.swift(1-200),Shared.swift(1-120)}`,
`LiveContainerSwiftUI/codesign/CodeSigner.{h,m}`, `LiveContainerSwiftUI/Models/{LCAppInfo.m (relevant parts),LCAppModel.swift (1-480),LCContainer.swift}`,
`LiveContainerSwiftUI/MultitaskSupport/AppSceneViewController.m(1-260)`, `LiveContainer/Info.plist`, `entitlements.xml`,
`xcconfigs/*.xcconfig`, `LiveContainer.xcodeproj/project.pbxproj` (build settings), `README.md`, `Resources/Localizable.xcstrings` (English strings),
and the binary `Resources/Frameworks/CydiaSubstrate.framework/CydiaSubstrate` (inspected read-only with `otool`/`nm`/`lipo`, never executed).

NOT available: `litehook/` is an empty submodule directory (`.gitmodules`), so `litehook_rebind_symbol` semantics are UNKNOWN.
There is no `docs/` folder in the repo; README only links to `https://livecontainer.github.io/docs/guides/tweaks` (`README.md:102`), content UNKNOWN (not fetched).

---------------------------------------------------------------------------------------------------

## 0. Ten facts the implementer must not get wrong

1. Tweaks are plain files ending in `.dylib` (or `.framework` directories) under `<LiveContainer Documents>/Tweaks/`.
   Top level = global (every guest). A named sub-folder = per-app, chosen in the app's settings as "Tweak Folder" (plist key `LCTweakFolder`).
2. `TweakLoader.dylib` is injected into the guest executable as its LAST `LC_LOAD_DYLIB`. Its constructor `dlopen()`s every tweak with
   `RTLD_LAZY | RTLD_GLOBAL`. So our constructor runs on the main thread, nested inside the `dlopen` of the guest executable:
   after LiveContainer has faked `NSBundle.mainBundle` / `HOME` / `NSUserDefaults`, before the guest's own static initializers, before guest `main()`,
   before `UIApplicationMain`. `UIApplication.sharedApplication` is nil. The main run loop / main dispatch queue is not being serviced yet.
3. If the app setting "Don't Inject TweakLoader" (`dontInjectTweakLoader`) is on, NO tweak is loaded at all (`TweakLoader/TweakLoader.m:85-89`).
   LiveContainer forces it on when the guest Mach-O header has no room for the load command (`LCAppInfo.m:330-333`).
4. On iOS/iPadOS 26 and later, JIT-less mode is mandatory (`LCBootstrap.m:337-342`) and the library-validation bypass is disabled
   (`dyld_bypass_validation.m:111`). Therefore our dylib MUST carry a valid signature from the same team as LiveContainer.
   LiveContainer re-signs tweaks on the device with the imported certificate; the user never signs anything manually.
5. Signing is NOT done by ZSign in this version. It uses Security.framework's private `SecCodeSigner` (`LiveContainerSwiftUI/codesign/CodeSigner.m`).
6. Automatic signing only looks at the TOP LEVEL of a tweak folder (`LCUtilsExtensions.swift:32`), while loading of the per-app folder is recursive.
   Put the dylib directly inside the per-app folder, never in a nested sub-folder.
7. The hooking library is ElleKit 1.1.3 shipped as `CydiaSubstrate.framework` (thin arm64). It is `dlopen`ed `RTLD_GLOBAL` before the tweaks.
   We do not need it: plain Objective-C runtime swizzling works and needs no JIT. Do not link it.
8. On import through the UI LiveContainer appends two `LC_RPATH` commands to our Mach-O header without checking for free space
   (`LCMachOUtils.m:97-110`). Build with generous header padding and with no pre-existing `@loader_path` rpath.
9. Default launch: the guest runs INSIDE the LiveContainer app process (LiveContainer kills and relaunches itself). Multitask launch: the guest
   runs in a separate `LiveProcess.appex` extension process. Either way the OS sees LiveContainer's code identity, Info.plist and TCC grants,
   while in-process `NSBundle.mainBundle` is the guest's bundle.
10. Host Info.plist has `NSBluetoothAlwaysUsageDescription`, `NSBluetoothPeripheralUsageDescription`, `NSMotionUsageDescription`,
    background mode `bluetooth-central`, `GCSupportedGameControllers`, `GCSupportsControllerUserInteraction`. LiveProcess gets the same usage
    strings through `INFOPLIST_KEY_*` build settings.

---------------------------------------------------------------------------------------------------

## 1. Process model and launch sequence

### 1.1 Entry points

- Host executable entry is `LiveContainerMainC` (linker flag `-e _LiveContainerMainC`, `project.pbxproj:1467-1470`), in `LiveContainer/main.c:9-40`.
  It optionally `dlopen`s paths listed in `$HOME/Library/preloadLibraries.txt` (`main.c:18-34`), then
  `dlopen("@executable_path/Frameworks/LiveContainerShared.framework/LiveContainerShared", RTLD_LAZY|RTLD_GLOBAL)` and tail-calls `LiveContainerMain` (`main.c:37-39`).
- `LiveContainerMain` (`LCBootstrap.m:749-961`): reads `selected` / `selectedContainer` from LiveContainer's own `NSUserDefaults.standardUserDefaults`
  (`LCBootstrap.m:759-760`). If an app is selected it calls `invokeAppMain` (`LCBootstrap.m:892`); otherwise it loads the SwiftUI launcher UI (`LCBootstrap.m:934-959`).
- "Run" in the UI (`LCAppModel.swift:225-401`): signs the app and its tweaks (`:335`), writes `selected` / `selectedContainer` (`:338-345`),
  then `LCSharedUtils.launchToGuestApp(withClassicMode:)` (`:392`), which asks `LSApplicationWorkspace` to open LiveContainer again and then
  `raise(SIGKILL)`s the current process (`LCSharedUtils.m:126-169`). The relaunched process becomes the guest.

### 1.2 `invokeAppMain` timeline (normal, non-multitask launch) - `LCBootstrap.m:332-737`

| Step | What | Line |
|---|---|---|
| 1 | No certificate and iOS >= 26: abort with "JITLess mode is required since iOS 26..." | 337-342 |
| 2 | No certificate, iOS < 26: wait up to 10 x 100 ms for JIT (`CS_DEBUGGED`), else error | 343-350 |
| 3 | `docPath = "$LC_HOME_PATH/Documents"`; `bundlePath = docPath/Applications/<selectedApp>` | 354, 360 |
| 4 | `guestAppInfo` = `<bundlePath>/LCAppInfo.plist`; if missing, look in `<AppGroup>/LiveContainer/Applications/<selectedApp>` and set `isSharedBundle = true` | 368-377 |
| 5 | `setenv("LC_GLOBAL_TWEAKS_FOLDER", <docPath or appGroup/LiveContainer>/Tweaks, 1)` | 426-433 |
| 6 | Ensure symlink `<Tweaks>/TweakLoader.dylib` -> `<LiveContainer.app>/Frameworks/TweakLoader.dylib` | 435-446 |
| 7 | JIT present: `init_bypassDyldLibValidation()` (no-op on iOS >= 26, see `dyld_bypass_validation.m:111`) | 448-452 |
| 8 | Overwrite process path / `@executable_path` with the guest executable | 455-461 |
| 9 | `lcGuestAppId` = guest bundle id (or `LCOrignalBundleIdentifier` when `doUseLCBundleId`) | 464-469 |
| 10 | Compute guest home `newHomePath` (section 9.2); symlink `<home>/tmp` -> LiveContainer's `$TMPDIR` | 501-520 |
| 11 | `setenv("CFFIXED_USER_HOME", newHomePath)`, `setenv("HOME", newHomePath)`; `TMPDIR` deliberately unchanged | 553-556 |
| 12 | Create `Library/Caches`, `Library/Cookies`, `Documents`, `SystemData` in guest home | 559-563 |
| 13 | `overwriteMainNSBundle(appBundle)`, `overwriteMainCFBundle()` | 570-574 |
| 14 | Fix `NSProcessInfo` arguments / processName | 581-591 |
| 15 | `NUDGuestHooksInit()` (guest `NSUserDefaults`), `SecItemGuestHooksInit()`, `NSFMGuestHooksInit()`, `initDead10ccFix()` | 594-602 |
| 16 | `NSSetUncaughtExceptionHandler` rebound to a no-op for the guest | 607 |
| 17 | `DyldHooksInit(hideLiveContainer, hookDlopen, spoofSDKVersion)` | 609-610 |
| 18 | `appHandle = dlopen_nolock(appExecPath, RTLD_LAZY\|RTLD_GLOBAL\|RTLD_FIRST)` - guest image + all dependents load, **TweakLoader constructor runs here, our constructor runs here** | 655-667 |
| 19 | Only when `dontInjectTweakLoader && !dontLoadTweakLoader`: late `dlopen` of TweakLoader (tweaks are then skipped) | 683-690 |
| 20 | `[appBundle loadAndReturnError:]` | 709 |
| 21 | `appMain = getAppEntryPoint(appHandle)` (LC_MAIN `entryoff`) | 718, 233-249 |
| 22 | `ret = appMain(argc, argv, environ)` - guest `main()`, which calls `UIApplicationMain` | 729-731 |

### 1.3 How the guest executable was prepared (install / first launch) - `LCMachOUtils.m:112-240`, `LCAppInfo.m:296-412`

- `MH_EXECUTE` -> `MH_DYLIB`, `MH_PIE` cleared, `__PAGEZERO` shrunk to `vmaddr 0xFFFFC000, vmsize 0x4000` (`LCMachOUtils.m:116-129`).
- An `LC_LOAD_DYLIB` is appended at the END of the load commands (`insertDylibCommand`, `LCMachOUtils.m:58-79`, placement at `:68`) with the exact name

  ```c
  const char *tweakLoaderPath = "@loader_path/../../Tweaks/TweakLoader.dylib";   // LCMachOUtils.m:133
  int tweakLoaderLoadDylibCmdSize = 0x48;                                          // LCMachOUtils.m:180
  ```
  `compatibility_version = current_version = 0x10000`, `timestamp = 2` (`:73-75`).
  With `doInject == false` the command is instead written with the bogus `cmd = 0x114514` and name `/usr/lib/libc++.1.dylib` (`:198-205`).
- `doInject = ![self dontInjectTweakLoader]` (`LCAppInfo.m:329`). No header room -> `LCTweakLoaderCantInject = YES`, `dontInjectTweakLoader = YES` (`LCAppInfo.m:330-333`).
- Patch revision: `currentPatchRev = 7` (`LCAppInfo.m:311`). Toggling `dontInjectTweakLoader` sets `LCPatchRevision = -1` to force a re-patch (`LCAppInfo.m:583-592`).
- `@loader_path` of the guest executable is `<Documents>/Applications/<X>.app/`, so the load command resolves to `<Documents>/Tweaks/TweakLoader.dylib`,
  the symlink from step 6. For shared apps it resolves to `<AppGroup>/LiveContainer/Tweaks/TweakLoader.dylib`.

---------------------------------------------------------------------------------------------------

## 2. On-disk layout

`LCPath` (`LiveContainerSwiftUI/Utilities/Shared.swift:14-39`):

```
<LC home>/Documents/                         LCPath.docPath   (LC home = getenv("LC_HOME_PATH"))
    Applications/<bundleid>.app/             private guest apps (folder name "<CFBundleIdentifier>.app",
                                             or "<bundleid>_<timestamp>.app" for a second install; LCAppListView.swift:630,660)
        Info.plist, <executable>, LCAppInfo.plist
    Data/Application/<dataUUID>/             private guest containers (guest HOME)
        Documents/ Library/ SystemData/ tmp -> symlink, LCContainerInfo.plist
    Data/AppGroup/<group id>/                emulated app groups
    Tweaks/                                  GLOBAL tweak folder  (LCPath.tweakPath, Shared.swift:22)
        TweakLoader.dylib                    symlink to <LiveContainer.app>/Frameworks/TweakLoader.dylib (LCBootstrap.m:435-446)
        <AnyGlobal>.dylib                    loaded into every guest
        <FolderName>/                        per-app tweak folder, selected by LCTweakFolder
            <Tweak>.dylib

<AppGroup container>/LiveContainer/          LCPath.lcGroupDocPath (Shared.swift:24-35), used for "Shared Apps"
    Applications/  Data/Application/  Data/AppGroup/  Tweaks/     (Shared.swift:36-39)
```

- Which root is used is decided per app: private bundle found -> Documents; otherwise app-group and `isSharedBundle = true` (`LCBootstrap.m:368-377, 426-432`).
- The per-app folder is stored as string `LCTweakFolder` in `<app bundle>/LCAppInfo.plist` (`LCAppInfo.m:142-154`). It is a folder NAME relative to the
  global Tweaks folder, joined with `stringByAppendingPathComponent` (`TweakLoader.m:139`).
- The picker in app settings lists every directory found at the top level of `Documents/Tweaks` (a trailing `.disabled` is stripped)
  (`LiveContainerSwiftUIApp.swift:95-105`, picker at `LCAppSettingsView.swift:66-82`). Value "None" stores nil.
  For shared apps the picker is read-only (`LCAppSettingsView.swift:85-94`); converting an app to shared moves its tweak folder to the app-group Tweaks folder (`:642-647`).
- UI strings (`Resources/Localizable.xcstrings`):
  - `lc.tweakView.globalFolderDesc` = "This is the global folder. All tweaks put here will be injected to all guest apps. Create a new folder if you use app-specific tweaks."
  - `lc.tweakView.appFolderDesc` = "This is the app-specific folder. Set the tweak folder and the guest app will pick them up recursively."
- Disabling: the UI renames an item to `<name>.disabled` (`LCTweaksView.swift:221-240`); such items are skipped by the loader (`TweakLoader.m:41-44, 126-129`).

---------------------------------------------------------------------------------------------------

## 3. TweakLoader algorithm (exact) - `TweakLoader/TweakLoader.m`

```objc
 __attribute__((constructor))
static void TweakLoaderConstructor() {                                   // :79-80
    const char *tweakFolderC = getenv("LC_GLOBAL_TWEAKS_FOLDER");        // :81
    NSString *globalTweakFolder = @(tweakFolderC);
    unsetenv("LC_GLOBAL_TWEAKS_FOLDER");                                 // :83  (the env var is GONE when our code runs)
    if([NSUserDefaults.guestAppInfo[@"dontInjectTweakLoader"] boolValue]) { return; }   // :85-89
    ...
    NSArray<NSURL *> *globalTweaks = [NSFileManager.defaultManager contentsOfDirectoryAtURL:... options:0 error:nil];  // :93-94
    NSString *tweakFolderName = NSUserDefaults.guestAppInfo[@"LCTweakFolder"];          // :95
    if([globalTweaks count] <= 1 && tweakFolderName.length == 0) { return; }            // :97-100  nothing to load
```

Order of operations after the early exits:

1. Load the hooking library (`:102-115`):
   `dlopen("<LC main bundle>/Frameworks/CydiaSubstrate.framework/CydiaSubstrate", RTLD_LAZY | RTLD_GLOBAL)`.
   In LiveProcess the main bundle path is the `.appex` path with two components removed (`:104-108`). A failure is only added to the error list.
2. Global folder, NON-recursive (`:117-134`): for each top-level entry, skip `TweakLoader.dylib`, skip `*.disabled`, then `loadTweakAtURL`.
3. Selected per-app folder, RECURSIVE (`:136-141`, `loadTweaksRecursively` `:37-57`): skip `*.disabled` (files and directories);
   recurse into directories that are not `*.framework`; otherwise `loadTweakAtURL`.
4. If any error: `dispatch_async(dispatch_get_main_queue(), ...)` shows an alert titled "Failed to load tweaks" with the joined `dlerror()` strings,
   buttons "OK" and "Copy" (`:59-77, 143-148`). The alert only appears once the guest's run loop is running.

`loadTweakAtURL` (`:7-35`):
- Returns nil silently unless the path `hasSuffix:@".dylib"` or `hasSuffix:@".framework"` (`:10-12`). Other files (logs, configs) in the folder are ignored.
- `.framework`: reads `Info.plist` `CFBundleExecutable` and loads `<framework>/<CFBundleExecutable>` (`:13-21`).
- `void *handle = dlopen(tweakPath.UTF8String, RTLD_LAZY | RTLD_GLOBAL);` (`:23`). The handle is never closed.

Enumeration order within a folder is whatever `contentsOfDirectoryAtURL:` returns. INFERRED: do not rely on any order between tweaks.

Consequences for us:
- File name must end in `.dylib`, must not end in `.disabled`, must not be `TweakLoader.dylib`.
- Putting the same dylib in both the global folder and a per-app folder loads two separate images (two paths). INFERRED: double hooks. Do not do it.
- Because of `[globalTweaks count] <= 1`, as soon as any second entry exists in the global folder (for example our per-app folder),
  ElleKit is loaded into every guest that has TweakLoader injected, even guests with no folder selected.

Other constructors in the same `TweakLoader.dylib` (all return early when `NSUserDefaults.lcGuestAppId` is nil):
- `UIKitGuestHooksInit` (`UIKit+GuestHooks.m:12-43`): `method_exchangeImplementations` swizzles on `UIApplication`
  (`_applicationOpenURLAction:payload:origin:`, `_connectUISceneFromFBSScene:transitionContext:`, `openURL:options:completionHandler:`, `canOpenURL:`, `setDelegate:`),
  `UIScene` (`scene:didReceiveActions:fromTransitionContext:`, `openURL:options:completionHandler:`), and with orientation lock also `FBSSceneParameters`,
  `UIViewController`, `UIWindow`. In `hook_setDelegate:` it additionally swizzles `UIWindow makeKeyAndVisible / makeKeyWindow / setHidden:` and
  `UIApplication statusBarFrame` for apps without a scene delegate (`UIKit+GuestHooks.m:638-648`).
- `+[UIApplication _wantsApplicationBehaviorAsExtension]` is overridden by a category to return `YES` (`UIKit+GuestHooks.m:650-653`).
- `NSFMGuestHooksInit` in `DocumentPicker.m:8-25`, `UNHooksInit` in `Notification.m:14-20`, one more in `BackgroundTasks.m:152`.
- None of them touch CoreBluetooth, GameController or CoreMotion (repo-wide grep for `CoreBluetooth|CBCentral|GCController|CMMotion` finds only Info.plist keys).
- Relative order of these constructors versus `TweakLoaderConstructor` is UNKNOWN (depends on link order of the 5 source files, `project.pbxproj:190-199`).

---------------------------------------------------------------------------------------------------

## 4. Exactly when our constructor runs

Facts from the code:
- TweakLoader is a load-time dependent of the guest executable (section 1.3), and it is the last `LC_LOAD_DYLIB` (`LCMachOUtils.m:68`).
- The guest executable is loaded by `dlopen_nolock(appExecPath, RTLD_LAZY|RTLD_GLOBAL|RTLD_FIRST)` on the main thread (`LCBootstrap.m:655-667`).
- Guest `main()` is called only after that `dlopen` returned and after `[appBundle loadAndReturnError:]` (`LCBootstrap.m:709-731`).
- LiveContainer's own comment for the non-injected path: "don't load any tweak since tweakloader is loaded after all initializers" (`TweakLoader.m:86`).

INFERRED from dyld's bottom-up initializer order (dependents are initialized in load-command order, then the image itself):

```
dlopen(guest executable)
  map guest image + all dependents (system frameworks, the app's embedded frameworks, TweakLoader.dylib)
  run initializers bottom-up:
     system frameworks the guest links (UIKit, Foundation, ... already initialized in the host anyway)
     the guest's embedded frameworks, in load-command order      <-- their +load / C++ static ctors run BEFORE us
     TweakLoader.dylib constructors
         TweakLoaderConstructor
             dlopen(CydiaSubstrate)                              (ElleKit initializers)
             dlopen(global tweaks...)
             dlopen(per-app tweaks...)                           <-- OUR +load methods, then OUR __attribute__((constructor))
     guest main executable: +load methods, C++ static ctors, constructors     <-- AFTER us
dlopen returns
[appBundle loadAndReturnError:]
guest main()  ->  UIApplicationMain  ->  delegate / scenes
```

State at the time our constructor runs:
- Thread: main thread.
- `NSBundle.mainBundle`, `CFBundleGetMainBundle()`, `HOME`, `CFFIXED_USER_HOME`, `NSUserDefaults.standardUserDefaults`, `NSProcessInfo.processName`
  already refer to the guest (steps 11-15 of section 1.2 come before step 18).
- `UIApplication.sharedApplication` is nil (INFERRED: `UIApplicationMain` has not been called; in LiveProcess the extension's `UIApplicationMain`
  is a fake that only runs `LiveProcessMain`, `LiveProcess/main.m:106-110`).
- No guest code from the MAIN binary has run. Code from the guest's embedded frameworks may already have run its initializers
  (relevant for engines shipped as a framework, e.g. a `UnityFramework.framework`-style layout). INFERRED: static initializers
  rarely touch `GCController`/`CMMotionManager`, so installing our swizzles in the constructor is still early enough for normal use.
- Blocks queued on the main queue (`dispatch_async(dispatch_get_main_queue(), ...)`) do not run until the guest's `UIApplicationMain` starts
  the run loop. TweakLoader relies on exactly this for its error alert (`TweakLoader.m:143-148`).
- The dyld lock: `dlopen_nolock` patches libdyld's `LibSystemHelpers` vtable so that, for the calling thread and the first lock it sees,
  `os_unfair_recursive_lock_lock_with_options` / `unlock` (and `trylock` on iOS >= 26.5) are skipped for the whole duration of the guest `dlopen`
  (`Dyld.m:406-432, 459-565`; pragma "Fix black screen"). The nested `dlopen` calls made by TweakLoader run under the same patched vtable.
  INFERRED consequence: while our constructor runs, the main thread is inside dyld WITHOUT holding dyld's lock, so another thread that enters
  dyld at the same time (`dlopen`, `dlsym`, lazy framework loads) is not serialized against it. See rules in section 11.

Not-injected mode (`dontInjectTweakLoader`): TweakLoader is `dlopen`ed after the guest image (`LCBootstrap.m:683-690`) and returns before loading
any tweak (`TweakLoader.m:85-89`). Our dylib is never loaded.

Guest app extensions (helper processes): patched with `doInject = false` (`LCAppInfo.m:439`); `LCRunGuestExtension` never loads TweakLoader
(`LCBootstrap.m:251-330`). Our dylib is not loaded there.

"Load Tweaks to LiveContainer Itself" (`LCLoadTweaksToSelf`, developer-mode toggle, `LCSettingsView.swift:322-326`): the GLOBAL folder is also loaded
into the launcher UI process (`LCBootstrap.m:941-956`). There `NSUserDefaults.lcGuestAppId` is nil. Using a per-app folder avoids this case; if we are
ever placed in the global folder we must bail out when `lcGuestAppId` is nil (the built-in constructors do the same, e.g. `UIKit+GuestHooks.m:14`).

---------------------------------------------------------------------------------------------------

## 5. Hooking library available at runtime

`Resources/Frameworks/CydiaSubstrate.framework/` (embedded as `<LiveContainer.app>/Frameworks/CydiaSubstrate.framework`, `project.pbxproj:242-249`):

| Property | Value | How determined |
|---|---|---|
| Real identity | ElleKit: `CFBundleName = "ElleKit"`, `CFBundleIdentifier = "libellekit.dylib"`, version `1.1.3` | `Info.plist` |
| Architecture | thin `arm64` only (no arm64e) | `lipo -detailed_info` |
| Install name | `@rpath/CydiaSubstrate.framework/CydiaSubstrate` (compat 1.0.0, current 1.0.0) | `otool -l` (LC_ID_DYLIB) |
| Min OS | `LC_VERSION_MIN_IPHONEOS` version 11.0, sdk 17.0 | `otool -l` |
| Own rpath | `/usr/lib/swift` | `otool -l` |
| Dependencies | Foundation, libobjc, libSystem, CoreFoundation, libc++, Swift runtime dylibs via `@rpath` | `otool -L` |
| SHA-256 | `bca859c9413cb85ca0d3ecfca494c61d67e4acd5846660e618526a152963965b` | `shasum` |

Exported C symbols (`nm -gU`, C names without the leading underscore; 759 exports in total, the rest are Swift-mangled):

```
MSHookMessageEx   MSHookFunction   MSHookMemory   MSHookClassPair   MSHookIvar
MSFindSymbol      MSGetImageByName MSCloseImage
LHHookFunctions   LHOpenImage      LHCloseImage   LHFindSymbols     LHPatchMemory   LHExecMemory   LHStrError
LBHookMessage
EKHookFunction    EKJITLessHook    EKPrecisionHook  EKHookMemoryRaw  EKEnableThreadSafety  EKAddHookToRegistry  EKLaunchExceptionHandler
```

- Loaded by full path with `RTLD_LAZY | RTLD_GLOBAL` before any tweak (`TweakLoader.m:102-115`), only when at least one tweak may load (`:97-100`).
- A tweak may resolve these lazily with `dlsym(RTLD_DEFAULT, "MSHookMessageEx")`. LiveContainer rebinds `dlsym` to `hook_dlsym` (`Dyld.m:84-109, 372`),
  which passes `RTLD_DEFAULT` lookups through to the real `dlsym`.
- A tweak that LINKS `@rpath/CydiaSubstrate.framework/CydiaSubstrate`: LiveContainer adds rpaths `@executable_path/../../Tweaks` and `@loader_path`
  on import (section 6.3); neither points at the framework. INFERRED: such a dependency resolves only because dyld matches the already loaded
  image by install name. We avoid the question by not linking it.
- JIT-less implication. `MSHookFunction` patches code pages. INFERRED: without JIT (no `CS_DEBUGGED`) inline patching cannot work; the binary
  contains a breakpoint-based fallback (`EKJITLessHook`, strings "ellekit: hook #1 set" ... "#6 set", data symbols `hook1`..`hook6`), i.e. at most
  6 such hooks. `MSHookMessageEx` is an Objective-C runtime operation and needs no JIT.

Decision for this project: do NOT link or require CydiaSubstrate/ElleKit. Everything we hook (`GCController`, `CMMotionManager`, and their
related classes) is Objective-C, so use `class_getInstanceMethod` / `class_getClassMethod` / `class_addMethod` / `method_setImplementation`.
LiveContainer itself swizzles the same way (`utils.h:30-36`, `NSUserDefaults.m:21-25`). Do not hook C functions.

---------------------------------------------------------------------------------------------------

## 6. Required properties of our dylib

### 6.1 Mach-O

| Requirement | Reason / citation |
|---|---|
| 64-bit `arm64` slice, `CPU_SUBTYPE_ARM64_ALL` | INFERRED: the host process is arm64 (ElleKit and the project ship arm64 only). An arm64e slice is not used. |
| Prefer a THIN arm64 file | Fat files: only `FAT_CIGAM` (32-bit fat header) is parsed, `FAT_MAGIC_64` gives "Not a Mach-O file" (`LCMachOUtils.m:251-266`). `checkCodeSignature` only examines the FIRST slice whose cputype is `CPU_TYPE_ARM64` (arm64 and arm64e share that cputype), so slice order decides which signature is checked (`LCMachOUtils.m:529-532`). `LCPatchAddRPath` is applied to every arm64-cputype slice (`LCMachOUtils.m:256-260`). LiveContainer also has an arm64e subtype fix-up (`CPU_SUBTYPE_LIB64`, `LCMachOUtils.m:275-308`) aimed at app bundles. A thin file avoids all of it. |
| `MH_DYLIB`, platform iOS (device, not simulator / Catalyst) | INFERRED (loaded by `dlopen` on device). |
| Minimum OS <= the device OS; use 15.0 | LiveContainer's own targets use `IPHONEOS_DEPLOYMENT_TARGET = 15.0` (`project.pbxproj:1155, 1179, 1460`); README "iOS/iPadOS 15+" (`README.md:75`). |
| File name ends with `.dylib` | `TweakLoader.m:10-12`; signer filter `LCUtilsExtensions.swift:53-55`. |
| Install name: anything | Loaded by absolute path (`TweakLoader.m:23`). LiveContainer never rewrites `LC_ID_DYLIB` of a tweak. Suggested: `@rpath/<Name>.dylib`. |
| Header padding: at least 0x48 (72) bytes free after the load commands, plus 16 if there is no `LC_CODE_SIGNATURE` | See 6.3. Recommend `-Wl,-headerpad,0x1000`. |
| No `LC_RPATH` equal to `@loader_path` or `@executable_path/../../Tweaks` at build time | See 6.3 (duplicate rpath). |
| No dependency on non-system dylibs | INFERRED: every non-platform image must pass library validation in JIT-less mode; only files directly in the tweak folder get signed (section 7). |
| Hidden symbol visibility (`-fvisibility=hidden`), prefixed ObjC class names | We are loaded `RTLD_GLOBAL` into a foreign app (`TweakLoader.m:23`). INFERRED: avoid symbol / class name clashes with the guest. |

### 6.2 System frameworks we link

`CoreBluetooth`, `GameController`, `CoreMotion`, `Foundation`, `UIKit` are platform binaries from the dyld shared cache.
Nothing in LiveContainer hooks, blocks or rewrites them (grep result in section 3). INFERRED: linking them normally (`-framework ...`) is fine and
they are exempt from the team-ID requirement because they are platform code. Their initializers run when our dylib is `dlopen`ed, before our constructor.

### 6.3 What LiveContainer modifies inside our file

(a) On import through the Tweaks tab (`LCTweaksView.swift:366-391`): the picked file is copied by the document picker (`asCopy: true`,
`ViewExtensions.swift:101`), moved into the current tweak folder (`LCTweaksView.swift:376-377`), then

```swift
LCParseMachO((toPath.path as NSString).utf8String, false) { path, header, _, _, _ in
    LCPatchAddRPath(path, header);                          // LCTweaksView.swift:378-380
}
```
```c
void LCPatchAddRPath(const char *path, struct mach_header_64 *header) {      // LCMachOUtils.m:107-110
    insertRPathCommand("@executable_path/../../Tweaks", header);
    insertRPathCommand("@loader_path", header);
}
static void insertRPathCommand(const char *path, struct mach_header_64 *header) {   // LCMachOUtils.m:97-105
    struct rpath_command *rpath = (struct rpath_command *)(sizeof(struct mach_header_64) + (void *)header+header->sizeofcmds);
    rpath->cmd = LC_RPATH;
    rpath->cmdsize = sizeof(struct rpath_command) + rnd32((uint32_t)strlen(path) + 1, 8);
    rpath->path.offset = sizeof(struct rpath_command);
    strncpy((void *)rpath + rpath->path.offset, path, strlen(path));
    header->ncmds++;
    header->sizeofcmds += rpath->cmdsize;
}
```
  - Computed sizes: `@executable_path/../../Tweaks` is 29 chars -> cmdsize 12 + 32 = 44 (0x2C); `@loader_path` is 12 chars -> cmdsize 12 + 16 = 28 (0x1C).
    Total 72 bytes (0x48), `ncmds += 2`. Note both sizes are multiples of 4 but not of 8.
  - There is NO check that 72 bytes are free between the end of the load commands and the first section. With too little padding the first
    bytes of `__TEXT` content are overwritten. The return value of `LCParseMachO` is ignored. Hence the `-headerpad` requirement.
  - The patch is applied on every import. INFERRED: re-importing a file that was already imported once (or that already has a `@loader_path` rpath)
    creates duplicate `LC_RPATH` commands, which recent dyld versions reject for binaries built with new SDKs. Always import a fresh build output.
  - This step does NOT happen when the file is dropped into the folder with the Files app. We do not need the rpaths, so both routes work.
  - `@executable_path/../../Tweaks` = the global Tweaks folder (the guest executable is in `<root>/Applications/<X>.app/`).

(b) Before signing (`LCUtilsExtensions.swift:68-70`): `LCPatchAppBundleFixupARM64eSlice(fileURL)`. For a plain `.dylib` path the enumerator finds
nothing, so nothing changes (INFERRED from `LCMachOUtils.m:310-326`: it enumerates the URL as a directory).

(c) Signing (`CodeSigner.m:161-219`): `fixMachO` makes `LC_CODE_SIGNATURE` extend to the end of the slice if it does not already
(`:161-185`); then the file is copied into a sibling temp directory `.lc-sign-<UUID>/`, signed there, and `rename()`d over the original, so the
file gets a NEW inode (`:142-159`). The signature blob replaces whatever signature we shipped.

(d) At load time in LiveProcess + JIT-less + private app only: `jitless_hook_mmap` may temporarily `rename()` our file to
`$LP_HOME_PATH/Documents/.fd<fd>.dylib`, `mmap` it, and rename it back (`Dyld.m:617-632`). This is armed by a hardware breakpoint on dyld's `mmap`
for the calling thread during the guest `dlopen` (`Dyld.m:574-615`), which INFERRED also covers TweakLoader's nested `dlopen` of our file because
it happens on the same thread before the outer call returns.

Do not embed any self-checksum of the file; it is rewritten on the device.

### 6.4 Suggested build line (PROPOSAL, not from LiveContainer sources)

```
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun --sdk iphoneos clang \
  -arch arm64 -miphoneos-version-min=15.0 -dynamiclib -fobjc-arc -fvisibility=hidden \
  -Wl,-headerpad,0x1000 -install_name @rpath/<Name>.dylib \
  -framework Foundation -framework UIKit -framework CoreBluetooth -framework GameController -framework CoreMotion \
  -o <Name>.dylib <sources>
```
The linker's default ad-hoc ("linker-signed") signature is acceptable input; LiveContainer replaces it.
UNKNOWN: whether a completely unsigned dylib (no `LC_CODE_SIGNATURE`) is signed correctly by `SecCodeSignerAddSignatureWithErrors`; ship ad-hoc signed to stay on the known path.

---------------------------------------------------------------------------------------------------

## 7. Code signing, JIT and JIT-less mode

### 7.1 Modes

- "JIT-less" = a signing certificate is stored: `LCSharedUtils.certificatePassword` != nil, read from key `LCCertificatePassword` in the app-group
  defaults (`LCSharedUtils.m:121-124`). Certificate data key `LCCertificateData` (`LCUtils.m:26-32`).
- `checkJITEnabled()` = jailbreak marker or `csops` flag `CS_DEBUGGED 0x10000000` (`LCBootstrap.m:85-102`, `utils.h:11`).
- With JIT and iOS < 26: `init_bypassDyldLibValidation()` hooks dyld's `fcntl`/`mmap` so unsigned binaries load (`dyld_bypass_validation.m:58-93, 106-130`).
  It returns immediately on new OS versions: `if (@available(iOS 19.0, *)) return;` (`dyld_bypass_validation.m:111`, comment: "supporting this on 26 requires other apps to use universal JIT script").
- No certificate and iOS >= 26: launch is refused with
  `"JITLess mode is required since iOS 26. Please set it up in settings. \nPlease go to LiveContainer settings -> tap \"Import Certificate from SideStore\" / \"Import Certificate\""` (`LCBootstrap.m:337-342`).
- README: "(Below iOS 26) When JIT is available, codesign is entirely bypassed ... Otherwise, your app will be signed with the same certificate used by LiveContainer." (`README.md:18`).

Conclusion for a current iPad: JIT-less, every non-platform Mach-O (guest app, TweakLoader, ElleKit, our dylib) must be validly signed by LiveContainer's team.

### 7.2 Certificate import

- Settings -> JIT-Less: "Import Certificate From SideStore/AltStore" (`lc.settings.importCertificateFromStore %@`) or "Import Certificate" (.p12 + password)
  (`LCSettingsView.swift:87-107, 552-584`).
- A manually imported certificate is accepted only if its team equals LiveContainer's own team:
  `certTeamId == LCSharedUtils.teamIdentifier()` (`LCSettingsView.swift:571-572`); otherwise "Failed to validate certificate...".
- "Test JIT-Less Mode" signs and loads `Frameworks/TestJITLess.dylib` (`LCUtils.m:213-246`, `TestJITLess/TestJITLess.m:3-7`).

### 7.3 How tweaks get signed

`LCUtils.signTweaks(tweakFolderUrl:force:progressHandler:)` (`LCUtilsExtensions.swift:13-89`):
1. Returns immediately when there is no certificate (`:14-16`).
2. Enumerates ONLY the top level of the given folder (`:32`).
3. Skips symlinks and other non-regular, non-directory entries (`:38-42`), so the `TweakLoader.dylib` symlink is skipped.
4. Directories: only `*.framework` (signs the bundle executable) (`:45-52`). Other sub-directories are skipped, NOT recursed.
5. Regular files: only names ending in `.dylib` (a trailing `.disabled` is ignored for the test) (`:43-44, 53-55`).
6. Unless `force`, files for which `checkCodeSignature` succeeds are skipped (`:57-59`).
7. Signs the rest with `SecuritySigner.signWithFileURLs` (`LCUtils.m:115-117`).

`checkCodeSignature(path)` (`LCMachOUtils.m:525-566`): on the first arm64 slice, finds `LC_CODE_SIGNATURE`, then
`fcntl(fd, F_ADDFILESIGS_RETURN, &siginfo)` and `fcntl(fd, F_CHECK_LV, &checkInfo)`; true only if both succeed. This is the kernel's own
library-validation check against the running LiveContainer, so it fails for ad-hoc, foreign-team, expired or revoked signatures.

Signing parameters (`CodeSigner.m:187-219`):
```objc
NSDictionary *parameters = @{
    (__bridge id)kSecCodeSignerIdentity: CFBridgingRelease(identity),            // identity from the imported PKCS#12
    (__bridge id)kSecCodeSignerIdentifier: NSBundle.mainBundle.bundleIdentifier  // LiveContainer's bundle id (signing runs in the launcher UI)
};
```
No entitlements are embedded for tweaks. If signing fails with `errSecInternalComponent` the Apple WWDR G3 intermediate is installed and it retries (`CodeSigner.m:129-135`).

When signing happens:
- At every launch from the UI: `runApp` -> `signApp(force: false)` (`LCAppModel.swift:335`, `417-472`):
  ```swift
  guard let tweakFolder = appInfo.tweakFolder else { return }                    // :450-452
  ... signTweaks(tweakFolderUrl: <tweakPath or lcGroupTweakPath>/<tweakFolder>)  // :454-464
  ... signTweaks(tweakFolderUrl: LCPath.tweakPath)                               // :466-471  global folder (private Documents one)
  ```
  SURPRISE: when the app has NO tweak folder selected, the function returns at `:450-452` and the global folder is not signed at launch either.
- Manually: the signature toolbar button in the Tweaks tab signs the currently shown folder with `force: true`
  (`LCTweaksView.swift:144-152, 330-345`). The button exists only when a certificate is stored.
- App settings "Force Sign" (`lc.appSettings.forceSign`) runs `signApp(force: true)` (`LCAppModel.swift:403-415`).
- Import comment: "we will sign later before app launch" (`LCTweaksView.swift:369`).

What the user must do for an external unsigned or ad-hoc dylib: nothing beyond placing it in the selected per-app folder (top level) and launching
the app from LiveContainer's UI with a valid certificate imported. If loading fails the "Failed to load tweaks" alert shows the `dlerror()` text (section 3).

INFERRED: when the store (SideStore/AltStore) renews its certificate, the old signature stops validating; the next UI launch re-signs automatically
(step 6 above) provided the certificate was refreshed in LiveContainer settings ("Refresh Certificate from %@").
INFERRED: launching a guest by a path that skips the launcher UI (URL scheme / home-screen shortcut straight into `LiveContainerMain`) does not run `signApp`;
after replacing the dylib, launch once from the LiveContainer app list.

---------------------------------------------------------------------------------------------------

## 8. Host Info.plist keys and entitlements

### 8.1 `LiveContainer/Info.plist` (main app)

| Key | Value | Line |
|---|---|---|
| `NSBluetoothAlwaysUsageDescription` | "The guest app is requesting for this permission." | 96-97 |
| `NSBluetoothPeripheralUsageDescription` | same string | 98-99 |
| `NSMotionUsageDescription` | same string | 190-191 |
| `UIBackgroundModes` | `audio`, `bluetooth-central`, `external-accessory`, `fetch`, `location`, `nearby-interaction`, `remote-notification`, `voip`, `processing` | 217-228 |
| `GCSupportedGameControllers` | `DirectionalGamepad`, `ExtendedGamepad`, `MicroGamepad` | 55-69 |
| `GCSupportsControllerUserInteraction` | true | 70-71 |
| `UIFileSharingEnabled` | true | 238-239 |
| `LSSupportsOpeningDocumentsInPlace` | true | 81-82 |
| `UISupportsDocumentBrowser` | true | 330-331 |
| `UIApplicationSceneManifest/UIApplicationSupportsMultipleScenes` | true | 212-216 |
| `CFBundleURLSchemes` | `livecontainer` | 42-52 |
| `UIDeviceFamily` | 1, 2 | 233-237 |
| `CFBundleDisplayName` | LiveContainer | 9-10 |

Not present: `bluetooth-peripheral` background mode, `NSBluetoothWhileInUseUsageDescription` (not a required key).
Bundle id: `com.kdt.livecontainer` plus `.<TEAMID>` in Debug builds (`xcconfigs/Global.xcconfig:11-16`). INFERRED: sideload stores usually re-identify it per team.

### 8.2 `LiveProcess.appex` (multitask extension)

- Static file `LiveProcess/Info.plist`: `GCSupportedGameControllers` (20-34), `UIBackgroundModes` incl. `bluetooth-central` (122-132, no `processing`),
  `NSExtensionPointIdentifier = com.apple.ar.viewer`, `NSExtensionPrincipalClass = LiveProcessHandler` (95-110),
  `XPCService { ServiceType = Application, _MultipleInstances = true, _ProcessType = App }` (133-141), `UIApplicationSupportsMultipleScenes = false` (117-121).
- The usage strings are NOT in that file; they are merged at build time (`GENERATE_INFOPLIST_FILE = YES`) from `INFOPLIST_KEY_*` settings:
  `INFOPLIST_KEY_NSBluetoothAlwaysUsageDescription` (`project.pbxproj:1624` Debug, `1692` Release), `INFOPLIST_KEY_NSBluetoothPeripheralUsageDescription` (1625 / 1693),
  `INFOPLIST_KEY_NSMotionUsageDescription` (1643 / 1711), `INFOPLIST_KEY_GCSupportsControllerUserInteraction = YES` (1620 / 1688), `INFOPLIST_KEY_GCSupportsGameMode = YES` (1621 / 1689).
- Bundle id `<LiveContainer bundle id>.LiveProcess` (`xcconfigs/LiveProcess.xcconfig:10`).

### 8.3 Entitlements

`entitlements.xml` (main app): `application-identifier`, `com.apple.developer.healthkit` (+ `.access` = `health-records`, `.background-delivery`),
`com.apple.developer.kernel.increased-memory-limit`, `com.apple.developer.team-identifier`, `com.apple.security.application-groups`
(`$(APP_GROUP_SIDESTORE)`, `$(APP_GROUP_ALTSTORE)`), `get-task-allow = true`, `keychain-access-groups` (`com.kdt.livecontainer.shared` + 128 numbered groups) (`entitlements.xml:5-28`).
`LiveProcess/LiveProcess.entitlements`: the same set minus `application-identifier` / `team-identifier` (`:5-24`).
No Bluetooth- or game-controller-specific entitlement exists (INFERRED: none is needed on iOS).
README: "Entitlements from the guest app are not applied to the host app" and "App Permissions are globally applied" (`README.md:183-184`).

---------------------------------------------------------------------------------------------------

## 9. What code inside a guest sees

### 9.1 Identity

| API | Value in the guest | Citation |
|---|---|---|
| `NSBundle.mainBundle` / `CFBundleGetMainBundle()` | the guest `.app` bundle: `<root>/Applications/<bundleid>.app` | `LCBootstrap.m:403, 570-574, 149-175, 109-147` |
| `NSBundle.mainBundle.bundleIdentifier` | guest's `CFBundleIdentifier`. Exception: with "Use LiveContainer's Bundle ID" (`doUseLCBundleId`) the guest Info.plist on disk is rewritten to LiveContainer's id | `LCBootstrap.m:383-401` |
| `NSBundle.mainBundle.infoDictionary` | the GUEST's Info.plist. It normally has no `NSBluetoothAlwaysUsageDescription` and no `UIBackgroundModes/bluetooth-central` | INFERRED |
| `+[NSUserDefaults lcGuestAppId]` | guest bundle id (original id when `doUseLCBundleId`) | `LCBootstrap.m:464-469` |
| `+[NSUserDefaults lcMainBundle]` | the real LiveContainer bundle (the `.appex` bundle in LiveProcess) | `LCBootstrap.m:750`, `TweakLoader.m:104-108` |
| `NSProcessInfo.processName`, `argv[0]`, `_NSGetExecutablePath` | guest executable name / path | `LCBootstrap.m:455-461, 581-585, 730` |
| Identity seen by the OS (TCC, bluetoothd, gamecontrollerd, SpringBoard) | LiveContainer (or its LiveProcess extension) | INFERRED (code signature of the real process) |

Category methods available at runtime on `NSUserDefaults` (declared in `utils.h:38-52`, implemented `LCBootstrap.m:37-83`); call them through
`respondsToSelector:` / `NSClassFromString` style dynamic dispatch so the dylib also loads outside LiveContainer:

```objc
+ (instancetype)lcUserDefaults;   + (instancetype)lcSharedDefaults;   + (NSString *)lcAppGroupPath;   + (NSString *)lcAppUrlScheme;
+ (NSBundle *)lcMainBundle;       + (NSDictionary *)guestAppInfo;     + (NSDictionary *)guestContainerInfo;
+ (bool)isLiveProcess;            + (bool)isSharedApp;                + (NSString*)lcGuestAppId;      + (bool)isSideStore;
+ (bool)sideStoreExist;           + (NSString*)lcLaunchURL;
```
Note the return type of the predicates is C `bool`.

### 9.2 Paths

| Thing | Value | Citation |
|---|---|---|
| `getenv("LC_HOME_PATH")` | LiveContainer's real sandbox home (in LiveProcess: the HOST app's home, passed as `lcHomePath`) | `LCBootstrap.m:757`; `LiveProcess/main.m:62-64`; `AppSceneViewController.m:65` |
| `getenv("LP_HOME_PATH")` | LiveProcess only: the extension's own sandbox home | `LiveProcess/main.m:62` |
| `getenv("LC_GLOBAL_TWEAKS_FOLDER")` | NULL (unset by TweakLoader before tweaks load) | `TweakLoader.m:83` |
| `NSHomeDirectory()`, `getenv("HOME")`, `getenv("CFFIXED_USER_HOME")` | guest container, private app: `$LC_HOME_PATH/Documents/Data/Application/<dataUUID>`; shared app: `<AppGroup>/LiveContainer/Data/Application/<dataUUID>`; or an external bookmarked folder | `LCBootstrap.m:501-515, 553-554` |
| Documents directory (`NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, ...)`) | `<guest home>/Documents` (created by LiveContainer) | `LCBootstrap.m:559-563` (path resolution INFERRED from `CFFIXED_USER_HOME`) |
| `NSTemporaryDirectory()` / `TMPDIR` | LiveContainer's own tmp (unchanged); `<guest home>/tmp` is a symlink to it | `LCBootstrap.m:518-520, 555-556` |
| `NSUserDefaults.standardUserDefaults` | a new instance whose identifier is the guest bundle id, stored under `<guest home>/Library/Preferences/` | `NSUserDefaults.m:30-101, 119-128` |
| `NSUserDefaults.lcUserDefaults` | LiveContainer's own standard defaults | `LCBootstrap.m:751` |
| Path of our own image (`dladdr`) | the path passed to `dlopen`: `<Tweaks root>/<folder>/<Name>.dylib` | `TweakLoader.m:23, 139-140` (INFERRED for `dladdr`) |
| `dataUUID` | `selectedContainer` or `LCDataUUID` from `LCAppInfo.plist`; an app can have several containers (`LCContainers`) | `LCBootstrap.m:409-417, 473-499` |

README: "Guest app containers are not sandboxed. This means one guest app can access other guest apps' data." (`README.md:185`).

### 9.3 Where to write the log and config (recommendation, INFERRED from the facts above)

LiveContainer's Documents folder is exposed in the Files app (`UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace`, section 8.1):
"On My iPad > LiveContainer".

1. Primary: next to our dylib, i.e. `dirname(dladdr(our function).dli_fname)`.
   Files app path: `On My iPad > LiveContainer > Tweaks > <FolderName>/`.
   - Non-dylib files there are ignored by the loader (`TweakLoader.m:10-12`) and by the signer (`LCUtilsExtensions.swift:53-55`). They do show up as rows in the Tweaks tab.
   - Same sandbox as LiveContainer in normal mode. In multitask mode with a private app the extension receives a security-scoped bookmark for
     `Documents/Tweaks` (`AppSceneViewController.m:84, 90`). UNKNOWN whether that grant is read-write in practice; fall back to (2) if `open` fails.
   - No UUID in the path, so it is easy for the user to find and to drop a config file into.
2. Fallback: `<NSHomeDirectory()>/Documents/<our subfolder>/`.
   Files app path for a private app: `On My iPad > LiveContainer > Data > Application > <dataUUID> > Documents`.
   Always writable (it is the guest's own container; the multitask extension gets a bookmark for it, `AppSceneViewController.m:83, 86-89`).
   It is per data container, so a config stored there is per container.
3. Shared apps keep bundle, data and tweaks in the App Group container (`Shared.swift:24-39`). UNKNOWN whether the user can reach that through the
   Files app. Recommend keeping the game a private (non-shared) app.

Do not hold `flock`/SQLite locks on files: LiveContainer has a dedicated workaround for the `0xdead10cc` suspend-kill caused by locked files in
shared containers (`Dead10ccFix.m:35-58`). Plain append-and-close (or an unlocked fd) is fine.
Uncaught NSExceptions: LiveContainer installs its own handler that stores `reason` + call stack in its defaults key `error` (`LCBootstrap.m:739-747, 884`)
and makes `NSSetUncaughtExceptionHandler` a no-op for guest images (`LCBootstrap.m:607`). UNKNOWN whether that rebinding also applies to images loaded later (our dylib).

---------------------------------------------------------------------------------------------------

## 10. Multitask, LiveProcess, multiple LiveContainers, and who owns Bluetooth

### 10.1 Normal ("Run") mode

- One process: the LiveContainer app process, relaunched as the guest (section 1.1). `NSUserDefaults.isLiveProcess == false`.
- A `CBCentralManager` created by our dylib lives in that process. INFERRED: the Bluetooth permission prompt is attributed to "LiveContainer",
  uses the host usage string, and the grant is shared by every guest ("App Permissions are globally applied", `README.md:184`).
- INFERRED: backgrounding keeps BLE alive to the extent `bluetooth-central` (host Info.plist) allows.
- INFERRED hazard: do NOT pass `CBCentralManagerOptionRestoreIdentifierKey`. CoreBluetooth validates state restoration against the app's background
  modes, and in-process `NSBundle.mainBundle.infoDictionary` is the GUEST's plist. Create the manager with no restore identifier.

### 10.2 Multitask mode (iOS/iPadOS 16+, `README.md:76, 92-99`)

- Chosen when the app's `MultitaskSpecified` is Yes (2), or Default (0) with the global default `LCLaunchInMultitaskMode` on
  (`LCAppModel.swift:157-166`; enum `LCAppInfo.h:11-15`), or via the banner's "Multitask" action. Never used when compatibility ("classic") mode is on (`LCAppModel.swift:247-248`).
- The guest runs in a SEPARATE process: an instance of `LiveProcess.appex` started with `NSExtension` (`LCUtils.m:42-90`, `AppSceneViewController.m:49-116`).
  The request carries `hostUrlScheme`, `selected`, `selectedContainer`, `bookmarks`, `lcHomePath` (`AppSceneViewController.m:58-66`).
  One process per running guest (`_MultipleInstances`).
- In the extension: `NSExtensionMain` -> fake `UIApplicationMain` -> `LiveProcessMain` -> `LiveContainerMain` -> `invokeAppMain`
  (`LiveProcess/main.m:41-153`). `isLiveProcess = true`, `lcAppUrlScheme = "liveprocess"` (`LCBootstrap.m:756`).
- Tweaks load the same way; ElleKit is taken from the parent app's `Frameworks` (`TweakLoader.m:104-111`).
- Sandbox: for a private app the extension only gets bookmarks for the app bundle, its data container and `Documents/Tweaks`
  (`AppSceneViewController.m:79-91`), unless the developer toggle "Allow Private Data access from LiveProcess" (`LCSharePrivateDataWithLiveProcess`) shares all of Documents (`:75-77`).
- `hookDlopen = !isSideStore && !isSharedBundle && certificatePassword && isLiveProcess` (`LCBootstrap.m:609`) enables the mmap workaround of 6.3(d).
- The BLE connection is owned by the extension process and dies with it. Closing the multitask window sends `SIGTERM` then `SIGKILL` after 3 s (`AppSceneViewController.m:241-248`).
- Lifecycle notifications differ: LiveContainer listens to `NSExtensionHostDidEnterBackgroundNotification` in LiveProcess instead of
  `UIApplicationDidEnterBackgroundNotification` (`Dead10ccFix.m:37-43`). INFERRED: if we need foreground/background events, observe both families.
- UNKNOWN: whether CoreBluetooth scanning/connecting works inside this app-extension process and to which bundle TCC attributes the prompt.
  The extension does carry the usage strings and `bluetooth-central` (section 8.2), which suggests it is intended to work. Bring-up should use normal mode first.
- UI string: "Multitask Mode allows you to open multiple apps at the same time. Convert your apps to Shared Apps to use them in this mode." (`lc.settings.multitaskDesc`),
  although the code path above explicitly supports private apps.

### 10.3 Multiple data containers

An app can own several containers (`LCContainers`, `LCDataUUID`; `LCBootstrap.m:409-417, 473-499`). Each is a different guest HOME, so anything we store
under `NSHomeDirectory()` is per container, while files next to the dylib are shared by all containers of all apps using that tweak folder.
A container in use is tracked in `<AppGroup>/LiveContainer/containerLock.plist` (`LCSharedUtils.m:213-294`).

### 10.4 Multiple LiveContainers (LiveContainer2 / 3)

- A second copy is generated with bundle id `com.kdt.<newBundleName>`, URL scheme `<newbundlename lowercase>`, and WITHOUT `PlugIns`
  (so no LiveProcess) (`LCUtils.m:248-403`, esp. `:271-274, 375`). Known schemes: `livecontainer`, `livecontainer2`, `livecontainer3` (`LCSharedUtils.m:400-403`).
- INFERRED: it is a different app to the OS, so it has its own Bluetooth permission prompt and its own private Documents (its own `Tweaks`).
- Only shared apps are visible to both; their tweaks come from `<AppGroup>/LiveContainer/Tweaks` (`LCBootstrap.m:426-432`).
  NOTE: at launch the per-app folder in the app-group is signed, but the "global" pass signs the PRIVATE `LCPath.tweakPath` (`LCAppModel.swift:454-471`),
  so top-level global tweaks in the app-group Tweaks folder are not auto-signed.

---------------------------------------------------------------------------------------------------

## 11. Things that can break a constructor using dispatch queues / CoreBluetooth early, and the rules that follow

Observed facts:
- F1. Constructor runs on the main thread inside nested `dlopen` calls; the main thread's dyld lock is bypassed (section 4).
- F2. Main queue / run loop is not serviced until the guest reaches `UIApplicationMain` (section 4).
- F3. `UIApplication.sharedApplication` is nil; no scenes, no key window.
- F4. `dlopen` uses `RTLD_LAZY | RTLD_GLOBAL` (`TweakLoader.m:23`).
- F5. In LiveProcess + JIT-less + private app, a hardware breakpoint on dyld's `mmap` and a swapped breakpoint exception port are active on the
  main thread for the whole guest `dlopen`, i.e. also while our constructor runs (`Dyld.m:574-615`).
- F6. TweakLoader swizzles `UIApplication` / `UIScene` / `UIWindow` methods with `method_exchangeImplementations` (section 3). It does not touch our target classes.
- F7. `dlsym` is rebound to `hook_dlsym` (`Dyld.m:84-109, 372`); with "Hide LiveContainer from dyld API" the `_dyld_image_*` functions are rebound too and report
  `count - 1 - tweakLoaderLoaded` images (`Dyld.m:111-125, 373-379`).
- F8. In-process main bundle is the guest's (section 9.1).

Rules for our dylib (INFERRED design rules derived from F1-F8):
1. Constructor does only cheap, synchronous, main-thread work: read config, open the log, install ObjC swizzles, register notification observers.
2. Never block the constructor waiting on another thread or on the main queue (`dispatch_sync`, semaphores, run-loop spinning). Because of F2 a wait on
   the main queue never completes; because of F1 concurrent dyld activity from a worker thread is unsafe.
3. Do not create `CBCentralManager` in the constructor. Defer it with `dispatch_async(dispatch_get_main_queue(), ...)` (runs once the guest's run loop
   starts) or on `UIApplicationDidFinishLaunchingNotification`. Give the manager its own serial queue (not the main queue) for delegate callbacks,
   and marshal state to the fake `GCController` with locks or main-queue hops as the design requires.
4. Creating a private serial `dispatch_queue_t` in the constructor is fine; do not start work on it that the constructor then waits for.
5. Do not use UIKit UI in the constructor (F3). The first UI moment is after `UIApplicationDidFinishLaunchingNotification` / `UISceneDidActivateNotification`.
6. Do not use `CBCentralManagerOptionRestoreIdentifierKey` (F8, section 10.1).
7. Do not depend on `_dyld_image_count()` / `_dyld_get_image_name()` to find ourselves (F7); use `dladdr` on one of our own functions.
8. Swizzle defensively: add the method to the exact class first (`class_addMethod`) and only then replace, so inherited implementations of
   superclasses are not exchanged; other tweaks and LiveContainer may swizzle too (F6).
9. Guard everything so the dylib is inert when `+[NSUserDefaults lcGuestAppId]` is missing or nil (section 4, "Load Tweaks to LiveContainer Itself").
10. Do not set debug registers or thread exception ports ourselves (F5).

---------------------------------------------------------------------------------------------------

## 12. Surprises and contradictions with the assignment's assumptions

1. "ZSign / LCUtils": this revision contains no ZSign. Signing is `SecuritySigner` in `LiveContainerSwiftUI/codesign/CodeSigner.m`
   using Security.framework private API (`SecCodeSignerCreate`, `SecCodeSignerAddSignatureWithErrors`); `README.md:140-141` says the same.
   `.github/build_github.sh:70` still has a stale `rm -r .zsign_cache`.
2. "CydiaSubstrate? ElleKit?": the file is named `CydiaSubstrate.framework/CydiaSubstrate` but it is ElleKit 1.1.3 (section 5).
3. "load commands that TweakLoader rewrites": TweakLoader rewrites nothing. The launcher UI adds two `LC_RPATH` commands on import, unchecked (section 6.3).
4. `LiveProcess/Info.plist` on disk lacks the Bluetooth / Motion usage strings; they come from `INFOPLIST_KEY_*` build settings (section 8.2). Easy to misread as missing.
5. Signing scans only the top level of a tweak folder, while loading the per-app folder is recursive (sections 3 and 7.3). A dylib in a nested folder
   would be loaded but never signed, and fails in JIT-less mode.
6. Global tweaks are not auto-signed at launch for an app that has no tweak folder selected (`LCAppModel.swift:450-452`).
7. "Don't Inject TweakLoader" disables all tweaks, and LiveContainer can force it on silently for binaries without header space (sections 1.3, 4).
8. JIT does not help on iOS >= 26: the library-validation bypass is compiled out by an availability check (section 7.1).
9. During the guest `dlopen` LiveContainer deliberately disables dyld's lock for the main thread (section 4).
10. There is no in-repo documentation of the tweak workflow; the README only links to the external site.
11. `+[UIApplication _wantsApplicationBehaviorAsExtension]` returns `YES` while its comment says it makes the check return NO (`UIKit+GuestHooks.m:650-653`).

---------------------------------------------------------------------------------------------------

## 13. UNKNOWN list

- U1. Content of the official "Installing external tweaks" guide (external website, not fetched).
- U2. `litehook` semantics (`LITEHOOK_REBIND_GLOBAL`): whether rebinding applies to images loaded later, such as our dylib (submodule not checked out).
- U3. Whether CoreBluetooth works inside the `LiveProcess.appex` extension process, and how TCC attributes it.
- U4. Whether the extension's bookmark for `Documents/Tweaks` allows writing (log next to the dylib in multitask mode).
- U5. Whether the App Group container used for shared apps is reachable from the Files app.
- U6. Whether a dylib with no `LC_CODE_SIGNATURE` at all is handled by the on-device signer.
- U7. Order of the five constructors inside `TweakLoader.dylib`, and enumeration order of tweaks in a folder.
- U8. Whether GameController.framework consults the in-process (guest) `GCSupportedGameControllers` or the host's; irrelevant for a fully faked `GCController`, relevant if we ever forward to real controllers.
- U9. Actual iPadOS behaviour of duplicate `LC_RPATH` commands and of rpath cmdsize values that are not multiples of 8 (flagged as precaution in 6.3).
- U10. Device-side verification of everything marked INFERRED; nothing here was executed (no simulator runtime, no device).

---------------------------------------------------------------------------------------------------

## 14. Checklist: install this tweak for one game

Prerequisites (once):
1. LiveContainer is installed through SideStore/AltStore. For multitask mode it must have been installed with "Keep App Extensions" (`README.md:97-99`).
2. LiveContainer > Settings > JIT-Less: tap "Import Certificate From SideStore" (or AltStore), or "Import Certificate" with the .p12 that signed LiveContainer.
   Optionally run "Test JIT-Less Mode" and expect "JIT-Less Mode Test Passed". On iPadOS 26+ this step is mandatory.
3. The game's decrypted IPA is installed in LiveContainer (Apps tab, "+"). Keep it a private app (do not "Convert to Shared App").

Install the tweak:
4. Copy `<Name>.dylib` (thin arm64, fresh build output, never a copy that was imported before) to the iPad, e.g. into the Files app.
5. LiveContainer > Tweaks tab > "+" > "New folder" > enter a name, e.g. `SteamController`.
6. Tap the new folder to open it > "+" > "Import Tweak" > pick `<Name>.dylib`. It must sit directly in this folder, not in a sub-folder.
   (Alternative: Files app > On My iPad > LiveContainer > Tweaks > SteamController, and drop the file there.)
7. Apps tab > long-press the game > Settings > "Tweak Folder" > choose `SteamController`.
8. In the same settings screen verify "Don't Inject TweakLoader" is OFF. If it is on and greyed out, this game's executable has no room for the
   loader command and tweaks cannot be used with it.
9. First bring-up: launch with plain "Run" (not "Multitask"), with "Launch in Multitask Mode by Default" off.
10. Launch the game from the LiveContainer app list. LiveContainer signs the game and the tweak, then restarts into the game.
11. When iPadOS asks "LiveContainer would like to use Bluetooth", allow it. If it was denied earlier: iPadOS Settings > LiveContainer > Bluetooth.
12. Put the controller in BLE pairing/advertising mode as described in the protocol spec; the tweak connects on its own.

Check and troubleshoot:
13. An alert "Failed to load tweaks" means `dlopen` failed; tap "Copy" and read the text. Signature errors: Tweaks tab > open the folder > tap the
    signature button (force re-sign), or game Settings > "Force Sign", or refresh the certificate in Settings > JIT-Less.
14. Log / config: Files app > On My iPad > LiveContainer > Tweaks > SteamController (next to the dylib), or, as fallback,
    On My iPad > LiveContainer > Data > Application > <container UUID> > Documents.
15. To disable without deleting: Tweaks tab > folder > switch the toggle off (renames the file to `<Name>.dylib.disabled`), or set "Tweak Folder" back to None.
16. To update: delete the old dylib in the folder, import the new build, launch from the app list again (it is re-signed automatically).
