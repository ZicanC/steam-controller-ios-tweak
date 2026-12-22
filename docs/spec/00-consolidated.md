# 00 - Consolidated, cross-checked spec (authoritative for implementation)

Cross-check of specs 01-08 against the reference sources. Where this file and a numbered spec
disagree, **this file wins**; the numbered specs remain the place for long tables (full command /
setting enums: 02 section 2-3, 05 section 1.2; full SDK API surface: 07 section 2; engine call
patterns: 08 sections 1-3; LiveContainer internals: 06).

Nothing in `refs/` was built, run or modified. Two throw-away checks were written and run on this
Mac only (macOS 27.3, not iOS): `scratch/00-consolidated/xcheck.m` (GameController / CoreMotion
claims of 07 and 08), `scratch/00-consolidated/offs.c` (struct offsets, `clang -fsyntax-only`),
`scratch/00-consolidated/fusion_check.py` (sign check of the fusion recipe in 5.6).

## 0. Legend, aliases, authority

Tags: **SRC** = I opened the cited lines myself. **XCHK** = observed in my own macOS run.
**INFERRED** = deduction, not stated by any source. **UNKNOWN** = only real hardware can tell.
**DECISION** = design choice made here where specs disagreed.

| Alias | File |
|---|---|
| HIDM | `refs/SDL/src/hidapi/ios/hid.m` |
| TRI | `refs/SDL/src/joystick/hidapi/SDL_hidapi_steam_triton.c` |
| STR | `refs/SDL/src/joystick/hidapi/steam/controller_structs.h` |
| CON | `refs/SDL/src/joystick/hidapi/steam/controller_constants.h` |
| SJAVA | `refs/SDL/android-project/app/src/main/java/org/libsdl/app/HIDDeviceBLESteamController.java` |
| SMGR | `refs/SDL/android-project/app/src/main/java/org/libsdl/app/HIDDeviceManager.java` |
| MFI | `refs/SDL/src/joystick/apple/SDL_mfijoystick.m` |
| SCM | `refs/SDL/src/sensor/coremotion/SDL_coremotionsensor.m` |
| LNX | `refs/linux/hid-steam.c` |
| BHM | `refs/SteamController-Android/app/src/main/java/com/steamcontroller/android/bt/BluetoothHidManager.kt` |
| SLH / SLC | `refs/SteamlessController/src/steam/SteamController.h` / `.cpp` |
| LC/ | `refs/LiveContainer/` |
| SDK/ | `/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS27.3.sdk/System/Library/Frameworks/` |

Authority order used to settle conflicts (DECISION): (1) Valve code that drives this controller
through CoreBluetooth = HIDM + TRI + STR/CON; (2) Valve kernel driver LNX; (3) SJAVA (Valve, Android
GATT); (4) SteamlessController hardware measurements; (5) SteamController-Android (useful only for
"what a GATT client observes"; its BLE command path is a record of failures, 02 section 0);
(6) OpenSteamController.

Names (SRC): SDL "Triton" (`TRITON_BLE_PID 0x1303`, HIDM:66), Linux "Ibex" (`STEAM_QUIRK_IBEX`,
LNX:62; BLE entry LNX:2756-2760), Android app "SC2026". VID `0x28DE` (HIDM:64). PIDs `0x1302`
wired, `0x1303` BLE, `0x1304` Proteus puck, `0x1305` Nereid (`refs/SDL/src/joystick/usb_ids.h:196-199`).
Product string "Steam Controller" (TRI:479, HIDM:958). Bluetooth name starts with `"Steam Ctrl"`
(SJAVA:705, SMGR:548); full name UNKNOWN.

---

## 1. Transport: GATT map (SRC unless tagged)

All UUIDs have the suffix `-1735-4313-B402-38567131E5F3`.

| UUID prefix | Role | Value on the characteristic | Source |
|---|---|---|---|
| `100F6C32` | Valve vendor **service** | - | HIDM:77, SJAVA:60, BHM:27 |
| `100F6C7A` | input report **0x45**, notify | 45 bytes, layout A (section 4.2) | HIDM:81, 752-758; SJAVA:62 |
| `100F6C7C` | input report **0x47**, notify | 45 bytes, layout B (section 4.3) | HIDM:82, 759-765; SJAVA:63 |
| `100F6C34` | **feature report / command** channel, read + write | `[cmd, len, payload, zero pad]`, no report id | HIDM:85, 635; SJAVA:64, 759-761 |
| `100F6C78` | battery report 0x43, notify | 14 bytes | BHM:52-53 (observed), size = `TritonBatteryStatus_t` STR:687-697; UUID by formula (INFERRED) |
| `100F6CB5` | output report 0x80 haptic rumble, write | 9 bytes | formula (below) + STR:162-173 |
| `100F6CB6` / `B7` / `B8` / `B9` / `BA` | output reports 0x81 pulse (7 B) / 0x82 command (3 B) / 0x83 LFO (9 B) / 0x84 sweep (8 B) / 0x85 script (3 B) | body without id | formula + STR:176-232 |
| `100F6C79` | report 0x44, notify, 5 bytes, meaning UNKNOWN | `01 02 00 00 00` / `00 02 00 00 00` seen | BHM:48-50 |
| `100F6C33` | 2015 controller input. **Not this device.** | - | HIDM:80 |

Formula (SRC, HIDM:773-784, same logic SJAVA:374-386): for any other characteristic of the service,
`report_id = <4th UUID byte> - 0x35`, registered as an output report only if `report_id >= 0x80`.
That the same formula holds for input ids (0x78 -> 0x43, 0x7A -> 0x45, 0x7C -> 0x47) is INFERRED
from three independent matches.

