# 03 - Input report layout and gamepad mapping (from refs/SteamController-Android)

Source read: `refs/SteamController-Android` at commit `af6a602` ("V3.0", versionName 3.0).
Device: **Steam Controller 2026**, Valve codename **Ibex** (README.md:3); the report structs are
called **Triton** in Valve/SDL code (`TritonMTUNoQuat_t`, `TritonBatteryStatus_t`). Both names
refer to the same wire format. The Android code calls it "SC2026".

Path shorthand used in citations:

| Short | Full path |
|---|---|
| `A/` | `refs/SteamController-Android/app/src/main/java/com/steamcontroller/android/` |
| `C/` | `refs/SteamController-Android/app/src/main/cpp/` |
| `SDL-T` | `refs/SDL/src/joystick/hidapi/SDL_hidapi_steam_triton.c` |
| `SDL-S` | `refs/SDL/src/joystick/hidapi/steam/controller_structs.h` |
| `SDL-I` | `refs/SDL/src/hidapi/ios/hid.m` |
| `LNX` | `refs/linux/hid-steam.c` |
| `SLC` | `refs/SteamlessController/src/steam/SteamController.h` |

Tags: **UNKNOWN** = could not be determined from source. **INFERRED** = my deduction, not stated
by code. **XREF** = fact taken from a reference other than the Android app (used only to
confirm or contradict it).

A compile-checked copy of the header in section 10 is at
`scratch/03-android-parser/sc_report.h` (+ `test.c` with the offset static-asserts and the
numeric test vectors quoted below; built and run with the host `cc`).

---

## 0. The ten facts that matter most

1. **A BLE notification has NO report-id byte. Byte index 0 of the notification is the
   sequence counter; buttons start at index 1.** Android prepends `0x45` itself and then parses
   with "USB offsets" (= BLE offset + 1). Every offset in the Kotlin code is +1 relative to the
   raw `CBCharacteristic.value` we will receive. (A/bt/BluetoothHidManager.kt:411-421)
2. BLE state notification = **45 bytes** (README.md:84; XREF SDL-I:752-757, LNX:2572).
   USB state report `0x42` = 54 bytes including id (README.md:84; XREF LNX:2553).
3. All multi-byte fields are **little-endian** (A/parser/SteamReportParser.kt:96-113).
4. Buttons: one **u32 LE** at BLE offset 1..4 (USB 2..5), 30 bits used.
5. Triggers: 16-bit, range **0..32767** (not 0..255, not 0..1023).
6. Sticks and trackpads: **s16**, **Y positive = up** (opposite of Linux/HID convention, same as
   GameController.framework).
7. IMU block: BLE offsets **29..44** (USB 30..45): u32 timestamp, accel XYZ s16, gyro XYZ s16.
   The project note "30-45" is correct **for the id-prefixed buffer only**.
8. Battery is **not** in the state report. It is its own report `0x43`
   (`[chargeState, percent, ...]`, 14-byte body), on BLE characteristic `100F6C78-...`.
9. **The Android app never enables the IMU and never consumes it** - `setImuEnabled()` has zero
   callers; gyro is display-only in the debug screen. There is no gyro scale, axis remap, or
   gyro-to-anything mapping in this reference. Take those from SDL/Linux (section 6).
10. The "DS4"/"DualSense" profiles are the Xbox layout with a Sony VID/PID. There is exactly one
    mapping for all profiles (section 8).

---

## 1. How a raw buffer is recognised

### 1.1 Report ids the Android app knows

A/parser/SteamReportParser.kt:10-13

```kotlin
const val REPORT_STATE = 0x45           // current firmware
const val REPORT_STATE_LEGACY = 0x42    // pre-update firmware, identical layout
const val REPORT_BATTERY_STATUS = 0x43  // [chargeState, percent]
const val REPORT_STATUS = 0x44          // 5 bytes, connection status
```

| Id | Android name | Android behaviour |
|---|---|---|
| `0x45` | `REPORT_STATE` | parsed as state |
| `0x42` | `REPORT_STATE_LEGACY` | parsed as state, **same code path, same offsets** (`isStateReportId`, SteamReportParser.kt:18) |
| `0x43` | `REPORT_BATTERY_STATUS` | parsed by `parseBatteryStatus` (SteamReportParser.kt:49-55) |
| `0x44` | `REPORT_STATUS` | constant only. **Never referenced** anywhere else (grep: one hit). Reports with this id are dropped. |
| anything else | - | dropped (section 1.4) |

The Android comments "current firmware" / "pre-update firmware" for 0x45/0x42 are
**contradicted** by every other reference: `0x42` is the USB/dongle report *with* quaternion
(body 53 bytes) and `0x45` is the BLE report *without* quaternion (body 45 bytes).
XREF: SDL-S:554-556 (`ID_TRITON_CONTROLLER_STATE = 0x42`, `ID_TRITON_CONTROLLER_STATE_BLE = 0x45`),
LNX:2325 ("The size for this message payload is 53 in REPORT_ID_INPUT and 45 in REPORT_ID_INPUT2"),
SLC:38-39. The first 45 body bytes are identical in both, which is why Android gets away with it.

### 1.2 USB path (what the parser was written for)

A/usb/HidReportReader.kt:17-43: `bulkTransfer(endpoint, buf, 64, 100 ms)`, then
`raw = buf.copyOf(len)`; `raw[0]` is the HID report id as delivered by the interrupt IN
endpoint. `SteamReportParser.parse(raw)`; if that returns null, `parseRaw(raw)`.

### 1.3 BLE path - exactly what byte 0 is

A/bt/BluetoothHidManager.kt:405-446, the whole notification handler:

```kotlin
val data = ch.value ?: return
...
// BLE strips the HID report ID, so re-attach it before the parsers see the
// data and they can work on the same shape they do over USB.
val short = shortUuid(ch.uuid)
val toForward: ByteArray = when {
    data.size >= 40 -> {
        val withId = ByteArray(data.size + 1)
        withId[0] = SteamReportParser.REPORT_STATE.toByte()     // 0x45
        System.arraycopy(data, 0, withId, 1, data.size)
        withId
    }
    short == VALVE_BATTERY_CHAR && data.size == VALVE_BATTERY_REPORT_LEN -> {   // 0x100f6c78, 14
        byteArrayOf(SteamReportParser.REPORT_BATTERY_STATUS.toByte(), data[0], data[1])
    }
    else -> { /* logged as "Unrecognized short report", forwarded untouched */ data }
}
onReport?.invoke(toForward)
```

Consequences, stated precisely:

- **Raw BLE notification byte 0 = sequence number.** There is no report id, no length byte, no
  type byte, no `01 00` version header (that header belongs to the 2015 controller / Deck
  `ValveInReport_t`, not to Triton - SDL-S:550 "Triton and derivatives do not use the
  ValveInReport_t structure").
- Android classifies a notification as "state" **purely by length `>= 40`**, from *any*
  subscribed characteristic. It does not look at which characteristic it arrived on.
- Android classifies "battery" by **characteristic short id `0x100f6c78` AND length exactly 14**
  (BluetoothHidManager.kt:52-53, 426), and keeps only `data[0]` (charge state) and `data[1]`
  (percent).
- Anything else is forwarded as-is, *without* an id. See hazard H2 in section 11.

Which characteristic carries the state report is **not hard-coded in the Android app**: it
subscribes to every notify-capable characteristic of service
`100f6c32-1735-4313-b402-38567131e5f3` whose first 32 bits are in
`0x100f6c75 .. 0x100f6c7a` inclusive (BluetoothHidManager.kt:27-29, 364-373), one CCCD write at
a time (`00002902-0000-1000-8000-00805f9b34fb`, value `ENABLE_NOTIFICATION_VALUE` = `01 00`;
BluetoothHidManager.kt:33, 494-503).

XREF that pins it down (SDL-I:81-82, 752-765, 773-777): Valve's own iOS code uses

```
characteristic UUID = 100F6C(0x35 + reportId)-1735-4313-B402-38567131E5F3
0x45 -> 100F6C7A-...   report_length = 45
0x47 -> 100F6C7C-...   report_length = 45   (different layout, see section 9)
```

and prepends the id on read exactly like Android does (SDL-I:589-595). The rule `0x35 + id`
also explains Android's two observations: battery `0x43` -> `100F6C78` (14 bytes =
`sizeof(TritonBatteryStatus_t)`), and the 5-byte reports Android saw on `100F6C79`
(BluetoothHidManager.kt:48-50) = id `0x44` = SLC:41 "REPORT_STATUS 5 bytes". **INFERRED**: the
Android notify window `6C75..6C7A` therefore corresponds to report ids `0x40..0x45`, and
Android **never subscribes to `100F6C7C` (0x47)**.

