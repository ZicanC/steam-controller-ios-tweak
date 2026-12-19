# 07 - GameController.framework fake controller + CoreMotion redirection: API surface, verified behaviour, hook design

Status of every statement is tagged:

| Tag | Meaning |
|---|---|
| **HEADER** | Read from the iOS 27.3 SDK header, cited `File.h:line`. |
| **VERIFIED-macOS** | Observed by running an experiment on this Mac (macOS 27.3 build 26C62, arm64, Apple clang 21.0.0, GameController.framework 14.2.3). Same framework source family as iOS (iOS 27.3 SDK `.tbd` says GameController 14.2.2) but **not** run on iOS. |
| **INFERRED** | My reasoning, not directly observed. |
| **UNKNOWN** | Could not be determined here. Must be checked on the iPad. |

Citation shorthands:

* `GCH/` = `/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS27.3.sdk/System/Library/Frameworks/GameController.framework/Headers/`
* `CMH/` = `/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS27.3.sdk/System/Library/Frameworks/CoreMotion.framework/Headers/`
* `EXP/` = `<project root>/scratch/gc-cm-api/` (all experiment sources + binaries live there; build line is in the first comment of each file: `clang -fobjc-arc -framework GameController -framework CoreMotion -framework Foundation X.m -o X`)
* `SDL-MFI` = `refs/SDL/src/joystick/apple/SDL_mfijoystick.m`

---

## 0. Executive summary

1. **The key idea works (VERIFIED-macOS).** `+[GCController controllerWithExtendedGamepad]` (public, iOS 13+, `GCH/GCController.h:310`) returns a writable snapshot controller: `isSnapshot == YES`, `extendedGamepad` non-nil with **40 elements / 44 alias keys** (incl. Home, Menu, Options, L3/R3, 4 back buttons = 4 "Paddle" aliases, 2 bumpers), `motion` non-nil. `-setValue:` / `-setValueForXAxis:yAxis:` are readable back synchronously by polling. No private constructor is needed.
2. **Trap #1 (VERIFIED-macOS): element `-setValue:` does NOT fire the profile-level handlers.** `GCExtendedGamepad.valueChangedHandler` and `GCPhysicalInputProfile.valueDidChangeHandler` stay silent when you write single elements. They **do** fire if you write into a second, private "staging" snapshot and then call the public `-[GCExtendedGamepad setStateFromExtendedGamepad:]` on the published fake. That call also fires all element-level handlers and copies every element. This staging pattern is the recommended update path (section 5).
3. **Trap #2 (VERIFIED-macOS): `GCMotion` on the snapshot accepts the setters but reports `hasRotationRate == NO`, `hasAttitude == NO`, `hasGravityAndUserAcceleration == NO`, and `motion.valueChangedHandler` does not fire on setters.** SDL only exposes controller gyro when `motion.hasRotationRate` (SDL-MFI:902). Fix: private `-_setHasRotationRate:` / `-_setHasAttitude:` exist and work, or hook the three getters for our instance; the handler fires via the staging pattern `-[GCMotion setStateFromMotion:]`.
4. **Trap #3 (VERIFIED-macOS): `controller.input` (`GCControllerLiveInput`, iOS 17+) on a snapshot is an empty object (0 buttons/axes/dpads, `device != controller`) and never changes.** Games that read only the new `GCDevicePhysicalInput` API see nothing from a snapshot. An all-private "Tier 2" construction that yields a non-snapshot controller with a populated live input was made to work on macOS (section 6); its availability on iOS is UNKNOWN.
5. **Nothing auto-publishes a snapshot (VERIFIED-macOS).** It is not in `+controllers`, never becomes `+current` (not even via private `-_becomeCurrent`), and no notification is posted. Swizzling `+controllers` and `+current` with `class_getClassMethod` + `method_setImplementation` works, and manually posted `GCControllerDidConnectNotification` reaches observers normally.
6. **CoreMotion (VERIFIED-macOS):** `CMMotionManager` exists at runtime on macOS (header says `API_UNAVAILABLE(macos)`), all 28 relevant methods were swizzled and a client saw substituted gyro / accelerometer / device-motion data in pull and push mode. **Safest way to build data objects: subclass `CMGyroData` / `CMAccelerometerData` / `CMDeviceMotion`, override every getter, and for `CMAttitude` use the real class through private `-initWithQuaternion:` (argument order `{w,x,y,z}`!) with a pure-subclass fallback.** Plain `[[CMGyroData alloc] init]` followed by any stock getter **segfaults** (nil internal object).
7. **SURPRISE - Apple already ships native support for this controller.** macOS 27.3's GameController.framework contains a class `_GCSteam2ControllerProfile` whose product category is the string `Steam Controller`, plus the C strings `Steam Controller`, `steamcontroller2`, `com.valvesoftware.steam` (VERIFIED-macOS, section 3.9). SDL's MFi driver in `refs/` already special-cases it: `IsControllerSteam()` = `vendorName hasPrefix:@"Steam Controller"` (SDL-MFI:147-153) mapped to `USB_VENDOR_VALVE` / `USB_PRODUCT_VALVE_STEAM_TRITON` (SDL-MFI:490-492; `refs/SDL/src/joystick/usb_ids.h:69,196-197` = `0x28de` / `0x1302`, BLE `0x1303`). Whether the iPad's iOS build has the same profile, over which transport, and whether it exposes gyro is UNKNOWN - but the project should test "pair the controller in iOS Settings and look at `[GCController controllers]`" before anything else, and the tweak must not create a duplicate if a native one is present (section 5.8).

---

## 1. Environment facts that constrain the design

* `xcode-select` points at CommandLineTools; experiments were built with plain `clang` against `/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk` and run natively. No simulator, nothing downloaded.
* macOS SDK lacks `GCVirtualController.h`, `GCEventInteraction.h`, `GCGameControllerActivationContext.h`, `GCGameControllerSceneDelegate.h` (diff of the two `Headers/` directories) - everything about those is HEADER-only.
* `CMMotionManager` is `API_UNAVAILABLE(macos)` in the header (`CMH/CMMotionManager.h:87`) but the class is present at runtime on macOS 27.3 (VERIFIED-macOS, `EXP/exp_e2.m`: `CMMotionManager class at runtime on macOS: 0x2060c81f8`). On this Mac every sensor is unavailable, which makes it a clean test bed for substitution.
* All hooks in this spec use only `<objc/runtime.h>`: `class_getClassMethod` / `class_getInstanceMethod` + `method_setImplementation` (returns the previous IMP). No fishhook / substrate needed. Plain C functions as IMPs.

---

## 2. GameController public API a game can use (iOS 27.3 SDK), and what the fake gives

### 2.1 Discovery

| API | Citation | Notes for the fake |
|---|---|---|
| `+ (NSArray<GCController *> *)controllers` | `GCH/GCController.h:130` | Must be hooked: snapshot is never listed (VERIFIED-macOS `EXP/exp_d.m`). Type encoding `@16@0:8`. |
| `@property (class, atomic, strong, readonly, nullable) GCController *current` (iOS 14) | `GCH/GCController.h:142` | Must be hooked (`+current`, `@16@0:8`). Private `-_becomeCurrent` on a snapshot has no effect (VERIFIED-macOS). KVC `[GCController valueForKey:@"current"]` goes through the hooked method (VERIFIED-macOS). |
| `GCControllerDidConnectNotification`, `GCControllerDidDisconnectNotification` (iOS 7) | `GCH/GCController.h:50-51` | String values equal the symbol names (VERIFIED-macOS: `"GCControllerDidConnectNotification"`, `"GCControllerDidDisconnectNotification"`). `note.object` = the controller (`GCH/GCController.h:37`). Must be posted manually. |
| `GCControllerDidBecomeCurrentNotification`, `GCControllerDidStopBeingCurrentNotification` (iOS 14) | `GCH/GCController.h:71-72` | Values equal symbol names (VERIFIED-macOS). `note.object` = controller. Must be posted manually. |
| `GCControllerUserCustomizationsDidChangeNotification` (iOS 16) | `GCH/GCController.h:94` | Never needed for the fake (no system remapping applies; `hasRemappedElements == NO` VERIFIED-macOS). |
| `+ startWirelessControllerDiscoveryWithCompletionHandler:` / `+ stopWirelessControllerDiscovery` | `GCH/GCController.h:341,351` | Leave unhooked (call-through). Header: new controllers "notify themselves as connected via GCControllerDidConnectNotification" (`:323`). Not executed in experiments (would start a real Bluetooth scan) - behaviour inside LiveContainer UNKNOWN. |
| `@property (class) BOOL shouldMonitorBackgroundEvents` (iOS 14.5) | `GCH/GCController.h:168` | "On iOS and tvOS, this property is ignored" (`:166`). Irrelevant: our values are written in-process regardless of foreground state. |
| `isSnapshot` | `GCH/GCController.h:275` | Fake returns `YES` (Tier 1). A game could in theory filter on it; none of the reference code does (`grep isSnapshot` in SDL-MFI: no hit). Tier 2 controller returns `NO`. Can be hooked per-instance if ever needed. |
| `- capture` | `GCH/GCController.h:289` | Works on the fake: returns a new snapshot with the same element values, motion values and has* flags (VERIFIED-macOS `EXP/exp_b.m`, `EXP/exp_d.m`). |
| `+ controllerWithMicroGamepad` / `+ controllerWithExtendedGamepad` | `GCH/GCController.h:300,310` | Constructors used by the tweak. |

Real-controller timing worth imitating: SDL notes `[GCController controllers]` "always returns an empty array on macOS 11+" at init (SDL-MFI:786-787) and relies on the connect notification (SDL-MFI:802-817, observer registered with `queue:nil`). So a game may **only** listen for the notification. See 5.6 for the "late observer replay" hook.

### 2.2 GCController instance properties (also via `GCDevice`)

