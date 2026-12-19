# 08 - Game-engine input paths: which GameController / CoreMotion APIs real iOS games call, and what the tweak must hook

Scope: decide the exact hook surface for the fake `GCController` and for `CMMotionManager`, the publish timing, the identity
strings and the threading rules. Protocol / BLE / parsing are in specs 01-05, LiveContainer loading in 06.

## 0. Provenance legend (every claim below carries one of these tags)

| Tag | Meaning |
|---|---|
| **[SDL]** | Read in local source, cited `file:line`. Tree: `refs/SDL` at commit `c33a56404d798efd154986203736bce13d13b5e1` (2026-12-19, shallow clone, SDL3). All paths relative to `refs/SDL/`. |
| **[LC]** | Read in `refs/LiveContainer` (commit `8db91242de6e8aba139bbb97dcd897dc7ea6294b`). |
| **[SDK]** | Read in `iPhoneOS27.3.sdk` headers (`System/Library/Frameworks/GameController.framework/Headers`, `CoreMotion.framework/Headers`). |
| **[HOST]** | Measured by me on this Mac (macOS 27.3, build 26C62) by calling the system `GameController.framework` / `CoreMotion.framework` through the ObjC runtime from a throw-away `python3 -c` (ctypes) process. No file was written. Same framework generation as iPadOS 27.3, but **it is macOS, not iOS**: treat as strong evidence, re-verify on device. |
| **[WEB]** | Fetched from a public mirror / documentation page through a summarising fetch tool. Short fragments are exact, line numbers are the mirror's, long passages could not be retrieved verbatim. URL given. |
| **[MEM]** | From my memory of the named source; NOT re-verified in this session. Treat as a hypothesis to test. |
| **INFERRED** | My reasoning from the facts next to it. |
| **UNKNOWN** | Could not be determined. |

## 0.1 The fifteen facts that decide the design

1. **Use a real `GCController` instance** made by `+[GCController controllerWithExtendedGamepad]` as the fake, not a from-scratch
   look-alike class. SDL type-checks elements with `isKindOfClass:[GCControllerAxisInput class]` / `[GCControllerButtonInput class]`
   (**[SDL]** `src/joystick/apple/SDL_mfijoystick.m:604-605, 618, 1013`) and walks `physicalInputProfile.elements` by key string.
2. On that snapshot object, **every write is silently dropped unless `-[GCController isSnapshot]` returns YES at the moment of the
   write** (**[HOST]**, section 5). Do not blindly override `isSnapshot` to NO.
3. **Profile-level handlers** (`GCExtendedGamepad.valueChangedHandler`, `GCPhysicalInputProfile.valueDidChangeHandler`) are **not** fired
   by per-element `setValue:` / `setValueForXAxis:yAxis:`. They fire only when state is pushed with
   `-[GCExtendedGamepad setStateFromExtendedGamepad:]`. Element-level handlers fire either way (**[HOST]**).
4. All handlers are delivered **asynchronously on `controller.handlerQueue`** (default: main queue), never synchronously inside the setter,
   whichever thread wrote (**[HOST]**).
5. The snapshot's `GCMotion` exists but reports `hasRotationRate == NO`, `hasAttitude == NO`, `hasGravityAndUserAcceleration == NO`
   (**[HOST]**). SDL only adds gyro/accel sensors `if (motion && motion.hasRotationRate)` (**[SDL]** `SDL_mfijoystick.m:901-905`). Must be forced.
6. `GCMotion.valueChangedHandler` fires only for `-setStateFromMotion:`, not for `setRotationRate:` etc. (**[HOST]**).
7. A snapshot is **not** in `+[GCController controllers]`, is not `+current`, and the private `-_becomeCurrent` does nothing for it
   (**[HOST]**). So `+controllers`, `+current` and all four notifications must be supplied by hooks.
8. `controller.input` (`GCControllerLiveInput`, iOS 17+) of a snapshot is **empty** ("0 buttons, 0 axes") (**[HOST]**). Games written only
   against the iOS 17 `input` API will see a controller with no elements. No fix known (UNKNOWN).
9. SDL discovers by **both** `+controllers` at init and connect/disconnect notifications, then **polls** every update; it never uses value
   handlers, `+current`, `isSnapshot`, `attachedToDevice` (**[SDL]** section 1).
10. Unity's legacy trampoline **polls `+controllers` every frame** and registers **no** notification observer (**[WEB]** section 2). Unity's
    new Input System gamepad state has **no motion fields**; controller gyro cannot reach a Unity game through `GCMotion` there (**[WEB]**).