### 1.4 Dispatch after parsing

A/service/ControllerService.kt:440-456

```kotlin
private fun onHidFrame(state: SteamControllerState, raw: ByteArray) {
    if (raw.isEmpty()) return
    val reportId = raw[0].toInt() and 0xFF
    SteamReportParser.parseBatteryStatus(raw)?.let { battery -> ...; return }
    if (!SteamReportParser.isStateReportId(reportId)) return
    _stateFlow.value = state
    _rawReportFlow.value = raw
    handleState(state)
}
```

Order: (1) empty -> drop; (2) `raw[0]==0x43 && size>=3` -> battery, stop; (3) `raw[0]` not in
{0x45, 0x42} -> drop; (4) state.

### 1.5 Length rules (all expressed on the id-prefixed buffer, as in the Kotlin)

A/parser/SteamReportParser.kt:15, 21, 23-35, 69

| Rule | Id-prefixed length | Equivalent raw BLE length |
|---|---|---|
| `MIN_REPORT_LEN` - below this `parse()` returns null and `parseRaw()` returns an all-zero `SteamControllerState()` | `< 40` | `< 39` |
| BLE "this is a state report" gate (BluetoothHidManager.kt:416) | - | `>= 40` |
| `IMU_REPORT_LEN` - IMU fields read only if `size >= 46`, else all IMU fields 0 and `imuValid=false` | `>= 46` | `>= 45` |
| Battery | `>= 3` and `[0]==0x43` | exactly 14 on `100F6C78` |

Notes:
- `40` is arbitrary. The non-IMU part needs only 30 id-prefixed bytes (29 raw). No reference
  ever shows a state report shorter than 46/45.
- `parse()` does **not** reject a wrong id; it only logs `Unexpected report ID` at verbose and
  parses anyway (SteamReportParser.kt:25-29). Rejection happens later in `onHidFrame`.