| Property | Citation | Snapshot value (VERIFIED-macOS, `EXP/exp_b.m`, `exp_c.m`, `exp_i.m`) | Action |
|---|---|---|---|
| `handlerQueue` (iOS 9) | `GCH/GCDevice.h:33` | default = main queue (`com.apple.main-thread`); settable; all element/profile/motion handlers are `dispatch_async`'d onto it. | none |
| `vendorName` | `GCH/GCDevice.h:39` | `@"ExtendedGamepad"` | set via private `-setVendorName:` (works, VERIFIED-macOS) or hook getter. Recommended value `@"Steam Controller"` (matches SDL-MFI:149 prefix test and Apple's own string). |
| `productCategory` (iOS 13) | `GCH/GCDevice.h:46` | `@"MFi"` (== `GCProductCategoryMFi`) | optional getter hook; see 5.2 for the choice. |
| `physicalInputProfile` (iOS 14) | `GCH/GCController.h:210` | same pointer as `extendedGamepad` | none |
| `extendedGamepad` | `GCH/GCController.h:230` | `GCExtendedGamepad` instance (not a `GCXboxGamepad`/`GCDualShockGamepad`/`GCDualSenseGamepad`) | none |
| `microGamepad` (iOS 10) | `GCH/GCController.h:229` | **same pointer as `extendedGamepad`**; `isKindOfClass:[GCMicroGamepad class] == NO` | none (`GCExtendedGamepad` implements `allowsRotation`/`reportsAbsoluteDpadValues` privately, so micro-gamepad messages do not crash) |
| `gamepad` (deprecated iOS 10) | `GCH/GCController.h:228` | same pointer as `extendedGamepad` | none |
| `motion` (iOS 8) | `GCH/GCController.h:238` | non-nil `GCMotion` | see 2.6 |
| `input` (iOS 17) | `GCH/GCController.h:193` | `GCControllerLiveInput` "DeviceInput LIVE, 0 buttons, 0 axes, 0 switches, 0 dpads", `input.device != controller`, `queue == nil`, never updates | **gap**, see 2.7 / 6 |
| `battery` (iOS 14) | `GCH/GCController.h:201` | `nil` | optional: hook getter, return a `GCDeviceBattery` subclass (5.3) |
| `haptics` (iOS 14) | `GCH/GCController.h:255` | `nil` | leave nil (games then skip rumble: SDL-MFI:924, :1407). Faking `CHHapticEngine` is out of scope here - UNKNOWN how to do it. |
| `light` (iOS 14) | `GCH/GCController.h:246` | `nil` | leave nil |
| `playerIndex` | `GCH/GCController.h:188` | fresh snapshot reads **0** (`GCControllerPlayerIndex1`), not `-1`; setter works for -1..4 | set to `GCControllerPlayerIndexUnset` (-1) after creation to match the header default (`:178`) |
| `isAttachedToDevice` | `GCH/GCController.h:175` | `NO` | none |
| `controllerPausedHandler` (deprecated iOS 13) | `GCH/GCController.h:157` | stored but **never invoked** when Menu is pressed via `setValue:` or `setState...` | optional: invoke it ourselves on Menu down edge (5.5) |

### 2.3 Profiles

`GCExtendedGamepad : GCPhysicalInputProfile` (`GCH/GCExtendedGamepad.h:29`):

| Member | Line | Snapshot (VERIFIED-macOS) |
|---|---|---|
| `controller` (weak) | 35 | == the snapshot controller; `profile.device` too (`GCH/GCPhysicalInputProfile.h:40`) |
| `valueChangedHandler` `(GCExtendedGamepad *, GCControllerElement *)` | 45-46 | fires only via `setStateFromExtendedGamepad:` (or private paths), see 3.2 |
| `saveSnapshot` (deprecated) | 56 | not tested |
| `dpad` | 61 | `GCControllerDirectionPad` |
| `buttonA/B/X/Y` | 74-77 | `GCControllerButtonInput` |
| `buttonMenu` (iOS 13) | 82 | `_GCControllerGestureAwareButtonInput` (subclass) |
| `buttonOptions` (iOS 13, nullable) | 87 | present, `_GCControllerGestureAwareButtonInput`, `isBoundToSystemGesture == YES` |
| `buttonHome` (iOS 14, nullable) | 92 | present, `_GCControllerGestureAwareButtonInput`, `isBoundToSystemGesture == YES` |
| `leftThumbstick`, `rightThumbstick` | 97, 102 | `GCControllerDirectionPad` |
| `leftShoulder`, `rightShoulder` | 107, 111 | button |
| `leftTrigger`, `rightTrigger` | 116-117 | button, analog |
| `leftThumbstickButton`, `rightThumbstickButton` (iOS 12.1, nullable) | 122-123 | present |
| `setStateFromExtendedGamepad:` (iOS 13) | 131 | "If the controller's snapshot flag is set to NO, this method has no effect" (`:128`) |

`GCPhysicalInputProfile` (`GCH/GCPhysicalInputProfile.h`): `device` :40, `lastEventTimestamp` :45 (snapshot: stays `0.0` with public setters - VERIFIED-macOS), `hasRemappedElements` :52 (`NO`), `valueDidChangeHandler` (iOS 16) :61, `elements`/`buttons`/`axes`/`dpads`/`touchpads` dictionaries :70-74, `allElements`/`allButtons`/`allAxes`/`allDpads`/`allTouchpads` :79-83, `objectForKeyedSubscript:` :92, `capture` :103, `setStateFromPhysicalInput:` :111, `mappedElementAliasForPhysicalInputName:` :125, `mappedPhysicalInputNamesForElementAlias:` :139.

SDL reads **only** through `physicalInputProfile.buttons/axes/dpads/elements` by polling (SDL-MFI:331-332, 428-435, 593, 980-1007) - this path works on the snapshot.

`GCMicroGamepad` (`GCH/GCMicroGamepad.h`): `dpad` :97, `buttonA` :104, `buttonX` :114, `buttonMenu` :119, `reportsAbsoluteDpadValues` :130, `allowsRotation` :137, `valueChangedHandler` :79-80. On the extended snapshot these resolve to the extended gamepad's same-named members.

`GCXboxGamepad` (`paddleButton1..4` `GCH/GCXboxGamepad.h:27-30`, `buttonShare` :42), `GCDualShockGamepad` / `GCDualSenseGamepad` (touchpads, adaptive triggers): the snapshot is none of these subclasses (VERIFIED-macOS). The paddles are still reachable by name (2.5).

### 2.4 Elements

`GCControllerElement` (`GCH/GCControllerElement.h`): `collection` :62, `isAnalog` :68, `sfSymbolsName` :75, `localizedName` :82, `unmappedSfSymbolsName` :89, `unmappedLocalizedName` :96, `aliases` :102, `isBoundToSystemGesture` :114, `preferredSystemGestureState` :128 (enum `GCSystemGestureStateEnabled = 0`, `AlwaysReceive = 1` (deprecated 27.0), `Disabled = 2`, :39-50).

`GCControllerButtonInput` (`GCH/GCControllerButtonInput.h`): `valueChangedHandler(button, float value, BOOL pressed)` :24-25; `pressedChangedHandler` (same signature) :32; `touchedChangedHandler(button, value, pressed, BOOL touched)` :44-45; `value` :52 (0..1 saturated); `isPressed` :67; `isTouched` :78; `- (void)setValue:(float)value` :87 (no effect if not snapshot, :84).

`GCControllerAxisInput` (`GCH/GCControllerAxisInput.h`): `valueChangedHandler(axis, float value)` :21-22; `value` :32 (-1..1); `setValue:` :41.

`GCControllerDirectionPad` (`GCH/GCControllerDirectionPad.h`): `valueChangedHandler(dpad, float x, float y)` :29-30; `xAxis` :32, `yAxis` :33, `up` :35, `down` :36, `left` :38, `right` :39; `- (void)setValueForXAxis:(float)xAxis yAxis:(float)yAxis` :50.

`GCControllerTouchpad` (`GCH/GCControllerTouchpad.h:30`, `setValueForXAxis:yAxis:touchDown:buttonValue:` :97): the snapshot has **no** touchpads (`touchpads` dictionary empty, VERIFIED-macOS). The controller's trackpads therefore cannot be exposed as GC touchpad elements in Tier 1.

### 2.5 Input-name strings (`GCH/GCInputNames.h`) - values VERIFIED-macOS (`EXP/exp_b.m`)

| Constant | Line | String value | In snapshot? |
|---|---|---|---|
| `GCInputButtonA/B/X/Y` | 53-56 | `"Button A"`, `"Button B"`, `"Button X"`, `"Button Y"` | yes |
| `GCInputDirectionPad` | 58 | `"Direction Pad"` | yes |
| `GCInputLeftThumbstick` / `GCInputRightThumbstick` | 61-62 | `"Left Thumbstick"` / `"Right Thumbstick"` | yes |
| `GCInputLeftThumbstickButton` / `GCInputRightThumbstickButton` | 65-66 | `"Left Thumbstick Button"` / `"Right Thumbstick Button"` | yes |
| `GCInputLeftShoulder` / `GCInputRightShoulder` | 78-79 | `"Left Shoulder"` / `"Right Shoulder"` | yes |
| `GCInputLeftBumper` / `GCInputRightBumper` (iOS 17.4) | 85-86 | `"Left Bumper"` / `"Right Bumper"` | yes (sf symbols `l4.button.horizontal` / `r4.button.horizontal`, localized "L4 Button"/"R4 Button") |
| `GCInputLeftTrigger` / `GCInputRightTrigger` | 89-90 | `"Left Trigger"` / `"Right Trigger"` | yes |
| `GCInputBackLeftButton(NSInteger position)` (iOS 17.4, function, position from 0) | 122 | `"Back Left Button 0"`, `"Back Left Button 1"` | yes |
| `GCInputBackRightButton(NSInteger position)` | 123 | `"Back Right Button 0"`, `"Back Right Button 1"` | yes |
| `GCInputButtonHome` / `GCInputButtonMenu` / `GCInputButtonOptions` | 125-127 | `"Button Home"` / `"Button Menu"` / `"Button Options"` | yes |
| `GCInputButtonShare` (iOS 15) | 128 | `"Button Share"` | **no** (`profile[@"Button Share"] == nil`) |
| `GCInputXboxPaddleOne..Four` | 138-141 | `"Paddle 1"`..`"Paddle 4"` | yes, as aliases (below) |
| `GCInputDualShockTouchpadOne/Two/Button` | 151-153 | `"Touchpad 1"`, `"Touchpad 2"`, `"Touchpad Button"` | **no** |
| `GCInputLeftSideButton` / `GCInputRightSideButton` (iOS 26.4) | 92-93 | not printed | not in snapshot key list |
| `GCInputThumbstick`, `GCInputThumbstickButton`, `GCInputGripButton`, `GCInputTrigger` (iOS 26.0) | 60, 64, 72, 88 | not printed | not in snapshot key list |

**Complete key list of `snapshot.extendedGamepad.elements` (44 keys -> 40 distinct elements: 31 buttons, 6 axes, 3 dpads; VERIFIED-macOS, `EXP/exp_b.m`):**

```
Back Left Button 0   (aliases: "Back Left Button 0"  | "Paddle 3")  sf m2.button.horizontal  "M2 Button"
Back Left Button 1   (aliases: "Back Left Button 1"  | "Paddle 4")  sf m4.button.horizontal  "M4 Button"
Back Right Button 0  (aliases: "Back Right Button 0" | "Paddle 1")  sf m1.button.horizontal  "M1 Button"
Back Right Button 1  (aliases: "Back Right Button 1" | "Paddle 2")  sf m3.button.horizontal  "M3 Button"
Button A, Button B, Button X, Button Y            sf a.circle b.circle x.circle y.circle
Button Home     sf house.circle            (_GCControllerGestureAwareButtonInput, boundToSystemGesture=1)
Button Menu     sf line.horizontal.3.circle (_GCControllerGestureAwareButtonInput, boundToSystemGesture=0)
Button Options  sf ellipsis.circle         (_GCControllerGestureAwareButtonInput, boundToSystemGesture=1)
Direction Pad (dpad)  + Direction Pad Up/Down/Left/Right (_GCControllerAxisButtonInput) + Direction Pad X Axis / Y Axis
Left Bumper, Right Bumper
Left Shoulder (sf l1.rectangle.roundedbottom), Right Shoulder
Left Thumbstick  + Left Thumbstick Up/Down/Left/Right + Left Thumbstick X Axis / Y Axis
Left Thumbstick Button (sf l.joystick.down), Right Thumbstick Button (sf r.joystick.press.down)
Left Trigger (sf l2.rectangle.roundedtop), Right Trigger
Paddle 1, Paddle 2, Paddle 3, Paddle 4            (same objects as the Back buttons above)
Right Thumbstick + Right Thumbstick Up/Down/Left/Right + Right Thumbstick X Axis / Y Axis
```

Every element reports `isAnalog == YES`. `buttons[GCInputXboxPaddleOne] == buttons[GCInputBackRightButton(0)]` is the same object (VERIFIED-macOS `EXP/exp_c.m`).

### 2.6 GCMotion (`GCH/GCMotion.h`)

| Member | Line | Snapshot behaviour (VERIFIED-macOS, `EXP/exp_b.m`, `exp_c.m`, `exp_d.m`) |
|---|---|---|
| `GCAcceleration {double x,y,z}` in G | 24-26 | |
| `GCRotationRate {double x,y,z}` rad/s, right-hand rule | 47-49 | |
| `GCEulerAngles {pitch,yaw,roll}` | 71-73 | not exposed by any public property |
| `GCQuaternion {double x,y,z,w}` | 82-84 | |
| `controller` (weak) | 105 | == snapshot controller |
| `valueChangedHandler(GCMotion *)` | 110-111 | **not fired by the public setters**; fired once (async on `handlerQueue`) by `-setStateFromMotion:` |
| `sensorsRequireManualActivation` (iOS 14) | 121 | `NO` |
| `sensorsActive` (iOS 14) | 132 | reads `YES`; setter is a no-op (stays `YES` after `= NO`); values are writable regardless |
| `hasGravityAndUserAcceleration` (iOS 14) | 142 | **`NO`**, no private setter found -> hook getter |
| `gravity`, `userAcceleration` | 152, 162 | read back what was set |
| `acceleration` (total, iOS 14) | 170 | **stored separately**: after `setGravity:`+`setUserAcceleration:` it still reads `(0,0,0)`; `setAcceleration:` does not change gravity/user. Write all three. |
| `hasAttitudeAndRotationRate` (deprecated) | 175 | `NO`; becomes `YES` when both flags below are set |
| `hasAttitude`, `hasRotationRate` (iOS 14) | 180, 185 | **`NO`** by default; private `-_setHasAttitude:` / `-_setHasRotationRate:` (`v20@0:8B16`) flip them and they stick |
| `attitude`, `rotationRate` | 194, 203 | read back what was set even while the has* flags are `NO` |
| `setGravity:` :211, `setUserAcceleration:` :219, `setAcceleration:` :227 (iOS 14), `setAttitude:` :235, `setRotationRate:` :243 | | all work on the snapshot |
| `setStateFromMotion:` | 251 | copies values, fires `valueChangedHandler`; does **not** clear the destination's has* flags when the source has them `NO` |

Other facts: `extendedGamepad setStateFromExtendedGamepad:` does **not** copy motion (VERIFIED-macOS `EXP/exp_d.m`). `physicalInputProfile._motion == controller.motion`. `_isUpdatingDeviceMotion == NO` on macOS.

Header note on frame: "a device held at rest with the z axis aligned with the azimuth is assumed to have gravitation applying the vector (0, 0, -1)" (`GCH/GCMotion.h:17-18`). The exact axis convention Apple uses for a *gamepad* body is not stated in the header -> UNKNOWN here; SDL's consumer-side conversion is `gyro = (rate.x, rate.z, -rate.y)` and `accel = -acceleration * g` (SDL-MFI:1159-1168) and only when `motion.sensorsActive` (SDL-MFI:1156). The IMU spec must pick the controller->GCMotion axis mapping so that this conversion yields SDL's gamepad sensor frame.

**Risk (UNKNOWN on iOS):** `GCMotion` has private `-_startDeviceMotionUpdates` / `-_stopDeviceMotionUpdates` / `-_isUpdatingDeviceMotion`. If iOS decides to feed a snapshot/MFi-category controller's `GCMotion` from the *device's* CoreMotion (legacy form-fitting MFi behaviour), it could overwrite our values. Not observed on macOS. On-device check: log `fake.motion.rotationRate` while only rotating the iPad.

### 2.7 The new physical-input API (`controller.input`)

* `GCControllerLiveInput : GCControllerInputState <GCDevicePhysicalInput>` (`GCH/GCControllerInput.h:13,18`), `unmappedInput` :31, `capture` :34, `nextInputState` :35.
* `GCDevicePhysicalInput` (`GCH/GCDevicePhysicalInput.h`): `device` :28, `queue` (iOS 17) :39, `elementValueDidChangeHandler` :52, `capture` :64, `inputStateAvailableHandler` :103, `inputStateQueueDepth` :117 (default 1), `nextInputState` :123.
* `GCDevicePhysicalInputState` (`GCH/GCDevicePhysicalInputState.h`): `device` :33, `lastEventTimestamp` :44, `lastEventLatency` :58, `elements`/`buttons`/`axes`/`switches`/`dpads` (`GCPhysicalInputElementCollection`) :68-72, `objectForKeyedSubscript:` :81.
* `GCDevicePhysicalInputStateDiff` (`GCH/GCDevicePhysicalInputStateDiff.h`): `changeForElement:` :43 (enum Unknown=-1, NoChange=0, Changed=1 :14-23), `changedElements` :53.
* Elements: `GCPhysicalInputElement` (`aliases`, `localizedName`, `sfSymbolsName`; `GCH/GCPhysicalInputElement.h:23,35,38`), `GCPhysicalInputElementCollection` (`count` :55, `elementForAlias:` :68, subscript :69, `elementEnumerator` :71; `+new`/`-init` unavailable :51-52), `GCButtonElement` (`pressedInput` :27, `touchedInput` :35, `forceInput` iOS 26 :43), `GCAxisElement` (`absoluteInput` :21, `relativeInput` :32), `GCDirectionPadElement` (`xyAxes` iOS 17.4 :29, `xAxis` :32, `yAxis` :34, `up/down/left/right` :37-43), `GCSwitchElement` (`positionInput` :24).
* Inputs: `GCPressedStateInput` (`pressedDidChangeHandler` :25, `isPressed` :41, `lastPressedStateTimestamp` :50, `lastPressedStateLatency` :60, `sources` :66), `GCTouchedStateInput` (:29, :39), `GCLinearInput` (`valueDidChangeHandler` :30, `value` :41, `isAnalog` :49, `canWrap` :58, `lastValueTimestamp` :67, `lastValueLatency` :77, `physicalExtents` iOS 26.2 :83, `sources` :90), `GCAxisInput` (:30, :42), `GCAxis2DInput` (`GCPoint2 value` :43), `GCRelativeInput`, `GCSwitchPositionInput`.

**Does a snapshot populate it? No (VERIFIED-macOS, `EXP/exp_b.m`):**

```
input=DeviceInput LIVE, 0 buttons, 0 axes, 0 switches, 0 dpads (GCControllerLiveInput) unmappedInput=DeviceInput LIVE, 0 ... device==c:0 queue=(nil)
input.buttons[A]=(nil)
after buttonA setValue:1 -> legacy value=1.00 ; input A pressed=0 value=0.00 ; nIn=0 nPressedIn=0 ; nextInputState=(nil)
```

Options: (a) accept the gap (Tier 1; games using only `controller.input` do not work); (b) Tier 2 private construction (section 6); (c) hook `-[GCController input]` for the fake and return a hand-written object graph implementing every selector above (large, not prototyped - UNKNOWN effort/compat); (d) `GCVirtualController` on iOS 17+ (2.10).

### 2.8 Battery / haptics / light

* `GCDeviceBattery` (`GCH/GCDeviceBattery.h:31`): `-init NS_UNAVAILABLE` :33 (compile-time only), `batteryLevel` float 0..1 :39, `batteryState` :46 (`Unknown=-1, Discharging=0, Charging=1, Full=2` :20-25). A subclass overriding both getters, instantiated with `objc_msgSend([SCBattery alloc], @selector(init))`, returned from a hooked `-[GCController battery]`, works (VERIFIED-macOS `EXP/exp_g.m`: `battery=0.83/0`). The property is declared `copy` -> also override `copyWithZone:` (return `self`).
* `GCDeviceHaptics` (`GCH/GCDeviceHaptics.h:21`): `supportedLocalities` :37, `createEngineWithLocality:` -> `CHHapticEngine` :56. Localities `GCH/GCDeviceHapticsLocality.h:26-35`. Not faked; `nil`.
* `GCDeviceLight` (`GCH/GCDeviceLight.h:19`, `color` :21, init unavailable :23), `GCColor` (`GCH/GCColor.h:21-25`). Not faked; `nil`.

### 2.9 UIKit coupling (gaps of any in-process fake)

* `GCEventViewController.controllerUserInteractionEnabled` (`GCH/GCEventViewController.h:42`): real controllers can drive UIKit (`UIPress`/focus) - "Controllers can be used to control the general UIKit user interface" (`:23`). **The fake generates no `UIPress`/`UIEvent`**, so UIKit/SwiftUI focus navigation or `pressesBegan:` based menus do not react. Synthesising UIKit press events is out of scope of this spec (UNKNOWN).
* `GCEventInteraction` (iOS 18, `GCH/GCEventInteraction.h:46`, `handledEventTypes` :55, `receivesEventsInView` iOS 26 :71) - same remark.
* `GCGameControllerSceneDelegate` / `UISceneConnectionOptions.gameControllerActivationContext` (iOS 18, `GCH/GCGameControllerSceneDelegate.h:22,33,47`) - system-driven, not applicable.
* `GCControllerHomeButtonSettingsManager` (iOS 27.0, `GCH/GCControllerHomeButtonSettingsManager.h:117`; "only permitted while a game controller is connected" :113-114) - system Home-button long-press action; the fake's Home button is plain in-process state and triggers no system action (INFERRED).
* `GCSyntheticDeviceKeys.h:57` `#define kIOHIDGCSyntheticDeviceKey "GCSyntheticDevice"` - the framework now creates synthetic HID devices for controllers (`:11-18`). The fake has no HID device at all; engines enumerating IOHID see nothing (INFERRED; IOHIDManager is not public API on iOS anyway).

### 2.10 GCVirtualController (`GCH/GCVirtualController.h`) - HEADER only (class absent on macOS)

* iOS 15+, `API_UNAVAILABLE(macos, tvos, visionos)` (:19, :69).
* `GCVirtualControllerConfiguration.elements` : `NSSet<NSString *>` of GCInput names (:26). `hidden` (iOS **17.0**, :33): "When set to true, the application is responsible for drawing its own control UI and should call -setValue: and -setPosition: methods on the GCVirtualController in response to touch or other events, which will then be translated into GCController events." So **yes, the on-screen UI can be hidden on iOS 17+**; on iOS 15-16 only per-element `hidden` exists (`GCVirtualControllerElementConfiguration.hidden` :48) while the overlay itself is still a "touchable full-screen overlay" (:29).
* `+virtualControllerWithConfiguration:` :77, `-initWithConfiguration:` :81, `-connectWithReplyHandler:` :83, `-disconnect` :84, `controller` (only while connected) :90, `-setValue:(CGFloat) forButtonElement:(NSString *)` iOS 17 :101 (clamped 0..1), `-setPosition:(CGPoint) forDirectionPadElement:(NSString *)` iOS 17 :106 (clamped -1..1).
* Workable alternative? **Partially, UNKNOWN in detail.** Pro: fully public; the resulting `controller` is a real system-published controller, so `+controllers`, `+current`, all notifications, UIKit focus events and (INFERRED) `controller.input` work without any hooks. Con / UNKNOWN: needs iOS 17 for hidden mode; no motion API at all (no setter for gyro -> `controller.motion` presumably nil); which element names are accepted (paddles/back buttons/Home?) UNKNOWN; whether triggers are analog UNKNOWN; latency through the daemon round-trip UNKNOWN; conflicts if the game creates its own `GCVirtualController` UNKNOWN; behaviour inside a LiveContainer guest UNKNOWN. Recommendation: keep as an optional backend to evaluate on device, not the primary design, because gyro is a core requirement.

---

## 3. Experiments - what was run and what came out (all VERIFIED-macOS)

Files in `EXP/`: `exp_a.m` (set/poll/handlers/queues), `exp_b.m` (introspection), `exp_c.m` (setState, gesture buttons, paddles, motion flags, private setters), `exp_d.m` (swizzle + notifications + private event path), `exp_e1.m` (CoreMotion data objects), `exp_e2.m` (CMMotionManager swizzle), `exp_f.m` (private protocols, handler matrix, event index table, motion source), `exp_g.m` (integration of the recommended design + cost), `exp_h.m` (late observer replay), `exp_i.m` (paused handler, concurrency stress), `exp_native.m` / `exp_native2.m` (Tier 2), `probe_steam.m` / `probe_steam2.m` / `strings_img.m` (Apple's built-in Steam profile), `dump.m` (runtime class dumper used for every private signature quoted below).

### 3.1 (a) set / poll / element handlers / queue / runloop (`exp_a.m`)

* `[g.buttonA setValue:1.0f]` -> immediately `value=1.00 pressed=1 touched=1`. Polling needs no runloop and works from any thread.
* Element handlers are **not** called synchronously. They are `dispatch_async`'d to `controller.handlerQueue` (default main). With the main thread sleeping and no runloop, nothing fires; they fire once the main queue is serviced. With `handlerQueue = dispatch_queue_create("exp.custom.queue", SERIAL)` they fire on that queue without any main runloop.
* Order per button write: `valueChangedHandler`, `touchedChangedHandler`, `pressedChangedHandler`. Arguments are captured at write time (a sweep 0.05, 0.3, 0.9, 0.0 delivers exactly those four values in order).
* Writing the same value again fires nothing.
* `pressed` threshold: any value > 0 (`set 0.05 -> pressed=1`). `touched` follows the same.
* Clamping: `setValue:2.5 -> 1.0`, `setValue:-1 -> 0.0`; stick `3.0 -> 1.0`, `-3.0 -> -1.0`. **No deadzone** is applied on a snapshot (`0.01 -> 0.0100`).
* `[leftThumbstick setValueForXAxis:0.5 yAxis:-0.25]` -> `x=0.5 y=-0.25 up=0 down=0.25 left=0 right=0.5 downPressed=1 rightPressed=1`. **+y is up.** The dpad handler fires once per changed axis: `(0.50, 0.00)` then `(0.50, -0.25)`; `xAxis.valueChangedHandler` fires too.
* `[rightThumbstick.xAxis setValue:-0.75]` works and updates `left`. `[rightThumbstick.up setValue:0.6]` (writing a direction button) is **ignored**.
* `lastEventTimestamp` stays `0.0`.
* Write from a background thread while handlers are on main: fine.

### 3.2 Handler matrix (`exp_b.m`, `exp_c.m`, `exp_d.m`, `exp_f.m`)

| Write path | element `valueChanged` / `pressedChanged` / dpad / axis handlers | `GCExtendedGamepad.valueChangedHandler` | `GCPhysicalInputProfile.valueDidChangeHandler` (iOS 16) | `lastEventTimestamp` |
|---|---|---|---|---|
| public `-[element setValue:]`, `-[dpad setValueForXAxis:yAxis:]` | yes | **no** | **no** | 0 |
| public `-[GCExtendedGamepad setStateFromExtendedGamepad:]` | yes (changed elements only) | **yes** (once per changed top-level element; a stick is reported once as the dpad collection) | **yes** | 0 |
| public `-[GCPhysicalInputProfile setStateFromPhysicalInput:]` | (not separately instrumented) no extra events when state already equal | | | |
| private `-[GCPhysicalInputProfile setButton:value:]` (`v32@0:8@16d24`), `-setDpad:x:y:` (`v40@0:8@16d24d32`) | yes | yes | no | 0 |
| private `-[GCExtendedGamepad handleGamepadEvent:]` with `_GCGamepadEventImpl` | yes | yes | yes | set (see 7.2) |
| private `-[GCPhysicalInputProfile _triggerValueChangedHandlerForElement:queue:]` (`v32@0:8@16@24`) | no | yes (for that element) | not checked | - |

Sample output (`exp_c.m`, setState with A=1, LT=0.4, LS=(0.2,0.8), dpad left):

```
fake dpad.left.pressedChanged v=1.00 p=1
fake dpad.valueChanged -1.00,0.00
fake LS.x.valueChanged 0.20
fake LS.valueChanged 0.20,0.00
fake LS.up.valueChanged v=0.80 p=1
fake LS.up.pressedChanged v=0.80 p=1
fake LS.valueChanged 0.20,0.80
fake [Button A].valueChanged v=1.00 p=1
fake [Button A].pressedChanged v=1.00 p=1
fake [Left Trigger].valueChanged v=0.40 p=1
fake [Left Trigger].pressedChanged v=0.40 p=1
fake PROFILE.valueChangedHandler Direction Pad (x: -1.000, y: +0.000)
fake PROFILE.valueChangedHandler Left Thumbstick (x: +0.200, y: +0.800)
fake PROFILE.valueChangedHandler Button A (value: 1.000, pressed: 1)
fake PROFILE.valueChangedHandler Left Trigger (value: 0.400, pressed: 1)
```

A second identical `setState...` fires nothing. `setState...` is a **full copy**: elements that are 0 in the staging object are reset on the fake (so the staging object must always hold the complete current state).

### 3.3 (b) Buttons that exist

Home, Menu, Options, L3, R3: present. Paddles: present as `"Paddle 1..4"` == Back Right 0, Back Right 1, Back Left 0, Back Left 1 respectively. Bumpers present. Share and touchpads absent. All of them accept `setValue:` and fire handlers; all survive the `setState...` path (`exp_c.m` section 3).

Gesture-aware buttons (Menu/Options/Home): on the snapshot, values and handlers are **immediate**, no long-press/double-press delay for short tap, 1.2 s hold and the setState path alike. Reported state: `isEnabled=1`, `isLongPressGestureRecognizerEnabled=0`, `isDoublePressGestureRecognizerEnabled=0`, `isSinglePressGestureRecognizerEnabled=0`, `preferredSystemGestureState=0`, private `actualSystemGestureState=2` (= Disabled). Whether iOS enables its gesture recognisers on a snapshot's Home/Options (which would delay or swallow those buttons, cf. `GCH/GCControllerElement.h:22-29`) is UNKNOWN; mitigation if seen on device: set `preferredSystemGestureState = GCSystemGestureStateDisabled` on those three elements right after creating the fake (SDL does the same to real controllers, SDL-MFI:330-336).

### 3.4 (c) Motion on the snapshot

See table 2.6. Raw output:

```
sensorsRequireManualActivation=0 sensorsActive=1 hasGravityAndUserAcceleration=0 hasAttitude=0 hasRotationRate=0 hasAttitudeAndRotationRate=0
rotationRate after set = (1.50, -2.50, 3.50)
gravity after set = (0.10, -0.90, 0.20)
userAcceleration after set = (0.30, 0.40, 0.50)
acceleration (total) = (0.00, 0.00, 0.00)
after setAcceleration(7,8,9): acceleration=(7.00,8.00,9.00) gravity=(0.10,-0.90,0.20) user=(0.30,0.40,0.50)
attitude after set = (0.10, 0.20, 0.30, 0.90)
motion handler count=0
setStateFromMotion -> other rot=(1.50,-2.50,3.50) grav=(0.10,-0.90,0.20)
after private _setRotationRate: nm=0            <- private underscore setters do not fire the handler either
after setStateFromMotion: nm=1                  <- this one does
after _setHasRotationRate:/_setHasAttitude: YES -> hasRotationRate=1 hasAttitude=1 hasAttitudeAndRotationRate=1 hasGravityAndUserAcceleration=0
sensorsActive set NO -> 1
```

`controllerWithMicroGamepad` also has a non-nil `motion`.

### 3.5 (d) Swizzle + notifications (`exp_d.m`, `exp_g.m`)

* `class_getClassMethod([GCController class], @selector(controllers))` / `@selector(current)` both found, encodings `@16@0:8`; `method_setImplementation` returns the originals; after the swap `[GCController controllers]` returns the array built by the hook and `[GCController current] == fake`.
* Manual `postNotificationName:GCControllerDidConnectNotification object:fake` is delivered to observers synchronously on the posting thread (standard `NSNotificationCenter` semantics); nothing inside GameController reacted to it (no crash, no state change). Same for the other three names.
* The framework itself never posted anything for the snapshot (baseline observer saw nothing while creating it, writing values, calling `_becomeCurrent`).

### 3.6 (e) CoreMotion - see section 8.

### 3.7 Integration + cost (`exp_g.m`)

Recommended design end-to-end: 2000 reports pushed from a background serial queue; "game" registered element, stick, profile and motion handlers after the connect notification:

```
TWEAK: fake=<GCController 0x... ('Steam Controller' - 0x...)> motion: hasRot=1 hasAtt=1 hasGU=1 hasAttAndRot(deprecated)=1
GAME: didConnect ... vendor=Steam Controller category=Steam Controller extended=1 motion=1 battery=0.83/0 inControllers=1 isCurrent=1
TWEAK: 2000 reports, mean applyReport cost = 34.1 us
GAME: handler counts: A.pressedChanged=1999 (expect 1999) LS.valueChanged=2000 profile.valueChanged=7997 motion.valueChanged=2000
GAME: poll A=1 L4=1 LS=(0.99,-0.50) LT=0.90 | motion rot.x=1.999 grav.y=-1.0 user.x=0.01 accel.y=-1.0 att.w=1.0 sensorsActive=1
GAME: didDisconnect ... inControllers=0
```

34 us per full report (≈ 20 element writes + `setState...` + 5 motion setters + `setStateFromMotion:`) on an M-series Mac: fine for 250-1000 Hz input. No edge was lost (every A transition delivered).

### 3.8 Concurrency stress (`exp_i.m`)

Background writer at full speed (65 455 full updates in 2 s) while main polls 3.4 M times: no crash, no torn value. INFERRED: element storage is safe for one writer + many readers; still, do all writes from **one** serial queue.

### 3.9 Apple's built-in Steam Controller profile (`probe_steam.m`, `probe_steam2.m`, `strings_img.m`)

* Runtime class `_GCSteam2ControllerProfile : NSObject <_GCControllerProfile>` exists in `/System/Library/Frameworks/GameController.framework` (macOS 27.3), next to `_GCSonyDualSenseControllerProfile`, `_GCMicrosoftXboxControllerProfile`, `_GCNintendoProControllerProfile`, `_GCAmazonLunaControllerProfile`, ...
* `+[_GCSteam2ControllerProfile logicalDeviceControllerProductCategory:nil]` returns `@"Steam Controller"` (others return `@"DualSense"`, `@"Xbox One"`, `@"Switch Pro Controller"`, `@"MFi"`).
* `+logicalDevice:getSystemButtonName:sfSymbolName:needsMFiCompatibility:` -> `YES`, name `"Home Button"`, symbol `"house.circle"`, `needsMFiCompatibility = NO`.
* C strings in the image containing "steam"/"valve": exactly `Steam Controller`, `com.valvesoftware.steam`, `steamcontroller2`.
* `+logicalDevice:makeControllerInputDescriptionWithIdentifier:bindings:` (nil device) returns Apple's element list for this controller - **this is how a natively supported Steam Controller looks to games, and the mapping the fake should imitate**:

```
Button 'button.home'    [Button Home]     'Home Button'    digital  P:0x16
Button 'button.menu'    [Button Menu]     'Menu Button'    digital  P:0x17
Button 'button.options' [Button Options]  'Options Button' digital  P:0x18
Button 'button.a' [Button A] P:0x4   'button.b' [Button B] P:0x5   'button.x' [Button X] P:0x6   'button.y' [Button Y] P:0x7   (digital)
Button 'button.l1' [Left Shoulder] 'L1 Button' digital P:0x8      'button.r1' [Right Shoulder] 'R1 Button' digital P:0x9
Button 'button.l2' [Left Trigger]  'L2 Button' analog  P:0x12     'button.r2' [Right Trigger]  'R2 Button' analog  P:0x13
Direction Pad 'dpad' [Direction Pad] digital  up 0x0  right 0x3  down 0x1  left 0x2
Direction Pad 'stick.left'  [Left Thumbstick, Left Thumbstick Button]   analog  up 0xa right 0xd down 0xb left 0xc      (class GCDevicePhysicalInputCapacitiveDirectionPadElementDescription)
Direction Pad 'stick.right' [Right Thumbstick, Right Thumbstick Button] analog  up 0xe right 0x11 down 0xf left 0x10    (capacitive, clickable)
Button 'button.r4' [Back Right Button 0, Paddle 1] 'R4 Button' digital P:0x2d
Button 'button.l4' [Back Left Button 0,  Paddle 3] 'L4 Button' digital P:0x2b
Button 'button.r5' [Back Right Button 1, Paddle 2] 'R5 Button' digital P:0x2e
Button 'button.l5' [Back Left Button 1,  Paddle 4] 'L5 Button' digital P:0x2c
```

  (`P:` = index into the 49-slot gamepad event, table in 7.2.) No trackpad, no extra "quick access" button, no gyro element appears in Apple's description. Whether Apple attaches a motion component for this controller is UNKNOWN (the description call only covers buttons/sticks).
* iOS: the iOS 27.3 SDK `.tbd` does not export `_GCSteam2ControllerProfile` - but neither does the macOS `.tbd`, where the class demonstrably exists at runtime, so the `.tbd` proves nothing. Presence on the iPad's iOS: **UNKNOWN** (INFERRED likely, same source version 14.2.x). Check on device: `NSClassFromString(@"_GCSteam2ControllerProfile")`.

**Mapping to adopt for the fake (INFERRED from the above, identical element names exist on the snapshot):**

| Physical control | GC element on the fake |
|---|---|
| A / B / X / Y | `buttonA` / `buttonB` / `buttonX` / `buttonY` |
| L1 / R1 (bumpers) | `leftShoulder` / `rightShoulder` |
| L2 / R2 (analog triggers) | `leftTrigger` / `rightTrigger` (0..1) |
| D-pad | `dpad` via `setValueForXAxis:yAxis:` (-1/0/+1) |
| Left / right stick | `leftThumbstick` / `rightThumbstick` (+y = up) |
| L3 / R3 (stick click) | `leftThumbstickButton` / `rightThumbstickButton` |
| Steam/Home button | `buttonHome` |
| right-hand "menu/start" button | `buttonMenu` |
| left-hand "view/select" button | `buttonOptions` |
| L4 / L5 (rear left upper / lower) | `buttons[GCInputBackLeftButton(0)]` / `buttons[GCInputBackLeftButton(1)]` (= `"Paddle 3"` / `"Paddle 4"`) |
| R4 / R5 | `buttons[GCInputBackRightButton(0)]` / `buttons[GCInputBackRightButton(1)]` (= `"Paddle 1"` / `"Paddle 2"`) |
| trackpads, capacitive touch, extra buttons | no GC element in Apple's native mapping; policy belongs to the mapping spec (e.g. unused `"Left Bumper"`/`"Right Bumper"` elements exist on the snapshot and could carry two extra buttons) |

Which physical button is "menu" vs "options" on the real hardware must be confirmed against the protocol spec (UNKNOWN here).

---

## 4. Decision summary

| Topic | Decision | Basis |
|---|---|---|
| Controller object | Tier 1: `+controllerWithExtendedGamepad` snapshot (public). Tier 2 (private, feature-flagged, runtime-probed) only if `controller.input` support is required. | 3.1-3.7, 6 |
| Update path | Staging snapshot + `setStateFromExtendedGamepad:` + `setStateFromMotion:` per report | 3.2 |
| Listing | Hook `+controllers`, `+current`; post the four notifications manually on the main thread | 3.5 |
| Motion capability flags | `_setHasRotationRate:YES`, `_setHasAttitude:YES` if `respondsToSelector:`, **and** getter hooks for `hasRotationRate`, `hasAttitude`, `hasGravityAndUserAcceleration` dispatching on `self == fakeMotion` | 3.4 |
| CoreMotion data objects | Subclasses with overridden getters; real `CMAttitude` via private `initWithQuaternion:{w,x,y,z}` when available | 8.3 |
| CoreMotion manager | Replace 27 instance IMPs + 1 class IMP; per-manager state in an associated object; own timer for push mode | 8.2 |

---

## 5. Tier 1 design (public API first) - implementable recipe

### 5.1 Objects (create once, on the main thread, lazily at first controller connection or at dylib load)

```objc
static GCController *gFake;     // published to the game
static GCController *gStage;    // private scratch copy, never handed out
static GCMotion     *gFakeMotion;
static BOOL          gPublished; // read by the hooks

gFake  = [GCController controllerWithExtendedGamepad];
gStage = [GCController controllerWithExtendedGamepad];
gFakeMotion = gFake.motion;
gFake.playerIndex = GCControllerPlayerIndexUnset;                  // fresh snapshot reads 0
if ([gFake respondsToSelector:sel_registerName("setVendorName:")])  // private, "v24@0:8@16"
    ((void(*)(id,SEL,id))objc_msgSend)(gFake, sel_registerName("setVendorName:"), @"Steam Controller");
SEL sr = sel_registerName("_setHasRotationRate:"), sa = sel_registerName("_setHasAttitude:");   // private, "v20@0:8B16"
if ([gFakeMotion respondsToSelector:sr]) ((void(*)(id,SEL,BOOL))objc_msgSend)(gFakeMotion, sr, YES);
if ([gFakeMotion respondsToSelector:sa]) ((void(*)(id,SEL,BOOL))objc_msgSend)(gFakeMotion, sa, YES);
```

Both controllers must stay strongly referenced for the life of the process (`profile.controller` and `motion.controller` are weak, `GCH/GCExtendedGamepad.h:35`, `GCH/GCMotion.h:105`).

### 5.2 Identity strings

* `vendorName`: `@"Steam Controller"`. Effects: SDL's `IsControllerSteam` matches (SDL-MFI:149) -> VID/PID `0x28de`/`0x1302` and `SDL_GAMEPAD_TYPE_STEAM` (SDL-MFI:490-492, 578-581). If `-setVendorName:` is missing, hook `-[GCController vendorName]` (`@16@0:8`) dispatching on `self == gFake`.
* `productCategory`: three sane choices, make it a config value:
  * `@"Steam Controller"` - what Apple's own profile reports (3.9). Most truthful; unknown to older games (they fall back to generic glyphs).
  * `@"MFi"` (snapshot default, `GCProductCategoryMFi` `GCH/GCProductCategories.h:23`) - zero hooks.
  * `@"Xbox One"` (`GCProductCategoryXboxOne` :24) - best glyph compatibility for the ABXY layout in games that key on category. SDL: `IsControllerXbox` is then true (SDL-MFI:137) but the VID/PID chain tests `IsControllerSteam` (vendorName prefix, SDL-MFI:490) before `IsControllerXbox` (SDL-MFI:510), so with `vendorName == @"Steam Controller"` SDL still reports Valve/Triton; if `vendorName` did not match, SDL would report an Xbox Elite pad because the snapshot has `"Paddle 1"` (SDL-MFI:458-459, 510-512). SDL also drops Xbox-category devices whose name starts with `"GamePad-"` (SDL-MFI:441-445) - not our name.
  Hook: `-[GCController productCategory]` (`@16@0:8`), `self == gFake ? ours : orig`. VERIFIED-macOS (`exp_g.m`).

### 5.3 Hooks to install (all with `method_setImplementation`, keep the returned original IMP)

| # | Class | Method | Kind | Hook behaviour |
|---|---|---|---|---|
| 1 | `GCController` | `+controllers` | class | `real = orig(); if (!gPublished) return real; return [gFake] + (real without gFake)` |
| 2 | `GCController` | `+current` | class | policy: `gPublished ? (gFakeIsMostRecent ? gFake : orig() ?: gFake) : orig()`; simplest: fake wins while published |
| 3 | `GCController` | `-productCategory` | instance | optional, 5.2 |
| 4 | `GCController` | `-battery` | instance | optional, return `SCBattery` for `gFake` |
| 5 | `GCController` | `-vendorName` | instance | only if `setVendorName:` unavailable |
| 6 | `GCMotion` | `-hasGravityAndUserAcceleration` (`B16@0:8`) | instance | `self == gFakeMotion ? YES : orig` |
| 7 | `GCMotion` | `-hasRotationRate`, `-hasAttitude` (`B16@0:8`) | instance | same (belt and braces with the private setters) |
| 8 | `GCMotion` | `-setSensorsActive:` (`v20@0:8B16`) | instance | optional: for `gFakeMotion`, forward to "enable/disable IMU stream on the physical controller"; then call orig |
| 9 | `NSNotificationCenter` | `-addObserver:selector:name:object:`, `-addObserverForName:object:queue:usingBlock:` | instance | optional late-observer replay, 5.6 |

Hooks 3-8 are class-wide IMP swaps that dispatch on `self`; they must call the saved original for every other instance. Install order does not matter, but install **before** `gPublished = YES`.

### 5.4 Per-report update (call on ONE serial queue; any thread is fine)

```objc
// r: parsed controller report already normalised: sticks -1..1 (+y up), triggers 0..1, buttons as booleans
GCExtendedGamepad *s = gStage.extendedGamepad;
[s.buttonA setValue:r->a]; [s.buttonB setValue:r->b]; [s.buttonX setValue:r->x]; [s.buttonY setValue:r->y];
[s.leftShoulder setValue:r->l1]; [s.rightShoulder setValue:r->r1];
[s.leftTrigger setValue:r->l2];  [s.rightTrigger setValue:r->r2];            // analog 0..1
[s.leftThumbstickButton setValue:r->l3]; [s.rightThumbstickButton setValue:r->r3];
[s.buttonMenu setValue:r->menu]; [s.buttonOptions setValue:r->options]; [s.buttonHome setValue:r->home];
[s.leftThumbstick  setValueForXAxis:r->lx yAxis:r->ly];
[s.rightThumbstick setValueForXAxis:r->rx yAxis:r->ry];
[s.dpad setValueForXAxis:(r->right - r->left) yAxis:(r->up - r->down)];
[s.buttons[GCInputBackLeftButton(0)]  setValue:r->l4]; [s.buttons[GCInputBackLeftButton(1)]  setValue:r->l5];
[s.buttons[GCInputBackRightButton(0)] setValue:r->r4]; [s.buttons[GCInputBackRightButton(1)] setValue:r->r5];
[gFake.extendedGamepad setStateFromExtendedGamepad:s];      // fires element + both profile handlers for every change

GCMotion *m = gStage.motion;
[m setRotationRate:(GCRotationRate){gx, gy, gz}];           // rad/s
[m setGravity:(GCAcceleration){grx, gry, grz}];             // G
[m setUserAcceleration:(GCAcceleration){ux, uy, uz}];       // G
[m setAcceleration:(GCAcceleration){grx+ux, gry+uy, grz+uz}]; // total is a separate field - SDL reads this one (SDL-MFI:1165)
[m setAttitude:(GCQuaternion){qx, qy, qz, qw}];
[gFakeMotion setStateFromMotion:m];                         // fires GCMotion.valueChangedHandler
```

Rules:

* Cache the element pointers once (they are stable); `GCInputBackLeftButton(n)` is a function call returning an `NSString` - call it once.
* Always write the **complete** state into `gStage` (setState is a full copy).
* Direction buttons (`dpad.up` etc.) are not writable; write the dpad/axis.
* No deadzone and `pressed` = `value > 0` on the snapshot: apply the stick deadzone and a trigger floor in the tweak before writing (thresholds belong to the input-mapping spec; behaviour of real controllers' thresholds is UNKNOWN here).
* Handlers reach the game on `gFake.handlerQueue` (main by default; the game may change it - we never touch it).
* If only motion changed, the gamepad `setState...` call fires nothing (cheap); no need to special-case.

### 5.5 Optional legacy pause handler

On Menu rising edge: `void (^h)(GCController *) = gFake.controllerPausedHandler; if (h) dispatch_async(gFake.handlerQueue, ^{ h(gFake); });` - the framework never calls it for a snapshot (VERIFIED-macOS `exp_i.m`). SDL installs it only when the profile has Menu but no Home (SDL-MFI:643-644, 887-895), which is not our case, so default this to OFF to avoid double pause in games that handle both.

### 5.6 Connect / disconnect sequences (ordering matters)

Connect (BLE link up and first valid input report parsed) - on the **main thread**:

1. Reset `gStage` to neutral, `setState...` to `gFake` (so no stale input is visible).
2. `gPublished = YES;` (hooks now list the fake) - must precede the notification because observers commonly call `[GCController controllers]` / read `note.object.extendedGamepad` inside the callback (SDL-MFI:805-812).
3. `[[NSNotificationCenter defaultCenter] postNotificationName:GCControllerDidConnectNotification object:gFake];`
4. `postNotificationName:GCControllerDidBecomeCurrentNotification object:gFake` (iOS 14+ semantic, `GCH/GCController.h:58`).

Disconnect - on the main thread:

1. Neutral state into the fake (releases every held button through the handlers).
2. `postNotificationName:GCControllerDidStopBeingCurrentNotification object:gFake`.
3. `gPublished = NO;`
4. `postNotificationName:GCControllerDidDisconnectNotification object:gFake` (observers typically remove it from their own list, SDL-MFI:822-826). VERIFIED-macOS ordering in `exp_g.m`: inside the disconnect callback `[[GCController controllers] containsObject:fake] == NO`.

Reuse the **same** `gFake` object across reconnects (games may keep references).

Late observers (VERIFIED-macOS, `exp_h.m`): real controllers present at launch are announced by notification shortly after launch, so some games never read `+controllers`. If the fake was published before the game registered, replay a connect notification to that observer only. Working hook:

```objc
static void (*o_addSel)(id, SEL, id, SEL, NSNotificationName, id);
static id   (*o_addBlock)(id, SEL, NSNotificationName, id, NSOperationQueue *, void (^)(NSNotification *));
static BOOL wantsReplay(NSNotificationName name, id object) {
    return gPublished && name && [name isEqualToString:GCControllerDidConnectNotification] && (object == nil || object == gFake);
}
static void h_addSel(id self, SEL _cmd, id observer, SEL sel, NSNotificationName name, id object) {
    o_addSel(self, _cmd, observer, sel, name, object);
    if (!wantsReplay(name, object)) return;
    __weak id weakObs = observer; GCController *c = gFake;
    dispatch_async(dispatch_get_main_queue(), ^{
        id obs = weakObs; if (!obs || !gPublished) return;
        NSNotification *n = [NSNotification notificationWithName:GCControllerDidConnectNotification object:c];
        NSMethodSignature *sig = [obs methodSignatureForSelector:sel];
        if (sig.numberOfArguments == 3) ((void(*)(id, SEL, id))objc_msgSend)(obs, sel, n); else ((void(*)(id, SEL))objc_msgSend)(obs, sel);
    });
}
static id h_addBlock(id self, SEL _cmd, NSNotificationName name, id object, NSOperationQueue *queue, void (^block)(NSNotification *)) {
    id token = o_addBlock(self, _cmd, name, object, queue, block);
    if (wantsReplay(name, object)) {
        GCController *c = gFake; void (^b)(NSNotification *) = [block copy];
        NSOperationQueue *q = queue ?: [NSOperationQueue mainQueue];
        [q addOperationWithBlock:^{ if (gPublished) b([NSNotification notificationWithName:GCControllerDidConnectNotification object:c]); }];
    }
    return token;
}
// install: class_getInstanceMethod([NSNotificationCenter class], @selector(addObserver:selector:name:object:)) etc.
```

Output: selector observer, block observer (`queue:nil`) and block observer (background queue) each received exactly one replay; unrelated names untouched. Caveat: Swift `NotificationCenter.notifications(named:)` / Combine publishers presumably funnel into these two methods - INFERRED, not tested. A game that both reads `+controllers` and gets the replay sees the controller twice; games must already tolerate that (SDL de-duplicates, SDL-MFI:810).

### 5.7 Threading summary

* Hooks 1-2 are called from arbitrary game threads: read `gPublished`/`gFake` without locks (set once / flipped on main); build a fresh array each call.
* Notifications: post on main.
* Writes: one serial queue (the BLE/report queue). Reads by the game: any thread (VERIFIED-macOS stress, 3.8).

### 5.8 Coexistence with a natively supported controller

If the OS itself publishes the Steam Controller (3.9), `orig +controllers` will contain a controller whose `vendorName` has prefix `"Steam Controller"` / `productCategory == @"Steam Controller"`. Then the tweak should not publish the fake buttons (duplicate input), and may restrict itself to what the native path lacks (e.g. gyro -> `GCMotion`/CoreMotion redirection, trackpads). Detecting this is a one-line check inside the tweak at connect time. Whether the native path and an app-level CoreBluetooth connection to the same peripheral can coexist is UNKNOWN (transport spec).

---

## 6. Tier 2 (all private, optional): a non-snapshot controller with a live `controller.input`

VERIFIED-macOS only (`EXP/exp_native.m`, `exp_native2.m`). Presence of every class/selector on iOS: UNKNOWN. Guard every step with `objc_getClass` / `respondsToSelector:` and fall back to Tier 1.

```objc
Class prof = objc_getClass("_GCSteam2ControllerProfile");
id inDesc = ((id(*)(id,SEL,id,id,id))objc_msgSend)(prof, sel_registerName("logicalDevice:makeControllerInputDescriptionWithIdentifier:bindings:"), nil, @"sc.input", @[]);          // -> _GCControllerInputComponentDescription
id gpDesc = ((id(*)(id,SEL,id,id,id))objc_msgSend)(prof, sel_registerName("logicalDevice:makeControllerPhysicalInputProfileDescriptionWithIdentifier:bindings:"), nil, @"sc.gamepad", @[]); // -> _GCDeviceExtendedGamepadComponentDescription
id inComp = ((id(*)(id,SEL,id))objc_msgSend)(inDesc, sel_registerName("createWithContext:"), nil);   // _GCControllerInputComponent  "DeviceInput LIVE, 17 buttons, 0 axes, 0 switches, 3 dpads"
id gpComp = ((id(*)(id,SEL,id))objc_msgSend)(gpDesc, sel_registerName("createWithContext:"), nil);   // GCExtendedGamepad "39 elements (30 buttons, 6 axes, 3 dpads)"
GCMotion *motion = ((id(*)(id,SEL,id))objc_msgSend)([GCMotion alloc], sel_registerName("initWithIdentifier:"), @"sc.motion");
GCController *c = ((id(*)(id,SEL,id,id))objc_msgSend)([GCController alloc], sel_registerName("initWithIdentifier:components:"), @"sc.controller", @[inComp, gpComp, motion]);
```

Observed:

* `c.isSnapshot == NO`, `c.extendedGamepad == gpComp`, `c.physicalInputProfile`/`microGamepad` same, `c.input.device == c`, `c.motion == motion`, `motion.controller == c`, default `playerIndex == -1`, `battery/haptics/light == nil`.
* `c.productCategory == @"Generic Game Controller"`, `c.vendorName == nil` and private `setVendorName:` does **not** take effect on this kind -> both getters need hooks.
* Public `setValue:` is rejected (non-snapshot) as documented.
* Feed input: build `_GCGamepadEventImpl` (7.2) and send `handleGamepadEvent:` to **both** `gpComp` and `inComp`:
  * legacy profile: updated synchronously, element + profile handlers fire.
  * live input: updated asynchronously (polled right after the call still 0; after the queue ran `pressedInput.isPressed == YES`), `elementValueDidChangeHandler`, `pressedDidChangeHandler`, `inputStateAvailableHandler`/`nextInputState` all fire, `capture` works, `lastEventLatency` is sane (0.30 s after a 0.3 s wait), `unmappedInput` non-nil.
* Motion: public setters rejected. `[motion setMotionEventSource:src]` where `src` implements `- (id)observeMotionEvents:(void (^)(id event))handler` (protocol `_GCMotionEventSource`, `@24@0:8@?16`) hands us the sink block; calling it with a `_GCMotionEventImpl` (7.3) updates `rotationRate` and `acceleration` and fires `valueChangedHandler` (the very first event did not fire it). **Setting `hasAttitude = YES` on the event throws** `NSInternalInconsistencyException: "Support for game controllers with attitude is not implemented."` - never set it. `gravity` stays `(0,0,-1)`, `userAcceleration` `(0,0,0)`, `hasRotationRate/hasAttitude/hasGravityAndUserAcceleration` stay `NO`, `sensorsRequireManualActivation == YES`, `sensorsActive` stays `NO` even after setting it -> getter hooks needed for all of these (and SDL will not read motion unless `sensorsActive`, SDL-MFI:1156).
* Still not listed by `+controllers` / `+current` -> same hooks + notifications as Tier 1.

Tier 2 depends on `_GCSteam2ControllerProfile` to mint the descriptions. Building the descriptions by hand from `GCDevicePhysicalInputButtonElementDescription` etc. (classes exist, living in the private `GameControllerFoundation.framework`) was not attempted - UNKNOWN.

---

## 7. Private API reference (optional paths; signatures from the ObjC runtime on macOS 27.3, `EXP/dump.m`)

### 7.1 Selectors and type encodings

| Receiver | Selector | Encoding | Use |
|---|---|---|---|
| `GCController` | `setVendorName:` | `v24@0:8@16` | set name on snapshot (works) |
| `GCController` | `_becomeCurrent` | `v16@0:8` | no effect on snapshot |
| `GCController` | `initWithIdentifier:components:` | `@32@0:8@16@24` | Tier 2 |
| `GCController` (class) | `snapshotWithProfile:` | `@24@0:8@16` | not explored |
| `GCMotion` | `_setHasRotationRate:` / `_setHasAttitude:` | `v20@0:8B16` | flags (work) |
| `GCMotion` | `_setRotationRate:` / `_setGravity:` / `_setUserAcceleration:` / `_setAcceleration:` | `v40@0:8{?=ddd}16` | no advantage over public setters |
| `GCMotion` | `_setAttitude:` | `v48@0:8{GCQuaternion=dddd}16` | - |
| `GCMotion` | `setMotionEventSource:` | `v24@0:8@16` | Tier 2 motion |
| `GCMotion` | `initWithIdentifier:` | `@24@0:8@16` | Tier 2 |
| `GCPhysicalInputProfile` | `setButton:value:` | `v32@0:8@16d24` | fires element + legacy profile handler |
| `GCPhysicalInputProfile` | `setDpad:x:y:` | `v40@0:8@16d24d32` | same |
| `GCPhysicalInputProfile` | `_triggerValueChangedHandlerForElement:queue:` | `v32@0:8@16@24` | fire legacy profile handler manually |
| `GCExtendedGamepad` / `_GCControllerInputComponent` | `handleGamepadEvent:` | `v24@0:8@16` | real-controller event path |
| `GCControllerElement` | `_setValue:queue:` | `B28@0:8f16@20` | not used |
| `_GCControllerGestureAwareButtonInput` | `actualSystemGestureState` | `q16@0:8` | diagnostics |

ivar layouts seen (do not poke directly; listed only for debugging): `GCController._snapshot` `B` @204, `_vendorName` @168, `_playerIndex` `q` @192 (instance size 296); `GCMotion._hasAttitude` `B` @168, `_hasRotationRate` `B` @169, `_sensorsActive` `B` @184 (size 208). These offsets are macOS-27.3-specific.

### 7.2 `_GCGamepadEventImpl` (exported in both the macOS and the iOS 27.3 `.tbd`)

`ivar _timestamp Q @8; ivar _data {? = "mask" Q, "buttons" [49f]} @16`. `[[_GCGamepadEventImpl alloc] init]`, then named float setters (`v20@0:8f16`) or `setFloatValue:(float) forElement:(long)` (`v28@0:8f16q20`), `setTimestamp:(uint64_t mach_absolute_time)`; `hasValidValueForElement:` (`B24@0:8q16`). **Mask semantics (VERIFIED-macOS): only elements that were set are applied; unset elements keep their previous value on the receiver.** After `handleGamepadEvent:` with `timestamp = mach_absolute_time()` the profile's `lastEventTimestamp` read `1797717596.78` (i.e. a wall-clock-like number, not uptime - do not rely on its epoch).

Element index table (from `debugDescription` + Apple's Steam description):

```
0x00 DpadUp      0x01 DpadDown    0x02 DpadLeft    0x03 DpadRight
0x04 ButtonA     0x05 ButtonB     0x06 ButtonX     0x07 ButtonY
0x08 LeftShoulder               0x09 RightShoulder
0x0a LeftThumbstickUp  0x0b LeftThumbstickDown  0x0c LeftThumbstickLeft  0x0d LeftThumbstickRight
0x0e RightThumbstickUp 0x0f RightThumbstickDown 0x10 RightThumbstickLeft 0x11 RightThumbstickRight
0x12 LeftTrigger 0x13 RightTrigger
0x14 LeftThumbstickButton       0x15 RightThumbstickButton
0x16 ButtonHome  0x17 ButtonMenu  0x18 ButtonOptions
0x19..0x26 ButtonSpecial0..13   0x27 ButtonSearch   0x28 ButtonShare
0x29, 0x2a  not printed by debugDescription (INFERRED: Left/Right Bumper; setters setButtonLeftBumper:/setButtonRightBumper: exist)
0x2b BackLeftPrimary (L4)  0x2c BackLeftSecondary (L5)  0x2d BackRightPrimary (R4)  0x2e BackRightSecondary (R5)   (from Apple's Steam description P: values)
0x2f LeftSideButton  0x30 RightSideButton
```

Named setters: `setButtonAValue: setButtonBValue: setButtonXValue: setButtonYValue: setButtonLeftShoulder: setButtonRightShoulder: setLeftTrigger: setRightTrigger: setLeftThumbstickUp:/Down:/Left:/Right: setRightThumbstickUp:/Down:/Left:/Right: setLeftThumbstickButton: setRightThumbstickButton: setDpadUpValue:/DownValue:/LeftValue:/RightValue: setButtonHome: setButtonMenu: setButtonOptions: setButtonBackLeftPrimary: setButtonBackLeftSecondary: setButtonBackRightPrimary: setButtonBackRightSecondary: setButtonLeftBumper: setButtonRightBumper: setLeftSideButton: setRightSideButton: setButtonSpecial0..15:`. Sticks are four non-negative half-axes.

`handleGamepadEvent:` also works on the **Tier 1 snapshot's** `extendedGamepad` (VERIFIED-macOS `exp_d.m`): it is the only path that fires element handlers + both profile handlers and sets `lastEventTimestamp`. It can therefore replace the staging pattern when the class and selector are present (it is not needed: staging already fires all three handler kinds).

### 7.3 `_GCMotionEventImpl` (not exported in either `.tbd`; exists at runtime on macOS)

ivars: `_hasGyro B @8, _hasAccelerometer B @9, _hasAttitude B @10, _timestamp Q @16, _gyroPitch d @24, _gyroYaw d @32, _gyroRoll d @40, _accelerometerX/Y/Z d @48/56/64, _attitudeW/X/Y/Z d @72/80/88/96`. Setters `setHasGyro: setHasAccelerometer: setHasAttitude:` (`v20@0:8B16`), `setGyroPitch: setGyroYaw: setGyroRoll: setAccelerometerX:/Y:/Z: setAttitudeW:/X:/Y:/Z:` (`v24@0:8d16`), `setTimestamp:` (`v24@0:8Q16`). Observed mapping on a snapshot's `GCMotion`: pitch/yaw/roll -> `rotationRate.x/.y/.z`; accelerometer -> `acceleration`; gravity becomes `(0,0,-1)`.

---

## 8. CoreMotion

### 8.1 Public surface (`CMH/CMMotionManager.h`) and what each hook must do

`@interface CMMotionManager : NSObject` (`:88`, `API_AVAILABLE(ios(4.0)) API_UNAVAILABLE(macos)` `:87`), private ivar `id _internal` (`:91`). Handler typedefs: `CMAccelerometerHandler` `(CMAccelerometerData * __nullable, NSError * __nullable)` :55; `CMGyroHandler` :63; `CMDeviceMotionHandler` :71; `CMMagnetometerHandler` :79. Usage contract: set interval, then pull (`start...Updates` + read property) or push (`start...UpdatesToQueue:withHandler:`), then stop (`:22-46`); "When you stop the updates ... all operations in the given NSOperationQueue will be cancelled" (`:39-41`).

| Member | Line | Runtime encoding | Hook (redirect mode) |
|---|---|---|---|
| `+authorizationStatus` (iOS 27.2) | 100 | `q16@0:8` | leave (optional: return `CMAuthorizationStatusAuthorized` = 3, `CMH/CMAuthorization.h:23-28`) - behaviour on iOS UNKNOWN |
| `accelerometerUpdateInterval` get/set | 115 | `d16@0:8` / `v24@0:8d16` | store per manager |
| `isAccelerometerAvailable` | 123 | `B16@0:8` | `YES` |
| `isAccelerometerActive` | 132 | `B16@0:8` | per-manager flag |
| `accelerometerData` | 141 | `@16@0:8` | latest sample (gravity + user accel, in G) or `nil` |
| `startAccelerometerUpdates` | 150 | `v16@0:8` | flag = YES |
| `startAccelerometerUpdatesToQueue:withHandler:` | 160 | `v32@0:8@16@?24` | flag = YES + push timer |
| `stopAccelerometerUpdates` | 168 | `v16@0:8` | cancel timer, flag = NO |
| `gyroUpdateInterval` get/set | 183 | as above | store |
| `isGyroAvailable` | 191 | `B16@0:8` | `YES` |
| `isGyroActive` | 199 | `B16@0:8` | flag |
| `gyroData` | 207 | `@16@0:8` | latest (rad/s) or `nil` |
| `startGyroUpdates` | 216 | `v16@0:8` | flag |
| `startGyroUpdatesToQueue:withHandler:` | 227 | `v32@0:8@16@?24` | flag + timer |
| `stopGyroUpdates` | 235 | `v16@0:8` | stop |
| magnetometer: interval :250, `isMagnetometerAvailable` :258, `isMagnetometerActive` :266, `magnetometerData` :274, `startMagnetometerUpdates` :283, `...ToQueue:withHandler:` :291, `stopMagnetometerUpdates` :299 | | | **do not hook** (controller has no magnetometer; let the device answer) |
| `deviceMotionUpdateInterval` get/set | 314 | | store |
| `+availableAttitudeReferenceFrames` | 322 | `Q16@0:8` | `orig | CMAttitudeReferenceFrameXArbitraryZVertical | CMAttitudeReferenceFrameXArbitraryCorrectedZVertical` (= `| 3`) |
| `attitudeReferenceFrame` | 334 | `Q16@0:8` | frame passed to the last start, default `1` ("If device motion is not active, returns the default attitude reference frame" :329-330) |
| `deviceMotionBody` get/set (iOS 27.0, `id<CMBodyIdentifiable>`) | 343 | `@16@0:8` | leave |
| `isDeviceMotionAvailable` | 351 | `B16@0:8` | `YES` |
| `isDeviceMotionActive` | 360 | `B16@0:8` | flag |
| `deviceMotion` | 368 | `@16@0:8` | latest or `nil` |
| `startDeviceMotionUpdates` | 378 | `v16@0:8` | flag |
| `startDeviceMotionUpdatesToQueue:withHandler:` | 389 | `v32@0:8@16@?24` | flag + timer |
| `startDeviceMotionUpdatesUsingReferenceFrame:` | 400 | `v24@0:8Q16` | remember frame, flag |
| `startDeviceMotionUpdatesUsingReferenceFrame:toQueue:withHandler:` | 410 | `v40@0:8Q16@24@?32` | remember frame, flag + timer |
| `stopDeviceMotionUpdates` | 418 | `v16@0:8` | stop |
| `showsDeviceMovementDisplay` get/set | 429 | | leave (calibration UI; never triggered because the real sensor path is not started) |

Reference frames (`CMH/CMAttitude.h:68-73`): `XArbitraryZVertical = 1<<0`, `XArbitraryCorrectedZVertical = 1<<1`, `XMagneticNorthZVertical = 1<<2`, `XTrueNorthZVertical = 1<<3`. The controller has no compass: serve the same gyro+accel fused attitude for every requested frame; yaw is arbitrary (INFERRED acceptable for games; north-referenced apps will be wrong).

Private entry points that exist on the class and are **not** covered (seen in the runtime dump): `startGyroUpdatesPrivateToQueue:withHandler:`, `startAccelerometerUpdatesPrivateToQueue:withHandler:`, `startDeviceMotionUpdatesNoSim*`, `isDeviceMotionAvailableNoSim`, `isDeviceMotionActiveNoSim`, `setAccelerometerDataCallback:info:interval:`, `setDeviceMotionCallback:info:interval:fsync:`, `predictedDeviceMotionAtTimestamp:error:`, `onGyro:` / `onAccelerometer:` / `onDeviceMotion:` (internal sample sinks taking C structs). Only code that calls private API bypasses the hooks. Injecting samples through `onDeviceMotion:` was rejected: its argument is an undocumented struct (`{Sample=d{?={?=dddd}{?=fff}{?=fff}{?=fff}iBBBfBBi}{?=f{?=fff}ff}BIC{Status=S}f}`) that can change per OS build.

Other motion consumers not covered by these hooks (INFERRED): `WKWebView` DeviceMotion/DeviceOrientation events (generated in another process), `CMHeadphoneMotionManager`, `UIDevice` orientation, ARKit.

Typical client pattern (SDL, `refs/SDL/src/sensor/coremotion/SDL_coremotionsensor.m`): one global manager `[[CMMotionManager alloc] init]` (:47), checks `.accelerometerAvailable` / `.gyroAvailable` once at init (:50-55), `startAccelerometerUpdates` / `startGyroUpdates` (:127, :130), polls `.accelerometerData` / `.gyroData` each frame and tolerates `nil` (:145-146, :160-161), reads `acceleration.x/y/z` (G) and `rotationRate.x/y/z` (rad/s) (:147-151, :162-166), `stop...` (:183, :186). Because availability is sampled once at init, **the availability hooks must be installed at dylib load, before the controller connects**.

### 8.2 Verified swizzle (`EXP/exp_e2.m`)

Baseline on this Mac (unhooked): all `is...Available == NO`, `is...Active == NO`, all three intervals read `0.01` and ignore writes, `attitudeReferenceFrame == 1`, `+availableAttitudeReferenceFrames == 0`, data properties `nil`, real `start...` are harmless no-ops.

After installing 28 hooks (27 instance + 1 class) with `method_setImplementation`:

```
== HOOKED, before any controller sample
gyroAvail=1 dmAvail=1 accAvail=1 gyroActive=0  gyroData(before start)=(nil)
after startGyroUpdates, still no sample: active=1 gyroData=(nil)
== PULL
gyroData=x 0.051977 y 2.000000 z -3.000000 @ 412461.267163 class=SCGyroData isKindOf CMGyroData=1 rot=(0.052,2.000,-3.000) ts=412461.267 (now=412461.268)
deviceMotion: rot=(0.052,2.000,-3.000) grav=(0.00,-1.00,0.00) user=(0.01,0.02,0.03) attitude=CMAttitude Pitch: 0.000000, Roll: -0.000000, Yaw: 2.979381 (CMAttitude) rpy=(-0.000,0.000,0.052) frame=2
relative attitude after 0.1s via multiplyByInverseOfAttitude: rpy=(-0.0000,0.0000,0.1000)
accelerometerData=x 0.010000 y -0.980000 z 0.030000 @ 412461.369598
after stopGyroUpdates: active=0 gyroData=(nil)
== PUSH to mainQueue @ 100 Hz for 0.5 s
handler calls=49 (all on main thread: 1) data timestamps span=0.481s ; calls after stop=0 ; active=0
== PUSH deviceMotion to a private serial NSOperationQueue @ 60 Hz with reference frame
handler calls=30 offMain=30  isDeviceMotionActive=0  the first manager instance sees hooks too: gyroAvail=1
managers released without crash
```

(`CMAttitude -description` prints degrees; the properties are radians.)

Implementation skeleton that produced this (complete file: `EXP/exp_e2.m`):

```objc
typedef NS_ENUM(int, SCKind) { kAccel, kGyro, kDM, kKinds };
@interface SCMMState : NSObject { @public BOOL active[kKinds]; double interval[kKinds]; dispatch_source_t timer[kKinds]; NSUInteger frame; _Atomic(unsigned) gen[kKinds]; } @end
@implementation SCMMState
- (instancetype)init { if ((self = [super init])) { for (int i = 0; i < kKinds; i++) interval[i] = 0.01; frame = 1; } return self; }
- (void)dealloc { for (int i = 0; i < kKinds; i++) if (timer[i]) dispatch_source_cancel(timer[i]); }
@end
static char kStateKey;
static SCMMState *St(id mm) { @synchronized (mm) { SCMMState *s = objc_getAssociatedObject(mm, &kStateKey);
    if (!s) { s = [SCMMState new]; objc_setAssociatedObject(mm, &kStateKey, s, OBJC_ASSOCIATION_RETAIN); } return s; } }

static void SCStop(id mm, SCKind k) { SCMMState *s = St(mm); @synchronized (s) {
    if (s->timer[k]) { dispatch_source_cancel(s->timer[k]); s->timer[k] = nil; } s->active[k] = NO; s->gen[k]++; } }
static void SCStart(id mm, SCKind k, NSOperationQueue *q, id handler) {
    SCMMState *s = St(mm);
    @synchronized (s) {
        if (s->timer[k]) { dispatch_source_cancel(s->timer[k]); s->timer[k] = nil; }
        s->active[k] = YES; unsigned gen = ++s->gen[k];       // operations queued before a stop/restart must not fire
        if (!q || !handler) return;                           // pull mode
        double iv = s->interval[k]; if (iv < 0.001) iv = 0.001;
        dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gTimerQ);
        dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(iv * NSEC_PER_SEC)), (uint64_t)(iv * NSEC_PER_SEC), (uint64_t)(iv * NSEC_PER_SEC / 10));
        id h = [handler copy];
        dispatch_source_set_event_handler(t, ^{
            id data = k == kAccel ? (id)SCMakeAccel() : k == kGyro ? (id)SCMakeGyro() : (id)SCMakeDM();
            if (!data) return;                                // no controller sample yet: stay silent
            [q addOperationWithBlock:^{ if (s->gen[k] == gen) ((void (^)(id, NSError *))h)(data, nil); }];
        });
        s->timer[k] = t; dispatch_resume(t);
    }
}
static BOOL  h_yes(id self, SEL _cmd) { return YES; }
static BOOL  h_gyroActive(id self, SEL _cmd) { return St(self)->active[kGyro]; }
static double h_gyroIv(id self, SEL _cmd) { return St(self)->interval[kGyro]; }
static void  h_setGyroIv(id self, SEL _cmd, double v) { St(self)->interval[kGyro] = v; }
static id    h_gyroData(id self, SEL _cmd) { return St(self)->active[kGyro] ? SCMakeGyro() : nil; }
static void  h_startGyro(id self, SEL _cmd) { SCStart(self, kGyro, nil, nil); }
static void  h_startGyroQ(id self, SEL _cmd, NSOperationQueue *q, id h) { SCStart(self, kGyro, q, h); }
static void  h_stopGyro(id self, SEL _cmd) { SCStop(self, kGyro); }
static void  h_startDMF(id self, SEL _cmd, NSUInteger f) { St(self)->frame = f; SCStart(self, kDM, nil, nil); }
static void  h_startDMFQ(id self, SEL _cmd, NSUInteger f, NSOperationQueue *q, id h) { St(self)->frame = f; SCStart(self, kDM, q, h); }
static NSUInteger h_frame(id self, SEL _cmd) { return St(self)->frame; }
static NSUInteger h_availFrames(id self, SEL _cmd) { return 1 | 2; }
static int hookI(Class c, const char *sel, IMP imp) { Method m = class_getInstanceMethod(c, sel_registerName(sel)); if (!m) return 0; method_setImplementation(m, imp); return 1; }
static int hookC(Class c, const char *sel, IMP imp) { Method m = class_getClassMethod(c, sel_registerName(sel)); if (!m) return 0; method_setImplementation(m, imp); return 1; }
// Class c = objc_getClass("CMMotionManager"); hookI(c, "isGyroAvailable", (IMP)h_yes); ... 27 instance selectors from the table + hookC(c, "availableAttitudeReferenceFrames", ...)
```

Details that matter:

* The **generation counter** is required: without it one already-queued operation was delivered after `stop...` (`calls after stop=1` in the first run), violating `CMH/CMMotionManager.h:39-41`.
* Hooks are class-wide: every `CMMotionManager` instance (games may create several) is covered; state is per instance through the associated object; the association is released with the manager and cancels its timers.
* The push timer runs on our own serial queue and only *enqueues* onto the client's `NSOperationQueue` - the handler runs on the client's queue (main queue requires the app's runloop, as with the real framework).
* Data is `nil` and no handler fires until the first controller IMU sample - matches the real warm-up behaviour clients already tolerate (SDL checks for nil).
* Interval: the real framework caps to hardware limits ("capped to certain minimum and maximum values", `CMH/CMMotionManager.h:108-109`). The experiment floors at 1 ms; INFERRED better: clamp to the controller's IMU period and return the clamped value from the getter. Real iOS default interval values are UNKNOWN (macOS reads 0.01).
* An alternative to the timer for push mode: deliver directly from the BLE sample callback, decimated to the requested interval - lower latency, same semantics. Either is fine.

Redirect policy (decide in the tweak config; only "always" was run here):

* **always** (verified): hooks never call the originals; real sensors stay off.
* **whenConnected** (INFERRED, not run - no sensors on the Mac): call the originals too, wrapping the client handler so real samples are dropped while the controller IMU is live and passed through otherwise; getters return ours while live, `orig` otherwise. Costs: real sensors powered; mixed timestamps; attitude jumps at the switch.

### 8.3 Constructing the data objects

Runtime facts (macOS 27.3, `EXP/dump.m`, `exp_e1.m`):

```
CMLogItem            ivar _internalLogItem @8   (CMLogItemInternal: fTimestamp d @8, fContinuousTimestamp d @16)
                     -initWithTimestamp: (@24@0:8d16), -initWithTimestamp:continuousTimestamp:, -timestamp, -continuousTimestamp, NSCopying, NSSecureCoding
CMGyroData           ivar _internal @16         (CMGyroDataInternal: fRotationRate {fff} @8)
                     -initWithRotationRate:andTimestamp:  @36@0:8{?=fff}16d28
CMAccelerometerData  ivar _internal @16         (CMAccelerometerDataInternal: fAcceleration {fff} @8)
                     -initWithAcceleration:andTimestamp:  @36@0:8{?=fff}16d28
CMAttitude           ivar _internal @8          (CMAttitudeInternal: fQuaternion {"w"d "x"d "y"d "z"d} @8)
                     -initWithQuaternion: @48@0:8{?=dddd}16 , -setQuaternion: v48@0:8{?=dddd}16
CMDeviceMotion       ivar _internal @16         (CMDeviceMotionInternal: fGravity ddd @8, fUserAcceleration @32, fRotationRate @56, fAttitude CMAttitude @80, fMagneticField @88, ... fSensorLocation q @136)
                     -initWithDeviceMotion:internal:timestamp:  @136@0:8{?={?=dddd}{?=fff}{?=fff}{?=fff}iBBBfBBi}16{?=f{?=fff}ff}104d128
```

| Approach | Result | Verdict |
|---|---|---|
| A. stock `[[CMGyroData alloc] init]` (also `CMAccelerometerData`, `CMAttitude`, `CMDeviceMotion`) then a stock getter | object is created, **first getter call (`timestamp`, `quaternion`, ...) crashes with SIGSEGV (exit 139)** - internal object is nil | never do this |
| B. private initialisers | `CMGyroData initWithRotationRate:andTimestamp:` works but takes **3 floats in degrees/second** (in `1.25` -> `rotationRate.x == 0.021817` rad/s; `-description` prints the deg/s number) - float precision, unit trap. `CMAccelerometerData initWithAcceleration:andTimestamp:` 3 floats in G, passes through. `CMAttitude initWithQuaternion:` takes **`{w, x, y, z}`** doubles (passing public-order `{0.1,0.2,0.3,0.927}` produced public `quaternion == (x 0.2, y 0.3, z 0.927, w 0.1)`). Copy + `NSSecureCoding` round-trip work. `CMDeviceMotion initWithDeviceMotion:internal:timestamp:` needs two undocumented structs - not attempted. | usable for gyro/accel/attitude with `respondsToSelector:` guard; **not** for device motion |
| C. subclass + override every getter | `[[SCGyroData alloc] init]` etc. work; `isKindOfClass:` the stock class; getters through base-typed pointers return our doubles; `copy` (overridden) works; stock `-dealloc` with nil internals does not crash; 100 000 `SCDeviceMotion`+`SCAttitude` alloc/dealloc = 9.8 ms | **recommended** for `CMGyroData`, `CMAccelerometerData`, `CMDeviceMotion` |
| D. NSCoding (build an archive, unarchive) | works for stock objects created by B (archive sizes 400-462 bytes) but needs B first and is slow | pointless |
| E. writing private ivars | layouts above are per-OS-build | rejected |

Rules for approach C: the stock implementation of anything **not** overridden dereferences the nil internal object. Override at least: the data getters, `-timestamp`, `-copyWithZone:`, `-description`, and for attitude/device motion `-isEqual:` / `-hash`. (`-encodeWithCoder:` and `-continuousTimestamp` (private) are not overridden in the experiment; a client archiving a sample would crash - INFERRED rare. Hardening option: make the subclass's designated initialiser call the private stock initialiser when it exists so the internals are valid, and still override the getters for full double precision.)

Subclasses that were verified:

```objc
@interface SCGyroData : CMGyroData { @public CMRotationRate _r; NSTimeInterval _t; } @end
@implementation SCGyroData
- (CMRotationRate)rotationRate { return _r; }
- (NSTimeInterval)timestamp { return _t; }
- (id)copyWithZone:(NSZone *)z { SCGyroData *c = [[[self class] allocWithZone:z] init]; c->_r = _r; c->_t = _t; return c; }
- (NSString *)description { return [NSString stringWithFormat:@"x %f y %f z %f @ %f", _r.x, _r.y, _r.z, _t]; }
@end

@interface SCAccelerometerData : CMAccelerometerData { @public CMAcceleration _a; NSTimeInterval _t; } @end
@implementation SCAccelerometerData
- (CMAcceleration)acceleration { return _a; }
- (NSTimeInterval)timestamp { return _t; }
- (id)copyWithZone:(NSZone *)z { SCAccelerometerData *c = [[[self class] allocWithZone:z] init]; c->_a = _a; c->_t = _t; return c; }
- (NSString *)description { return [NSString stringWithFormat:@"x %f y %f z %f @ %f", _a.x, _a.y, _a.z, _t]; }
@end

@interface SCDeviceMotion : CMDeviceMotion { @public CMAttitude *_att; CMRotationRate _r; CMAcceleration _g, _u; NSTimeInterval _t; } @end
@implementation SCDeviceMotion
- (CMAttitude *)attitude { return _att; }
- (CMRotationRate)rotationRate { return _r; }
- (CMAcceleration)gravity { return _g; }
- (CMAcceleration)userAcceleration { return _u; }
- (CMCalibratedMagneticField)magneticField { CMCalibratedMagneticField f = {{0,0,0}, CMMagneticFieldCalibrationAccuracyUncalibrated}; return f; }   // accuracy -1, CMH/CMDeviceMotion.h:41
- (double)heading { return -1.0; }            // "A negative value is returned for ...XArbitrary..." CMH/CMDeviceMotion.h:135-136
- (double)headingAccuracy { return -1.0; }    // "A negative value indicates an invalid heading" CMH/CMDeviceMotion.h:145
- (CMDeviceMotionSensorLocation)sensorLocation { return CMDeviceMotionSensorLocationDefault; }   // CMH/CMDeviceMotion.h:27
- (NSTimeInterval)timestamp { return _t; }
- (id)copyWithZone:(NSZone *)z { SCDeviceMotion *c = [[[self class] allocWithZone:z] init]; c->_att = [_att copy]; c->_r = _r; c->_g = _g; c->_u = _u; c->_t = _t; return c; }
- (BOOL)isEqual:(id)o { return o == self; }
- (NSUInteger)hash { return (NSUInteger)self; }
- (NSString *)description { return [NSString stringWithFormat:@"SCDeviceMotion rot=(%f,%f,%f) @ %f", _r.x, _r.y, _r.z, _t]; }
@end
```

`CMAttitude` (`CMH/CMAttitude.h:76`; `roll` :89, `pitch` :98, `yaw` :107, `rotationMatrix` :116, `quaternion` :125, `multiplyByInverseOfAttitude:` :134):

* Preferred: a **real** `CMAttitude` - Apple's own Euler/matrix/multiply code, and safe when mixed with other real attitudes:

```objc
// argument order is w, x, y, z (four doubles) - NOT the public CMQuaternion {x,y,z,w} order
CMAttitude *att = ((id(*)(id,SEL,double,double,double,double))objc_msgSend)([CMAttitude alloc], sel_registerName("initWithQuaternion:"), q.w, q.x, q.y, q.z);
```

  (passing four doubles is ABI-identical to the `{?=dddd}` struct on arm64 - it is a homogeneous floating-point aggregate of 4 doubles; VERIFIED-macOS in `exp_e2.m`.) Guard with `[CMAttitude instancesRespondToSelector:sel_registerName("initWithQuaternion:")]`.
* Fallback: `SCAttitude : CMAttitude` holding a public-order `CMQuaternion _q` and overriding everything. Formulas fitted against the stock class (matrix difference <= 1e-15 for unit quaternions; roll/pitch/yaw equal up to the ±pi / -0.0 representation; `multiplyByInverseOfAttitude:` equal to 4 decimals):

```objc
- (CMRotationMatrix)rotationMatrix { double x=_q.x,y=_q.y,z=_q.z,w=_q.w; CMRotationMatrix m;
    m.m11 = 1-2*(y*y+z*z); m.m12 = 2*(x*y+w*z);   m.m13 = 2*(x*z-w*y);
    m.m21 = 2*(x*y-w*z);   m.m22 = 1-2*(x*x+z*z); m.m23 = 2*(y*z+w*x);
    m.m31 = 2*(x*z+w*y);   m.m32 = 2*(y*z-w*x);   m.m33 = 1-2*(x*x+y*y); return m; }
- (double)roll  { double x=_q.x,y=_q.y,z=_q.z,w=_q.w; return atan2(2*(w*y - x*z), 1 - 2*(x*x + y*y)); }
- (double)pitch { double x=_q.x,y=_q.y,z=_q.z,w=_q.w; double s = 2*(w*x + y*z); if (s > 1) s = 1; if (s < -1) s = -1; return asin(s); }
- (double)yaw   { double x=_q.x,y=_q.y,z=_q.z,w=_q.w; return atan2(2*(w*z - x*y), 1 - 2*(x*x + z*z)); }
- (void)multiplyByInverseOfAttitude:(CMAttitude *)o {      // self = conj(o) * self   (Hamilton product)
    CMQuaternion a = _q, b = o.quaternion; b.x = -b.x; b.y = -b.y; b.z = -b.z; CMQuaternion r;
    r.w = b.w*a.w - b.x*a.x - b.y*a.y - b.z*a.z;
    r.x = b.w*a.x + b.x*a.w + b.y*a.z - b.z*a.y;
    r.y = b.w*a.y - b.x*a.z + b.y*a.w + b.z*a.x;
    r.z = b.w*a.z + b.x*a.y - b.y*a.x + b.z*a.w; _q = r; }
```

  Check values: public `q=(0.1,0.2,0.3,0.9273618495)` -> stock and subclass `roll=0.3327 pitch=0.3104 yaw=0.5732`; `q=(0,0,0.7071,0.7071)` -> `roll=0 pitch=0 yaw=1.5708`, `R=[0 1 0; -1 0 0; 0 0 1]`; A=`(0.1,0.2,0.3,0.927)` times inverse of B=`(0,0,0.7071,0.7071)` -> `(0.2121, 0.0707, -0.4436, 0.8679)` for both.
  **Hazard:** a *stock* `CMAttitude` receiving `multiplyByInverseOfAttitude:` with an `SCAttitude` **argument** crashes (SIGSEGV, the stock code reads the argument's nil internal object). If every attitude the game ever sees comes from our hooks this cannot happen, but it is the reason to prefer the real class.

Units and time base:

* `CMRotationRate` rad/s (`CMH/CMGyro.h:24`), `CMAcceleration` in G (`CMH/CMAccelerometer.h:24`), `CMAttitude` angles in radians (`CMH/CMAttitude.h:86,95,104`).
* `CMLogItem.timestamp`: "Mach absolute time at which the item is valid" (`CMH/CMLogItem.h:26`), an `NSTimeInterval` -> seconds on the `mach_absolute_time` clock (time since boot). Produce it with `mach_absolute_time() * timebase.numer / timebase.denom / 1e9` at report arrival (the experiment did this: `ts=412461.267 (now=412461.268)`).
* `accelerometerData.acceleration` = gravity + userAcceleration ("total acceleration of the device is equal to gravity plus userAcceleration", `CMH/CMDeviceMotion.h:102-104`).
* Device body axes for CoreMotion are not defined in the headers read here; the controller->device axis mapping (and screen-orientation handling) is UNKNOWN in this spec and belongs to the IMU spec.

---

## 9. macOS-vs-iOS caveats and UNKNOWN list (to verify on the iPad, in priority order)

1. **Does iOS on the target iPad natively support the 2026 Steam Controller** (`_GCSteam2ControllerProfile`, 3.9)? If yes: transport, whether it appears in `[GCController controllers]` with `vendorName` prefix `"Steam Controller"`, whether `motion` is non-nil, and whether a simultaneous CoreBluetooth connection from the tweak is possible. Changes the scope of the whole project.
2. All section 3 results were obtained on macOS 27.3. The public contract (snapshot writable, `setValue:` semantics, `setStateFrom...`) is HEADER-documented for iOS 13+, but the *handler matrix* (3.2), the element list (2.5), `motion` flags (3.4), gesture-aware button timing (3.3), default `vendorName`/`productCategory`/`playerIndex` are implementation behaviour -> re-run `exp_a`-`exp_d`, `exp_g`, `exp_i` logic on device (they compile unchanged for iOS apart from `exp_e2.m`'s protocol shim).
3. Minimum iOS version actually targeted is UNKNOWN to this reader. Header floors: snapshot controller iOS 13; `physicalInputProfile`, `buttonHome`, `current`, has* motion flags iOS 14; `valueDidChangeHandler` iOS 16; `controller.input` iOS 17; back buttons / bumpers names iOS 17.4 (whether older iOS snapshots contain the `"Back ..."`/`"Paddle N"` elements is UNKNOWN - look them up by name and tolerate nil).
4. Whether iOS feeds a snapshot's `GCMotion` from the device's own sensors (2.6 risk).
5. Whether iOS runs system gesture recognisers on the snapshot's Home/Options buttons (3.3).
6. Private selectors on iOS: `setVendorName:`, `_setHasRotationRate:`, `_setHasAttitude:`, `handleGamepadEvent:`, `_GCGamepadEventImpl` (exported in the iOS `.tbd`), `_GCMotionEventImpl`, `_GCControllerInputComponent`, `initWithIdentifier:components:` - presence UNKNOWN; every use is guarded and has a public fallback except Tier 2.
7. `controller.input` remains empty in Tier 1 - how many target games use only the new API is UNKNOWN.
8. No `UIPress`/focus events, no haptics, no light, no system Home-button action, no synthetic HID device for the fake (2.8, 2.9).
9. `GCVirtualController` (2.10) entirely untested (class does not exist on macOS).
10. `CMMotionManager` on iOS: the real class has live sensors; replacing the IMPs means the real ones are never started. Not verified: `+authorizationStatus` (iOS 27.2) interplay, default intervals, behaviour of games that call private CoreMotion API, the "whenConnected" pass-through policy, and anything in other processes (WKWebView).
11. Private CoreMotion initialisers (`initWithQuaternion:` `{w,x,y,z}`, `initWithRotationRate:andTimestamp:` deg/s floats) verified on macOS 27.3 only; guard with `instancesRespondToSelector:` and keep the subclass fallback.
12. `+startWirelessControllerDiscoveryWithCompletionHandler:` was not executed (would start a real scan); behaviour inside LiveContainer UNKNOWN.
13. Hook installation timing inside LiveContainer: TweakLoader `dlopen`s tweak dylibs from its constructor (`refs/LiveContainer/TweakLoader/TweakLoader.m:23`, `:80`); GameController/CoreMotion classes must be loaded before `class_getClassMethod` is called - link the dylib against both frameworks (or `dlopen` them first, as `EXP/dump.m` does) so `objc_getClass("CMMotionManager")` is non-nil. Not tested in LiveContainer.

## 10. Things that contradicted the assignment's assumptions

* "elements accept `-setValue:`" - true, but that alone leaves the profile-level `valueChangedHandler` (the most common callback style in simple games) dead; the staging + `setStateFromExtendedGamepad:` pattern is mandatory.
* "we would ... make it `+[GCController current]`" - there is no API (public or the private `_becomeCurrent`) that makes a snapshot current; `+current` has to be hooked.
* `GCMotion` on the snapshot exists and is writable, but advertises no capability (`has*` all `NO`) and its handler is silent - needs flags/hooks + `setStateFromMotion:`.
* `controller.input` is not populated by snapshots at all.
* `microGamepad` and deprecated `gamepad` both return the very same `GCExtendedGamepad` object.
* Paddle/back buttons do exist on the generic snapshot (4 of them, with both the Xbox "Paddle N" and the new "Back Left/Right Button N" aliases), and Apple's own Steam Controller mapping uses exactly those for L4/L5/R4/R5.
* CoreMotion classes do have (private) initialisers, with surprising argument conventions (deg/s floats; `{w,x,y,z}`), and a bare `alloc/init` of the stock classes is a crash, not an empty object.
* Apple's framework already knows the "Steam Controller" (class `_GCSteam2ControllerProfile`, category string `Steam Controller`), and SDL in `refs/` already consumes that native path (`IsControllerSteam`, `USB_PRODUCT_VALVE_STEAM_TRITON 0x1302`).