11. Unreal 5.4 registers for `GCControllerDidBecomeCurrentNotification` (queue = the constructing thread's `currentQueue`) when
    `bGameSupportsMultipleActiveControllers` is false, which is the default (**[WEB]** section 3). `+current` / "did become current" are
    therefore MUST hooks, not optional.
12. Games' "gyro aiming" almost always reads the **device** IMU through `CMMotionManager` (Unity `Input.gyro`, Unreal `GetMovementData`),
    not `GCMotion`. Hooking `CMMotionManager` is what makes the controller IMU usable in most titles; `GCMotion` covers SDL-based apps
    and old Unity joystick axes.
13. **Surprise:** SDL already contains `IsControllerSteam()` = `[controller.vendorName hasPrefix:@"Steam Controller"]` and maps it to
    VID `0x28de` / PID `0x1302` (`USB_PRODUCT_VALVE_STEAM_TRITON`) (**[SDL]** `SDL_mfijoystick.m:147-153, 490-492`, `usb_ids.h:69,196`). So some
    Apple OS version exposes the real controller natively as a `GCController`. Which versions / transports: UNKNOWN. Duplicate
    (native + fake) controllers must be handled (section 7, G12).
14. **Surprise:** SDL has its own iOS CoreBluetooth path for this controller (`src/hidapi/ios/hid.m`, `TRITON_BLE_PID 0x1303`), off by
    default. An SDL app that turns it on will open a second `CBCentralManager` to the same pad from inside the same process (section 1.8).
15. CoreMotion data objects can be fabricated: private `-[CMGyroData initWithRotationRate:andTimestamp:]` (float x3 **in deg/s**),
    `-[CMAccelerometerData initWithAcceleration:andTimestamp:]` (float x3, g), `-[CMAttitude initWithQuaternion:]` (double x4 **in
    w,x,y,z order**) exist; a runtime subclass of `CMDeviceMotion` overriding the getters can be `alloc/init`'ed and released
    safely, while calling the *base* getters on an `init`-only `CMDeviceMotion` crashes (**[HOST]**, section 5.4).

---

## 1. SDL3 (local source, verified)

File: `src/joystick/apple/SDL_mfijoystick.m` (1955 lines, read fully) and `src/sensor/coremotion/SDL_coremotionsensor.m` (214 lines, read
fully). Note this SDL is newer than what shipped games contain: the joystick core was refactored into `SDL_JoystickDevice` lists with
`QueryDevices` / `PrepareDevice`. Section 1.9 lists what older SDL2 did (**[MEM]**).

### 1.1 Build / runtime gating

- iOS Xcode config: `#define SDL_JOYSTICK_MFI 1`, HIDAPI commented out: `/*#define SDL_JOYSTICK_HIDAPI 1*/` with the comment
  "Only enable HIDAPI support if you want to support Steam Controllers on iOS and tvOS" (`include/build_config/SDL_build_config_ios.h:144-146`).
  CoreMotion sensor driver on: `#define SDL_SENSOR_COREMOTION 1` (`:156`).
- `IOS_JoystickInit` returns immediately when hint `SDL_JOYSTICK_MFI` is false (default true) (`SDL_mfijoystick.m:768-770`,
  `include/SDL3/SDL_hints.h:2503-2515`).
- Driver priority order: HIDAPI first, then ... `SDL_IOS_JoystickDriver` (`src/joystick/SDL_joystick.c:54-75`).

### 1.2 Discovery (both mechanisms)

`IOS_JoystickInit` (`SDL_mfijoystick.m:766-838`), exact order:

1. `NSArray<GCController *> *current = [GCController controllers];` (`:787`; comment `:786` "This always returns an empty array on macOS 11+").
2. For each: `IOS_InitializeController(controller)` (`:788-790`).
3. `SDL_controllers = [NSMutableArray arrayWithArray:current];` under a spinlock (`:791-793`).
4. Observer for `GCControllerDidConnectNotification`, `object:nil queue:nil usingBlock:` (`:802-817`):
   ```objc
   GCController *controller = note.object;
   IOS_InitializeController(controller);
   SDL_LockSpinlock(&SDL_controllers_lock);
   if (SDL_controllers && ![SDL_controllers containsObject:controller]) {
       [SDL_controllers addObject:controller];
   }
   SDL_UnlockSpinlock(&SDL_controllers_lock);
   SDL_RequestJoystickDeviceUpdate(false);
   ```
   Consequences: `queue:nil` means the block runs **synchronously on whatever thread posts**. A duplicate connect notification for an
   already-known controller is harmless (`containsObject:` check, pointer/`isEqual:` identity).
5. Observer for `GCControllerDidDisconnectNotification`, same form: `[SDL_controllers removeObject:controller];
   SDL_RequestJoystickDeviceUpdate(true);` (`:819-829`).
6. `UIKit_SetGameControllerInteraction(true)` (`:832-834`): on iOS 18+ adds a `GCEventInteraction` with
   `handledEventTypes = GCUIEventTypeGamepad` to every window (`src/video/uikit/SDL_uikitvideo.m:395-425`).

SDL never calls `+[GCController current]`, `startWirelessControllerDiscoveryWithCompletionHandler:`, never reads `isSnapshot` or
`attachedToDevice`, never installs `valueChangedHandler` on a gamepad (grep over `src/`: no hits outside GCMouse/GCKeyboard code).

`IOS_InitializeController` (`:322-344`) on every controller seen:
```objc
for (id key in controller.physicalInputProfile.buttons) {
    GCControllerButtonInput *button = controller.physicalInputProfile.buttons[key];
    if ([button isBoundToSystemGesture]) {
        button.preferredSystemGestureState = GCSystemGestureStateDisabled;
    }
}
...
if (!GCController.shouldMonitorBackgroundEvents) { GCController.shouldMonitorBackgroundEvents = YES; }   // iOS 14.5+
```
(**[HOST]**: on a snapshot `buttonHome.isBoundToSystemGesture == YES`, the setter is accepted.)

Device list rebuild: `IOS_JoystickQueryDevices` (`:840-867`) copies `SDL_controllers` and calls `IOS_CreateJoystickDevice` for each.
Devices are published from `SDL_ProcessPendingJoystickDevices` (`src/joystick/SDL_joystick.c:1153-1273`), called from the joystick update,
i.e. from the thread that pumps SDL events (`src/events/SDL_events.c:1546-1550` `SDL_UpdateJoysticks()`; sensors `:1540-1543`).

### 1.3 Identity: how names decide VID/PID (`IOS_CreateJoystickDevice`, `:379-584`)

Name source (`:409-421`): `controller.vendorName` if non-nil, else `controller.productCategory`, else the literal `"MFi Gamepad"`.

Rejections:
- `if (SDL_strncmp(name, "GamePad-", 8) == 0 && IsControllerXbox(controller))` -> device destroyed ("Steam Virtual Gamepad") (`:441-445`).
  **Never use a vendorName starting with `GamePad-`.**
- Siri Remote with hint `SDL_HINT_TV_REMOTE_AS_JOYSTICK` false (`:446-452`).
- Pre-iOS-14 with no `extendedGamepad` (`:543-547`).

Predicates (exact strings):

| Predicate | Test | Line |
|---|---|---|
| `IsControllerPS4` | `productCategory isEqualToString:@"DualShock 4"` | 108-120 |
| `IsControllerPS5` | `productCategory isEqualToString:@"DualSense"` | 121-133 |
| `IsControllerXbox` | `productCategory isEqualToString:@"Xbox One"` | 134-146 |
| `IsControllerSteam` | `vendorName hasPrefix:@"Steam Controller"` | 147-153 |
| `IsControllerSwitchPro` | `productCategory isEqualToString:@"Switch Pro Controller"` | 154-162 |
| JoyCon L / R / pair | `@"Nintendo Switch Joy-Con (L)"`, `(R)`, `(L/R)` | 163-189 |
| `IsControllerNVIDIASHIELD` | `vendorName hasPrefix:@"NVIDIA Controller"` | 190-196 |
| `IsControllerStadia` | `vendorName hasPrefix:@"Stadia"` | 197-203 |
| `IsControllerBackboneOne` | `vendorName hasPrefix:@"Backbone One"` | 204-210 |

Evaluation order of the if/else chain (`:466-547`): Backbone -> PS4 -> PS5 -> NVIDIA -> Stadia -> **Steam** -> JoyCon L -> JoyCon R ->
JoyCon pair -> Switch Pro -> **Xbox** -> (iOS 14+) generic Apple. So PlayStation categories beat a "Steam Controller" vendorName; a
"Steam Controller" vendorName beats an "Xbox One" category.

Resulting identities (bus is always `SDL_HARDWARE_BUS_BLUETOOTH`, `:384`):

| What the fake reports | SDL name | VID:PID | Extra |
|---|---|---|---|
| vendorName `Steam Controller...`, category not DualShock 4/DualSense | vendorName | `0x28de:0x1302` (`usb_ids.h:69,196`) | `SDL_AddJoystickDeviceMatchVIDPID` (`:574-577`) and `SDL_AddJoystickDeviceMatchType(device, SDL_GAMEPAD_TYPE_STEAM)` (`:578-581`) |
| category `Xbox One`, profile has element `"Paddle 1"` | forced `"Xbox One Elite 2 Controller"` | `0x045e:0x0b05` (`usb_ids.h:48,213`) | `:510-519` |
| category `Xbox One`, has `"Button Share"`, no paddles | forced `"Xbox Series X Controller"` | `0x045e:0x0b13` (`:220`) | `:520-523` |
| category `Xbox One`, neither | forced `"Xbox One Wireless Controller"` | `0x045e:0x02e0` (`:216`) | `:524-528` |
| category `DualSense` | vendorName | `0x054c:0x0ce6` (`:65,189`) | `:481-483` |
| category `DualShock 4` | vendorName | `0x054c:0x09cc` (`:187`), subtype 1 if element `"Touchpad Button"` exists | `:474-480` |
| anything else, iOS 14+ | vendorName | `0x05ac:0x0004`, subtype 4 (`usb_ids.h:30`) | `:529-532` |

**[HOST]** a snapshot from `controllerWithExtendedGamepad` *does* have `"Paddle 1".."Paddle 4"` and does *not* have `"Button Share"` or
`"Touchpad Button"`. So a fake with category `Xbox One` is seen by this SDL as an **Xbox Elite Series 2**.

How SDL would treat the two names asked about:
- vendorName `"Xbox Wireless Controller"` alone changes nothing (SDL keys Xbox on `productCategory`); with category `"MFi"` it becomes a
  generic Apple `0x05ac:0x0004` pad named "Xbox Wireless Controller"; with category `"Xbox One"` see table.
- vendorName `"Steam Controller"`: becomes Valve Triton `0x28de:0x1302`. It is **hidden** if a higher-priority driver (HIDAPI) has a
  device that matches by VID:PID or by type STEAM (`SDL_DevicesMatch` / `SDL_DeviceHidden` / `SDL_RemoveHiddenDevices`,
  `src/joystick/SDL_joystick.c:1034-1088`; HIDAPI adds `SDL_AddJoystickDeviceMatchType(device, entry->type)` at
  `src/joystick/hidapi/SDL_hidapijoystick.c:1338-1341`). That only happens in an app that compiled HIDAPI in and enabled the Steam
  hint (section 1.8). In that case SDL is itself talking BLE to the pad and hiding the GCController is the intended behaviour.
  The auto-mapping for Triton VID/PID in `SDL_gamepad.c:1414-1416` ("misc1:b11,paddle1:b12,...") applies to HIDAPI-shaped devices;
  for the MFi driver the mapping comes from `IOS_JoystickGetGamepadMapping` by element key (section 1.5).

`isSnapshot`: never read by SDL. No special-casing of snapshot controllers.

### 1.4 What SDL reads, per update (`IOS_MFIJoystickUpdate`, `:968-1198`) - pure polling

iOS 14+ path (`:1005-1029`):
```objc
NSDictionary<NSString *, GCControllerElement *> *elements = controller.physicalInputProfile.elements;
NSDictionary<NSString *, GCControllerButtonInput *> *buttons = controller.physicalInputProfile.buttons;
for (id key in device->axes) {
    GCControllerElement *element = elements[key];
    if ([element isKindOfClass:[GCControllerAxisInput class]]) {
        value = (Sint16)([(GCControllerAxisInput *)element value] * 32767);
    } else {
        value = (Sint16)([(GCControllerButtonInput *)element value] * 32767);
    }
    ...
}
for (id key in device->buttons) { bool down = buttons[key].isPressed; ... }
```
The key lists are built once in `IOS_JoystickPrepareDevice` (`:586-748`): all keys of `physicalInputProfile.elements`, sorted with
`caseInsensitiveCompare:`, filtered by `ElementAlreadyHandled` (`:223-320`); axes = elements with `.analog` that are
`GCControllerAxisInput` or `GCControllerButtonInput` (`:596-610`); buttons = every `GCControllerButtonInput` (`:611-622`). The CRC16
of name + key lists goes into the GUID (`:727-742`). `controller.playerIndex = -1;` is written at `:746`.
(**[HOST]**: on a snapshot every element reports `analog == YES`, so every button is also exported as an SDL axis. Harmless.)

Pre-iOS-14 path (`:1030-1096`) polls `controller.extendedGamepad` properties: `leftThumbstick.xAxis.value`, `yAxis.value * -32767`,
`leftTrigger.value`, `buttonA.isPressed` ..., `leftThumbstickButton`, `buttonOptions`, `buttonMenu`, `dpad.up/down/left/right.isPressed`.

Only handler ever installed: `controller.controllerPausedHandler` when `pause_button_index >= 0` (`:887-897`); on the iOS 14+ path that
index is set only under `SDL_PLATFORM_TVOS` (`:641-646`), so on iPadOS 14+ it is not installed. Cleared at close (`:1541`).

Other per-update reads:
- Touchpads `controller.physicalInputProfile.dpads[GCInputDualShockTouchpadOne/Two]` only if `"Touchpad Button"` existed (`:1134-1152`).
- Motion (`:1154-1171`), only when `motion && motion.sensorsActive`:
  ```objc
  GCRotationRate rate = motion.rotationRate;
  data[0] = rate.x;  data[1] = rate.z;  data[2] = -rate.y;                 // SDL_SENSOR_GYRO, rad/s
  GCAcceleration accel = motion.acceleration;
  data[0] = -accel.x * SDL_STANDARD_GRAVITY;  data[1] = -accel.y * SDL_STANDARD_GRAVITY;  data[2] = -accel.z * SDL_STANDARD_GRAVITY;
  ```
  `SDL_STANDARD_GRAVITY` = `9.80665f` (`include/SDL3/SDL_sensor.h:76`). Note the gyro is axis-swapped (x, z, -y) and the accelerometer is
  only negated. `motion.gravity`, `userAcceleration`, `attitude` are never read.
- Battery (`:1173-1195`): `controller.battery`, `battery.batteryLevel * 100`, `battery.batteryState` (Discharging / Charging / Full).
  `nil` is fine.

At open (`IOS_JoystickOpen`, `:869-941`): `GCMotion *motion = controller.motion; if (motion && motion.hasRotationRate)` -> adds GYRO and
ACCEL sensors (`:899-906`); `controller.light` non-nil -> RGB LED capability (`:918-922`); `controller.haptics.supportedLocalities`
containing `GCHapticsLocalityHandles` -> rumble capability, `GCHapticsLocalityTriggers` -> trigger rumble (`:924-932`).
Sensors are switched with `motion.sensorsActive = enabled ? YES : NO;` (`IOS_JoystickSetSensorsEnabled`, `:1472-1492`).
Rumble (`:1376-1447`) calls `[controller.haptics createEngineWithLocality:GCHapticsLocalityLeftHandle / RightHandle / LeftTrigger / RightTrigger]`
and needs a real `CHHapticEngine`; with `haptics == nil` SDL returns "unsupported". LED: `light.color = [[GCColor alloc] initWithRed:green:blue:]` (`:1449-1470`).
Player index: `device->controller.playerIndex = player_index;` (`:1507-1515`), reset to `-1` at close (`:1543`).

### 1.5 Element keys SDL maps (`IOS_JoystickGetGamepadMapping`, `:1594-1734`)

Axes by key: `"Left Thumbstick X Axis"` / `"Direction Pad X Axis"` -> leftx; `"Left Thumbstick Y Axis"` / `"Direction Pad Y Axis"` -> lefty
(reversed); `"Right Thumbstick X Axis"`, `"Right Thumbstick Y Axis"` (reversed); `GCInputLeftTrigger` / `GCInputRightTrigger` -> triggers,
`half_axis_positive`.

Buttons by key: `GCInputButtonA/B/X/Y`; `"Direction Pad Left/Right/Up/Down"` (also `"Cardinal Direction Pad ..."`); `GCInputLeftShoulder`,
`GCInputRightShoulder`; `GCInputLeftThumbstickButton`, `GCInputRightThumbstickButton`; `"Button Home"` -> guide; `GCInputButtonMenu` -> start;
`GCInputButtonOptions` -> back; `"Button Share"` -> misc1; `GCInputXboxPaddleOne` -> right_paddle1, `Two` -> right_paddle2,
`Three` -> left_paddle1, `Four` -> left_paddle2 (`:1703-1710`); `GCInputDualShockTouchpadButton` -> touchpad.

String values of those constants (**[HOST]**, read from the framework's exported `NSString *const` symbols):

| Constant | Value | Constant | Value |
|---|---|---|---|
| `GCInputButtonA/B/X/Y` | `Button A` / `Button B` / `Button X` / `Button Y` | `GCInputDirectionPad` | `Direction Pad` |
| `GCInputLeftThumbstick` / `Right` | `Left Thumbstick` / `Right Thumbstick` | `GCInputLeftThumbstickButton` / `Right` | `Left Thumbstick Button` / `Right Thumbstick Button` |
| `GCInputLeftShoulder` / `Right` | `Left Shoulder` / `Right Shoulder` | `GCInputLeftBumper` / `Right` | `Left Bumper` / `Right Bumper` |
| `GCInputLeftTrigger` / `Right` | `Left Trigger` / `Right Trigger` | `GCInputButtonHome` / `Menu` / `Options` / `Share` | `Button Home` / `Button Menu` / `Button Options` / `Button Share` |
| `GCInputXboxPaddleOne..Four` | `Paddle 1` .. `Paddle 4` | `GCInputDualShockTouchpadOne` / `Two` / `Button` | `Touchpad 1` / `Touchpad 2` / `Touchpad Button` |
| `GCInputLeftSideButton` / `Right` | `Left Side Button` / `Right Side Button` | `GCHapticsLocalityHandles` / `LeftHandle` / `RightHandle` / `Triggers` / `LeftTrigger` / `RightTrigger` | `Handles` / `Left Handle` / `Right Handle` / `Triggers` / `Left Trigger` / `Right Trigger` |

Product categories (**[HOST]** values of the constants declared in **[SDK]** `GCProductCategories.h`): `GCProductCategoryDualSense` = `DualSense`,
`GCProductCategoryDualShock4` = `DualShock 4`, `GCProductCategoryMFi` = `MFi`, `GCProductCategoryXboxOne` = `Xbox One`,
`GCProductCategoryHID` = `HID`, `GCProductCategorySpatialController` = `Spatial Controller`, `GCProductCategoryArcadeStick` = `Arcade Stick`.
There is **no** Steam / Valve product-category constant in the 27.3 SDK headers (grep for `Steam|Valve` over the GameController headers: no hit).

Notification names (**[HOST]**): each constant's value equals its own identifier, e.g. `GCControllerDidConnectNotification` =
`@"GCControllerDidConnectNotification"`; same for `DidDisconnect`, `DidBecomeCurrent`, `DidStopBeingCurrent`,
`GCControllerUserCustomizationsDidChangeNotification`.

### 1.6 SDL CoreMotion (`src/sensor/coremotion/SDL_coremotionsensor.m`) - device sensors

| Step | Exact call | Line |
|---|---|---|
| create | `SDL_motion_manager = [[CMMotionManager alloc] init];` (one static instance) | 46-48 |
| probe | `SDL_motion_manager.accelerometerAvailable`, `.gyroAvailable` | 50-55, 64-73 |
| open accel | `[SDL_motion_manager startAccelerometerUpdates];` | 126-128 |
| open gyro | `[SDL_motion_manager startGyroUpdates];` | 129-131 |
| poll accel | `CMAccelerometerData *accelerometerData = SDL_motion_manager.accelerometerData;` then `-acceleration.x/y/z * SDL_STANDARD_GRAVITY` | 145-151 |
| poll gyro | `CMGyroData *gyroData = SDL_motion_manager.gyroData;` then `rotationRate.x/y/z` unmodified | 160-166 |
| close | `stopAccelerometerUpdates` / `stopGyroUpdates` | 181-190 |

No update interval is ever set, no handler/queue variant, no `deviceMotion`, no reference frame, no attitude. Values are forwarded only
when they changed (`SDL_memcmp`, `:152, :167`). Polled from `SDL_UpdateSensors()` on the event-pump thread (`src/events/SDL_events.c:1540-1543`).

### 1.7 SDL threading summary

- Notification observers: `queue:nil` -> run on the poster's thread; protected by a spinlock; they touch `GCController` objects.
- Polling: on the thread that calls `SDL_PumpEvents` / `SDL_UpdateJoysticks` (normally the main thread in an SDL iOS app; UNKNOWN per game).
- `controllerPausedHandler` (old path only) just stores a tick count.

### 1.8 SDL's own BLE path competes with the tweak (surprise)

`src/hidapi/ios/hid.m` (1145 lines) is a CoreBluetooth HID shim for Valve controllers: `VALVE_USB_VID 0x28DE`, `D0G_BLE2_PID 0x1106`,
`TRITON_BLE_PID 0x1303` (`:64-66`), service `100F6C32-1735-4313-B402-38567131E5F3` (`:77`). It creates its `CBCentralManager` on a private
serial queue `"com.valvesoftware.steamcontroller.ble"` (`:283-289`) **only if** `SDL_GetHintBoolean(SDL_HINT_JOYSTICK_HIDAPI_STEAM, false)`
(`:269-271`), finds pads with `retrieveConnectedPeripheralsWithServices:@[180A]` + `peripheral.name hasPrefix:@"Steam"` (`:356-364`).
HIDAPI is off by default on iOS (`src/joystick/hidapi/SDL_hidapijoystick_c.h:62-70`: `SDL_HIDAPI_DEFAULT false` for iOS/tvOS/visionOS)
and not even compiled in the stock iOS config (1.1). INFERRED: only apps that deliberately enable it (Steam Link is the obvious
candidate, [MEM]) are affected. In such an app two centrals in one process would both configure the same pad. Recommendation: at
start-up test `NSClassFromString(@"HIDBLEManager") != nil` (class name at `hid.m:256`) and, if present, log it and make
"stand down / fake only" a config choice. Behaviour of two `CBCentralManager`s subscribed to the same characteristic in one process: UNKNOWN.

### 1.9 Older SDL2 as shipped in existing games ([MEM], not re-verified)

- File was `src/joystick/iphoneos/SDL_sysjoystick.m` (later `apple/SDL_mfijoystick.m`). Init: loop `for (GCController *controller in [GCController controllers]) IOS_AddJoystickDevice(controller, SDL_FALSE);`
  then the same two `addObserverForName:... queue:nil` observers. So old SDL also uses both mechanisms and also polls.
- Polls `controller.extendedGamepad` (older: also `controller.gamepad`) properties; installs `controllerPausedHandler` whenever `buttonMenu`
  is unavailable; SDL 2.0.14+ reads `controller.motion`; 2.0.16+ CoreHaptics rumble; late 2.x switched to `physicalInputProfile` keys.
- The old SDL2 also added a fake joystick for the device accelerometer via `CMMotionManager startAccelerometerUpdates` + polling
  `accelerometerData` (hint `SDL_HINT_ACCELEROMETER_AS_JOYSTICK`).

---

## 2. Unity

### 2.1 Legacy input (`Classes/iPhone_Sensors.mm` in the generated Xcode project) - [WEB]

Source fetched: `https://raw.githubusercontent.com/GameDesignerBen/LightLeft-iOS/master/Classes/iPhone_Sensors.mm` (an **old** trampoline,
roughly Unity 5.x / 2017, exact version UNKNOWN; no newer public copy could be retrieved, so behaviour of 2019+ trampolines is [MEM]).

Controllers:
- Framework is loaded lazily: `[NSBundle bundleWithPath:@"/System/Library/Frameworks/GameController.framework"]`, `[bundle load]`,
  `[bundle classNamed:@"GCController"]`, then `respondsToSelector:@selector(controllers)` (in `UnityInitJoysticks`). Unity's manual
  says the same: the framework is only added to the project when a script references `Input.GetJoystickNames`, and the runtime loads
  it dynamically when available (`https://docs.unity3d.com/2019.2/Documentation/Manual/iphone-joystick.html`).
  INFERRED: the class object Unity gets is the real `GCController`, so swizzling class methods on the real class covers it; the tweak
  itself must link/load GameController early so that the class exists when hooks are installed.
- Enumeration: `QueryControllerCollection()` = `(NSArray*)[gGameControllerClass performSelector:@selector(controllers)]`, called from
  `UnityUpdateJoystickData` **every frame**. **No `NSNotificationCenter` observer, no `GCControllerDidConnectNotification` anywhere in the
  file.** No `startWirelessControllerDiscovery`, no `playerIndex`, no `isSnapshot`, no `productCategory`, no `physicalInputProfile`, no haptics.
- Reading: polling only. Profile order `if ([controller extendedGamepad] != nil)` / `else if ([controller gamepad] != nil)` /
  (tvOS) `microGamepad`. Sticks: `UnitySetJoystickPosition(idx + 1, 0, GetAxisValue([leftStick xAxis]));`, axis 1 =
  `-GetAxisValue([leftStick yAxis])`, axis 2 / 3 right stick (y negated). Buttons through `ReportJoystickButton(idx, BTN_x, element)`
  which sets a key state **and** writes the analog value to the axis with the same number.
  Enum: `BTN_PAUSE=0, BTN_DPAD_UP=4, BTN_DPAD_RIGHT=5, BTN_DPAD_DOWN=6, BTN_DPAD_LEFT=7, BTN_L1=8, BTN_R1=9, BTN_L2=10, BTN_R2=11,
  BTN_Y=12, BTN_B=13, BTN_A=14, BTN_X=15, BTN_MENU=16`. Thumbstick-click buttons are not read in this version.
- Pause: `if (controller.controllerPausedHandler == nil) controller.controllerPausedHandler = gControllerHandler;` The block toggles
  `gPausedJoysticks[idx]` (`#define MAX_JOYSTICKS 4`), reported as `BTN_PAUSE` then cleared. So the old trampoline gets Pause **only**
  from `controllerPausedHandler` being invoked.
- **Controller motion is read:** `if (controller.motion != nil)` -> `ReportJoystickMotion(idx, motion)`: gravity -> joystick axes 15-17,
  userAcceleration -> 18-20, rotationRate -> 21-23, attitude -> 24-27 (with a `SIMULATE_ATTITUDE_FROM_GRAVITY` path).
- Name: `snprintf(buffer, maxLen, "[%s,%s] joystick %d by %s", type, attached, idx + 1, vendorName)` where type is `"extended"` if
  `extendedGamepad != nil` else `"basic"`, attached is `controller.attachedToDevice ? "wired" : "wireless"` (or `"unknown"` if vendorName
  contains `"Forwarded"`). Example for the fake: `[extended,wireless] joystick 1 by Xbox Wireless Controller`.

CoreMotion (device) in the same file:
- `sMotionManager = [[CMMotionManager alloc] init];` in `UnityCoreMotionStart`; guards `sMotionManager.gyroAvailable`,
  `.deviceMotionAvailable`, `.accelerometerAvailable`.
- `[sMotionManager startGyroUpdates]; [sMotionManager setGyroUpdateInterval: sUpdateInterval];`
- `[sMotionManager startDeviceMotionUpdates]; [sMotionManager setDeviceMotionUpdateInterval: sUpdateInterval];` (**no reference-frame
  argument**, i.e. the default frame).
- Accelerometer by handler: `[sMotionManager startAccelerometerUpdatesToQueue: sMotionQueue withHandler:^(CMAccelerometerData* data, NSError* error){...}]`
  with `sMotionQueue = [[NSOperationQueue alloc] init]` and `setAccelerometerUpdateInterval:1.0f/frequency` (frequency from
  `UnityGetAccelerometerFrequency()`, Player Settings; comment assumes 60 Hz). Handler -> `UnityDidAccelerate(x, y, z, data.timestamp)`.
- Interval: `UnitySetGyroUpdateInterval` clamps to `[1/60, 1.0]` s; `sUpdateInterval` starts at `0.0f`, so the first start passes 0.
- Pull, in `UnityUpdateGyroData` (once per frame): `sMotionManager.gyroData.rotationRate` -> `UnitySensorsSetGyroRotationRate`
  (= `Input.gyro.rotationRate`); `sMotionManager.deviceMotion` -> `.rotationRate` -> `UnitySensorsSetGyroRotationRateUnbiased`,
  `.attitude.quaternion` -> `UnitySensorsSetAttitude`, `.userAcceleration` -> `UnitySensorsSetUserAcceleration`, `.gravity` ->
  `UnitySensorsSetGravity`.
- **Orientation remap:** vectors go through `UnityReorientVector3` and the attitude through `UnityReorientQuaternion`, both switching on
  `UnityCurrentOrientation()`. Unity assumes the IMU is rigidly attached to the *screen* (see 8.4).
- `UnityIsGyroAvailable` = `sMotionManager.gyroAvailable`; `UnityIsGyroEnabled` = `gyroAvailable && gyroActive`.
- Stop: `stopGyroUpdates`, `stopDeviceMotionUpdates`, `stopAccelerometerUpdates`.

[MEM] for newer trampolines (2019-6000): same file and same structure; adds thumbstick buttons / `buttonMenu` / `buttonOptions` reads and
still polls `[GCController controllers]` per frame; magnetometer via `startMagnetometerUpdates` when the compass is enabled. Not re-verified.

### 2.2 New Input System (package `com.unity.inputsystem`) - [WEB]

Files: `InputSystem/Runtime/Plugins/iOS/iOSSupport.cs` and `IOSGameController.cs` (mirror
`https://github.com/needle-mirror/com.unity.inputsystem`, branch `master`).

- The C# side only *describes* devices; the native backend that talks to GameController lives inside the closed-source engine
  library. Its discovery mechanism, thread and polling/handler choice are **UNKNOWN**.
- Layout matchers (all `.WithInterface("iOS").WithDeviceClass("iOSGameController")`):

  | Layout | Extra matcher |
  |---|---|
  | `iOSGameController` (generic `Gamepad`) | none |
  | `XboxOneGampadiOS` (`XInput.XInputController`) | `.WithProduct("Xbox Wireless Controller")` |
  | `DualShock4GampadiOS` | `.WithProduct("DUALSHOCK 4 Wireless Controller")` |
  | `DualSenseGampadiOS` | `.WithProduct("DualSense Wireless Controller")` |
  | `SwitchProGamepadiOS` | `.WithProduct("Pro Controller")` |

  INFERRED: `product` is filled from `GCController.vendorName` (those are exactly Apple's vendorName strings for those pads).
- State struct `iOSGameControllerState`, format FourCC `'I','G','C',' '`: `uint buttons`, `fixed float buttonValues[16]`,
  `fixed float axisValues[4]`. `iOSButton` order: `DpadUp, DpadDown, DpadLeft, DpadRight, LeftStick, RightStick, LeftShoulder,
  RightShoulder, LeftTrigger, RightTrigger, X, Y, A, B, Start, Select` (0..15). `iOSAxis`: `LeftStickX, LeftStickY, RightStickX, RightStickY`.
  **No motion, no paddles, no home button, no touchpad in the state.** So through the Input System a Unity game can never receive
  controller gyro, grips or trackpads from a `GCController`; only the 16 buttons + 4 axes.
- Device sensors are separate devices matched by `.WithInterface("iOS").WithDeviceClass("Gravity" | "Attitude" | "LinearAcceleration")`
  (plus the built-in Gyroscope / Accelerometer). INFERRED: fed natively from `CMMotionManager` device motion; exact calls UNKNOWN.

### 2.3 How a Unity game's "gyro aim" reads rotation ([MEM] for the C# side, [WEB] for the native feed)

- Legacy: `Input.gyro.enabled = true` (starts CoreMotion as in 2.1), then per frame `Input.gyro.rotationRateUnbiased` (from
  `deviceMotion.rotationRate`) or `Input.gyro.rotationRate` (from raw `gyroData.rotationRate`), multiplied by sensitivity and
  `Time.deltaTime`; some games integrate `Input.gyro.attitude` deltas instead; `Input.gyro.gravity` / `Input.acceleration` for tilt.
- Input System: `InputSystem.EnableDevice(UnityEngine.InputSystem.Gyroscope.current)` then `Gyroscope.current.angularVelocity.ReadValue()`,
  or `AttitudeSensor.current.attitude`.
- Conclusion: to give a Unity game gyro aim from the controller, the tweak must feed **all four** of `gyroData`, `deviceMotion.rotationRate`,
  `deviceMotion.attitude`, `deviceMotion.gravity/userAcceleration` consistently.

---

## 3. Unreal Engine

Full source could not be fetched (Epic's repository is private, mirrors are not indexed). What follows is split accordingly.

### 3.1 Verified fragments ([WEB], `https://indxzero.github.io/ue544cvarwiki/articles/bgamesupportsmultipleactivecontrollers`, `.../ballowcontrollers`, `.../bdisablemotiondata`; UE 5.4.4 line numbers)

- Two files: `Engine/Source/Runtime/ApplicationCore/Private/IOS/IOSInputInterface.cpp` and (new in UE5)
  `Engine/Source/Runtime/ApplicationCore/Private/Apple/AppleControllerInterface.cpp` (class `FAppleControllerInterface`, log category
  `LogAppleController`, a fixed `Controllers[]` array with player indices).
- `FIOSInputInterface::FIOSInputInterface` (`IOSInputInterface.cpp:100-120`): reads from `[/Script/IOSRuntimeSettings.IOSRuntimeSettings]`
  in `GEngineIni`: `bDisableMotionData` (into `bPauseMotion`), `bGameSupportsMultipleActiveControllers`, `bAllowRemoteRotation`,
  `bAllowControllers`, `bControllersBlockDeviceFeedback`; then `NSNotificationCenter* notificationCenter = [NSNotificationCenter defaultCenter];`.
- `IOSInputInterface.cpp:155`: `if (!bGameSupportsMultipleActiveControllers)` ->
  `[notificationCenter addObserverForName:GCControllerDidBecomeCurrentNotification object:nil queue:currentQueue ...`.
  Default is `bGameSupportsMultipleActiveControllers = false;` (`IOSRuntimeSettings.cpp:52`).
- `AppleControllerInterface.cpp:16`: `bAllowControllers(true)`; `:167` early return `if (!bAllowControllers)` next to a `static_assert` on the
  `GCControllerPlayerIndex` enum values; `:228` a comment noting a code path that occurs on iOS when `bGameSupportsMultipleActiveControllers` is false;
  `:334` `return bIsAttached && bAllowControllers`.
- A blog showing a patch to the same class (`https://seonghyeonchoe.wordpress.com/2023/10/07/ue-support-multi-gamepads-on-mac/`):
  methods `SetCurrentController(GCController*)`, `GetPlayerIndex`, `HandleConnection` (allocates the first free slot; logs
  `Controller.productCategory`).

### 3.2 From memory of UE 4.2x `IOSInputInterface.cpp` ([MEM] - verify before relying on any line)

- Constructor (runs on the **game thread**, which on iOS is not the main thread): observers
  `addObserverForName:GCControllerDidConnectNotification object:nil queue:[NSOperationQueue currentQueue]` -> `HandleConnection(Notification.object)`
  (UE5 also `SetCurrentController`), and `GCControllerDidDisconnectNotification` -> `HandleDisconnect`. Then
  `dispatch_async(dispatch_get_main_queue(), ^{ [GCController startWirelessControllerDiscoveryWithCompletionHandler:^{}]; });`.
  I do **not** remember an initial `[GCController controllers]` loop: UE relies on the connect notification that the system posts for
  already-attached controllers shortly after launch. If that is right, a fake that is only present in `+controllers` is invisible to Unreal.
- `HandleConnection`: picks the first unassigned slot, sets `Controller.playerIndex`, installs
  `Controller.controllerPausedHandler = ^(GCController*) { Controllers[i].bPauseWasPressed = true; }`, classifies by
  `Controller.productCategory` (`"Siri Remote"`, `"Xbox One"`, `"DualShock 4"`, `"DualSense"`, else generic extended) for glyphs / button
  naming. I do not remember a duplicate check: a second connect notification for the same object may occupy a second slot.
- Per tick (`SendControllerEvents`, game thread): **polls**; UE 4.26+ takes `[Cont capture]` (iOS 13+) and compares
  `capture.extendedGamepad` against the previous capture, button by button. No `valueChangedHandler`.
- Device motion, `FIOSInputInterface::GetMovementData`, lazily on first use: `MotionManager = [[CMMotionManager alloc] init];`
  `if (MotionManager.deviceMotionAvailable) { MotionManager.deviceMotionUpdateInterval = 0.02; [MotionManager startDeviceMotionUpdates]; }`
  else `[MotionManager startAccelerometerUpdates]`. Each tick, if `MotionManager.deviceMotionActive`: `deviceMotion.attitude`
  (`.pitch`, `.yaw`, `.roll`, after optional `[CurrentAttitude multiplyByInverseOfAttitude:ReferenceAttitude]`), `deviceMotion.rotationRate`,
  `.gravity`, `.userAcceleration`; else `[MotionManager accelerometerData].acceleration`. Result goes to
  `MessageHandler->OnMotionDetected(Attitude, RotationRate, Gravity, Acceleration, 0)` = keys `Tilt`, `RotationRate`, `Gravity`, `Acceleration`.
  Reference frame: I believe the argument-less `startDeviceMotionUpdates` (default frame); UNKNOWN whether any version passes a frame.
- Whether any UE version reads `GCController.motion`: UNKNOWN.

### 3.3 What this implies

Unreal needs: connect notification delivered **after** its observer exists (3.2), `GCControllerDidBecomeCurrentNotification` + `+current`
(3.1), a fake that survives `-capture` with its state (**[HOST]** it does, 5.1), `productCategory` among the known strings, and
`CMMotionManager` device-motion pull getters including a `CMAttitude` that implements `multiplyByInverseOfAttitude:`.

---

## 4. Native / other games (patterns from Apple's headers and sample code)

**[SDK]** `GCController.h` (class comment) tells developers to adopt **both** access paths: query `[GCController controllers]` and register
for the connect / disconnect notifications. The `current` property comment recommends it for single-player games and says the app
still has to observe changes of the current controller.

Patterns a native (Swift/ObjC, SpriteKit/Metal, emulator front-end) game uses ([MEM] for prevalence):
1. `NotificationCenter.default.addObserver(forName: .GCControllerDidConnect ...)` in `viewDidLoad` + loop over `GCController.controllers()`.
2. `GCController.current` + `.GCControllerDidBecomeCurrent` / `.GCControllerDidStopBeingCurrent` (iOS 14+).
3. **Handlers rather than polling**: `controller.extendedGamepad?.valueChangedHandler = { gamepad, element in ... }` (profile level), or
   `gamepad.buttonA.pressedChangedHandler`, `gamepad.leftThumbstick.valueChangedHandler` (element level), or iOS 16+
   `physicalInputProfile.valueDidChangeHandler`. Requires facts 3 and 4 of 0.1.
4. `controller.motion?.valueChangedHandler` with `motion.sensorsActive = true` when `motion.sensorsRequireManualActivation`.
5. iOS 17+ `controller.input` (`GCControllerLiveInput`, `elementValueDidChangeHandler`, `inputStateAvailableHandler`, `nextInputState()`):
   empty on a snapshot (fact 8).
6. Device gyro: `CMMotionManager.startDeviceMotionUpdates(to: queue) { motion, error in ... }` or
   `startDeviceMotionUpdates(using: .xArbitraryZVertical, to:withHandler:)`, `startGyroUpdates(to:withHandler:)`.

**[SDK]** `GCDevice.h` on `handlerQueue`: it is the queue on which element value-change handlers are submitted; default is the main
queue; setting another queue makes the handlers dispatch asynchronously on that queue.
**[WEB]** Apple's documentation page for `GCControllerDidConnectNotification` states that the system posts it on the main thread
(`https://developer.apple.com/documentation/gamecontroller/gccontrollerdidconnectnotification`).

---

## 5. Measured behaviour of a snapshot `GCController` and of CoreMotion data classes ([HOST], macOS 27.3)

### 5.1 `c = [GCController controllerWithExtendedGamepad]`

| Query | Result |
|---|---|
| class / description | `GCController`, `<GCController 0x... ('MFi' - 0x...)>` |
| `vendorName` | `ExtendedGamepad` |
| `productCategory` (also private `detailedProductCategory`, `[extendedGamepad productCategory]`) | `MFi` |
| `isSnapshot` | YES |
| `isAttachedToDevice` | NO |
| `playerIndex` | `0` (not `GCControllerPlayerIndexUnset`); `setPlayerIndex:-1` then reads `-1` |
| `extendedGamepad` | `GCExtendedGamepad`, "40 elements (31 buttons, 6 axes, 3 dpads)" |
| `microGamepad`, `gamepad` | the **same** `GCExtendedGamepad` object (non-nil) |
| `physicalInputProfile` | identical pointer to `extendedGamepad` |
| `extendedGamepad.controller`, `motion.controller`, `extendedGamepad.device` | all `== c` |
| `motion` | a `GCMotion` (non-nil) |
| `battery`, `haptics`, `light` | nil, nil, nil |
| `handlerQueue` | main queue |
| `input` | `GCControllerLiveInput`, "DeviceInput LIVE, 0 buttons, 0 axes, 0 switches, 0 dpads"; `input.buttons[@"Button A"]` = nil |
| `[GCController controllers].count`, `[GCController current]` | 0, nil (also after writes, also after private `-_becomeCurrent`) |
| `physicalInputProfile.lastEventTimestamp` | stays `0.0` after writes |
| private `isPublished`, `isComponentBased`, `physicalInputProfileName`, `identifier` | NO, NO, `ExtendedGamepad`, nil |

`physicalInputProfile.elements` has 44 keys (all `analog == YES`):
`Back Left Button 0`, `Back Left Button 1`, `Back Right Button 0`, `Back Right Button 1`, `Button A`, `Button B`, `Button Home`,
`Button Menu`, `Button Options`, `Button X`, `Button Y`, `Direction Pad`, `Direction Pad Down/Left/Right/Up`, `Direction Pad X Axis`,
`Direction Pad Y Axis`, `Left Bumper`, `Left Shoulder`, `Left Thumbstick`, `Left Thumbstick Button`, `Left Thumbstick Down/Left/Right/Up`,
`Left Thumbstick X Axis`, `Left Thumbstick Y Axis`, `Left Trigger`, `Paddle 1`, `Paddle 2`, `Paddle 3`, `Paddle 4`, `Right Bumper`,
`Right Shoulder`, `Right Thumbstick`, `Right Thumbstick Button`, `Right Thumbstick Down/Left/Right/Up`, `Right Thumbstick X Axis`,
`Right Thumbstick Y Axis`, `Right Trigger`. Not present: `Button Share`, `Touchpad *`, `Left/Right Side Button`.
Classes: plain buttons `GCControllerButtonInput`; Home/Menu/Options `_GCControllerGestureAwareButtonInput`; dpad directions
`_GCControllerAxisButtonInput`; axes `GCControllerAxisInput`; pads `GCControllerDirectionPad`.
`buttonHome`, `buttonOptions`, `buttonMenu`, `leftThumbstickButton`, `rightThumbstickButton` are all non-nil on the snapshot.
`Left Bumper` is a **separate** element from `Left Shoulder` here (writing one does not change the other): write both.
The grips of the Steam Controller can be delivered on `Paddle 1..4` (SDL maps them, 1.5) and/or `Back Left/Right Button 0/1`.

Writes (with `isSnapshot` YES):
- `-[GCControllerButtonInput setValue:]` clamps to `[0,1]`; `isPressed` became YES at `0.01` and was NO at `0.0001` (threshold between
  them; INFERRED "value > ~0" with a tiny epsilon). **A trigger resting at 1 % reads as pressed: apply the tweak's own trigger dead zone
  before writing.**
- `-[GCControllerDirectionPad setValueForXAxis:yAxis:]` clamps to `[-1,1]`; sets `xAxis`, `yAxis` and the four direction buttons
  (`(0.5, -0.25)` -> `right.value 0.5`, `down.value 0.25`, `left.value 0`). +y is up.
- `Button Home/Menu/Options`, thumbstick buttons, `Paddle n`, `Back * Button n`, bumpers all accept `setValue:`.

Handlers (blocks installed, then values written from the main thread and from a background thread, then the main run loop spun):

| Write | Element handlers (`buttonA.valueChangedHandler`, `.pressedChangedHandler`, `leftThumbstick.valueChangedHandler`) | Profile handlers (`extendedGamepad.valueChangedHandler`, `valueDidChangeHandler`) |
|---|---|---|
| `setValue:` / `setValueForXAxis:yAxis:` directly on the fake | fired, async, on main (never synchronously, even when written on main) | **not fired** |
| `[fake.extendedGamepad setStateFromExtendedGamepad:other.extendedGamepad]` | fired for changed elements, async on main | **fired** once per changed element, async on main |

`isSnapshot` overridden to return NO (isa-swizzled subclass): `setValue:`, `setValueForXAxis:yAxis:`, `setStateFromExtendedGamepad:`,
`-[GCMotion setRotationRate:]` and `setStateFromMotion:` all became **no-ops** (values stayed 0). Returning YES again restored writes.
The check is made through the controller's `-isSnapshot` method at write time.

Other:
- Private `-[GCController setVendorName:]` exists and works (`vendorName` then returns the new string). There is no setter for
  `productCategory` (it comes from the profile); override the getter.
- An isa-swizzled runtime subclass of `GCController` (`objc_allocateClassPair(GCController, ...)` + `object_setClass`) overriding
  `productCategory` works; `isKindOfClass:[GCController class]` stays YES.
- `-[GCController capture]` on the (swizzled, `isSnapshot`-NO) fake returns a **plain** `GCController` snapshot carrying button state and
  motion values (`rotationRate` and `hasRotationRate` preserved) but with `vendorName` back to `ExtendedGamepad` and `productCategory`
  `MFi`. `-[GCExtendedGamepad saveSnapshot]` returns a `GCExtendedGamepadSnapshot` with state. `[extendedGamepad capture]` returns a
  detached `GCExtendedGamepad` whose `.controller` is nil.

### 5.2 The snapshot's `GCMotion`

| Query | Fresh | After |
|---|---|---|
| `hasRotationRate`, `hasAttitude`, `hasAttitudeAndRotationRate` | NO, NO, NO | YES, YES, YES after private `-_setHasRotationRate:YES` and `-_setHasAttitude:YES` |
| `hasGravityAndUserAcceleration` | NO | stays NO (no private setter exists: override the getter) |
| `sensorsRequireManualActivation`, `sensorsActive` | NO, YES | `setSensorsActive:` accepted |
| `gravity`, `userAcceleration`, `acceleration`, `rotationRate` | `(0,0,-1)`, `(0,0,0)`, `(0,0,0)`, `(0,0,0)` | |
| `attitude` | `(0,0,0,0)` (not a valid quaternion) | `setAttitude:` stores what is given: write identity `(x0,y0,z0,w1)` at creation |

- `setRotationRate:` works even while `hasRotationRate` is NO.
- `acceleration` is stored **independently** of `gravity` / `userAcceleration`: after `setGravity:(0,-1,0)` + `setUserAcceleration:(0.5,0,0)`,
  `acceleration` was still `(0,0,0)`; after `setAcceleration:(0.1,0.2,0.3)`, gravity and userAcceleration were unchanged. Set all three.
- `motion.valueChangedHandler`: not fired by `setRotationRate:` (with `hasRotationRate` YES, sensors active); **fired** (async, main) by
  `[fake.motion setStateFromMotion:other.motion]`.
- Units per **[SDK]** `GCMotion.h`: rotation rate rad/s right-hand rule; acceleration "as a scalar multiple of earth's gravitational
  acceleration, G"; `GCQuaternion {double x, y, z, w}`.

### 5.3 Private method inventory worth knowing (names only; [HOST] `class_copyMethodList`)

`GCController` class: `controllers`, `current`, `controllerWithExtendedGamepad`, `controllerWithMicroGamepad`, `snapshotWithProfile:`,
`supportsHIDDevice:`, `startWirelessControllerDiscoveryWithCompletionHandler:`, `stopWirelessControllerDiscovery`,
`shouldMonitorBackgroundEvents`, `setShouldMonitorBackgroundEvents:`, ...
`GCController` instance (selection): `vendorName`, `setVendorName:`, `productCategory`, `detailedProductCategory`, `isSnapshot`,
`isAttachedToDevice`, `playerIndex`, `setPlayerIndex:`, `handlerQueue`, `setHandlerQueue:`, `controllerPausedHandler`,
`setControllerPausedHandler:`, `extendedGamepad`, `microGamepad`, `gamepad`, `physicalInputProfile`, `input`, `motion`, `battery`,
`haptics`, `light`, `capture`, `isPublished`, `setPublished:`, `_becomeCurrent`, `identifier`, `persistentIdentifier`, `sampleRate`,
`initWithProfile:`.
`GCMotion` instance (selection): `_setHasRotationRate:`, `_setHasAttitude:`, `_setRotationRate:`, `_setAcceleration:`, `_setGravity:`,
`_setUserAcceleration:`, `_setAttitude:`, `setStateFromMotion:`, `setSensorsActive:`, `_startDeviceMotionUpdates`, `_stopDeviceMotionUpdates`.
`GCExtendedGamepad` instance (selection): `setStateFromExtendedGamepad:`, `_triggerValueChangedHandlerForElement:queue:`, `saveSnapshot`.
These are private: always guard with `respondsToSelector:` and keep a getter-override fallback.

### 5.4 CoreMotion data classes

Type encodings and behaviour:

| Class / selector | Encoding | Measured |
|---|---|---|
| `-[CMLogItem initWithTimestamp:]` | `@24@0:8d16` | |
| `-[CMGyroData initWithRotationRate:andTimestamp:]` | `@36@0:8{?=fff}16d28` | argument is 3 **floats in deg/s**: passing `(1.5, 2.5, 3.5)` gave `rotationRate` = `(0.0261799, 0.0436332, 0.0610865)` rad/s (x pi/180); timestamp kept |
| `-[CMAccelerometerData initWithAcceleration:andTimestamp:]` | `@36@0:8{?=fff}16d28` | 3 floats in g, returned unchanged; `copy` and `release` fine |
| `-[CMAttitude initWithQuaternion:]`, `-setQuaternion:` | `@48@0:8{?=dddd}16` | 4 doubles in **(w, x, y, z)** order: passing `(0.1, 0.2, 0.3, 0.9274)` gave public `quaternion` `{x 0.2, y 0.3, z 0.9274, w 0.1}`. `roll/pitch/yaw`, `copy`, `multiplyByInverseOfAttitude:` work (attitude times its own inverse = identity) |
| `-[CMDeviceMotion initWithDeviceMotion:internal:timestamp:]` | `@136@0:8{?={?=dddd}{?=fff}{?=fff}{?=fff}iBBBfBBi}16{?=f{?=fff}ff}104d128` | private struct layout: quaternion(4 d), 3 x float3, int, 3 BOOL, float, 2 BOOL, int; then a second struct; field meanings UNKNOWN - do not use |
| `[[CMDeviceMotion alloc] init]` then a base getter (`gravity`) | | **process crashed** |
| runtime subclass of `CMDeviceMotion` overriding getters, `alloc/init`, call overrides, `release` | | works, base `dealloc` survives, `isKindOfClass:[CMDeviceMotion class]` YES |
| `[[CMGyroData alloc] init]`, `release` | | works |

Public getter encodings: `rotationRate`, `gravity`, `userAcceleration`, `acceleration` = `{?=ddd}16@0:8`; `attitude` = `@16@0:8`;
`quaternion` = `{?=dddd}16@0:8`; `rotationMatrix` = `{?=ddddddddd}16@0:8`; `timestamp` = `d16@0:8`.

`CMMotionManager` exists as a class on macOS with the full selector set (`gyroData`, `deviceMotion`, `isGyroAvailable`, `isGyroActive`,
`isDeviceMotionAvailable`, `isDeviceMotionActive`, `gyroUpdateInterval`, ...; class methods `authorizationStatus`,
`availableAttitudeReferenceFrames`), so the selectors in section 7.2 are real instance methods and can be swizzled by name.
Behaviour on iPadOS (argument conventions above included): INFERRED identical, verify on device.

---

## 6. Prior art for faking a controller inside a process

| Project | Technique | Source | Relevance / pitfalls |
|---|---|---|---|
| MFiWrapper (meancoot) | Not a GCController fake: per its README it is a Substrate tweak loaded into the **BTServer** daemon that rewrites HCI packets so DualShock 4 / Wii pads pair as supported devices. | [WEB] `https://github.com/meancoot/MFiWrapper` | Needs a jailbreak (daemon injection). Not applicable under LiveContainer. |
| VirtualGameController (robreuss) | Source-level drop-in **wrapper** around Apple's GCController API (README's own description); the game must be recompiled against it; README lists GCController-compatible snapshots and device motion as features. | [WEB] `https://github.com/robreuss/VirtualGameController` | Confirms that a wrapper must present every profile + motion; not an injection technique. |
| `GCVirtualController` (Apple, iOS 15+) | Official on-screen controller; `connectWithReplyHandler:` makes a real `GCController` appear in `+controllers` and posts the connect notification; iOS 17 added `setValue:forButtonElement:` / `setPosition:forDirectionPadElement:`. | [SDK] `GCVirtualController.h:69-106`; Apple forum note that its vendorName is "Apple Touch Controller" ([WEB] `https://developer.apple.com/forums/thread/691677`) | A tempting alternative carrier (a *published* controller driven programmatically, with the on-screen UI `hidden`, [SDK] `GCVirtualControllerConfiguration.hidden` iOS 17). Pitfalls: it owns a view / touch overlay, elements limited to the configured set, no motion, vendorName fixed, games filter on "Apple Touch Controller". Whether a hidden virtual controller reports as `+current`: UNKNOWN. Keep as plan B only. |
| "Controllers for All", nControl (jailbreak) | Present DualShock / Xbox / Switch pads as MFi controllers to all apps. | [WEB] only product descriptions (`https://getsileo.app/2019/09/28/ncontrol`); mechanism **UNKNOWN** (closed source). [MEM]: they inject into each app and hook GameController so that `+controllers` returns their own `GCController` subclasses and they post the connect notification; unverified. | Known user-visible pitfall from reviews: reconnect handling. |
| PlayCover / PlayTools (macOS) | Maps keyboard/mouse to touches and passes real controllers through; I found no evidence that it fabricates `GCController` objects. | [WEB] search only; UNKNOWN | - |
| Virtual HID device (`IOHIDUserDevice`) | A user-space HID gamepad that the system's GameController daemon would pick up as a real controller (all engines, `controller.input` included). | [SDK] `GCSyntheticDeviceKeys.h` documents that GameController itself creates synthetic HID devices | Requires an entitlement that a sideloaded LiveContainer guest does not have ([MEM]); not available non-jailbroken. |
| Snapshot-controller injection (this design) | `controllerWithExtendedGamepad` + hooked `+controllers` / notifications. | No public implementation found. All behaviour in section 5 was measured for this spec. | Pitfalls found: facts 2-8 of 0.1. |

---

## 7. Prioritised hook list

Conventions: "fake" = the isa-swizzled snapshot instance; "staging" = a second, never-published snapshot used as the write buffer.
All class-method hooks are method swizzles on the real `GCController` / `CMMotionManager` classes (hooking library: see spec 06).
Instance behaviour of the fake is changed by **isa-swizzling the one instance** to a private runtime subclass, so real controllers are
untouched.

### 7.1 GameController

**MUST**

| # | Hook / action | Why (who needs it) |
|---|---|---|
| G1 | `+[GCController controllers]`: return `orig` plus the fake while published (same object every time, stable order: real controllers first unless the fake is `current`; make the order a config flag). | SDL init enumeration (`SDL_mfijoystick.m:787`); Unity polls it every frame (2.1); Apple's recommended pattern (4). |
| G2 | Post `GCControllerDidConnectNotification` / `GCControllerDidDisconnectNotification`, `object` = fake, via `[NSNotificationCenter defaultCenter]`, on the main thread, list updated **before** the post. | SDL observers (`:802-829`); Unreal relies on it exclusively (3.2 [MEM]); native games. |
| G3 | `+[GCController current]`: return the fake when it was the most recently actuated controller (or when no real controller exists); post `GCControllerDidBecomeCurrentNotification` (object = fake) right after connect and whenever the fake takes over from a real pad, and `GCControllerDidStopBeingCurrentNotification` when it loses that role or disconnects. | Unreal 5 default configuration (`IOSInputInterface.cpp:155`, 3.1); native single-player games (4). |
| G4 | Fake object = `[GCController controllerWithExtendedGamepad]`, retained forever, `object_setClass` to a private subclass overriding: `productCategory`, `vendorName` (or call `setVendorName:` once), `isSnapshot` (see G5), `isAttachedToDevice` -> NO, `capture` (G8), `debugDescription`/`description` (optional). At creation: `playerIndex = GCControllerPlayerIndexUnset`, attitude = identity. | Fact 1; identity strings (section 9); **[HOST]** defaults (`ExtendedGamepad` / `MFi` / playerIndex 0). |
| G5 | `isSnapshot` policy: return YES while the tweak itself is writing (flag set around the write on the main thread), otherwise the configured public answer. Default public answer: **YES** (simplest, nothing found that rejects snapshots); NO only as an option. | Fact 2: writes are gated on it. SDL / Unity legacy / UE do not read it (1.2, 2.1, 3). |
| G6 | State push on the main thread: write the decoded report into the **staging** snapshot with element setters, then `[fake.extendedGamepad setStateFromExtendedGamepad:staging.extendedGamepad]`. | Only this path fires profile-level handlers (fact 3) as well as element handlers; polling engines read the same values. |
| G7 | Motion on the fake: force `hasRotationRate`, `hasAttitude`, `hasAttitudeAndRotationRate`, `hasGravityAndUserAcceleration` -> YES (private `_setHasRotationRate:` / `_setHasAttitude:` if they respond, plus getter overrides on a swizzled `GCMotion` subclass instance), `sensorsRequireManualActivation` -> NO; push with staging motion (`setRotationRate:`, `setAcceleration:`, `setGravity:`, `setUserAcceleration:`, `setAttitude:`) then `[fake.motion setStateFromMotion:staging.motion]`. Honour `sensorsActive` (SDL toggles it, `:1485`; it gates SDL's read at `:1156`). | SDL gyro (`:901-905, 1154-1170`); old Unity joystick axes 15-27 (2.1); native `motion.valueChangedHandler` (fact 6). |

**SHOULD**

| # | Hook / action | Why |
|---|---|---|
| G8 | `-capture` on the fake: call `orig`, then give the copy the same identity (`setVendorName:` + isa-swizzle to a subclass that overrides `productCategory`). | Unreal polls captures (3.2 [MEM]); **[HOST]** capture resets identity. |
| G9 | `controllerPausedHandler`: on the Menu/Start button **down edge**, if `fake.controllerPausedHandler != nil`, call it with the fake on `fake.handlerQueue` (in addition to setting `Button Menu`). | Old Unity gets Pause only this way (2.1); UE4 (3.2); old SDL path (`:887-897`). INFERRED that the property is a plain stored block on a snapshot (getter/setter exist, 5.3). |
| G10 | Observe new observers: hook `-[NSNotificationCenter addObserverForName:object:queue:usingBlock:]` and `-addObserver:selector:name:object:` only to *record* registrations whose name is `GCControllerDidConnectNotification` (and `DidBecomeCurrent`), for the late-observer replay of section 8. | Timing. |
| G11 | `+[GCController startWirelessControllerDiscoveryWithCompletionHandler:]`: call through; additionally (optional) use it as a "the engine is ready for controllers" signal for section 8. | UE calls it at start-up (3.2 [MEM]). |
| G12 | De-duplicate a natively exposed pad: in G1 (and by swallowing its notifications, or simply by not publishing the fake) handle real controllers whose `vendorName hasPrefix:@"Steam Controller"`. Config: `prefer = fake | native`. | Fact 13. Native product category and element set: UNKNOWN. |
| G13 | Write duplicate aliases: both `Left Shoulder` and `Left Bumper` (and right); grips on `Paddle 1..4` **and** `Back Left/Right Button 0/1`. | **[HOST]** separate elements on a snapshot; SDL maps paddles (`:1703-1710`). |
| G14 | Apply a trigger dead zone before writing (`isPressed` flips at about 0.01). | **[HOST]** 5.1. |

**NICE**

| # | Hook / action | Why |
|---|---|---|
| G15 | `battery`: return an object answering `batteryLevel` (float 0..1) and `batteryState` (`GCDeviceBatteryStateDischarging/Charging/Full`). `GCDeviceBattery` has no public initialiser: runtime subclass with overridden getters (INFERRED workable, untested). | SDL power info (`:1173-1195`). nil is acceptable. |
| G16 | `haptics`: leave nil. SDL then reports no rumble (`:924-932, 1407`). A fake `GCDeviceHaptics` must hand out real `CHHapticEngine`s; out of scope. | - |
| G17 | `light`: leave nil. | SDL `:918-922`. |
| G18 | `-[GCController input]` for iOS 17 `GCControllerLiveInput` users. | Fact 8; no known way to populate it: **UNKNOWN**. Log when a game calls it (diagnostic hook). |
| G19 | UIKit focus/press events (`UIPressTypeMenu`, arrows, select) that real controllers also generate when `GCSupportsControllerUserInteraction` is set (LiveContainer's Info.plist sets it true, **[LC]** `LiveContainer/Info.plist:70-71`). | Menu navigation in UIKit-based launch screens. Not needed by the engines above. |

### 7.2 CoreMotion (`CMMotionManager`, all instance methods unless noted; keep state **per manager instance**, e.g. associated object)

**MUST**

| # | Selector(s) | Behaviour while the controller IMU is the source | Who calls it |
|---|---|---|---|
| C1 | `isGyroAvailable`, `isDeviceMotionAvailable` | YES | SDL (`SDL_coremotionsensor.m:53`), Unity, UE [MEM] |
| C2 | `startGyroUpdates`, `stopGyroUpdates`, `isGyroActive`, `gyroData` | mark active; `gyroData` returns nil until active (as the real API), then a `CMGyroData` with the latest rate and a timestamp | SDL (`:130, :160`), Unity (2.1) |
| C3 | `startDeviceMotionUpdates`, `startDeviceMotionUpdatesUsingReferenceFrame:`, `stopDeviceMotionUpdates`, `isDeviceMotionActive`, `deviceMotion` | same pattern; returned object answers `attitude` (a real `CMAttitude`), `rotationRate`, `gravity`, `userAcceleration`, `timestamp` | Unity (2.1), UE [MEM] |
| C4 | `startGyroUpdatesToQueue:withHandler:`, `startDeviceMotionUpdatesToQueue:withHandler:`, `startDeviceMotionUpdatesUsingReferenceFrame:toQueue:withHandler:` | store queue + copied block; on every IMU sample (rate-limited to the manager's interval) `[queue addOperationWithBlock:^{ handler(data, nil); }]`; the pull getters work too | native games (4) |
| C5 | `gyroUpdateInterval` / `setGyroUpdateInterval:`, `deviceMotionUpdateInterval` / `setDeviceMotionUpdateInterval:` | store and return; `0` (old Unity passes 0.0 first, 2.1) means "every sample" | Unity, UE (`0.02` [MEM]) |

**SHOULD**

| # | Selector(s) | Behaviour | Why |
|---|---|---|---|
| C6 | `isAccelerometerAvailable`, `startAccelerometerUpdates`, `startAccelerometerUpdatesToQueue:withHandler:`, `stopAccelerometerUpdates`, `isAccelerometerActive`, `accelerometerData`, `accelerometerUpdateInterval` | Config `accelSource = device (default) | controller`. With `device`, call through untouched. | SDL (`:127, :145`), Unity `Input.acceleration` (handler form), UE fallback. Many games use the raw accelerometer for screen tilt / shake, where the tablet's own sensor is the right answer. |
| C7 | `attitudeReferenceFrame`, `+[CMMotionManager availableAttitudeReferenceFrames]` | report the frame passed to start (default `CMAttitudeReferenceFrameXArbitraryZVertical` = `1 << 0`, **[SDK]** `CMAttitude.h:68-73`); available = `XArbitraryZVertical | XArbitraryCorrectedZVertical` at least | completeness |
| C8 | `+[CMMotionManager authorizationStatus]` | return authorised while overriding. New in iOS 27.2 (**[SDK]** `CMMotionManager.h:100`); enum values: read `CMAuthorization.h` (not read here: UNKNOWN). When `accelSource = device` let the real answer through. | a 27.2+ game may refuse to start motion otherwise. LiveContainer declares `NSMotionUsageDescription` (**[LC]** `LiveContainer/Info.plist:190`). |
| C9 | A master switch `gyroSource = controller | device` re-evaluated on connect/disconnect: when the pad is not connected (or the user turned the feature off) every hook calls through to the original implementation. Do **not** call the original start methods while overriding (avoids the 27.2 permission prompt and wasted power), but remember the request so it can be replayed to the real manager when falling back. | correctness on disconnect |

**NICE**

| # | Selector(s) | Behaviour |
|---|---|---|
| C10 | `CMDeviceMotion` extras: `magneticField` (accuracy `CMMagneticFieldCalibrationAccuracyUncalibrated`, field 0), `heading` (-1 / 0), `sensorLocation` (default) | so that code touching them does not crash on the fabricated object (base getters crash, 5.4) - therefore **override every public getter** of `CMDeviceMotion` in the subclass, including `copyWithZone:`, `isEqual:`, `description`, `encodeWithCoder:` |
| C11 | Magnetometer API (`startMagnetometerUpdates`, `magnetometerData`, ...) | call through |
| C12 | `deviceMotionBody` (iOS 27.0, **[SDK]** `CMMotionManager.h:343`), `showsDeviceMovementDisplay` | call through / ignore |
| C13 | `CMHeadphoneMotionManager`, `UIAccelerometer`, WebKit `DeviceMotionEvent` | not hooked |

Fabricating the data objects (from 5.4):
- `CMGyroData`: `[[CMGyroData alloc] initWithRotationRate:(struct{float x,y,z;}){deg/s} andTimestamp:t]` if it responds, else a runtime
  subclass overriding `rotationRate` and `timestamp`. **The private initialiser takes degrees per second.**
- `CMAccelerometerData`: `initWithAcceleration:andTimestamp:` (float x3, g).
- `CMAttitude`: `[[CMAttitude alloc] initWithQuaternion:(struct{double w,x,y,z;}){...}]` gives a fully functional attitude (`roll`, `pitch`,
  `yaw`, `rotationMatrix`, `quaternion`, `multiplyByInverseOfAttitude:`, `copy`). Create a **new** instance per `deviceMotion` read: games call
  `multiplyByInverseOfAttitude:` which mutates the receiver.
- `CMDeviceMotion`: runtime subclass, instance from `[[Sub alloc] init]`, all getters overridden, values stored in an associated object or
  in extra ivar bytes (`objc_allocateClassPair(cls, name, extraBytes)` is for class data; use `class_addIvar` before registering).
- Timestamps: `CMLogItem.timestamp` is "time since boot" in seconds ([MEM]); use `NSProcessInfo.processInfo.systemUptime` captured when the
  BLE report arrived. Unity forwards `data.timestamp` to `UnityDidAccelerate` (2.1).

---

## 8. Timing: being in `+controllers` before the first enumeration AND notifying after the observer exists

### 8.1 What the real framework does (the behaviour to imitate)

[MEM] + **[SDL]** comment `SDL_mfijoystick.m:786`: for a pad that is already paired when the app starts, `+controllers` is empty for the
first moments of the process; the framework then connects to its daemon and posts `GCControllerDidConnectNotification` on the main
thread, by which time `+controllers` contains the pad. Engines are therefore written to cope with "empty at init, notification a
little later" (SDL: both paths; Unreal: notification only; Unity legacy: polling). The invariant every engine relies on is only:

> **When the connect notification is delivered, `+controllers` already contains the object; and a controller that is in
> `+controllers` at the time an engine enumerates will not *also* be announced to that same engine later.**

### 8.2 Constraints from LiveContainer (spec 06)

The tweak constructor runs on the main thread inside the `dlopen` of the guest executable, **before** guest `main()` /
`UIApplicationMain`; the main queue is not being serviced yet; guest frameworks' `+load` / static constructors have already run.
So hooks installed in the constructor precede every engine's controller code (engines initialise from `main` onwards).

### 8.3 Algorithm

State (all mutated on the main thread only): `published` (BOOL), `enumeratedSincePublish` (BOOL), `observers` (list of recorded
connect-observer registrations from G10, each with a `notified` flag).

1. **Constructor:** install G1, G3, G10, G11 and the CoreMotion hooks. Create nothing that needs the run loop.
   Start BLE according to spec 06's rules.
2. **Earliest publish time** = first main-queue turn after `UIApplicationDidFinishLaunchingNotification` (INFERRED safe point: UIKit is
   up; Unity/Unreal/SDL have created or are about to create their input back ends). Create the fake + staging objects here (main thread).
3. **Publish** (main thread, one uninterrupted block) when `earliest publish time reached && (controller link is up || presentAtLaunch)`:
   1. `published = YES; enumeratedSincePublish = NO;` (from now on G1 returns the fake and sets `enumeratedSincePublish = YES` on every call).
   2. `[[NSNotificationCenter defaultCenter] postNotificationName:GCControllerDidConnectNotification object:fake];` then mark every
      recorded observer `notified = YES`.
   3. Make the fake current: post `GCControllerDidBecomeCurrentNotification` (object = fake) if no real controller is current.
4. **Late observer** (G10 sees a new connect-observer while `published`): if `enumeratedSincePublish == NO`, deliver the connect
   notification **to that observer only**, asynchronously: block observers -> run the block with
   `[NSNotification notificationWithName:GCControllerDidConnectNotification object:fake]` on the observer's queue
   (`queue == nil` -> main queue); selector observers -> `performSelector` on the main thread. Then the "did become current" one
   the same way if such an observer is registered later. If `enumeratedSincePublish == YES`, deliver nothing (the engine that just
   registered has, in every engine studied, enumerated first: SDL `:787` precedes `:802`).
   Rationale: SDL tolerates duplicates (`containsObject:`), Unity legacy has no observer, but Unreal may allocate a second slot on a
   duplicate (3.2 [MEM]); and Unreal does not enumerate, so it must get the targeted delivery. This rule gives each of the three
   exactly one announcement in every ordering.
5. **Unpublish** (link lost for longer than a debounce, e.g. 2 s; value is a PROPOSAL): main thread: neutral state push,
   `DidStopBeingCurrent` if current, `published = NO`, then post `GCControllerDidDisconnectNotification` (object = fake). Reconnect =
   step 3 again with the **same** fake object (engines key on pointer identity: SDL `unique_id = &data->controller`, `:405-407`).
6. **`presentAtLaunch` option** (default OFF; PROPOSAL): publish at step 2 even without a link, with neutral values, for games that
   enumerate exactly once and have no hot-plug support. The cost is a phantom "controller connected" UI.
7. **Manual re-announce**: a debug action that runs step 5 then step 3, for the residual race in step 4.

Residual race (documented, not solved): an engine thread that calls `+controllers` (sees the fake), and whose *own* observer is
registered later, while a *different* component registered an observer in between. Not observed in any engine studied.

### 8.4 Orientation pitfall for the CoreMotion path (INFERRED, validate on device)

Engines treat `CMMotionManager` data as fixed to the **device body** and re-map it by interface orientation themselves (Unity:
`UnityReorientVector3` / `UnityReorientQuaternion`, 2.1 [WEB]; UE: its own orientation handling [MEM]). CoreMotion's device frame is
+x to the right edge, +y to the top edge, +z out of the screen, in **portrait**. The tweak must therefore first express the controller
IMU in a virtual *screen* frame (x right, y up, z towards the player) and then rotate that into the portrait device frame for the
current `UIWindowScene.interfaceOrientation`, so that the engine's own re-mapping brings it back:

| interfaceOrientation | device-frame vector from screen-frame `(sx, sy, sz)` |
|---|---|
| Portrait | `( sx,  sy, sz)` |
| PortraitUpsideDown | `(-sx, -sy, sz)` |
| LandscapeRight (home indicator on the right, device top points left) | `( sy, -sx, sz)` |
| LandscapeLeft (home indicator on the left, device top points right) | `(-sy,  sx, sz)` |

The same rotation applies to rotation rate, gravity and user acceleration; the attitude quaternion must be pre-multiplied by the
corresponding rotation about z. This table is my derivation, not taken from any source: test all four orientations.
`GCMotion` data is **not** re-oriented by engines (SDL forwards it per 1.4); it stays in the controller's own frame.

---

## 9. Identity strings

Facts that constrain the choice:
- SDL: `productCategory` decides PS/Xbox; `vendorName` prefix decides Steam; `GamePad-` prefix + Xbox category is rejected (1.3).
- Unity Input System: `product` (INFERRED = `vendorName`) must equal exactly `Xbox Wireless Controller`, `DUALSHOCK 4 Wireless Controller`,
  `DualSense Wireless Controller` or `Pro Controller` for a specific layout; anything else is the generic `iOSGameController`
  gamepad, which works (2.2).
- Unity legacy: name is only embedded in the joystick-name string (2.1).
- Unreal: `productCategory` among `Xbox One` / `DualShock 4` / `DualSense` selects glyphs; other values are generic (3.2 [MEM]).
- The controller has ABXY in the Xbox arrangement (see spec 03/04 for the physical layout), so Xbox glyphs are the truthful ones.
- Games that expose "controller gyro" UI usually tie it to PlayStation identities, because Xbox pads have no IMU ([MEM]).

Recommended profiles (config key `identity`, switchable per game):

| Profile | `vendorName` | `productCategory` | Use |
|---|---|---|---|
| `xbox` (**default**) | `Xbox Wireless Controller` | `Xbox One` | Best button/glyph compatibility in Unity (XInput layout), Unreal, SDL (seen as "Xbox One Elite 2 Controller" `0x045e:0x0b05`, paddles mapped). Gyro still present on `GCMotion` and through `CMMotionManager`. |
| `dualsense` | `DualSense Wireless Controller` | `DualSense` | For titles that only enable controller-gyro features for PlayStation pads. SDL: `0x054c:0x0ce6`. Risk: code that casts the profile to `GCDualSenseGamepad` or expects `Touchpad Button` / adaptive triggers (the snapshot profile is a plain `GCExtendedGamepad` without those elements): UNKNOWN per game. A/B glyphs become Cross/Circle. |
| `steam` | `Steam Controller` | `MFi` | Truthful. SDL: `0x28de:0x1302` + type STEAM (hidden if the app's own HIDAPI Steam driver is active). Unity: generic layout. What Apple's native support reports exactly (full vendorName, category): UNKNOWN, so this may not equal the native identity. |
| `mfi` | `Steam Controller (MFi)` or any neutral name not matching the prefixes in 1.3 | `MFi` | Most generic: SDL `0x05ac:0x0004`, generic everywhere. |

Never: a vendorName beginning `GamePad-`; a nil vendorName (SDL then falls back to the category, Unity `snprintf("%s")` of a nil
`UTF8String` is undefined [MEM]); `NVIDIA Controller`, `Stadia`, `Backbone One` prefixes (SDL special cases, 1.3).
`isAttachedToDevice` = NO (Unity prints "wireless"). `playerIndex` = `GCControllerPlayerIndexUnset` initially, then store what the
game sets (SDL `:746, :1512`, UE [MEM]).

---

## 10. Threading requirements

| Topic | Requirement | Basis |
|---|---|---|
| Creating the fake / staging objects, every write, every `setState...` | main thread only | handlers are dispatched to `handlerQueue` (default main) anyway (fact 4); keeps one writer; `isSnapshot` write-window flag needs a single writer |
| Connect / disconnect / current notifications | post on the main thread | Apple doc says the system posts it on the main thread [WEB]; SDL's `queue:nil` blocks then run on main and take only a spinlock (`SDL_mfijoystick.m:802-829`); UE uses an explicit queue so the posting thread does not matter to it (3.1) |
| Element / profile / motion handlers | let the framework dispatch them (never call them inline from the BLE queue). A game that set `controller.handlerQueue` gets them on its queue | **[SDK]** `GCDevice.h`; **[HOST]** tested for the default queue only (custom queue: INFERRED) |
| `controllerPausedHandler` (G9) | `dispatch_async(fake.handlerQueue, ...)` | consistency with the above |
| Engine polling threads | SDL: event-pump thread (`SDL_events.c:1540-1550`), normally main. Unity legacy: once per frame on Unity's main loop thread ([MEM]: the UI main thread). Unreal: game thread, **not** the main thread ([MEM]). So `+controllers`, `+current`, element getters, `-capture`, and all `CMMotionManager` getters can be called from a non-main thread concurrently with main-thread writes. | hooks G1/G3 must be thread-safe (read immutable snapshot arrays / atomics); element values are single floats written on main (benign tearing between elements within one frame is possible: UNKNOWN whether `setStateFromExtendedGamepad:` is atomic) |
| `CMMotionManager` pull getters | protect the latest-sample struct with `os_unfair_lock` (or a seqlock); build the returned ObjC object inside the getter on the caller's thread | Unity/SDL/UE poll from their own threads |
| `CMMotionManager` handler variants | `[queue addOperationWithBlock:]` on the `NSOperationQueue` the game passed (Unity legacy passes a private queue, 2.1) | API contract |
| BLE delegate queue -> consumers | BLE callback: parse, store under the lock (CoreMotion path is done here, lowest latency), then **coalesced** `dispatch_async(dispatch_get_main_queue())` for the GameController push (at most one pending block; push the newest state). | Engines poll at frame rate; do not queue hundreds of main-thread blocks per second |
| Button edges shorter than one frame | with coalescing a press+release inside one main-queue turn would vanish. Keep a per-button "pressed since last push" latch so a tap is visible for at least one push. | INFERRED from the coalescing design |
| Before `UIApplicationMain` | no reliance on main-queue blocks running until the app run loop starts (spec 06) | **[LC]** |

---

## 11. Surprises and contradictions with the assignment's assumptions

1. "Fake GCController" should be a **real snapshot instance**, and the SDK's own writable-snapshot API has three traps (write gate on
   `isSnapshot`, profile handlers only via `setState...`, motion capabilities off by default). None is documented in the headers beyond
   the remark that writes to elements of a non-snapshot controller are rejected (**[SDK]** `GCController.h`, Snapshot category).
2. The assumption that hooking `+controllers` plus a connect notification is enough is wrong for Unreal 5: `+current` and
   `GCControllerDidBecomeCurrentNotification` are used by default (3.1).
3. Unity legacy does not use the connect notification at all; it polls `+controllers` every frame (2.1). Unity Input System cannot carry
   controller motion (2.2). So for Unity titles the gyro **must** go through `CMMotionManager`.
4. Apple's GameController already knows a "Steam Controller" according to SDL (fact 13) and SDL can talk BLE to it by itself (fact 14).
   The 27.3 SDK headers have no Steam-specific product category. `+[GCController supportsHIDDevice:]` exists as a class method on macOS
   27.3 (**[HOST]**) although SDL guards it with `@available(macOS 27.4, *)` (`SDL_mfijoystick.m:1748-1750`) and the iOS 27.3 headers do
   not declare it.
5. `controller.input` (iOS 17 API) is empty on snapshots (fact 8).
6. A snapshot answers `microGamepad` and the deprecated `gamepad` with the extended profile object, `playerIndex` starts at 0.
7. On a snapshot every element is `analog`, `Left Bumper` is distinct from `Left Shoulder`, and `Paddle 1-4` / `Back * Button 0-1` exist,
   which makes SDL classify an "Xbox One" fake as an Elite Series 2.
8. `CMMotionManager.authorizationStatus` is new in iOS 27.2: device motion now has an authorisation state.
9. Private CoreMotion initialisers use different units/orders from the public getters (deg/s floats; quaternion w-first).
10. LiveContainer's host `Info.plist` already declares `GCSupportedGameControllers` (DirectionalGamepad, ExtendedGamepad, MicroGamepad) and
    `GCSupportsControllerUserInteraction` (**[LC]** `LiveContainer/Info.plist:55-71`, `LiveProcess/Info.plist:20-33`), so the real
    framework is fully active in guests; the fake coexists with real pads.

## 12. UNKNOWN list

- Which Apple OS versions / transports expose the 2026 Steam Controller natively through GameController, its exact `vendorName`,
  `productCategory`, element set, and whether it carries motion. Whether a native connection and the tweak's CoreBluetooth connection
  can coexist.
- Unreal: every [MEM] item in 3.2 (initial enumeration or not, duplicate handling in `HandleConnection`, capture-based polling,
  `CMMotionManager` interval / reference frame, any use of `GCMotion`).
- Unity: the native iOS back end of the new Input System (discovery, thread, which `CMMotionManager` calls); trampolines newer than
  the one fetched (2.1).
- How to populate `GCControllerLiveInput` (`controller.input`) for a fake.
- Whether `-[GCController isSnapshot]` is checked by any shipping game.
- iPadOS behaviour of everything tagged **[HOST]** (measured on macOS 27.3 only), especially the private selectors of 5.3 / 5.4 and
  the `isPressed` threshold.
- Whether a custom `handlerQueue` is honoured for snapshot writes; whether `setStateFromExtendedGamepad:` is atomic for concurrent readers.
- The axis convention Apple uses for `GCMotion` on real pads (SDL swaps the gyro to (x, z, -y) but only negates the accelerometer,
  1.4), hence the correct default mapping of controller axes into `GCMotion`. Make it configurable; start from SDL's gyro convention.
- Enum values of `CMAuthorizationStatus` (header not read) and whether a 27.2+ game is blocked when the real status is "denied".
- Mechanism used by Controllers-for-All / nControl; whether PlayTools fabricates controllers.
- Behaviour of two `CBCentralManager`s (the tweak's and SDL's `HIDBLEManager`) driving the same peripheral in one process.
- `GCDeviceBattery` subclass fabrication (G15) and `GCVirtualController` as an alternative carrier (section 6): untested.