- Android's comment that the report "stops short" when the IMU is off (SteamReportParser.kt:65-68,
  A/parser/SteamControllerState.kt:22-24) is **not supported** by the other references: the
  Linux driver requires `size == 46` for 0x45 and `size == 54` for 0x42 unconditionally
  (LNX:2553, 2572) and SDL-I expects exactly 45 bytes per BLE notification (SDL-I:756, 810).
  **INFERRED**: the report is fixed-size and the IMU block is always present; with IMU mode off
  its contents are **UNKNOWN** (zeros or stale - SteamlessController says "The IMU fields beyond
  are off and would be noise", refs/SteamlessController/src/app/ControllerManager.cpp:1313).
  So `imu_valid` by length is necessary but not sufficient; use "timestamp changed since last
  report" as the liveness test, as SDL does (SDL-T:289).

---

## 2. State report - complete byte table

Source of every row: A/parser/SteamReportParser.kt:57-94 and A/parser/SteamControllerState.kt:3-33.
Layout confirmed byte-for-byte by XREF SDL-S:631-650 (`TritonMTUNoQuat_t`, `#pragma pack(1)` at
SDL-S:24), LNX:2324-2354, SLC:79-147.

`BLE` = index into the raw notification from `100F6C7A`. `USB` = index into the id-prefixed
buffer (what the Kotlin uses).

| BLE | USB | Size | Type | Field (Kotlin name) | Range / notes |
|---|---|---|---|---|---|
| - | 0 | 1 | u8 | report id | 0x45 (BLE, synthesised) or 0x42 (USB) |
| 0 | 1 | 1 | u8 | sequence counter | rolling 0..255, wraps. Android ignores it (SteamReportParser.kt:58). |
| 1 | 2 | 1 | bits | buttons byte 0 | see section 3 |
| 2 | 3 | 1 | bits | buttons byte 1 | |
| 3 | 4 | 1 | bits | buttons byte 2 | |
| 4 | 5 | 1 | bits | buttons byte 3 ("flags") | top 2 bits unused |
| 5 | 6 | 2 | **u16 LE** in Android (`readUInt16LE`); s16 in SDL/Linux | `leftTrigger` | 0 released .. 32767 full |
| 7 | 8 | 2 | same | `rightTrigger` | 0 .. 32767 |
| 9 | 10 | 2 | s16 LE | `leftJoyX` | -32768..32767, + = right, centre ~0 |
| 11 | 12 | 2 | s16 LE | `leftJoyY` | + = **up** |
| 13 | 14 | 2 | s16 LE | `rightJoyX` | + = right |
| 15 | 16 | 2 | s16 LE | `rightJoyY` | + = **up** |
| 17 | 18 | 2 | s16 LE | `leftPadX` | 0 when not touched (SLC:131) |
| 19 | 20 | 2 | s16 LE | `leftPadY` | + = **up** |
| 21 | 22 | 2 | u16 LE | `leftPadContact` | pressure / contact area, 0 = none |
| 23 | 24 | 2 | s16 LE | `rightPadX` | |
| 25 | 26 | 2 | s16 LE | `rightPadY` | + = **up** |
| 27 | 28 | 2 | u16 LE | `rightPadContact` | pressure / contact area |
| 29 | 30 | 4 | u32 LE | `imuTimestamp` | units disputed, see section 6 |
| 33 | 34 | 2 | s16 LE | `accelX` | |
| 35 | 36 | 2 | s16 LE | `accelY` | |
| 37 | 38 | 2 | s16 LE | `accelZ` | |
| 39 | 40 | 2 | s16 LE | `gyroX` | |
| 41 | 42 | 2 | s16 LE | `gyroY` | |
| 43 | 44 | 2 | s16 LE | `gyroZ` | **last byte of a BLE state report is BLE index 44** |
| 45 | 46 | 2 | s16 LE | quaternion W | **0x42 (USB) only.** XREF LNX:2351-2354, SDL-S:580-583. Not read by Android. |
| 47 | 48 | 2 | s16 LE | quaternion X | 0x42 only |
| 49 | 50 | 2 | s16 LE | quaternion Y | 0x42 only |
| 51 | 52 | 2 | s16 LE | quaternion Z | 0x42 only; last byte USB index 53 |

Totals: BLE body 45 bytes; USB 0x45 = 46 with id; USB 0x42 = 54 with id.

Exact reader semantics (SteamReportParser.kt:96-113): `readInt16LE` = `((hi<<8)|lo).toShort()`
(two's complement); `readUInt16LE` = `(hi<<8)|lo` as non-negative Int; `readUInt32LE` builds a
Kotlin `Int`, so a timestamp >= 2^31 becomes **negative** in the Android model. In C use
`uint32_t`.

Not present anywhere in the state report: battery level, d-pad as hat, trigger-as-8-bit,
per-pad timestamp (that is the 0x47 variant, section 9), any capacitive *analog* value (touch is
1 bit each).

---

## 3. Button bits

`buttons = b[BLE 1] | b[BLE 2] << 8 | b[BLE 3] << 16 | b[BLE 4] << 24`
(SteamReportParser.kt:60-63, using USB indices 2..5).

Source: A/parser/SteamControllerState.kt:39-77. Confirmed by XREF SDL-T:64-100, LNX:2356-2390,
SLC:84-120, refs/OpenSteamController/src/devices/steam_controller.rs:47-78 (all five agree on
every bit position).

| u32 mask | BLE byte.bit | USB byte.bit | Android name | Physical control | Kind |
|---|---|---|---|---|---|
| `0x00000001` | 1.0 | 2.0 | `A` | A (south) | mechanical |
| `0x00000002` | 1.1 | 2.1 | `B` | B (east) | mechanical |
| `0x00000004` | 1.2 | 2.2 | `X` | X (west) | mechanical |
| `0x00000008` | 1.3 | 2.3 | `Y` | Y (north) | mechanical |
| `0x00000010` | 1.4 | 2.4 | `QUICK_ACCESS` | Quick Access ("...") button | mechanical |
| `0x00000020` | 1.5 | 2.5 | `RS` | right stick click (R3) | mechanical |
| `0x00000040` | 1.6 | 2.6 | `MENU` | Menu / Start (right centre button) | mechanical |
| `0x00000080` | 1.7 | 2.7 | `R4` | right upper back paddle | mechanical |
| `0x00000100` | 2.0 | 3.0 | `R5` | right lower back paddle | mechanical |
| `0x00000200` | 2.1 | 3.1 | `RB` | right bumper (R1) | mechanical |
| `0x00000400` | 2.2 | 3.2 | `DPAD_DOWN` | d-pad down | mechanical |
| `0x00000800` | 2.3 | 3.3 | `DPAD_RIGHT` | d-pad right | mechanical |
| `0x00001000` | 2.4 | 3.4 | `DPAD_LEFT` | d-pad left | mechanical |
| `0x00002000` | 2.5 | 3.5 | `DPAD_UP` | d-pad up | mechanical |
| `0x00004000` | 2.6 | 3.6 | `VIEW` | View / Select / Back (left centre button) | mechanical |
| `0x00008000` | 2.7 | 3.7 | `LS` | left stick click (L3) | mechanical |
| `0x00010000` | 3.0 | 4.0 | `STEAM` | Steam / Guide | mechanical |
| `0x00020000` | 3.1 | 4.1 | `L4` | left upper back paddle | mechanical |
| `0x00040000` | 3.2 | 4.2 | `L5` | left lower back paddle | mechanical |
| `0x00080000` | 3.3 | 4.3 | `LB` | left bumper (L1) | mechanical |
| `0x00100000` | 3.4 | 4.4 | `RS_TOUCH` | right stick touched | **capacitive** |
| `0x00200000` | 3.5 | 4.5 | `TP_RT` | right trackpad active (touch or click) | **capacitive** |
| `0x00400000` | 3.6 | 4.6 | `TP_RT_CLICK` | right trackpad physical click | mechanical |
| `0x00800000` | 3.7 | 4.7 | `RT_FULL` | right trigger fully pulled (digital end stop) | mechanical |
| `0x01000000` | 4.0 | 5.0 | `LS_TOUCH` | left stick touched | **capacitive** |
| `0x02000000` | 4.1 | 5.1 | `TP_LT` | left trackpad active (touch or click) | **capacitive** |
| `0x04000000` | 4.2 | 5.2 | `TP_LT_CLICK` | left trackpad physical click | mechanical |
| `0x08000000` | 4.3 | 5.3 | `LT_FULL` | left trigger fully pulled | mechanical |
| `0x10000000` | 4.4 | 5.4 | `GRIP_RT` | right grip sensor | **capacitive** |
| `0x20000000` | 4.5 | 5.5 | `GRIP_LT` | left grip sensor | **capacitive** |
| `0x40000000` | 4.6 | 5.6 | - | unmapped in every reference (LNX:2389) | UNKNOWN |
| `0x80000000` | 4.7 | 5.7 | - | unmapped in every reference (LNX:2390) | UNKNOWN |

Naming traps:
- **Menu vs View.** Android/SteamlessController/Linux: `0x40` = Menu (acts as *Start*), `0x4000`
  = View (acts as *Select/Back*). SDL uses the **opposite names** for the same bits
  (`TRITON_LBUTTON_VIEW = 0x40`, `TRITON_LBUTTON_MENU = 0x4000`, SDL-T:71, 81) but the same
  function: `0x40 -> SDL_GAMEPAD_BUTTON_START`, `0x4000 -> SDL_GAMEPAD_BUTTON_BACK`
  (SDL-T:178-181). Go by function: **0x40 = Start, 0x4000 = Back/Select.**
- **"Grip".** In Android, `GRIP_LT/GRIP_RT` (bits 28/29) are the capacitive grip *sensors*; the
  four back *paddles* are `L4/L5/R4/R5`. Linux calls the paddles `BTN_GRIPL/GRIPL2/GRIPR/GRIPR2`
  ("left top grip button" etc., LNX:2366-2377). Same bits, different words.
- `LT_FULL` is `0x08000000`, **not** `0x00400000` (that is the right pad click) - explicit warning
  at A/input/ButtonMapping.kt:37-39.
- Which paddle is physically upper vs lower: Linux says 4 = "top", 5 = "bottom" (LNX:2366-2377).
  Android does not say. Treat as XREF.

Which bits Android treats as noisy: A/service/ControllerService.kt:95-108 - capacitive bits
(`GRIP_*`, `TP_LT`, `TP_RT`, `LS_TOUCH`, `RS_TOUCH`) "are capacitive and inherently noisy when
the controller is held". Note `TP_LT_CLICK`/`TP_RT_CLICK` are also left out of the debounce mask
although they are physical clicks.

---

## 4. Value ranges and normalisation used by Android

| Quantity | Raw | Android normalisation | Cite |
|---|---|---|---|
| Stick | s16 | legacy path: `v / 32767f` (so -32768 gives -1.00003, **not clamped**); uinput path: passed through as integer after calibration, clamped to +-32767 | A/input/GamepadMapper.kt:11, 29-32; A/input/JoystickCalibration.kt:38-39 |
| Trigger | u16, 0..32767 | uinput: `(t * 255 / 32767).coerceIn(0, 255)` integer division (truncates); legacy: `t / 32767f` unclamped | A/uinput/UInputGamepad.kt:280-281; GamepadMapper.kt:12, 33-34 |
| Trackpad X/Y | s16 | never normalised; used only as deltas for mouse (section 8.6). Debug UI labels "+-32767" | A/ui/DebugScreen.kt:99-107 |
| Trackpad pressure | u16 | **parsed, never used** (no reader of `leftPadContact`/`rightPadContact` anywhere) | SteamReportParser.kt:81, 84 |
| IMU | s16 / u32 | **parsed, never scaled, never used** except `toString()` in the debug screen | DebugScreen.kt:109-123 |
| Debug bar | - | signed: `(v + 32768) / 65535f`; unsigned: `v / 32767f` | DebugScreen.kt:155 |

Trigger integer test vectors (`t*255/32767`): 0->0, 128->0, 129->1, 16384->127, 32639->254,
32767->255, 32768+->255 (clamp).

XREF normalisations (for comparison, not Android): SDL trigger `t * 2 - 32768` into an s16 axis
(SDL-T:237-240); SDL pad `x / 65536.0f + 0.5f`, `-(float)y / 65536.0f + 0.5f`, pressure
`/ 32768.0f` (SDL-T:266-273); Rust `v / 32767.0` for everything
(refs/OpenSteamController/src/devices/steam_controller.rs:39, 211-214).

---

## 5. Y-axis sign conventions

- Device convention: **Y positive = up** for both sticks and both trackpads. Evidence:
  - A/uinput/UInputGamepad.kt:298 `// SC2026 reports Y positive = up; Linux input ABS_Y convention is Y positive = down.`
  - UInputGamepad.kt:367 `// SC2026 Y up positive -> mouse Y down positive: invert`
  - UInputGamepad.kt:386 `// Y positive = up on SC2026; scroll wheel positive = up -> keep sign.`
  - XREF SLC:127 "+0x7FFF = up"; SDL-T:243-248 negates both stick Y; LNX:2423, 2425 use sign -1 for ABS_Y/ABS_RY.
- X positive = right (SLC:126, 128).
- Android therefore **negates Y** on both output paths because its targets are Y-down
  (uinput: UInputGamepad.kt:299-300; legacy: GamepadMapper.kt:30, 32).
- **For GameController.framework do NOT negate.** `GCControllerDirectionPad.yAxis` is +1 = up,
  the same as the device. (Project note, not from the Android source.)
- D-pad in Android is Y-down too: `DPAD_DOWN -> +1`, `DPAD_UP -> -1` (UInputGamepad.kt:290-294,
  GamepadMapper.kt:115-119). For GC flip it: up = +1.

---

## 6. IMU block

### 6.1 What Android does

- Parses 16 bytes at USB 30..45 / **BLE 29..44** when the buffer is long enough
  (SteamReportParser.kt:69, 85-92).
- Stores raw: `imuTimestamp: Int`, `accelX/Y/Z: Short`, `gyroX/Y/Z: Short`
  (SteamControllerState.kt:25-32). Comment there: timestamp "UInt32 LE, ~16us units (stored raw)".
- Displays the six shorts as decimal text in the debug screen (DebugScreen.kt:109-123).
  The timestamp and `imuValid` are **not displayed and not read by anything**.
- **Never enables it.** `SteamHidProtocol.setImuEnabled` (A/usb/SteamHidProtocol.kt:83-87) and
  `BluetoothHidManager.setImuEnabled` (BluetoothHidManager.kt:284-286) exist but have **no call
  site** (repo-wide grep). README.md:161: "parsed and shown in the debug view but not yet routed
  anywhere".
- The BLE variant would not work as written anyway: it enqueues
  `SteamCommands.setImuMode(enabled)`, which always builds a **64-byte padded**
  `[0x01, 0x87, 0x03, 0x30, 0x18, 0x00, 0...]` buffer (A/protocol/SteamCommands.kt:58-71, 108-115;
  `setImuMode` has no `padded` parameter), and the same file documents that a 64-byte write to
  that characteristic is rejected with GATT status 7 (SteamCommands.kt:52-56).

So from this reference: gyro scale = **UNKNOWN**, accel scale = **UNKNOWN**, axis orientation =
**UNKNOWN**, whether the IMU block is live over BLE without an enable command = **UNKNOWN**,
how to enable it over BLE = **UNKNOWN** (another spec must cover the `100F6C34` feature-report
channel that SDL-I uses).

The setting itself, for reference (A/protocol/SteamCommands.kt:28, 35, 38-39; XREF
refs/SDL/src/joystick/hidapi/steam/controller_constants.h:479, 542-543 confirms the numbers):
`CMD_SET_SETTINGS = 0x87`, `SETTING_IMU_MODE = 0x30`, value `0x0018` =
`SEND_RAW_ACCEL (0x0008) | SEND_RAW_GYRO (0x0010)`, `0x0000` = off. Setting entry on the wire:
`[key u8][value u16 LE]` (SteamCommands.kt:74-82).

### 6.2 XREF - scale, axes, timestamp (needed for CMMotionManager; none of this is in Android)

| Item | Value | Cite |
|---|---|---|
| Gyro full scale | +-2000 deg/s over s16: `dps = raw / 32768.0 * 2000`; rad/s = that * pi/180 | SDL-T:294-296; LNX:80-82 (16 LSB per dps, approx.) |
| Accel full scale | +-2 g over s16: `g = raw / 32768.0 * 2`; 16384 LSB per g | SDL-T:299-301; LNX:75-77 |
| Axis remap to SDL sensor frame | `out = ( rawX, rawZ, -rawY )` for both gyro and accel | SDL-T:294-296, 299-301 |
| Same remap in Linux | accel: ABS_X=+X(34), ABS_Z=-Y(36), ABS_Y=+Z(38); gyro: ABS_RX=+X(40), ABS_RZ=-Y(42), ABS_RY=+Z(44) (USB offsets) | LNX:2431-2438 |
| Timestamp (0x42/0x45, u32) | SDL treats the difference of consecutive values **directly as microseconds** | SDL-T:289-292 |
| Timestamp per Android/SteamlessController | "~16 us units" | SteamControllerState.kt:26; SLC:141 |
| Liveness test | process IMU only when `timestamp != last_timestamp` | SDL-T:289 |
| Nominal rate | `TRITON_SENSOR_UPDATE_INTERVAL_US 4032` (~248 Hz), "Always 1kHz according to USB descriptor, but actually about 4 ms" - USB figure | SDL-T:41-42 |

**Timestamp unit is a real conflict (1 us vs ~16 us) -> UNKNOWN.** Recommendation: do not derive
`CMDeviceMotion.timestamp` from it; stamp samples with host time, and use the field only for
"changed?" and (optionally) for delta-t after measuring it on hardware against report arrival.

**INFERRED** raw device frame, from SDL's remap and SDL's documented gamepad sensor frame
(+X right, +Y up, +Z toward the player): raw **+X = right, +Y = away from the player (forward),
+Z = up**. Verify on hardware before trusting signs.

---

## 7. Battery report (0x43) and other non-state reports

### 7.1 Battery

A/parser/SteamReportParser.kt:49-55, A/parser/BatteryStatus.kt:10-36.

Id-prefixed: `[0x43, chargeState, percent, ...]`; raw BLE on `100F6C78`: `[chargeState, percent, 12 more bytes]`, total 14.

```kotlin
if (report.size < 3) return null
if ((report[0].toInt() and 0xFF) != REPORT_BATTERY_STATUS) return null
val chargeState = report[1].toInt() and 0xFF
val percent = (report[2].toInt() and 0xFF).coerceIn(0, 100)
```

| chargeState | Constant | Meaning |
|---|---|---|
| 1 | `DISCHARGING` | on battery; percent is real |
| 2 | `CHARGING` | charging |
| 4 | `CHARGING_DONE` | observed whenever the cable is in, even at 92 % -> "on external power" (BatteryStatus.kt:25-28) |
| 0 | - | XREF `k_EChargeStateReset` (SDL-S:680) |
| 3 | - | XREF `k_EChargeStateSrcValidate` (SDL-S:683); Rust treats 2 and 3 as charging |

- `percent` is 0..100, no scaling. **While on the charger the firmware pins percent to 100**
  (observed `04 64`; BatteryStatus.kt:19-23). Android shows `"$percent%"` only when
  `chargeState == 1`, otherwise the literal "Charging" (BatteryStatus.kt:30).
- Remaining 12 bytes: Android leaves them "unidentified" (BluetoothHidManager.kt:427-430).
  XREF full struct (SDL-S:687-697, LNX:356-365), all u16 LE after the two u8:
  battery voltage, system voltage, input voltage, battery current, input current, temperature.
  Units **UNKNOWN**.
- Cadence **UNKNOWN** (Android log says samples "seconds apart", BluetoothHidManager.kt:44-46).

### 7.2 Everything else

| Id | BLE char (INFERRED `0x35+id`) | Length | What Android does | What it is |
|---|---|---|---|---|
| `0x44` | `100F6C79` | 5 | Constant defined, never used. Over BLE the 5-byte payload is forwarded without id and dropped by `onHidFrame`. Observed payloads alternate `01 02 00 00 00` / `00 02 00 00 00` "in lockstep with our own heartbeat writes" (BluetoothHidManager.kt:48-50) | **UNKNOWN** (Android: "ack ping-pong"; SLC:41: "battery / connection") |
| `0x46` | - | 1 | unknown to Android -> dropped | XREF wireless status "X", 1 = disconnect, 2 = connect (SDL-S:557, 563-567; SDL-T:563-568). Dongle only. |
| `0x47` | `100F6C7C` | 45 | **never subscribed** (outside 6C75..6C7A); on USB it would be dropped as a non-state id | XREF state with trackpad timestamp, different layout - section 9 |
| `0x79` | - | 1 | unknown to Android -> dropped | XREF wireless event: 1 disconnect, 2 connect, 3 pair (LNX:344-349, 2605-2616). Dongle only. |
| `0x7B` | - | 12 | unknown to Android | SLC:42 "TBD". UNKNOWN |
| `0x40`, `0x41` | `100F6C75`, `100F6C76` | ? | subscribed if they exist and notify; payloads < 40 bytes are logged "Unrecognized short report" and dropped | **UNKNOWN** whether they exist |

There is **no wireless-state / connection report handling at all** in Android; BLE connection
state comes from the GATT callback (BluetoothHidManager.kt:297-328).

---

## 8. Mapping onto the virtual gamepad (what to replicate for GCExtendedGamepad)

Pipeline: `ControllerService.handleState` (debounce) -> `UInputGamepad.pushFrame` (mapping,
calibration, scaling) -> AIDL -> `uinput_jni.cpp sendFrame` (evdev events).
A second, fallback path (`GamepadMapper` + `injectInputEvent`) uses the same mapping with float
axes.

### 8.1 The virtual device

C/uinput_jni.cpp:29-35, 56-61, 311-329; A/uinput/GamepadProfile.kt:10-14.

| Profile id | Name string | VID:PID |
|---|---|---|
| 0 (default, A/Prefs.kt:113-115) | "Microsoft X-Box 360 pad" | 045E:028E |
| 1 | "Microsoft Xbox One Controller" | 045E:02EA |
| 2 | "Sony Interactive Entertainment Wireless Controller" (DS4) | 054C:05C4 |
| 3 | "Sony Interactive Entertainment DualSense Wireless Controller" | 054C:0CE6 |
| 4 | "Steam Controller Desktop" (mouse + keyboard mode) | 046D:C077 |

**All four gamepad profiles declare the identical event set** - only VID/PID/name differ. There
is no DS4-specific axis layout, no touchpad, no motion sensor device, no L2/R2 digital buttons:

- Keys: `BTN_A, BTN_B, BTN_X, BTN_Y, BTN_TL, BTN_TR, BTN_SELECT, BTN_START, BTN_MODE, BTN_THUMBL, BTN_THUMBR` (11).
- Axes: `ABS_X, ABS_Y, ABS_RX, ABS_RY` range -32768..32767, fuzz 16, flat 128;
  `ABS_Z, ABS_RZ` (triggers) range 0..255, fuzz 0, flat 0; `ABS_HAT0X, ABS_HAT0Y` range -1..1.
- FF: `FF_RUMBLE`, `FF_PERIODIC`.

The `flat 128` is the only "deadzone" declared on the virtual device (a hint to the Android
input stack, ~0.4 % of range); the real deadzone is the radial one in section 8.4.

### 8.2 Buttons - default mapping

A/input/ButtonMapping.kt:124-148 (`DEFAULT_MAPPING`), A/uinput/XboxDescriptor.kt:5-17,
C/uinput_jni.cpp:369-374, legacy path A/input/GamepadMapper.kt:48-62.

| SC bit | SC control | Virtual button (bit in IPC mask -> evdev) | Suggested GCExtendedGamepad element (project note) |
|---|---|---|---|
| `0x00000001` A | A | bit 0 `BTN_A` | `buttonA` |
| `0x00000002` B | B | bit 1 `BTN_B` | `buttonB` |
| `0x00000004` X | X | bit 2 `BTN_X` | `buttonX` |
| `0x00000008` Y | Y | bit 3 `BTN_Y` | `buttonY` |
| `0x00080000` LB | left bumper | bit 4 `BTN_TL` | `leftShoulder` |
| `0x00000200` RB | right bumper | bit 5 `BTN_TR` | `rightShoulder` |
| `0x00004000` VIEW | View | bit 6 `BTN_SELECT` | `buttonOptions` |
| `0x00000040` MENU | Menu | bit 7 `BTN_START` | `buttonMenu` |
| `0x00010000` STEAM | Steam | bit 8 `BTN_MODE` | `buttonHome` |
| `0x00008000` LS | L3 | bit 9 `BTN_THUMBL` | `leftThumbstickButton` |
| `0x00000020` RS | R3 | bit 10 `BTN_THUMBR` | `rightThumbstickButton` |
| `0x08000000` LT_FULL | left trigger end stop | no button; forces left trigger axis to 255 (`XboxTarget.LT_TRIGGER`) | force `leftTrigger` value 1.0 |
| `0x00800000` RT_FULL | right trigger end stop | no button; forces right trigger axis to 255 (`XboxTarget.RT_TRIGGER`) | force `rightTrigger` value 1.0 |
| `0x00000400/0800/1000/2000` | d-pad | not buttons; hat axes (8.5) | `dpad` |
| `0x00000010` QUICK_ACCESS | Quick Access | `NONE` (unmapped by default) | free (e.g. share/capture) |
| `0x00020000` L4, `0x00040000` L5, `0x00000080` R4, `0x00000100` R5 | back paddles | `NONE` by default | free (`GCXboxGamepad` paddles / `GCDualSenseGamepad` have no generic slot) |
| `0x20000000` GRIP_LT, `0x10000000` GRIP_RT | grip sensors | `NONE` by default | free |
| `0x04000000` TP_LT_CLICK | left pad click | not in the gamepad; sidecar **left mouse button** when trackpad-as-mouse is on (default on) | - |
| `0x00400000` TP_RT_CLICK | right pad click | unused in gamepad mode | - |
| `0x02000000` TP_LT, `0x00200000` TP_RT | pad touch | gate for sidecar scroll / cursor only | - |
| `0x01000000` LS_TOUCH, `0x00100000` RS_TOUCH | stick touch | **unused everywhere** | - |

The mapping is level-based: each frame the Xbox bitmask is rebuilt from scratch by OR-ing the
target of every pressed source (UInputGamepad.kt:254-275), and the native side writes all 11
`EV_KEY` values every frame followed by one `SYN_REPORT` (uinput_jni.cpp:376-390).

User-remappable (stored as `map_<SteamButton name>` = `XboxTarget` ordinal, Prefs.kt:211-217).
Remappable sources are the 20 entries of `SteamButton` (ButtonMapping.kt:28-53): A, B, X, Y, LB,
RB, LT(full), RT(full), LS, RS, MENU, VIEW, STEAM, QUICK_ACCESS, L4, R4, L5, R5, GRIP_LT,
GRIP_RT. D-pad, analog triggers and trackpads are deliberately not remappable
(ButtonMapping.kt:20-21).

### 8.3 Triggers

A/uinput/UInputGamepad.kt:277-283

```kotlin
val ltAnalog = (state.leftTrigger  * 255 / 32767).coerceIn(0, 255)
val rtAnalog = (state.rightTrigger * 255 / 32767).coerceIn(0, 255)
val lt = maxOf(ltAnalog, ltOverride)   // ltOverride = 255 if any source mapped to LT_TRIGGER is pressed
val rt = maxOf(rtAnalog, rtOverride)
```

- Output `ABS_Z` = left, `ABS_RZ` = right, 0..255 (uinput_jni.cpp:385-386).
- **No deadzone, no curve, no press threshold.** The only digital trigger signal is the
  firmware's `LT_FULL`/`RT_FULL` end-stop bit, which by default just pins the axis to max.
- Legacy path: `AXIS_LTRIGGER = leftTrigger / 32767f`, `AXIS_RTRIGGER = rightTrigger / 32767f`,
  no clamp, no full-press override (GamepadMapper.kt:33-34).
- For GC (project note): `value = clamp(raw / 32767.0f, 0, 1)`, then `1.0` if the `*_FULL` bit
  is set. A `pressed` threshold for `GCControllerButtonInput` is not defined by this reference.
- LNX:2332-2333 calls the trigger values "uncalibrated": expect a few counts of rest offset and
  possibly < 32767 at the end stop before the click. Rest/peak values are **UNKNOWN** from source.

### 8.4 Sticks: calibration, deadzone, inversion

A/input/JoystickCalibration.kt:8-41, applied per stick in UInputGamepad.kt:295-296 with values
from Prefs (defaults A/Prefs.kt:149-174: `centerX = 0, centerY = 0, deadzonePercent = 8,
invertY = false`; refreshed from prefs at most every 250 ms, UInputGamepad.kt:59, 231-239).

```kotlin
fun apply(rawX: Int, rawY: Int): Pair<Int, Int> {
    var x = rawX - centerX
    var y = rawY - centerY
    if (invertY) y = -y
    val dz = (32767.0 * deadzonePercent / 100.0)
    if (dz > 0) {
        val mag = sqrt((x * x + y * y).toDouble())
        if (mag < dz) return 0 to 0
        val scale = (mag - dz) / (32767.0 - dz) * 32767.0 / mag
        x = (x * scale).toInt()
        y = (y * scale).toInt()
    }
    x = x.coerceIn(-32767, 32767)
    y = y.coerceIn(-32767, 32767)
    return x to y
}
```

Exact order: (1) subtract centre; (2) optional user Y invert; (3) **radial** deadzone with
rescale so the deadzone edge maps to 0 and 32767 stays 32767; `toInt()` truncates toward zero;
(4) clamp each axis to +-32767.

With the default 8 %: `dz = 2621.36`. Test vectors (x, y) -> (x', y'), from `scratch/03-android-parser/test.c`:

| in | out |
|---|---|
| (0, 0) | (0, 0) |
| (2621, 0) | (0, 0) |
| (2622, 0) | (0, 0) (0.69 truncates) |
| (3000, 0) | (411, 0) |
| (16384, 0) | (14959, 0) |
| (32767, 0) | (32767, 0) |
| (-32768, 0) | (-32767, 0) |
| (23170, 23170) | (23170, 23170) |
| (1000, -2500) | (28, -71) |
| (100, 100) | (0, 0) |

Then, uinput path (UInputGamepad.kt:298-309):

```kotlin
// SC2026 reports Y positive = up; Linux input ABS_Y convention is Y positive = down.
val ly = -lyCalRaw.coerceAtLeast(-32767)     // parses as -(lyCalRaw.coerceAtLeast(-32767))
val ry = -ryCalRaw.coerceAtLeast(-32767)
svc.sendFrame(xboxButtons, lxCal, ly, rxCal, ry, lt, rt, dpadX, dpadY)
```

-> `ABS_X = lx'`, `ABS_Y = -ly'`, `ABS_RX = rx'`, `ABS_RY = -ry'` (uinput_jni.cpp:381-384).
No per-axis scaling: "SC2026 sticks are already in Int16 range - direct passthrough"
(UInputGamepad.kt:277).

Legacy path (GamepadMapper.kt:26-32): same `apply`, then `AXIS_X = lx/32767f`,
`AXIS_Y = -(ly/32767f)`, `AXIS_Z = rx/32767f`, `AXIS_RZ = -(ry/32767f)`.

For GC (project note): `leftThumbstick.x = lx'/32767.0f`, `leftThumbstick.y = +ly'/32767.0f`
(**no negation**), same for right.

Kotlin quirk not to copy: `x * x + y * y` is 32-bit `Int`; at exactly (-32768, -32768) (or with
a large centre offset) it overflows to a negative number, `sqrt` returns NaN and the output
becomes (0, 0). Use `double`/`int64` in C.

### 8.5 D-pad

UInputGamepad.kt:285-294 (identical logic in GamepadMapper.kt:109-119):

```kotlin
val dpadX = when { DPAD_RIGHT -> 1;  DPAD_LEFT -> -1; else -> 0 }
val dpadY = when { DPAD_DOWN  -> 1;  DPAD_UP   -> -1; else -> 0 }
```

-> `ABS_HAT0X`, `ABS_HAT0Y`. If opposite directions are both set, **right wins over left and
down wins over up**. The legacy path additionally injects `KEYCODE_DPAD_*` key events
(GamepadMapper.kt:59-62). For GC: `dpad.x = right ? 1 : left ? -1 : 0`,
`dpad.y = up ? 1 : down ? -1 : 0`.

### 8.6 Trackpads (not part of the gamepad; "sidecar" mouse)

Only relevant if we ever expose pads; listed for completeness. UInputGamepad.kt:327-395.
Enabled by default (`trackpad_as_mouse_gamepad` = true, Prefs.kt:203-204); sensitivity default
1.0, range 0.1..3.0 (Prefs.kt:194-195).

- Right pad -> relative cursor, only while `TP_RT` (0x00200000) is set; first touched frame
  yields no motion:
  `relX = ((curX - lastX) / 128f * sens).toInt()`, `relY = (-(curY - lastY) / 128f * sens).toInt()`.
- Left pad -> wheel, only while `TP_LT` (0x02000000) is set:
  `acc += (curY - lastY) / 8` (integer division); when `|acc| >= 1000`, `ticks = acc / 1000`,
  `acc -= ticks * 1000`; sign kept (up = positive wheel). Accumulator reset on lift.
- `TP_LT_CLICK` (0x04000000) -> left mouse button in gamepad mode; -> **right** mouse button in
  Desktop mode (UInputGamepad.kt:341-344, 423-426).
- Pressure is never consulted; touch is purely the `TP_*` bit.

### 8.7 Debounce (ControllerService, before mapping)

A/service/ControllerService.kt:95-115, 544-601.

- `INJECTABLE_MASK` = A|B|X|Y|LB|RB|LT_FULL|RT_FULL|MENU|VIEW|STEAM|QUICK_ACCESS|LS|RS|L4|L5|R4|R5|DPAD x4
  = **`0x088FFFFF`** (22 bits; computed in `scratch/03-android-parser/test.c`. README.md:89 says
  "15-bit" - stale).
- `DEBOUNCE_FRAMES = 3`.
- First frame after start: becomes `confirmedState`, **nothing is sent** for that frame.
- Each later frame: `bits = buttons & MASK`. If `bits == pendingButtons` then `pendingFrames++`
  and, when `pendingFrames >= 3` and `bits` differs from the confirmed masked bits,
  `confirmedState = state`. Otherwise `pendingButtons = bits; pendingFrames = 1`.
  So a change is accepted on the **3rd consecutive identical frame** (2 frames of added latency).
- uinput gamepad mode sends `state.copy(buttons = confirmedState.buttons)`: **axes are always
  current, buttons are the debounced snapshot.** Desktop (mouse) mode bypasses the debounce.
- Legacy path: axes every frame; key events only on the frame a change is confirmed.

Do **not** copy this as-is - see hazard H1.

### 8.8 Report rates quoted by this repo (inconsistent)

| Claim | Where |
|---|---|
| ~66 Hz BLE, ~240 Hz USB (measured, debug view) | README.md:47 |
| "USB=333Hz ... BT=~150Hz" | ControllerService.kt:110 |
| BLE connection interval ~50 ms default, 11.25-15 ms after `CONNECTION_PRIORITY_HIGH` | BluetoothHidManager.kt:302-305, README.md:119 |
| USB ~248 Hz (4032 us) | XREF SDL-T:41-42 |

Actual BLE rate on iOS: **UNKNOWN** (CoreBluetooth cannot request a connection priority).

---

## 9. XREF: the 0x47 state layout Android cannot see (read this before subscribing to 100F6C7C)

SDL-S:652-676 `TritonMTUNoQuat32TS_t`, handled at SDL-T:308-364, 545-556; BLE char
`100F6C7C-...`, 45 bytes (SDL-I:82, 759-765). It is **not** the layout in section 2:

| BLE | USB | Field |
|---|---|---|
| 0 | 1 | seq u8 |
| 1 | 2 | buttons u32 (same bits) |
| 5, 7 | 6, 8 | triggers |
| 9..16 | 10..17 | sticks LX, LY, RX, RY |
| **17** | **18** | **trackpad timestamp u16** |
| 19, 21, 23 | 20, 22, 24 | left pad X, Y, pressure |
| 25, 27, 29 | 26, 28, 30 | right pad X, Y, pressure |
| **31** | **32** | **IMU timestamp u16, units of 32 us** (SDL-T:347-348) |
| 33, 35, 37 | 34, 36, 38 | accel X, Y, Z |
| 39, 41, 43 | 40, 42, 44 | gyro X, Y, Z |

Buttons, triggers, sticks, accel and gyro sit at the **same** offsets as in 0x45; only the pads
move by +2 and the IMU timestamp shrinks to 16 bits. SDL-I takes whichever of 7A/7C it
enumerates last (SDL-I:752-765). Android's length-only test (`>= 40`) could not tell the two
apart, but Android never subscribes to 7C. If our tweak subscribes to 7C it must parse by
characteristic, not by length.

---

## 10. Ready-to-paste C header

Offsets are **BLE-notification-relative** (index 0 = sequence byte). Add 1 for an id-prefixed
(USB / hidapi-style) buffer. Compiles clean with `cc -std=c11 -Wall -Wextra`; all
`_Static_assert`s pass; `sc_parse_state_body` verified against a synthetic packet.

```c
/* sc_report.h - 2026 Steam Controller ("Triton"/"Ibex") input report layout. */
#ifndef SC_REPORT_H
#define SC_REPORT_H
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

/* ---- report ids (byte 0 on USB / hidapi; NOT present in a BLE notification) ---- */
#define SC_RID_STATE_FULL      0x42  /* USB/dongle state, body 53 bytes (IMU + quaternion) */
#define SC_RID_BATTERY         0x43  /* body 14 bytes, TritonBatteryStatus_t             */
#define SC_RID_STATUS          0x44  /* body 5 bytes, meaning UNKNOWN (ack/ping)         */
#define SC_RID_STATE_BLE       0x45  /* BLE state, body 45 bytes (IMU, no quaternion)    */
#define SC_RID_WIRELESS_X      0x46  /* SDL only: wireless status (1 byte)               */
#define SC_RID_STATE_TS        0x47  /* SDL only: DIFFERENT layout, see spec section 9   */
#define SC_RID_WIRELESS        0x79  /* dongle connect/disconnect (1 byte)               */

/* BLE characteristic <-> report id: UUID 100F6Cxx-1735-4313-B402-38567131E5F3, xx = 0x35 + rid */
#define SC_BLE_CHAR_SHORT_FOR_RID(rid)  (0x100F6C35u + (uint32_t)(rid))

/* ---- body lengths (bytes AFTER the report id == BLE notification length) ---- */
#define SC_BODY_LEN_STATE_BLE     45
#define SC_BODY_LEN_STATE_FULL    53
#define SC_BODY_LEN_BATTERY       14
#define SC_BODY_LEN_NO_IMU        29   /* fixed part up to and including right pad pressure */
/* Android thresholds, expressed on the body (Android applies them on body+1): */
#define SC_ANDROID_MIN_BODY       39   /* MIN_REPORT_LEN 40 incl. id  */
#define SC_ANDROID_IMU_MIN_BODY   45   /* IMU_REPORT_LEN 46 incl. id  */
#define SC_ANDROID_BLE_STATE_MIN  40   /* BluetoothHidManager: data.size >= 40 => state */

/* ---- offsets into the BODY (BLE notification byte index). USB index = these + 1 ---- */
#define SC_OFF_SEQ            0   /* u8  rolling counter                         */
#define SC_OFF_BUTTONS        1   /* u32 LE                                      */
#define SC_OFF_TRIG_L         5   /* u16 LE, 0..32767                            */
#define SC_OFF_TRIG_R         7   /* u16 LE, 0..32767                            */
#define SC_OFF_LSTICK_X       9   /* s16 LE, + = right                           */
#define SC_OFF_LSTICK_Y      11   /* s16 LE, + = up                              */
#define SC_OFF_RSTICK_X      13   /* s16 LE, + = right                           */
#define SC_OFF_RSTICK_Y      15   /* s16 LE, + = up                              */
#define SC_OFF_LPAD_X        17   /* s16 LE, 0 when not touched                  */
#define SC_OFF_LPAD_Y        19   /* s16 LE, + = up                              */
#define SC_OFF_LPAD_PRESSURE 21   /* u16 LE                                      */
#define SC_OFF_RPAD_X        23   /* s16 LE                                      */
#define SC_OFF_RPAD_Y        25   /* s16 LE, + = up                              */
#define SC_OFF_RPAD_PRESSURE 27   /* u16 LE                                      */
#define SC_OFF_IMU_TS        29   /* u32 LE                                      */
#define SC_OFF_ACCEL_X       33   /* s16 LE                                      */
#define SC_OFF_ACCEL_Y       35
#define SC_OFF_ACCEL_Z       37
#define SC_OFF_GYRO_X        39   /* s16 LE                                      */
#define SC_OFF_GYRO_Y        41
#define SC_OFF_GYRO_Z        43
/* only in 0x42 (USB) bodies: */
#define SC_OFF_QUAT_W        45   /* s16 LE */
#define SC_OFF_QUAT_X        47
#define SC_OFF_QUAT_Y        49
#define SC_OFF_QUAT_Z        51

/* ---- button bits: buttons = b[1] | b[2]<<8 | b[3]<<16 | b[4]<<24 (body indices) ---- */
#define SC_BTN_A             0x00000001u  /* body[1] bit0 */
#define SC_BTN_B             0x00000002u
#define SC_BTN_X             0x00000004u
#define SC_BTN_Y             0x00000008u
#define SC_BTN_QAM           0x00000010u  /* Quick Access ("...") */
#define SC_BTN_R3            0x00000020u  /* right stick click */
#define SC_BTN_MENU          0x00000040u  /* right centre button = Start/Menu */
#define SC_BTN_R4            0x00000080u  /* right upper back paddle */
#define SC_BTN_R5            0x00000100u  /* body[2] bit0, right lower back paddle */
#define SC_BTN_RB            0x00000200u
#define SC_BTN_DPAD_DOWN     0x00000400u
#define SC_BTN_DPAD_RIGHT    0x00000800u
#define SC_BTN_DPAD_LEFT     0x00001000u
#define SC_BTN_DPAD_UP       0x00002000u
#define SC_BTN_VIEW          0x00004000u  /* left centre button = Select/View/Back */
#define SC_BTN_L3            0x00008000u  /* left stick click */
#define SC_BTN_STEAM         0x00010000u  /* body[3] bit0 */
#define SC_BTN_L4            0x00020000u
#define SC_BTN_L5            0x00040000u
#define SC_BTN_LB            0x00080000u
#define SC_BTN_RSTICK_TOUCH  0x00100000u  /* capacitive */
#define SC_BTN_RPAD_TOUCH    0x00200000u  /* capacitive: pad active (touch or click) */
#define SC_BTN_RPAD_CLICK    0x00400000u  /* physical click */
#define SC_BTN_RT_FULL       0x00800000u  /* right trigger end-of-travel click */
#define SC_BTN_LSTICK_TOUCH  0x01000000u  /* body[4] bit0, capacitive */
#define SC_BTN_LPAD_TOUCH    0x02000000u
#define SC_BTN_LPAD_CLICK    0x04000000u
#define SC_BTN_LT_FULL       0x08000000u
#define SC_BTN_RGRIP_TOUCH   0x10000000u  /* capacitive grip sensor */
#define SC_BTN_LGRIP_TOUCH   0x20000000u
/* 0x40000000, 0x80000000: unmapped in every reference */

/* Android debounces exactly these ("mechanical") bits: */
#define SC_ANDROID_INJECTABLE_MASK 0x088FFFFFu

/* ---- value scaling ---- */
#define SC_STICK_MAX      32767
#define SC_TRIGGER_MAX    32767
#define SC_GYRO_DPS_PER_LSB   (2000.0f / 32768.0f)   /* SDL/Linux; NOT in the Android app */
#define SC_ACCEL_G_PER_LSB    (2.0f / 32768.0f)      /* SDL/Linux; NOT in the Android app */

/* ---- battery (0x43) ---- */
#define SC_CHARGE_DISCHARGING   1
#define SC_CHARGE_CHARGING      2
#define SC_CHARGE_DONE          4   /* in practice: "on external power" */

#pragma pack(push, 1)
typedef struct {
    uint32_t timestamp;                   /* body 29 */
    int16_t  accel_x, accel_y, accel_z;   /* body 33,35,37 */
    int16_t  gyro_x,  gyro_y,  gyro_z;    /* body 39,41,43 */
} sc_imu_t;                               /* 16 bytes */

typedef struct {
    uint8_t  seq;                  /* body 0  */
    uint32_t buttons;              /* body 1  */
    uint16_t trigger_l;            /* body 5  */
    uint16_t trigger_r;            /* body 7  */
    int16_t  lstick_x, lstick_y;   /* body 9, 11  */
    int16_t  rstick_x, rstick_y;   /* body 13, 15 */
    int16_t  lpad_x, lpad_y;       /* body 17, 19 */
    uint16_t lpad_pressure;        /* body 21 */
    int16_t  rpad_x, rpad_y;       /* body 23, 25 */
    uint16_t rpad_pressure;        /* body 27 */
    sc_imu_t imu;                  /* body 29..44 */
} sc_state_body_t;                 /* 45 bytes == BLE notification on 100F6C7A */

typedef struct {
    sc_state_body_t s;                       /* body 0..44 */
    int16_t quat_w, quat_x, quat_y, quat_z;  /* body 45..52, USB 0x42 only */
} sc_state_full_body_t;                      /* 53 bytes */

typedef struct {
    uint8_t  charge_state;         /* body 0: SC_CHARGE_* */
    uint8_t  percent;              /* body 1: 0..100 */
    uint16_t battery_mv;           /* body 2  (names from SDL/Linux; units UNKNOWN) */
    uint16_t system_mv;            /* body 4  */
    uint16_t input_mv;             /* body 6  */
    uint16_t battery_current;      /* body 8  */
    uint16_t input_current;        /* body 10 */
    uint16_t temperature;          /* body 12 */
} sc_battery_body_t;               /* 14 bytes == BLE notification on 100F6C78 */
#pragma pack(pop)

_Static_assert(sizeof(sc_imu_t) == 16, "imu");
_Static_assert(sizeof(sc_state_body_t) == SC_BODY_LEN_STATE_BLE, "state body");
_Static_assert(sizeof(sc_state_full_body_t) == SC_BODY_LEN_STATE_FULL, "full body");
_Static_assert(sizeof(sc_battery_body_t) == SC_BODY_LEN_BATTERY, "battery body");
_Static_assert(offsetof(sc_state_body_t, buttons)       == SC_OFF_BUTTONS, "o");
_Static_assert(offsetof(sc_state_body_t, trigger_l)     == SC_OFF_TRIG_L, "o");
_Static_assert(offsetof(sc_state_body_t, lstick_x)      == SC_OFF_LSTICK_X, "o");
_Static_assert(offsetof(sc_state_body_t, rstick_y)      == SC_OFF_RSTICK_Y, "o");
_Static_assert(offsetof(sc_state_body_t, lpad_x)        == SC_OFF_LPAD_X, "o");
_Static_assert(offsetof(sc_state_body_t, rpad_pressure) == SC_OFF_RPAD_PRESSURE, "o");
_Static_assert(offsetof(sc_state_body_t, imu.timestamp) == SC_OFF_IMU_TS, "o");
_Static_assert(offsetof(sc_state_body_t, imu.accel_x)   == SC_OFF_ACCEL_X, "o");
_Static_assert(offsetof(sc_state_body_t, imu.gyro_x)    == SC_OFF_GYRO_X, "o");
_Static_assert(offsetof(sc_state_body_t, imu.gyro_z)    == SC_OFF_GYRO_Z, "o");
_Static_assert(offsetof(sc_state_full_body_t, quat_w)   == SC_OFF_QUAT_W, "o");

/* ---- alignment/endianness-safe readers ---- */
static inline uint16_t sc_rd_u16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static inline int16_t  sc_rd_s16(const uint8_t *p) { return (int16_t)sc_rd_u16(p); }
static inline uint32_t sc_rd_u32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

/* Decoded state, host-endian. */
typedef struct {
    uint8_t  seq;
    uint32_t buttons;
    uint16_t trigger_l, trigger_r;
    int16_t  lstick_x, lstick_y, rstick_x, rstick_y;
    int16_t  lpad_x, lpad_y; uint16_t lpad_pressure;
    int16_t  rpad_x, rpad_y; uint16_t rpad_pressure;
    bool     imu_valid;      /* length says the block is there; NOT proof the IMU is enabled */
    uint32_t imu_timestamp;
    int16_t  accel[3];       /* raw X,Y,Z as on the wire */
    int16_t  gyro[3];        /* raw X,Y,Z as on the wire */
} sc_state_t;

/* b = BLE notification bytes from 100F6C7A (NO report id), len = notification length.
 * Mirrors SteamReportParser.doParse with every offset shifted by -1. */
static inline bool sc_parse_state_body(const uint8_t *b, size_t len, sc_state_t *o)
{
    if (len < SC_BODY_LEN_NO_IMU) return false;
    o->seq           = b[SC_OFF_SEQ];
    o->buttons       = sc_rd_u32(b + SC_OFF_BUTTONS);
    o->trigger_l     = sc_rd_u16(b + SC_OFF_TRIG_L);
    o->trigger_r     = sc_rd_u16(b + SC_OFF_TRIG_R);
    o->lstick_x      = sc_rd_s16(b + SC_OFF_LSTICK_X);
    o->lstick_y      = sc_rd_s16(b + SC_OFF_LSTICK_Y);
    o->rstick_x      = sc_rd_s16(b + SC_OFF_RSTICK_X);
    o->rstick_y      = sc_rd_s16(b + SC_OFF_RSTICK_Y);
    o->lpad_x        = sc_rd_s16(b + SC_OFF_LPAD_X);
    o->lpad_y        = sc_rd_s16(b + SC_OFF_LPAD_Y);
    o->lpad_pressure = sc_rd_u16(b + SC_OFF_LPAD_PRESSURE);
    o->rpad_x        = sc_rd_s16(b + SC_OFF_RPAD_X);
    o->rpad_y        = sc_rd_s16(b + SC_OFF_RPAD_Y);
    o->rpad_pressure = sc_rd_u16(b + SC_OFF_RPAD_PRESSURE);
    o->imu_valid     = (len >= SC_BODY_LEN_STATE_BLE);
    if (o->imu_valid) {
        o->imu_timestamp = sc_rd_u32(b + SC_OFF_IMU_TS);
        o->accel[0] = sc_rd_s16(b + SC_OFF_ACCEL_X);
        o->accel[1] = sc_rd_s16(b + SC_OFF_ACCEL_Y);
        o->accel[2] = sc_rd_s16(b + SC_OFF_ACCEL_Z);
        o->gyro[0]  = sc_rd_s16(b + SC_OFF_GYRO_X);
        o->gyro[1]  = sc_rd_s16(b + SC_OFF_GYRO_Y);
        o->gyro[2]  = sc_rd_s16(b + SC_OFF_GYRO_Z);
    } else {
        o->imu_timestamp = 0;
        o->accel[0] = o->accel[1] = o->accel[2] = 0;
        o->gyro[0]  = o->gyro[1]  = o->gyro[2]  = 0;
    }
    return true;
}
#endif
```

Mapping sketch for the fake `GCExtendedGamepad` (project note; Android's algorithm with the two
Y inversions removed because GC is Y-up like the device):

```c
/* 64-bit-safe port of StickCalibration.apply (JoystickCalibration.kt:15-41), defaults cx=cy=0, dz=8 */
static void sc_stick(int rawX, int rawY, int dzPct, float *ox, float *oy) {
    double x = rawX, y = rawY, dz = 32767.0 * dzPct / 100.0;
    if (dz > 0) {
        double mag = sqrt(x * x + y * y);
        if (mag < dz) { *ox = 0; *oy = 0; return; }
        double scale = (mag - dz) / (32767.0 - dz) * 32767.0 / mag;
        x = (double)(int)(x * scale); y = (double)(int)(y * scale);   /* Kotlin toInt() truncation */
    }
    if (x < -32767) x = -32767; if (x > 32767) x = 32767;
    if (y < -32767) y = -32767; if (y > 32767) y = 32767;
    *ox = (float)(x / 32767.0); *oy = (float)(y / 32767.0);          /* +Y = up, no negation for GC */
}
static float sc_trigger(uint16_t raw, bool full) {
    float v = raw / 32767.0f; if (v > 1) v = 1;
    return full ? 1.0f : v;                                          /* LT_FULL/RT_FULL pin to max */
}
/* dpad.x = RIGHT ? 1 : LEFT ? -1 : 0;   dpad.y = UP ? 1 : DOWN ? -1 : 0  (GC is Y-up) */
```

---

## 11. Hazards, surprises, contradictions

**H1 - Android's debounce freezes the capacitive bits (bug; do not replicate).**
`confirmedState` is replaced only when a bit inside `INJECTABLE_MASK` changes
(ControllerService.kt:556-565), yet gamepad mode sends `confirmedState.buttons` wholesale
(ControllerService.kt:578-583). So `TP_RT`, `TP_LT`, `TP_LT_CLICK`, `GRIP_*`, `*_TOUCH` seen by
`pushFrame` are whatever they were at the last *mechanical* change. The file's own comment
admits mapping a grip "will misbehave (known limitation)" (ControllerService.kt:96-99); the same
staleness applies to the sidecar mouse touch gate in gamepad mode. If we debounce at all,
debounce only the masked bits and pass the rest through live: `out = (confirmed & MASK) | (raw & ~MASK)`.
Also README.md:90 "ignore buttons held at startup" is true only for the edge-based legacy path;
the level-based uinput path reports buttons held at startup as pressed from the second frame.

**H2 - short BLE notifications are forwarded without an id.** An unrecognised notification is
passed through raw (BluetoothHidManager.kt:435-439), and `onHidFrame` then interprets its first
*payload* byte as a report id. A short notification starting with `0x43` (and >= 3 bytes) would
be taken as battery; one starting with `0x45`/`0x42` would inject an **all-zero state** (because
`parseRaw` returns `SteamControllerState()` for < 40 bytes, SteamReportParser.kt:32-35).
Route by characteristic UUID instead.

**H3 - state detection by length only.** `>= 40` bytes from any subscribed characteristic is
called 0x45 (BluetoothHidManager.kt:416). Harmless on Android only because it never subscribes
to `100F6C7C`.

**S1 - IMU is dead code in this reference** (section 6.1). The assignment assumed the debug
screen proves a working gyro path; it only proves the *offsets*. Nothing in this repo shows the
IMU being enabled over BLE. Whether the values on the debug screen were ever non-zero over BLE
is **UNKNOWN**.

**S2 - 0x42 vs 0x45 are transport variants, not firmware generations** (section 1.1).

**S3 - BLE offsets are USB offsets minus 1.** The project note "IMU at 30-45" is the id-prefixed
numbering; on the raw CoreBluetooth value it is **29-44**.

**S4 - No Xbox-vs-DS4 mapping difference exists** (section 8.1). Nothing to learn here about a
DS4/DualSense-style layout, touchpad or motion.

**S5 - Trigger width.** 16-bit with a 15-bit range (0..32767). Android reads it unsigned;
SDL/Linux declare it `short`. Values > 32767 are not expected; Android clamps on the uinput path
and does not clamp on the legacy float path.

**S6 - No trigger threshold and no stick deadzone in the wire data.** All shaping is host-side:
8 % radial deadzone by default, user-adjustable, centre offset user-calibrated (default 0).

**S7 - Timestamp unit conflict** (1 us per SDL vs ~16 us per Android/SteamlessController) -
UNKNOWN (section 6.2).

**S8 - Setting-id naming conflict (command channel, not parser).** Android/SteamlessController:
`SETTING_RIGHT_TRACKPAD_MODE = 0x07`, `SETTING_LEFT_TRACKPAD_MODE = 0x08`
(SteamCommands.kt:33-34). SDL: `SETTING_LEFT_TRACKPAD_MODE = 7`, `SETTING_RIGHT_TRACKPAD_MODE = 8`
(controller_constants.h:430-431). And Android's `TRACKPAD_NONE = 0x0000` (SteamCommands.kt:37)
is `TRACKPAD_ABSOLUTE_MOUSE` in the SDL/Linux enum, where `TRACKPAD_NONE` is **7** (LNX:304-313).
Android only sends these over USB. Flagged for whoever specs the command channel.

**S9 - Over BLE Android sends no lizard-mode / keepalive command at all** (`sendHeartbeat()` is
intentionally empty, BluetoothHidManager.kt:267-269; the only BLE writes are haptic pulses, e.g. the stop pulse
`[0x8F, pad, 0,0,0,0,0,0]`). State notifications on the vendor service flowed regardless, per
the measurements quoted at BluetoothHidManager.kt:461-480. So, per this reference, **no init
write is required to receive 45-byte state notifications** - only the CCCD subscriptions.
(Whether the same holds for the IMU fields is the UNKNOWN of S1.)

**S10 - Rates disagree inside the repo** (section 8.8).

## 12. UNKNOWN list (consolidated)

1. Whether the IMU block carries live data over BLE without an enable command; how to enable it
   over BLE (not in this reference).
2. Gyro/accel scale and axis orientation - absent from Android; XREF values in 6.2 unverified on
   hardware.
3. IMU timestamp unit (1 us vs ~16 us).
4. Meaning of report `0x44` (5 bytes, `0x/02/00/00/00`), of `0x7B`, and of button bits 30/31.
5. Whether characteristics `100F6C75`/`100F6C76` (ids 0x40/0x41) exist and what they carry.
6. Units of the 12 trailing battery bytes; battery report cadence.
7. Trackpad coordinate extent actually reached (nominal s16), pressure scale and rest value.
8. Trigger rest offset / value at the end-stop click.
9. Real BLE report rate on iOS.
10. Contents of bytes 29..44 when the IMU is off (zeros vs stale).