**Byte 0 of a notification is NOT a report id.** HIDM prepends it (`*dst = self.report_id;`
HIDM:589-597), the Android app prepends `0x45` (BHM:411-421: "BLE strips the HID report ID"). Byte 0
of a state notification is the sequence counter (`uint8_t seq_num`, STR:632). One notification = one
report; no segmentation or reassembly for this controller (the `0x80/0x40` segment flags at
HIDM:74-75 belong to the 2015 controller's driver).

Property bits of every characteristic on real hardware: UNKNOWN (no reference contains a captured
GATT table). The implementation MUST log the table once per connection (section 8.2).

---

## 2. Connection sequence (CoreBluetooth) - ordered, with timings

Values marked (SRC) come from Valve code; values marked (DECISION) are mine because the reference
has none.

```
S0 IDLE
   Create CBCentralManager NOT in the dylib constructor (section 6.2): first main-queue turn after
   UIApplicationDidFinishLaunchingNotification.
     queue   = dispatch_queue_create("...ble", DISPATCH_QUEUE_SERIAL), target = global HIGH priority   (SRC HIDM:283-289)
     options = nil. Never CBCentralManagerOptionRestoreIdentifierKey (06 section 10.1; HIDM:289 uses none).
   Wait for centralManagerDidUpdateState: == CBManagerStatePoweredOn (HIDM:286-289: never powered on at creation).
   Unauthorized / Unsupported / PoweredOff: log, stay idle, re-evaluate on the next state callback.

S1 FINDING   (repeat every 5 s while nothing is connected - throttle value SRC HIDM:340)
   a. retrievePeripheralsWithIdentifiers:@[saved NSUUID]            (DECISION; identifier persisted next to the log)
   b. retrieveConnectedPeripheralsWithServices:@[180A, 100F6C32-..., 1812, 180F]
        SDL passes only 180A (SRC HIDM:356). The extra UUIDs are a DECISION: the call returns the union,
        so they can only add candidates. Accept a peripheral iff [name hasPrefix:@"Steam"] (SRC HIDM:364).
        If name is nil: connect anyway and keep it only if the Valve service is found (DECISION).
   c. If a+b found nothing: scanForPeripheralsWithServices:nil options:nil for 20 s (SRC HIDM:389, 442),
        match advertisementData[CBAdvertisementDataLocalNameKey] hasPrefix:@"Steam" (SRC HIDM:485-488).
        Never scan with the Valve service filter: "that service doesn't currently fit in the base
        advertising packet" (SRC HIDM:438-441). Never scan continuously (SRC HIDM:431-435).
        Re-run a+b (+ one 20 s scan) on UIApplicationDidBecomeActiveNotification (SRC HIDM:318-322).

S2 CONNECTING
   Retain the CBPeripheral, set delegate, connectPeripheral:options:nil (SRC HIDM:369, 493).
   No timeout: a pending connect is the reconnect mechanism (01 section 13.2).

S3 DISCOVERING   (DECISION: 5 s watchdog per step -> cancelPeripheralConnection + S1)
   didConnect -> discoverServices:nil (SRC HIDM:581)
   didDiscoverServices -> for the service 100F6C32 only: discoverCharacteristics:nil (SRC HIDM:713-723)
   didDiscoverCharacteristics -> classify by exact UUID (section 1), build output map with the -0x35 rule,
       LOG every characteristic UUID + properties. Need at least one of 7A / 7C; 34 is needed for gyro.

S4 SUBSCRIBING
   setNotifyValue:YES on 7A and/or 7C (both if both exist - section 2.1), and on 78 (battery, optional).
   Re-issue setNotifyValue:YES every 1 s (DECISION) until the first state notification arrives:
   "this call will silently fail until the pairing finalizes with user acceptance" (SRC HIDM:984-986).
   Write NOTHING to the controller in this state ("we can actually corrupt the BLE stack for the entire
   system", SRC HIDM:973-978; Steamless: firmware "may reject feature commands until the active slot has
   produced an input report", SRC SLH:176-178).

S5 READY   = first notification of exactly 45 bytes on the input characteristic
   ("receiving an input report is the final indicator that the user accepted a pairing request",
   SRC HIDM:794-796).
   -> immediately write the maintenance message (section 3.2) to 100F6C34, then every 2000 ms.
   -> publish the fake GCController (section 7.5).

any state: didDisconnect / didFailToConnect / PoweredOff
   -> stop timers, drop characteristic references, unpublish after a 2 s debounce (section 7.5),
      connectPeripheral: again on the same retained peripheral (pending) and fall back to S1 polling.
```

Not available on iOS, do not port: MTU request (Android app asks 100, BHM:37; SDL Android asks 517
because "Triton controllers require DLE support", SRC SJAVA:575-581), connection priority, CCCD
descriptor writes, bonded-device list. iOS negotiates MTU itself; log
`[peripheral maximumWriteValueLengthForType:CBCharacteristicWriteWithoutResponse]` (must be >= 45
for an untruncated notification; INFERRED).

Resign-active: SDL tears every connection down on `UIApplicationWillResignActive` unless a pairing
is pending (SRC HIDM:297-313). DECISION: do **not** copy that; keep the link, only pause the rumble
timer; keep the maintenance timer running while the process runs (host plist has
`bluetooth-central`, SRC LC/LiveContainer/Info.plist:220).

### 2.1 Which input characteristic (7A vs 7C)

SDL keeps one and lets the last enumerated win (SRC HIDM:752-765). Which one a given firmware
exposes or streams on: UNKNOWN. DECISION: subscribe to both if both exist; parse **by
characteristic UUID, never by length** (both are 45 bytes with different layouts); the first one
that delivers becomes the active source; if both deliver within 1 s keep 7C (the newer packet,
STR:652) and `setNotifyValue:NO` on 7A. Config override `input=auto|45|47`.

### 2.2 How to find an already-paired controller (highest-value question, answered)

A controller paired and connected in iPadOS Settings does not advertise, so a scan never sees it.
The only API is `retrieveConnectedPeripheralsWithServices:` - "peripherals that are connected to
the system and implement any of the services listed ... can include peripherals which were
connected by other applications, which will need to be connected locally via connectPeripheral:"
(SRC SDK/CoreBluetooth.framework/Headers/CBCentralManager.h:156-165). Valve's shipping recipe is
service `180A` + name prefix `"Steam"` (SRC HIDM:356-364). Whether it also matches on the Valve
UUID, and whether `peripheral.name` is populated: UNKNOWN (hence the multi-UUID list and the
nil-name rule in S1). User instruction for bring-up: pair in Settings > Bluetooth first.

---

## 3. Commands (feature channel `100F6C34`)

### 3.1 Framing (SRC)

Logical message `[cmd u8][len u8][payload len bytes]`; settings payload = packed
`{u8 settingNum; u16 LE settingValue}` records (STR:29-40, `#pragma pack(1)` STR:24), max 20.
USB/HID: 64-byte feature report whose byte 0 is report id `0x01` (TRI:135 `Uint8 buffer[HID_FEATURE_REPORT_BYTES] = { 1 }`).
BLE: the id byte is **not sent**; the write starts at the message type:

```objc
// HIDM:635   (report->segment is at caller-buffer offset 1; length is the caller's 64)
[_bleSteamController writeValue:[NSData dataWithBytes:&report->segment length:MIN(length, 64)]
              forCharacteristic:_bleCharacteristicReport type:CBCharacteristicWriteWithResponse];
```

Write type: with response (SRC HIDM:635). Result is not awaited by SDL ("fire-and-forget",
HIDM:633-634); we DO read `didWriteValueForCharacteristic:error:` for diagnostics.

Write length (DECISION, see contradiction C1): **64 bytes, zero padded**. Valve's iOS code puts 64
bytes on air (63 message bytes + 1 stray byte past the caller's buffer, an SDL over-read); Valve's
Android code puts 62 (`Arrays.copyOfRange(report, 1, report.length - 1)`, SRC SJAVA:759). Both work
for Valve, so the firmware is tolerant; 64 is the value proven on CoreBluetooth. If the write
callback reports an ATT error, step down once per attempt through 64 -> 63 -> 62 -> `2 + len` and
remember the first length that succeeds (log every step).

### 3.2 The messages (bytes on air on `100F6C34`, then zero padding)

| Purpose | Bytes | Source |
|---|---|---|
| **Maintenance: lizard off + IMU raw accel+gyro on** | `87 06 09 00 00 30 18 00` | SRC TRI:130-155 |
| Lizard off only | `87 03 09 00 00` | SRC TRI:138-141 |
| IMU on only | `87 03 30 18 00` | SRC TRI:683-687; LNX:957-959 |
| IMU off | `87 03 30 00 00` | SRC TRI:689; LNX:975 |
| Optional, Linux recipe: clear digital mappings | `81 00` | SRC LNX:892 |
| Optional, Linux recipe: lizard off + Steam watchdog off | `87 06 09 00 00 47 00 00` | SRC LNX:894-900 |
| Hand back: default mappings, then default settings | `85 00`, then `8E 00` | SRC LNX:885-889 |
| Power off (explicit user request only) | `9F 04 6F 66 66 21` ("off!") | SLC:279-289, OpenSC (05 section 2.5); never sent by Valve code |

Constants (SRC, recounted by script over both enums): `ID_SET_SETTINGS_VALUES 0x87` (CON:64),
`SETTING_LEFT_TRACKPAD_MODE 7`, `SETTING_RIGHT_TRACKPAD_MODE 8`, `SETTING_LIZARD_MODE 9`,
`SETTING_IMU_MODE 48 = 0x30`, `SETTING_STEAM_WATCHDOG_ENABLE 71 = 0x47` (identical in CON and LNX);
`SETTING_GYRO_MODE_SEND_RAW_ACCEL 0x0008 | SEND_RAW_GYRO 0x0010 = 0x0018` (CON:542-543);
`LIZARD_MODE_OFF 0` (CON:416).

```c
#define SC_FEATURE_LEN 64
static const uint8_t kSCFeat_LizardOff_ImuOn[SC_FEATURE_LEN]       = { 0x87, 0x06, 0x09,0x00,0x00, 0x30,0x18,0x00 };
static const uint8_t kSCFeat_LizardOff[SC_FEATURE_LEN]             = { 0x87, 0x03, 0x09,0x00,0x00 };
static const uint8_t kSCFeat_ImuOff[SC_FEATURE_LEN]                = { 0x87, 0x03, 0x30,0x00,0x00 };
static const uint8_t kSCFeat_ClearDigitalMappings[SC_FEATURE_LEN]  = { 0x81, 0x00 };
static const uint8_t kSCFeat_LizardOff_WatchdogOff[SC_FEATURE_LEN] = { 0x87, 0x06, 0x09,0x00,0x00, 0x47,0x00,0x00 };
static const uint8_t kSCFeat_SetDefaultMappings[SC_FEATURE_LEN]    = { 0x85, 0x00 };
static const uint8_t kSCFeat_LoadDefaultSettings[SC_FEATURE_LEN]   = { 0x8E, 0x00 };
```

### 3.3 Ordering and cadence (DECISION, each item backed)

1. Nothing before the first state notification (section 2, S4). *Implementation note, after
   the first observation on hardware (iPadOS holds the controller as a keyboard, i.e. in
   lizard mode):* the code waits `writeBeforeReady` seconds (default 3) for that first
   notification and then sends the maintenance message anyway, repeating it every period,
   in case this firmware does not report until lizard mode is off. The link still counts as
   ready only from the first state notification. `writeBeforeReady = 0` restores the rule.
2. On READY: write `kSCFeat_LizardOff_ImuOn` once, then re-send it every **2000 ms** for as long as
   the link is up. SDL re-sends every 3000 ms (SRC TRI:500-505) and relies on the firmware
   watchdog to undo it ("Lizard mode id automatically re-enabled by watchdog", SRC TRI:704);
   Steamless and the Android USB path use 2000 ms; nobody reports harm from a shorter period, and
   the watchdog timeout itself is UNKNOWN ("several seconds", 05 section 3.5). The IMU setting
   rides in the same message, so the gyro dies with the keep-alive.
3. The gyro MUST be enabled explicitly on BLE: kernel comment "Steam Controller (2026): Only when
   wireless/BLE" (SRC LNX:1249-1266). The Android app never does it (`setImuEnabled` has two
   definitions and zero callers - SRC grep over `app/src`), so its "IMU works" is unproven.
4. The Linux extras (`81 00`, watchdog off) are **off by default** (config `linuxInit=1` to try):
   they are proven over HOGP only, never over the vendor characteristic, and SDL/OpenSC work
   without `0x81`. Keep the keep-alive even when they are on.
5. IMU-dead detector: if state notifications keep arriving but the IMU timestamp has not changed
   for 500 ms, re-send the maintenance message immediately (rate-limit 1 per 500 ms) and log it.
6. Teardown (app termination is rarely observable; best effort): zero rumble, `kSCFeat_ImuOff`,
   then nothing - the watchdog restores lizard mode by itself (SRC TRI:702-705). Do not send
   `85`/`8E` by default (config `restoreOnExit`).
7. No read-back anywhere: the Triton driver never calls `hid_get_feature_report`; BLE feature
   read-back is untested in every reference (02 section 8). Do not make start-up depend on a read.

Never send: `0x86` factory reset, `0xA9` set serial, trackpad-mode settings with value 0 (the
Android/Steamless constants are wrong, contradiction C6).

---

## 4. Input reports

### 4.1 Recognition

Dispatch on the **characteristic**, then require the exact length; anything else is counted,
hex-logged (first 8 occurrences) and dropped.

| Characteristic | Report id | Required length | Parser |
|---|---|---|---|
| `100F6C7A` | 0x45 | 45 | layout A |
| `100F6C7C` | 0x47 | 45 | layout B |
| `100F6C78` | 0x43 | 14 | battery |
| anything else | - | - | log only |

SDL only logs a length mismatch and copies 45 bytes anyway (SRC HIDM:810-814); the kernel drops
anything that is not exactly 46 with id (SRC LNX:2571-2572). The Android/Steamless idea that the
report "grows" when the IMU is on is contradicted by both (C8). A 20-byte notification means the
ATT MTU was never raised: log that explicitly.

### 4.2 Layout A - report 0x45, `TritonMTUNoQuat_t` (SRC STR:586-595, 631-650; offsets asserted in `offs.c`)

Offsets are into the raw notification value (add 1 for every id-prefixed table in 01-05, LNX, SLH).
All fields little-endian.

```c
#define SC_STATE_LEN         45
#define SC_OFF_SEQ            0   /* u8  rolling counter                                   */
#define SC_OFF_BUTTONS        1   /* u32 LE, bits in 4.4                                   */
#define SC_OFF_TRIG_L         5   /* s16 LE, 0 released .. 32767 full                      */
#define SC_OFF_TRIG_R         7
#define SC_OFF_LSTICK_X       9   /* s16 LE, + = right                                     */
#define SC_OFF_LSTICK_Y      11   /* s16 LE, + = UP                                        */
#define SC_OFF_RSTICK_X      13
#define SC_OFF_RSTICK_Y      15
#define SC_A_OFF_LPAD_X      17   /* s16 LE, valid only while the pad-touch bit is set     */
#define SC_A_OFF_LPAD_Y      19   /* s16 LE, + = up                                        */
#define SC_A_OFF_LPAD_PRESS  21   /* u16 LE                                                */
#define SC_A_OFF_RPAD_X      23
#define SC_A_OFF_RPAD_Y      25
#define SC_A_OFF_RPAD_PRESS  27
#define SC_A_OFF_IMU_TS      29   /* u32 LE                                                */
#define SC_OFF_ACCEL_X       33   /* s16 LE  (same offset in layout B)                     */
#define SC_OFF_ACCEL_Y       35
#define SC_OFF_ACCEL_Z       37
#define SC_OFF_GYRO_X        39   /* s16 LE  (same offset in layout B)                     */
#define SC_OFF_GYRO_Y        41
#define SC_OFF_GYRO_Z        43   /* last byte of the notification = index 44              */
```

### 4.3 Layout B - report 0x47, `TritonMTUNoQuat32TS_t` (SRC STR:597-607, 652-676)

Identical to A for offsets 0..16 and 33..44. Differences only:

```c
#define SC_B_OFF_PAD_TS      17   /* u16 LE trackpad timestamp, unit UNKNOWN, unused by SDL */
#define SC_B_OFF_LPAD_X      19
#define SC_B_OFF_LPAD_Y      21
#define SC_B_OFF_LPAD_PRESS  23
#define SC_B_OFF_RPAD_X      25
#define SC_B_OFF_RPAD_Y      27
#define SC_B_OFF_RPAD_PRESS  29
#define SC_B_OFF_IMU_TS      31   /* u16 LE, units of 32 us ("The timestamp is in units of 32 microseconds", TRI:347) */
```

A gamepad + gyro implementation therefore needs only the common offsets plus the timestamp; pads
are optional. For the u16 delta use `(uint16_t)(ts - last) * 32u` (SDL's own expression mishandles
the wrap, 04 section 2.6).

### 4.4 Buttons (SRC TRI:61-101; identical positions in LNX:2356-2391, SLH:84-121, Android `SteamControllerState.kt:39-77`)

`buttons = v[1] | v[2]<<8 | v[3]<<16 | v[4]<<24`

| Mask | Control | GC element on the fake (section 7.3) |
|---|---|---|
| `0x00000001` / `2` / `4` / `8` | A / B / X / Y | `buttonA` / `buttonB` / `buttonX` / `buttonY` |
| `0x00000010` | Quick Access ("...") | unmapped by default (config: `"Left Bumper"` / `"Right Bumper"` / home) |
| `0x00000020` | R3 right stick click | `rightThumbstickButton` |
| `0x00000040` | right centre button = Menu / **Start** | `buttonMenu` |
| `0x00000080` | R4 right upper back paddle | `"Back Right Button 0"` (= `"Paddle 1"`) |
| `0x00000100` | R5 right lower back paddle | `"Back Right Button 1"` (= `"Paddle 2"`) |
| `0x00000200` | RB / R1 | `rightShoulder` |
| `0x00000400` / `0800` / `1000` / `2000` | D-pad down / right / left / up | `dpad` (up = +1) |
| `0x00004000` | left centre button = View / **Back** | `buttonOptions` |
| `0x00008000` | L3 left stick click | `leftThumbstickButton` |
| `0x00010000` | Steam | `buttonHome` |
| `0x00020000` | L4 left upper back paddle | `"Back Left Button 0"` (= `"Paddle 3"`) |
| `0x00040000` | L5 left lower back paddle | `"Back Left Button 1"` (= `"Paddle 4"`) |
| `0x00080000` | LB / L1 | `leftShoulder` |
| `0x00100000` / `0x01000000` | right / left stick touched (capacitive) | - |
| `0x00200000` / `0x02000000` | right / left pad touched | - (gate for pad X/Y) |
| `0x00400000` / `0x04000000` | right / left pad click | unmapped by default |
| `0x00800000` / `0x08000000` | right / left trigger fully pulled | force trigger value 1.0 |
| `0x10000000` / `0x20000000` | right / left grip touch (capacitive) | - |
| `0x40000000`, `0x80000000` | undefined in every reference | - |

Menu vs View (C5, resolved): by **function** all sources agree - `0x40` is Start (`BTN_START | menu`,
SRC LNX:2365; `≡ Menu / Start`, SRC SLH:91; SDL sends it as `SDL_GAMEPAD_BUTTON_START`, SRC
TRI:180-181), `0x4000` is Back/Select (`BTN_SELECT | view`, SRC LNX:2373; SDL `BUTTON_BACK`, SRC
TRI:178-179). Only SDL's *identifier names* are swapped (`TRITON_LBUTTON_VIEW = 0x40`). Config
`swapMenuView` exists in case the physical feel disagrees.

### 4.5 Analog normalisation (DECISION, from 03 section 8 + Steamless measurements)

- Sticks: raw s16, +Y up. `GCControllerDirectionPad` is +Y up too (XCHK), so **no negation**.
  Radial dead zone 8 % with rescale (Android `JoystickCalibration.kt:15-41`, Steamless measured rest
  offset up to 5.9 %), compute in `double`, clamp to +-32767, divide by 32767.0.
- Triggers: `v = clamp(raw / 32767.0, 0, 1)`; `if (v < 0.02) v = 0` (snapshot `isPressed` flips
  near 0.01, 08 section 5.1; Steamless measured rest = exactly 0); `if (FULL bit) v = 1`.
- D-pad: `x = right - left`, `y = up - down`.
- Pads: ignore X/Y unless the touch bit is set (SRC LNX:2460-2477, TRI:261-287).
- No debounce (the Android debounce is buggy, 03 H1).

### 4.6 Battery (0x43, 14 bytes, SRC STR:678-697; units SRC LNX:1016-1024)

`[0]` charge state (1 discharging, 2 charging, 4 charging done / on external power; 0 reset,
3 source-validate), `[1]` percent 0..100 (pinned to 100 on the charger, Android `BatteryStatus.kt:19-23`),
then u16 LE: `[2]` battery mV, `[4]` system mV, `[6]` input mV, `[8]` battery mA, `[10]` input mA,
`[12]` temperature in thousandths of a degree C. Consumers: `GCDeviceBattery` (G7) and the
floating menu. When the controller sends it is UNKNOWN; without one 3 s after the link is ready
the characteristic is read once, if it can be.

---

## 5. IMU

### 5.1 Scale (SRC, two Valve sources agree)

```c
/* TRI:294-301 */
values[0] = (pTritonReport->imu.sGyroX / 32768.0f) * (2000.0f * (SDL_PI_F / 180.0f));
values[0] = (pTritonReport->imu.sAccelX / 32768.0f) * 2.0f * SDL_STANDARD_GRAVITY;
/* LNX:75-82 */
/* Accelerometer has 16 bit resolution and a range of +/- 2g */      #define STEAM_ACCEL_RES_PER_G 16384
/* Gyroscope has 16 bit resolution and a range of +/- 2000 dps */    #define STEAM_GYRO_RES_PER_DPS 16
```

```c
#define SC_GYRO_RAD_PER_LSB   0.0010652644360316951   /* 2000/32768 deg/s * pi/180 */
#define SC_GYRO_DPS_PER_LSB   0.06103515625
#define SC_ACCEL_G_PER_LSB    6.103515625e-05          /* 1/16384 g; 1 g = 16384 counts */
```

These are constants shared with the Steam Deck driver, not a datasheet value for this IMU part:
sanity-check on hardware (|accel| at rest must be about 16384) and keep `gyroScale` / `accelScale`
multipliers in the config (default 1.0).

### 5.2 Axes (SRC for the remap, INFERRED for the physical frame)

Valve's remap into the SDL sensor frame, identical for gyro and accel, identical in SDL, Linux and
Steamless (SRC TRI:294-301; LNX:2431-2439 `{ABS_X,1,34} {ABS_Z,-1,36} {ABS_Y,1,38}` ...; `VirtualController.cpp:526-532`):

```
S = ( rawX, rawZ, -rawY )
```

SDL's frame: "For phones and tablets held in natural orientation and game controllers held in front
of you ... -X ... +X : left ... right, -Y ... +Y : bottom ... top, -Z ... +Z : farther ... closer",
and a device at rest reads `+SDL_STANDARD_GRAVITY` on +Y (SRC `refs/SDL/include/SDL3/SDL_sensor.h:70-73, 98-103`).

INFERRED raw frame (right-handed): raw +X = player's right, raw +Y = away from the player, raw +Z =
up out of the controller's face. INFERRED checks: lying flat face-up at rest, raw accel is about
`(0, 0, +16384)`; raw gyro Z > 0 = yaw to the left; raw gyro X > 0 = far edge rising. OpenSC's lab
notes (bytes 34-35 "rotate left down", 36-37 "rotate bottom down", 44-45 "rotate left";
SRC `steam_controller.rs:336-339`) are consistent with X = left-right, Y = near-far, Z = face normal.
**Absolute signs are unverified on hardware.**

### 5.3 Timestamp, liveness, rate

- Layout A: u32, unit **1 microsecond** per two Valve sources: SDL feeds the raw delta to
  `SDL_US_TO_NS` (`Uint32 delta_us = ...`, SRC TRI:289-292); the kernel passes the raw value as
  `MSC_TIMESTAMP` (SRC LNX:2492-2493), the evdev code it also fills with its own microsecond
  counter for older pads. The "~16 us" in SLH:141 / Android is a comment with no derivation (C4).
  Layout B: u16 x 32 us (SRC TRI:347).
- DECISION: never use the device timestamp as the CoreMotion timestamp. Stamp samples with host
  uptime at notification arrival. Use the device timestamp only for (a) liveness: process an IMU
  sample only when the timestamp differs from the previous one (SRC TRI:289, 346), (b) integration
  `dt` once the unit is confirmed by the self-check below, else host `dt` clamped to [1, 50] ms.
- Unit self-check (log once after 2 s of data): median device delta per IMU sample vs. median host
  delta. About 4032 per 4 ms = 1 us (TRI:41-42 "actually about 4 ms"); about 252 = 16 us; about 126 = 32 us.
- Whether the IMU fields are zero, frozen or live before the enable command: UNKNOWN - hence the
  timestamp-changed rule and the IMU-dead detector (3.3 item 5).
- Rates: IMU nominal 4032 us = 248 Hz (SRC TRI:41-42, a USB figure). BLE notifications: about 157 Hz,
  batched (Steamless measurement, `TriggerProbe.cpp:37-39`); iPadOS value UNKNOWN - measure and log.

### 5.4 Mapping into GCMotion (INFERRED; config `gcGyroMap`, `gcAccelMap`)

Derived by requiring that an SDL app reading the fake through its MFi backend
(`data = (rate.x, rate.z, -rate.y)`, `accel = -acceleration * g`, SRC MFI:1159-1168) gets exactly
what SDL's native Triton driver reports (5.2):

```
rotationRate (rad/s) =  SC_GYRO_RAD_PER_LSB * (  gX,  gY,  gZ )        gcGyroMap  default "+x+y+z"
acceleration (G)     =  SC_ACCEL_G_PER_LSB  * ( -aX, -aZ, +aY )        gcAccelMap default "-x-z+y"
gravity              =  unit vector from the fusion (5.6), same axis map as acceleration
userAcceleration     =  acceleration - gravity
attitude             =  fusion quaternion (5.6)   (frame not validated; low stakes)
```

Known inconsistency (04 section 7.6, 08 section 12): SDL's MFi gyro and accel conversions are not the
same rotation, and `GCMotion.h` says a device at rest with z on the azimuth has gravity `(0,0,-1)`
(SRC SDK/GameController.framework/Headers/GCMotion.h:17-18), which would suggest the alternative
`gcAccelMap = "-x-y-z"`. Which one real pads follow on iPadOS is UNKNOWN; the default above is the
one that is right for SDL-based games, the only consumer whose expectations are readable.

### 5.5 Mapping into CoreMotion (INFERRED; config `cmGyroMap`, `cmAccelMap`)

Idea: the controller lying flat in the hands stands in for the tablet held upright in front of the
player, which is exactly how SDL equates the two frames (quote in 5.2). SDL's CoreMotion backend
passes `rotationRate` through and negates `acceleration` (SRC SCM:147-151, 162-166). So the
"virtual screen frame" vectors that make a CoreMotion client see the Triton driver's values are

```
rot_S (rad/s) = SC_GYRO_RAD_PER_LSB * (  gX,  gZ, -gY )       cmGyroMap  default "+x+z-y"
acc_S (G)     = SC_ACCEL_G_PER_LSB  * ( -aX, -aZ, +aY )       cmAccelMap default "-x-z+y"
```

(flat at rest -> `acc_S = (0,-1,0)` = an iPad standing upright in portrait). Engines re-map device
data by interface orientation themselves (Unity `UnityReorientVector3`, 08 section 2.1), so rotate S
into the portrait device frame D before handing it out (table derived in 08 section 8.4, re-derived
here, INFERRED - test all four):

| `UIWindowScene.interfaceOrientation` | D from S = (sx, sy, sz) |
|---|---|
| Portrait | ( sx,  sy, sz) |
| PortraitUpsideDown | (-sx, -sy, sz) |
| LandscapeRight (home indicator right, device top points left) | ( sy, -sx, sz) |
| LandscapeLeft | (-sy,  sx, sz) |

`gyroData.rotationRate = rot_D`; `accelerometerData.acceleration = acc_D`;
`deviceMotion.rotationRate = rot_D`, `.gravity`, `.userAcceleration`, `.attitude` from 5.6 run on
the D-frame vectors. Config `cmOrient=auto|portrait|landscapeLeft|landscapeRight|upsideDown`.

### 5.6 Fusion (gravity / attitude) - DECISION, signs checked (`fusion_check.py`, XCHK item 10)

The BLE report carries no quaternion (the quaternion exists only in USB report 0x42, LNX:2351-2354),
so attitude must be computed. State `q = (x,y,z,w)`, a standard body-to-reference quaternion; the
real `CMAttitude.rotationMatrix` is its transpose and its third column is
`c3 = ( 2(xz - wy), 2(yz + wx), 1 - 2(x^2 + y^2) )` (formula from 07 section 8.3, re-checked against a
real `CMAttitude` in XCHK). Estimated gravity in the body frame is `g_est = -c3`. Per IMU sample with
`w = rot_D`, `a = acc_D`, step `dt`:

```
if (0.7 < |a| < 1.3)  { e = cross(a/|a|, g_est);  w = w + Kp * e; }      /* Kp = 1.0 (config) */
q = normalize( q + 0.5 * dt * (q (x) (w.x, w.y, w.z, 0)) );              /* Hamilton product */
gravity = -c3(q);   userAcceleration = a - gravity;
```

Checked numerically: +1 rad/s about body x for pi/2 s gives `q = (0.707,0,0,0.707)`, pitch +90 deg,
gravity `(0,-1,0)`; the correction term converges to the measured gravity. Yaw is free
(`XArbitraryZVertical` semantics). Initialise `q` from the first valid accel sample (or identity),
and re-initialise when the interface orientation changes or after a reconnect.

---

## 6. LiveContainer constraints (from 06; spot-checked lines marked SRC)

### 6.1 Build and install

- Thin `arm64` `MH_DYLIB`, min iOS 15.0, file name ends in `.dylib`, hidden visibility, prefixed
  ObjC class names, no non-system dependencies, **do not link CydiaSubstrate/ElleKit** (ObjC runtime
  swizzling only; no C-function hooks). `-Wl,-headerpad,0x1000` and no pre-existing `@loader_path`
  rpath, because the import UI appends two `LC_RPATH` commands (72 bytes) with no free-space check
  (SRC LC/LiveContainer/LCMachOUtils.m:97-110).
- Link `Foundation`, `UIKit`, `CoreBluetooth`, `GameController`, `CoreMotion` so the classes exist
  when the constructor installs hooks.
- Place the file **directly** in the per-app tweak folder `Documents/Tweaks/<Folder>/`: loading is
  recursive (SRC LC/TweakLoader/TweakLoader.m:136-141) but signing scans only the top level
  (SRC LC/LiveContainerSwiftUI/Utilities/LCUtilsExtensions.swift:32).
- JIT-less is mandatory on iOS 26+ (SRC LC/LiveContainer/LCBootstrap.m:337-342) and the
  library-validation bypass is compiled out (`if (@available(iOS 19.0, *)) return;`, SRC
  LC/LiveContainer/dyld_bypass_validation.m:111): LiveContainer re-signs the dylib at each launch
  from its UI; always launch from the app list after replacing the file.
- "Don't Inject TweakLoader" = no tweaks at all (SRC TweakLoader.m:85-89).
- Bring-up in normal "Run" mode. Multitask (`LiveProcess.appex`) is UNKNOWN for CoreBluetooth; its
  on-disk Info.plist lacks the usage strings but they are injected at build time (SRC
  `LiveContainer.xcodeproj/project.pbxproj:1617-1625, 1643`: `GENERATE_INFOPLIST_FILE = YES`,
  `INFOPLIST_KEY_NSBluetoothAlwaysUsageDescription`, `INFOPLIST_KEY_NSMotionUsageDescription`) -
  this settles 01's "LiveProcess lacks the usage description" risk.
- Host plist has `NSBluetoothAlwaysUsageDescription` (SRC LC/LiveContainer/Info.plist:96) and
  `bluetooth-central` (:220). The permission prompt reads "LiveContainer" and is global to all guests.

### 6.2 Constructor rules

The constructor runs on the main thread, nested inside the `dlopen` of the guest executable
(`dlopen(tweakPath.UTF8String, RTLD_LAZY | RTLD_GLOBAL)`, SRC TweakLoader.m:23, called from
`TweakLoaderConstructor` :79), before guest `main()`; `UIApplication.sharedApplication` is nil; the
main queue is not serviced; LiveContainer has disabled dyld's lock for this thread (06 section 4).

1. Constructor does only: bail out if `+[NSUserDefaults lcGuestAppId]` is missing/nil (call via
   `respondsToSelector:`), read config, open log, install every hook of sections 7 and 8, register
   for `UIApplicationDidFinishLaunchingNotification`.
2. Never wait on another thread or the main queue; never start threads that may enter dyld.
3. `CBCentralManager`, the fake controller and all UIKit access start from the first main-queue
   turn after did-finish-launching.
4. Find our own path with `dladdr`, not `_dyld_image_*` (rebound by LiveContainer).
5. Log/config next to the dylib (`On My iPad > LiveContainer > Tweaks > <Folder>`), fallback
   `NSHomeDirectory()/Documents`. No file locks.

---

## 7. GameController hook design (07 + 08 merged; conflicts resolved in section 9)

### 7.1 Facts the design rests on (macOS 27.3 only; re-run by me = XCHK; iPadOS = UNKNOWN)

| # | Fact | Status |
|---|---|---|
| F1 | `+[GCController controllerWithExtendedGamepad]`: `isSnapshot` YES, vendorName `ExtendedGamepad`, category `MFi`, `playerIndex` 0, 44 element keys, not in `+controllers`, `+current` nil | XCHK 1 |
| F2 | element `setValue:` fires element handlers only; `GCExtendedGamepad.valueChangedHandler` and `valueDidChangeHandler` fire only via `-setStateFromExtendedGamepad:` from a second snapshot | XCHK 2, 3 |
| F3 | `setStateFromExtendedGamepad:` is a full copy (elements absent in the source are reset) | XCHK 5 |
| F4 | writes work from a background thread; handlers are delivered on `controller.handlerQueue`, including a custom queue | XCHK 4 (answers 08's UNKNOWN) |
| F5 | if `-isSnapshot` returns NO, `setValue:` and `setState...` are silently dropped | XCHK 5 (confirms 08) |
| F6 | private `-setVendorName:` works; a class-wide `-productCategory` hook dispatching on `self` works; `-capture` returns a plain snapshot with identity reset to `ExtendedGamepad` / `MFi` | XCHK 6 |
| F7 | snapshot `GCMotion`: `hasRotationRate`/`hasAttitude`/`hasGravityAndUserAcceleration` NO; `sensorsActive` YES and its setter is a no-op (still YES after `= NO`); private `_setHasRotationRate:` / `_setHasAttitude:` work; `valueChangedHandler` fires only via `-setStateFromMotion:`; `acceleration` is stored separately from gravity/user | XCHK 7, 8 (settles 07 vs 08 on `sensorsActive`) |
| F8 | `controller.input` (iOS 17 `GCControllerLiveInput`) of a snapshot is empty and never updates | 07, 08 (not re-run) |
| F9 | `_GCSteam2ControllerProfile` exists; its product category is `"Steam Controller"`; `+[GCController supportsHIDDevice:]` responds | XCHK 9 |

SDL consumes the native path already: `IsControllerSteam` = `[controller.vendorName hasPrefix:@"Steam Controller"]`
-> `USB_PRODUCT_VALVE_STEAM_TRITON` (SRC MFI:147-153, 490-492), gyro only `if (motion && motion.hasRotationRate)`
(SRC MFI:902), read only `if (motion && motion.sensorsActive)` (SRC MFI:1156).

### 7.2 Objects (create on the main thread, after did-finish-launching, once, keep forever)

```objc
gFake  = [GCController controllerWithExtendedGamepad];   // published
gStage = [GCController controllerWithExtendedGamepad];   // private write buffer, never handed out
gFake.playerIndex = GCControllerPlayerIndexUnset;
// identity: 7.4.   motion flags: private _setHasRotationRate:/_setHasAttitude: if respondsToSelector:
// attitude: write identity (0,0,0,1) once (fresh value is the invalid (0,0,0,0), 08 section 5.2)
// Home/Menu/Options: preferredSystemGestureState = GCSystemGestureStateDisabled (what SDL does to real pads, SRC MFI:330-336)
```

`isSnapshot` stays YES and is NOT hooked (F5; nothing in SDL / Unity legacy / UE reads it).

### 7.3 Per-report push (DECISION on thread: section 9, C12)

Runs on the **main thread**, coalesced: the BLE queue stores the newest decoded state under a lock
and schedules at most one pending `dispatch_async(dispatch_get_main_queue())`. A per-button
"pressed since last push" latch guarantees a tap shorter than one main-queue turn is still seen
for one push (press on this push, release on the next). Config `gcPush=main|ble` allows pushing
straight from the BLE queue (F4) once verified on device.

```objc
GCExtendedGamepad *s = gStage.extendedGamepad;             // cache all element pointers once
/* write the COMPLETE state into s every time (F3): buttons via setValue:, sticks/dpad via
   setValueForXAxis:yAxis: (direction buttons are not writable), paddles via
   s.buttons[GCInputBackLeftButton(0)] etc. (look up once, tolerate nil on older iOS) */
[gFake.extendedGamepad setStateFromExtendedGamepad:s];     // fires element + both profile handlers (F2)

GCMotion *m = gStage.motion;                               // values from 5.4
[m setRotationRate:...]; [m setAcceleration:...]; [m setGravity:...]; [m setUserAcceleration:...]; [m setAttitude:...];
[gFake.motion setStateFromMotion:m];                       // fires GCMotion.valueChangedHandler (F7)
```

Element mapping: table in 4.4. It is Apple's own mapping for this controller (`button.l4 ->
Back Left Button 0 / Paddle 3`, `r4 -> Back Right Button 0 / Paddle 1`, `l5 -> Back Left Button 1 /
Paddle 4`, `r5 -> Back Right Button 1 / Paddle 2`, 07 section 3.9) and agrees with SDL's paddle
order (SRC TRI:192-199 R4 = RIGHT_PADDLE1, L4 = LEFT_PADDLE1, R5 = RIGHT_PADDLE2, L5 = LEFT_PADDLE2 vs
SRC MFI:1703-1710 Paddle 1/2 = right 1/2, Paddle 3/4 = left 1/2). Do **not** mirror LB/RB into
`"Left Bumper"` / `"Right Bumper"` (C11).

### 7.4 Hooks (all `class_getClassMethod` / `class_getInstanceMethod` + `method_setImplementation`, installed in the constructor)

| # | Hook | Behaviour | Needed by |
|---|---|---|---|
| G1 | `+[GCController controllers]` | `orig` + `gFake` while published; sets `enumeratedSincePublish = YES` | SDL init (SRC MFI:786-793), Unity legacy (polls every frame, 08 section 2.1) |
| G2 | `+[GCController current]` | `gFake` while published unless config prefers a real pad | Unreal 5 default (08 section 3.1) |
| G3 | `-[GCController productCategory]`, `-vendorName` (class-wide, `self == gFake` or `self` in the weak set of our captures, else `orig`) | identity (below). Prefer `setVendorName:` when it responds; keep the getter hook as fallback | SDL / Unity / UE identity tables (08 section 9) |
| G4 | `-[GCController capture]` | for `gFake`: call `orig`, add the result to a weak `NSHashTable` so G3 answers for it too | Unreal polls captures ([MEM] in 08); F6 |
| G5 | `-[GCMotion hasRotationRate]`, `-hasAttitude`, `-hasGravityAndUserAcceleration`, `-hasAttitudeAndRotationRate` | YES for `gFake.motion` and motions of our captures, else `orig` | SDL gyro gate (SRC MFI:902); F7 |
| G6 | `-[NSNotificationCenter addObserverForName:object:queue:usingBlock:]`, `-addObserver:selector:name:object:` | record observers of `GCControllerDidConnectNotification` / `DidBecomeCurrent` for the late-observer rule (7.5) | Unreal (notification-only, [MEM]) |
| G7 | `-[GCController battery]` | `GCDeviceBattery` subclass overriding `batteryLevel`, `batteryState`, `copyWithZone:` (verified in 07 `exp_g`) | SDL power info |
| G8 | `controllerPausedHandler` (no hook; optional, default OFF) | on Start down-edge call the stored block on `gFake.handlerQueue` | old Unity trampoline only |

Not provided: `controller.input` (F8, log when a game reads it), light, UIKit focus/press
events, `GCVirtualController` (plan B only). (`-haptics` was added later: `SCHaptics.h`.)

Identity (C10, DECISION): config `identity`, default **`xbox`**:

| Profile | `vendorName` | `productCategory` | Effect |
|---|---|---|---|
| `xbox` (default) | `Xbox Wireless Controller` | `Xbox One` | Unity Input System XInput layout, Unreal Xbox glyphs, SDL "Xbox One Elite 2" (paddles present) - correct ABXY glyphs |
| `steam` | `Steam Controller` | `Steam Controller` | what Apple's own profile reports (F9); SDL -> `0x28de:0x1302`, type STEAM |
| `dualsense` | `DualSense Wireless Controller` | `DualSense` | only for titles that gate gyro UI on PlayStation pads |
| `mfi` | `Steam Controller (MFi)` | `MFi` | neutral |

Never a name starting `GamePad-` (SDL drops it with the Xbox category, MFI:441-445), never nil.

### 7.5 Publish / unpublish (08 section 8.3, adopted)

Invariant every engine relies on: when the connect notification is delivered `+controllers`
already contains the object, and an engine that enumerated it is not also notified.

- Publish (main thread, one block) when READY (S5) and did-finish-launching has passed:
  neutral state into the fake; `published = YES; enumeratedSincePublish = NO`; post
  `GCControllerDidConnectNotification` (object `gFake`), mark recorded observers notified; post
  `GCControllerDidBecomeCurrentNotification`.
- Late observer registered while published: only if `enumeratedSincePublish == NO`, deliver the
  connect (and become-current) notification to that observer alone, asynchronously on its queue
  (`queue == nil` -> main). Gives SDL (enumerates, de-duplicates with `containsObject:` SRC
  MFI:809-811), Unity legacy (polls) and Unreal (notification only) exactly one announcement each.
- Unpublish after the link has been down for 2 s: neutral state, `DidStopBeingCurrent`,
  `published = NO`, then `GCControllerDidDisconnectNotification`. Reconnect re-publishes the **same**
  `gFake` object.
- Native duplicate guard: before publishing, look at `orig +controllers` for a controller whose
  `vendorName` has prefix `"Steam Controller"`; config `native=preferFake|preferNative|both`
  (default `preferNative` for buttons, i.e. do not publish the fake, but keep the CoreMotion
  redirection and log loudly). Also log `NSClassFromString(@"_GCSteam2ControllerProfile")` and
  `NSClassFromString(@"HIDBLEManager")` (an SDL app with its own BLE path, HIDM:258) at start-up.

---

## 8. CoreMotion hook design

Why: game "gyro aim" reads the device IMU through `CMMotionManager` (Unity `Input.gyro`, UE
`GetMovementData`; 08 sections 2-3), not `GCMotion`. SDL samples `.gyroAvailable` once at init
(SRC SCM:50-55), so hooks must exist from the constructor.

### 8.1 Hooks (class-wide IMP replacement, state per manager in an associated object)

Selectors and encodings (07 section 8.1, runtime-dumped): `isGyroAvailable`, `isDeviceMotionAvailable`,
`isAccelerometerAvailable`, `isGyroActive`, `isDeviceMotionActive`, `isAccelerometerActive` (`B16@0:8`);
`gyroData`, `deviceMotion`, `accelerometerData` (`@16@0:8`); `startGyroUpdates`,
`startDeviceMotionUpdates`, `startAccelerometerUpdates`, the three `stop...Updates` (`v16@0:8`);
`startGyroUpdatesToQueue:withHandler:`, `startDeviceMotionUpdatesToQueue:withHandler:`,
`startAccelerometerUpdatesToQueue:withHandler:` (`v32@0:8@16@?24`);
`startDeviceMotionUpdatesUsingReferenceFrame:` (`v24@0:8Q16`);
`startDeviceMotionUpdatesUsingReferenceFrame:toQueue:withHandler:` (`v40@0:8Q16@24@?32`);
the three `...UpdateInterval` getters/setters (`d16@0:8` / `v24@0:8d16`); `attitudeReferenceFrame`
(`Q16@0:8`); `+availableAttitudeReferenceFrames` (`Q16@0:8`, return `orig | 3`). Leave the
magnetometer API, `deviceMotionBody`, `showsDeviceMovementDisplay` alone.
`+authorizationStatus` (iOS 27.2, SRC SDK/CoreMotion.framework/Headers/CMMotionManager.h:100): return
`CMAuthorizationStatusAuthorized` = **3** while overriding (enum SRC
SDK/CoreMotion.framework/Headers/CMAuthorization.h:23-28: NotDetermined 0, Restricted 1, Denied 2, Authorized 3).

Behaviour (DECISION, config `cm=whenConnected|always|off`, default `whenConnected`; `cmAccel=device|controller`,
default `device` for the raw accelerometer because games use it for screen tilt):

- Availability getters: `YES` when overriding is enabled, else `orig`.
- Per manager and per kind remember: active flag, interval, queue + copied handler, reference frame.
- Controller IMU live (READY and timestamp changing): do not call the original start methods; pull
  getters return fabricated objects (nil until the first sample, as the real API); push clients are
  fed by our timer (or directly from the BLE callback, decimated to the interval) via
  `[queue addOperationWithBlock:]`, guarded by a generation counter so nothing is delivered after
  `stop...` (07 section 8.2: one stray call was observed without it).
- Controller not live: forward to the originals (replay remembered start requests with the client's
  queue/handler; stop them again when the controller takes over). `always` never forwards (the only
  mode verified in 07); `whenConnected` is INFERRED and must be tested on device.
- Interval 0 means every sample (old Unity passes 0.0 first).

### 8.2 Data objects (07 section 8.3; XCHK 10-12)

- Never `[[CMGyroData alloc] init]` + stock getter: it crashes (nil internal object).
- `CMGyroData`, `CMAccelerometerData`, `CMDeviceMotion`: private subclasses overriding **every**
  getter (`rotationRate` / `acceleration` / `attitude`, `gravity`, `userAcceleration`,
  `magneticField` (accuracy -1), `heading` (-1), `headingAccuracy` (-1), `sensorLocation`) plus
  `timestamp`, `copyWithZone:`, `description`, `isEqual:`, `hash`. Units: rad/s, G, radians.
- `CMAttitude`: a **real** instance through private `-initWithQuaternion:` whose four doubles are in
  **(w, x, y, z)** order (XCHK 10: init `(0.9274, 0.1, 0.2, 0.3)` -> public `x 0.1 y 0.2 z 0.3 w 0.9274`),
  guarded by `instancesRespondToSelector:`; a new instance per read (games call
  `multiplyByInverseOfAttitude:`, which mutates). Fallback: the `SCAttitude` subclass of 07 section 8.3.
- Private `-[CMGyroData initWithRotationRate:andTimestamp:]` takes three floats in **degrees/s**
  (XCHK 11: 57.29578 -> `rotationRate.x == 1.0`); only use it as a hardening option, the subclass is
  the primary path.
- Timestamp: seconds on the uptime clock (`mach_absolute_time` scaled, or `NSProcessInfo.systemUptime`)
  captured when the notification arrived.

### 8.3 Threading

BLE queue: parse, run 5.6, store the newest sample under an `os_unfair_lock`. CoreMotion getters
build the returned object on the caller's thread from that sample. `+controllers` / `+current`
hooks are called from arbitrary threads (Unreal game thread): read immutable/atomic state only.
Notifications are posted on the main thread. Never block the BLE queue ("iOS on slower devices may
stop delivery of packets to the app WITHOUT ACTUALLY DISCONNECTING", SRC HIDM:279-281).

### 8.4 Haptics (optional, not needed for input)

Rumble = output report 0x80: 9-byte body `00 00 00 LL LH 00 RL RH 00` (type 0, intensity 0, left
speed u16 LE = low-frequency, gain 0, right speed u16 LE = high-frequency, gain 0; SRC TRI:601-624,
STR:162-173) written with response to `100F6CB5`, re-sent every 40 ms while non-zero ("hardware
safety timeout is around 50ms", SRC TRI:44-45), one all-zero body to stop. SDL Android sends only
the first 8 of those bytes (SRC SJAVA:776). Do not port the Android app's `8F ...` pulse
(a mis-parsed rumble body, 01 section 12.2). With `gFake.haptics == nil` no game will ask for rumble,
so this is future work.

### 8.5 Config and self-diagnostics (DECISION)

Plain `key=value` file next to the dylib; every UNKNOWN in section 12 has a key. Log (same
folder), at minimum: build id; LiveContainer mode (`isLiveProcess`); central state changes; each
candidate peripheral (name, identifier); full GATT table with property bits; every write
(characteristic, length, error); first 5 raw notifications per characteristic in hex, then one per
10 s; counters of wrong-length notifications; measured notification rate; IMU timestamp unit
verdict; |accel| at rest; snapshot self-test results (the XCHK items 1-8 re-run on two throw-away
snapshots at start-up: this turns every "macOS only" assumption into a logged pass/fail on the
iPad); observers recorded; publish/unpublish events; which engine calls arrived
(`+controllers`, `+current`, each `CMMotionManager` start variant, `controller.input`).

---

## 9. Contradictions between specs, with the deciding source lines

| # | Topic | Who says what | Decision and deciding evidence |
|---|---|---|---|
| C1 | Feature write length on `100F6C34` | 04: 63 bytes; 01, 02: 64 (01 fallback 62) | **64, zero padded, with a step-down ladder.** HIDM:635 writes `MIN(length, 64)` = 64 from buffer+1; SJAVA:759 writes `copyOfRange(report, 1, report.length - 1)` = 62. Two Valve lengths in use -> firmware tolerant; 64 is the CoreBluetooth-proven one. 63 was never sent by anyone. |
| C2 | Which characteristic takes commands | Android app: first writable in `6CB5..6CBE` (BHM:30-31, 374-376); 01/02/04: `6C34` | **`6C34`.** HIDM:85 `VALVE_REPORT_CHAR`, HIDM:635; `6CB5..` are output reports by HIDM:773-784. The Android range is the haptic range; its "raw command channel" theory is wrong. |
| C3 | Is byte 0 of a notification a report id | Project note "IMU at 30-45"; 05 uses id-prefixed offsets; 01/03/04: no id | **No id; byte 0 = sequence counter; IMU block at 29-44.** HIDM:589-597 prepends `report_id`; BHM:411-421 prepends `0x45`; STR:632 `uint8_t seq_num` first. |
| C4 | IMU timestamp unit (0x45) | 03/05 quote Android + Steamless "~16 us"; 02/04: 1 us | **1 us (Valve x2), confirm on hardware.** TRI:290-292 `Uint32 delta_us = (...); ... SDL_US_TO_NS(delta_us)`; LNX:2492-2493 raw value -> `MSC_TIMESTAMP`. SLH:141 is an underived comment. Design does not depend on it (5.3). |
| C5 | Menu / View | 04: "SDL maps MENU(0x4000) to BACK, verify"; 03/05: 0x40 = Menu = Start | **0x40 = Start, 0x4000 = Back.** TRI:178-181, LNX:2365 + 2373, SLH:91 + 101 all agree on function; only SDL's enum names are swapped. |
| C6 | Trackpad setting ids / NONE value | Android + Steamless: RIGHT = 7, LEFT = 8, NONE = 0 | **Valve enum: LEFT = 7, RIGHT = 8, NONE = 7, 0 = absolute mouse** (script count over CON:421+ and LNX:147+; CON:402-409). Irrelevant in practice: for this controller use `SETTING_LIZARD_MODE (9) = 0` (TRI:138-141, LNX:894-900), never the trackpad modes. |
| C7 | Lizard-off recipe / keep-alive | SDL: `87 03 09 00 00` every 3 s; Linux: `81` + `87 06 09 00 00 47 00 00` once; Steamless: `81`, IMU off, trackpad modes, every 2 s; Android BLE: nothing | **SDL message (with IMU) every 2 s**; Linux extras optional. SDL is the only recipe that runs over the vendor characteristic (TRI:130-155, 500-505, HIDM:635). |
| C8 | Does the state report "grow" when the IMU is on | Android (`SteamReportParser.kt:65-69`), SLH:139-140: yes; 02/03/04: fixed size | **Fixed 45 bytes.** STR:631-650 always contains `TritonMTUIMUNoQuat_t`; HIDM:756 `report_length = 45`; LNX:2571-2572 `if (size != 46) return 0;`. IMU validity = timestamp changed. |
| C9 | Serial query bytes | 02: `AE 15 01`; 05: `AE 16 01` | **`AE 16 01`.** LNX:674 `u8 cmd[] = {ID_GET_STRING_ATTRIBUTE, sizeof(steam->serial_no), ATTRIB_STR_UNIT_SERIAL};` with `char serial_no[STEAM_SERIAL_LEN + 1]`, `STEAM_SERIAL_LEN 0x15` (LNX:399, 414); the comment above (LNX:670) says 0x15. Not used by the tweak. |
| C10 | Default identity strings | 07: vendor `Steam Controller`, category configurable; 08: default `Xbox Wireless Controller` / `Xbox One`, and its `steam` profile uses category `MFi` | **Default `xbox` (08's compatibility argument); `steam` profile uses category `Steam Controller`** (XCHK 9: Apple's profile returns that string; 08 had no way to know). |
| C11 | Mirror shoulders into `Left/Right Bumper` | 08 G13: write both; 07: bumpers are separate spare elements | **Do not mirror.** Apple's native mapping puts L1/R1 on `Left/Right Shoulder` only (07 section 3.9); the bumper elements carry their own names/symbols ("L4 Button", `l4.button.horizontal`), so mirroring would fire two distinct inputs. Bumpers stay free for optional extras. |
| C12 | Thread that writes the fake | 07: any single serial queue (BLE queue), verified by stress test; 08: main thread only, coalesced | **Main thread, coalesced, tap latch; BLE-queue push as an option.** Both work on macOS (XCHK 4); main matches where the real framework delivers and keeps publish/unpublish and report writes on one thread without locks. CoreMotion stays on the BLE queue. |
| C13 | How to override per-instance getters | 07: class-wide IMP swap dispatching on `self`; 08: isa-swizzle the one instance | **Class-wide swap** (XCHK 6 ran it; also covers captures through a weak set). isa-swizzle is acceptable but unnecessary. `isSnapshot` is left alone (F5). |
| C14 | Late-observer replay | 07: replay to every late connect-observer; 08: only if `+controllers` was not called since publish | **08's rule** (avoids a double slot in Unreal). |
| C15 | `GCMotion.sensorsActive` | 07: setter is a no-op, always YES; 08: "setter accepted", honour it | **Always YES on the snapshot** (XCHK 8), so SDL's read gate (MFI:1156) is always open; nothing to hook. |
| C16 | LiveProcess usage strings | 01: missing from `LiveProcess/Info.plist` (risk); 06: injected by build settings | **06 is right** (pbxproj:1617-1625). Whether CoreBluetooth works in the extension is still UNKNOWN. |
| C17 | Rumble body length / fields | Android USB: intensity = max(l, r); Linux: left gain 2; SDL iOS: 9 bytes, intensity 0, gains 0; SDL Android: 8 bytes | **SDL iOS: 9 bytes, zeros** (TRI:612-618, HIDM:613). |
| C18 | Rumble refresh | Android 200 ms; Linux 50 ms; SDL / Steamless 40 ms | **40 ms** (TRI:44-45). |
| C19 | GATT status 7 | Android comment: "invalid attribute length" | ATT 0x07 = Invalid Offset, 0x0D = Invalid Attribute Value Length (SRC SDK/CoreBluetooth.framework/Headers/CBError.h:62, 68). Consistent with a long write into a 9-byte attribute. |
| C20 | 0x42 vs 0x45 | Android: "legacy vs current firmware" | Transport variants: `ID_TRITON_CONTROLLER_STATE = 0x42`, `ID_TRITON_CONTROLLER_STATE_BLE = 0x45` (STR:554-556); 0x42 adds a quaternion (LNX:2325, 2351-2354). |
| C21 | Feature report id 0x02 | Android / Steamless: "fallback" | Dongle's feature report (`REPORT_ID_FEATURES_DONGLE = 2`, 05 section 1.2). Irrelevant on BLE (no id on air). |
| C22 | BLE report rate | Android README 66 Hz; Android code comment 150 Hz; Steamless 157 Hz | Unresolvable from source; measure on the iPad. |

---

## 10. UNKNOWNs of one spec answered by another spec or by source

| Open in | Question | Answer |
|---|---|---|
| 03 | Gyro / accel scale and axis remap | 5.1-5.2: +-2000 dps, +-2 g, `(X, Z, -Y)` (TRI:294-301, LNX:75-82, 2431-2439). |
| 03, 01 | How to enable the IMU over BLE, and is it needed | `87 03 30 18 00` (or folded into the maintenance message) on `6C34` (TRI:130-155, HIDM:635); required on BLE (LNX:1249-1266). |
| 01, 02 | Does `6C34` exist / accept this framing on the 2026 controller | Strong evidence, still not hardware-proven here: SDL Android refuses to register a Triton unless the characteristic exists (SJAVA:637-644) and both Valve back ends write Triton feature reports to it. |
| 04 | Which physical button carries 0x40 / 0x4000 | 0x40 = right centre "≡ Menu / Start", 0x4000 = "View / Back" (SLH:91, 101; LNX:2365, 2373). |
| 03 | Units of the battery tail bytes | mV, mV, mV, mA, mA, thousandths of a degree C (LNX:1016-1024, 05 section 1.5). |
| 03 | Trigger rest / end-stop, pad extent, pressure scale | Rest exactly 0, full exactly 0x7FFF, FULL bit on at 95-100 % and off near 80 %; pads saturate at +-32767; contact area resting 259-381, press >= 1800 (Steamless measurements, 05 section 3.3). |
| 04 | Lizard watchdog timeout | Only "several seconds" (Steamless); 2-3 s refresh is sufficient in every reference. Exact value stays UNKNOWN. |
| 04, 03 | Advertised name | Prefix `"Steam Ctrl"` (SJAVA:705, SMGR:548). Suffix UNKNOWN. |
| 01 (#13) | LiveProcess lacks the Bluetooth usage string | No: build-time `INFOPLIST_KEY_*` (C16). |
| 05 | Any GATT detail at all | Entirely answered by 01 / 04 (section 1). The three sources of 05 run over HOGP, which CoreBluetooth does not expose. |
| 05 | Is 0x45 ever shorter than 46 with id | Valve code says never (C8). |
| 07 | Which physical button is Menu vs Options | `buttonMenu` = 0x40, `buttonOptions` = 0x4000 (C5). |
| 07 | GCMotion / CoreMotion axis mapping "left to the IMU spec" | 5.4 / 5.5 (INFERRED defaults, configurable). |
| 08 | `CMAuthorizationStatus` enum values | 0 / 1 / 2 / 3, Authorized = 3 (CMAuthorization.h:23-28). |
| 08 | Is a custom `handlerQueue` honoured for snapshot writes | Yes on macOS (XCHK 4; 07 `exp_a`). |
| 08 | `GCDeviceBattery` fabrication untested | Works on macOS (07 `exp_g`: subclass + hooked `-battery`). |
| 08 | Native product category of the Steam Controller | `"Steam Controller"` (XCHK 9; 07 section 3.9). |
| 04, 08 | Which Apple OS exposes the pad natively | Partial: the profile class exists in macOS 27.3 (XCHK 9) and SDL guards `+[GCController supportsHIDDevice:]` with `@available(macOS 27.4, *)` (SRC MFI:1748-1749). iPadOS: UNKNOWN. |
| 02 | Is the IMU setting subject to the watchdog | INFERRED yes: SDL re-sends it in every maintenance message (TRI:143-147). Covered by the IMU-dead detector either way. |

---

## 11. Spot-check results (claims where a wrong value means the hardware silently does nothing)

| # | Claim (spec) | Checked against | Result |
|---|---|---|---|
| 1 | Service UUID `100F6C32-1735-4313-B402-38567131E5F3` (01, 02, 04) | HIDM:77; SJAVA:60; BHM:27 | PASS |
| 2 | Input characteristics `100F6C7A` = 0x45 and `100F6C7C` = 0x47, `report_length = 45` (01, 04) | HIDM:81-82, 752-765; SJAVA:62-63, 358-367 | PASS |
| 3 | Feature characteristic `100F6C34`; write starts after the id byte, with response, `MIN(length, 64)` (01, 02, 04) | HIDM:85, 635, 1078-1086 | PASS |
| 4 | Output report characteristic = `100F6C` + (id + 0x35), only ids >= 0x80; id stripped; with response (01, 02, 04) | HIDM:773-784, 607-616 | PASS |
| 5 | Notification has no report id; byte 0 = sequence (01, 03, 04) | HIDM:589-597; BHM:411-421; STR:632 | PASS |
| 6 | Maintenance message `87 06 09 00 00 30 18 00`, sent at first update then every 3000 ms (01, 02, 04) | TRI:130-155, 500-505; enum indices recounted by script: 9, 48, 0x0018 | PASS |
| 7 | Layout A raw offsets: buttons 1, triggers 5/7, sticks 9/11/13/15, IMU ts 29, accel 33/35/37, gyro 39/41/43, size 45 (03, 04) | STR:586-595, 631-650 + `offs.c` static asserts | PASS |
| 8 | Layout B: pad timestamp at 17, pads +2, u16 IMU timestamp at 31 in 32 us units, accel/gyro unchanged (03, 04) | STR:597-607, 652-676; TRI:346-348; `offs.c` | PASS |
| 9 | Gyro `raw/32768 * 2000 dps`, accel `raw/32768 * 2 g`, remap `(X, Z, -Y)` (03, 04, 05) | TRI:294-301, 350-357; LNX:75-82, 2431-2439 | PASS |
| 10 | Button masks, incl. 0x40 = Start, 0x4000 = Back, LT_FULL 0x08000000 (03, 04, 05) | TRI:61-101, 161-184; LNX:2363-2390; SLH:84-102 | PASS |
| 11 | IMU must be enabled on BLE; enable = setting 0x30 value 0x18 (05) | LNX:948-963, 1249-1266 | PASS |
| 12 | Discovery: `retrieveConnectedPeripheralsWithServices:@[180A]` + name prefix "Steam"; unfiltered 20 s scan on local-name prefix "Steam"; 5 s throttle (01, 04) | HIDM:340, 356-369, 389, 436-443, 485-493 | PASS |
| 13 | `setNotifyValue:YES` re-issued until the first report; ready = first notification (01, 04) | HIDM:794-805, 979-988 | PASS |
| 14 | Name prefix `"Steam Ctrl"` for the 2026 controller (01) | SJAVA:705-707; SMGR:548 | PASS |
| 15 | SDL Android writes 62-byte feature / 8-byte rumble values (01) | SJAVA:759, 776 (`copyOfRange(report, 1, report.length - 1)`); `android/hid.cpp:628-640` passes the buffer through | PASS |
| 16 | Rumble: 10-byte report `80 00 00 00 LL LL 00 RR RR 00`, 40 ms resend (02, 04, 05) | TRI:44-45, 601-624; STR:162-173; `offs.c` (body 9, speeds at 3 and 6) | PASS |
| 17 | Linux lizard-off = `81` then settings `09 = 0`, `47 = 0`; restore = `85` then `8E` (02, 05) | LNX:880-900 (clear at 892, settings 894-900, restore 887-889) | PASS |
| 18 | Serial query is `AE 15 01` (02 section 8.1) | LNX:399, 414, 674 -> length byte is 0x16 | **FAIL** (05 is right; unused by the tweak) |
| 19 | Android `setImuEnabled` has no callers (01, 02, 03) | `grep -rn "setImuEnabled\|setImuMode" app/src`: two definitions + builder + one comment | PASS |
| 20 | Android battery char forwards `data[0]` = charge state, `data[1]` = percent (01, 03) | BHM:426-433 (the comment block at BHM:422-425 above it is stale and says the opposite) | PASS |
| 21 | LiveProcess gets Bluetooth/Motion usage strings from build settings (06) vs "lacks them" (01) | pbxproj:1617-1625, 1643; `LiveProcess/Info.plist` has only `bluetooth-central` (:125) | PASS for 06; 01's risk note withdrawn |
| 22 | TweakLoader: `dlopen(..., RTLD_LAZY | RTLD_GLOBAL)` from a constructor, per-app folder recursive, signing top-level only, JIT-less forced on iOS 26 (06) | TweakLoader.m:23, 79-141; LCUtilsExtensions.swift:32; LCBootstrap.m:337-342; dyld_bypass_validation.m:111 | PASS |
| 23 | SDL MFi: `vendorName hasPrefix:@"Steam Controller"` -> Triton; gyro gated on `hasRotationRate`; read gated on `sensorsActive`; conversions `(x, z, -y)` / `-accel` (04, 07, 08) | MFI:147-153, 490-492, 578-581, 902, 1156-1168 | PASS |
| 24 | Snapshot traps: profile handlers only via `setState...`; motion flags off; `isSnapshot` write gate; capture loses identity (07, 08) | XCHK 2, 3, 5, 6, 7, 8 (macOS only) | PASS (macOS) |
| 25 | `CMAttitude initWithQuaternion:` is (w, x, y, z); `CMGyroData` private init takes deg/s floats (07, 08) | XCHK 10, 11 (macOS only) | PASS (macOS) |
| 26 | `sensorsActive` setter "accepted" and should be honoured (08) | XCHK 8: reads YES after `= NO` | **FAIL** as a design input (07 is right) |
| 27 | `steam` identity profile should use category `MFi` (08) | XCHK 9: Apple's profile category is `Steam Controller` | **FAIL** (corrected in 7.4) |
| 28 | ATT error 7 is Invalid Offset, not invalid length (01, 02) | CBError.h:62, 68 | PASS |

---

## 12. Genuinely unknown until real hardware, and how the implementation stays robust

| # | Unknown | Robustness / self-diagnosis |
|---|---|---|
| H1 | Real GATT table: which characteristics exist, order, property bits | Log the whole table at every connection. Select by exact UUID. Fail loudly ("no input characteristic") instead of hanging. |
| H2 | Firmware exposes 0x45, 0x47 or both | Parse both layouts by characteristic; subscribe to both; rule in 2.1; config `input`. |
| H3 | `6C34` present; accepted write length; write-without-response support | Length ladder 64/63/62/short driven by the write callback; choose write type from property bits; log error codes. Success criterion = IMU timestamp starts changing within 500 ms of the write. |
| H4 | Pairing / encryption requirement and whether iPadOS shows a pairing alert; behaviour of resign-active during it | 1 s `setNotifyValue:` retry until the first report; never tear down on resign-active; log ATT errors 0x05 / 0x0F and `CBErrorPeerRemovedPairingInformation` with a "forget device in Settings" hint. |
| H5 | Does `retrieveConnectedPeripheralsWithServices:` return the system-connected pad, with which service UUIDs, and is `name` set | Multi-UUID list, nil-name fallback, saved identifier, periodic 5 s retry, 20 s scan fallback; log every candidate. |
| H6 | IMU fields before/without the enable (zeros, frozen, live) | Timestamp-changed liveness; expose "IMU live" in the log; IMU-dead detector re-sends the settings. |
| H7 | IMU timestamp unit (1 us vs 16 us) and 0x47 trackpad timestamp unit | Host clock for all output timestamps; auto-classification from the delta ratio; `dt` falls back to host time. |
| H8 | True IMU full-scale ranges | Log |accel| at rest (expect 16384); config `gyroScale`, `accelScale`. |
| H9 | Absolute axis signs; Apple's real GCMotion convention; the orientation table of 5.5 | Four signed-permutation config keys (`gcGyroMap`, `gcAccelMap`, `cmGyroMap`, `cmAccelMap`) + `cmOrient`; a "calibration log" mode that prints raw and mapped vectors at 5 Hz so three gestures (flat at rest, yaw left, pitch up) settle every sign. |
| H10 | Lizard watchdog timeout; whether watchdog-off (0x47) works over BLE; whether lizard keyboard/mouse output reaches iPadOS | 2 s keep-alive regardless; optional `linuxInit`; note in the log if the user reports stray cursor/keys. |
| H11 | BLE notification rate and batching on iPadOS; MTU | Log rate, inter-arrival jitter, `maximumWriteValueLengthForType:`; warn on 20-byte notifications. |
| H12 | Whether iPadOS itself publishes the pad as a `GCController` (and with motion), and whether that coexists with our CoreBluetooth link | Start-up probe of the profile class and of `orig +controllers`; `native` policy key; never publish a duplicate silently. Check this first: it may shrink the project to "gyro only". |
| H13 | Every snapshot behaviour on iPadOS (handler matrix, private selectors, element list on older iOS, gesture recognisers on Home/Options, whether iOS feeds a snapshot's `GCMotion` from device sensors) | Start-up self-test on throw-away snapshots with logged pass/fail; `respondsToSelector:` guards with getter-hook fallbacks; look paddles up by name and tolerate nil; log `fake.motion.rotationRate` drift while only the iPad moves. |
| H14 | Games that use only `controller.input` (empty on snapshots) | Log the first call to `-[GCController input]` on the fake; plan B = `GCVirtualController` (iOS 17 hidden mode) or the private Tier 2 of 07 section 6. |
| H15 | `whenConnected` CoreMotion pass-through, `+authorizationStatus` interplay, real default intervals | Config `cm=always|whenConnected|off`; log every hooked call with arguments once. |
| H16 | CoreBluetooth inside `LiveProcess.appex` (multitask) | Bring-up in normal Run mode; log `isLiveProcess`; treat multitask as unsupported until tested. |
| H17 | Two centrals in one process (an SDL game with its own `HIDBLEManager`) | Detect the class, log, config `standDownIfSDLBLE`. |
| H18 | Meaning of 5-byte report 0x44 on `6C79`, reports 0x40 / 0x7B, button bits 30/31 | Debug option to subscribe and hex-log only; never parsed. |
| H19 | Haptic side byte (Linux/OpenSC 1 = left on 0x81; Steamless 0 = left on 0x82), rumble `type` / `intensity` / gain semantics | Haptics are out of the first milestone; if added, make `side` configurable and test 0/1 per report id. |
| H20 | Menu/View physical placement as felt by the user | `swapMenuView` key. |

---

## 13. Things that contradict the assumptions of the assignment

1. The main "protocol source" (SteamController-Android) has **no working BLE command path**: no
   lizard-off, no keep-alive, no IMU enable, and its write characteristic is a haptic output
   report. Everything needed for gyro over BLE comes from Valve's SDL code (HIDM + TRI).
2. "IMU at bytes 30-45" is the id-prefixed numbering; in the CoreBluetooth value it is 29-44, and a
   second layout (0x47 on `100F6C7C`) exists that the project notes do not mention.
3. `refs/linux/hid-steam.c` fully supports the 2026 controller, including BLE, and is
   Valve-authored; it is where "IMU needs enabling on BLE" and the battery units come from.
4. Apple's GameController already contains a Steam Controller profile on macOS 27.3
   (`_GCSteam2ControllerProfile`, category "Steam Controller") and SDL already consumes that native
   path. Whether the target iPad does the same decides how much of this tweak is needed.
5. A snapshot `GCController` is writable but silent in four ways (profile handlers, motion
   capability flags, `+controllers`/`+current`, `controller.input`); the staging-snapshot pattern
   and the hooks of section 7 are mandatory, not optional polish.
6. Gyro aiming in Unity/Unreal titles goes through `CMMotionManager`, not `GCMotion`; the
   CoreMotion redirection is the feature that matters for those games, and it needs an
   orientation-dependent axis mapping that no reference provides (5.5 is derived, not sourced).
7. SDL's own tree states that AI must not be used for contributions to SDL (`refs/SDL/CLAUDE.md`,
   noted by reader 01). Nothing here contributes to SDL; it is only read.
