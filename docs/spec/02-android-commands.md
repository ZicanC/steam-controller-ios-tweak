# 02 - Command / feature-report layer of SteamController-Android (plus cross-checks)

Reader key: `02-android-commands`. Source read: `refs/SteamController-Android` at commit
`af6a602149c64b69062ac2b6c4702949a971a667` ("V3.0", 2026-10-18; the clone has a single commit).
Everything below was read from code, not from READMEs. Comments inside the reference files are
treated as that project's own lab notes (data), and are labelled "repo comment" where a claim
rests only on them.

Path abbreviations used in citations:

| Prefix | Real path |
|---|---|
| `A/` | `refs/SteamController-Android/app/src/main/java/com/steamcontroller/android/` |
| `S/` | `refs/SteamlessController/src/steam/` (the upstream the Android repo says it copied, `A/protocol/SteamCommands.kt:6`) |
| `SDLT` | `refs/SDL/src/joystick/hidapi/SDL_hidapi_steam_triton.c` |
| `SDLC` | `refs/SDL/src/joystick/hidapi/steam/controller_constants.h` |
| `SDLS` | `refs/SDL/src/joystick/hidapi/steam/controller_structs.h` |
| `SDLI` | `refs/SDL/src/hidapi/ios/hid.m` |
| `L` | `refs/linux/hid-steam.c` |
| `OSC` | `refs/OpenSteamController/src/devices/steam_controller.rs` |

Tags: **UNKNOWN** = could not be determined from source. **INFERRED** = my deduction, not stated in
source. **CONTRADICTION / SURPRISE** = differs from the assignment's assumptions or between references.

---

## 0. Read this first (the eight facts that change the implementation)

1. **The Android project never successfully sends any command over BLE except a haptic write.**
   Its BLE keepalive is an intentionally empty function (`A/bt/BluetoothHidManager.kt:267-269`),
   its BLE "disable lizard" step sends nothing (`A/bt/BluetoothHidManager.kt:449-492`), and BLE
   `restoreLizardMode()` only stops haptics (`A/bt/BluetoothHidManager.kt:289-293`).
   So this repo is **not** a working reference for BLE feature commands. It is a working reference
   for the **USB** framing only.
2. **`setImuEnabled()` is defined twice and called zero times** (section 9). The IMU-enable path is
   untested by this project on both transports; over BLE it is additionally known-broken by the
   repo's own notes.
3. **CONTRADICTION**: the Android repo sends BLE writes to "the first writable characteristic in
   `100f6cb5..100f6cbe`" (`A/bt/BluetoothHidManager.kt:30-31,374-376`). Per SDL's CoreBluetooth
   backend, characteristics `100F6C(35+N)` are the per-report characteristics for HID report id `N`,
   and `N >= 0x80` are **output** reports (`SDLI:773-783`). So `6CB5..6CBE` = output reports
   `0x80..0x89` (haptics), **not** the feature-report channel. The feature-report characteristic
   SDL uses is **`100F6C34-1735-4313-B402-38567131E5F3`** (`SDLI:85`, `SDLI:635`), which the
   Android code never touches.
4. Over BLE, SDL writes a feature report **without the report-id byte**: `[cmd, len, payload...]`
   (`SDLI:635` writes from `&report->segment`, i.e. buffer+1; struct at `SDLI:91-108`). This is
   exactly the "next thing to try" the Android author wrote down but never tried
   (`A/bt/BluetoothHidManager.kt:264-265`), just on a different characteristic.
5. `SETTING_IMU_MODE = 0x30`, value `0x0018` is **verified**: `0x30` = 48 = `SETTING_IMU_MODE`
   (`SDLC:479`, `L:205`), `0x0018` = `SEND_RAW_ACCEL (0x0008) | SEND_RAW_GYRO (0x0010)`
   (`SDLC:542-543`, `L:299-300`); Android `A/protocol/SteamCommands.kt:35,39`.
6. **SURPRISE**: Android/Steamless name the trackpad settings backwards and use the wrong "none"
   value. Android: `SETTING_RIGHT_TRACKPAD_MODE = 0x07`, `SETTING_LEFT_TRACKPAD_MODE = 0x08`,
   `TRACKPAD_NONE = 0x0000` (`A/protocol/SteamCommands.kt:33-34,37`). Valve's enum:
   `SETTING_LEFT_TRACKPAD_MODE = 7`, `SETTING_RIGHT_TRACKPAD_MODE = 8` (`SDLC:430-431`, `L:156-157`),
   `TRACKPAD_ABSOLUTE_MOUSE = 0`, `TRACKPAD_NONE = 7` (`SDLC:402-409`, `L:305-312`). So the Android
   "disable trackpads" command actually writes *both pads := mode 0 (absolute mouse)* by Valve's
   naming. Neither SDL nor hid-steam touches trackpad modes on this controller; both write
   `SETTING_LIZARD_MODE (0x09) = 0` instead (`SDLT:138-141`, `L:894-900`).
7. **SURPRISE**: feature report id `0x02` is not a "fallback" (`A/protocol/SteamCommands.kt:21`,
   `A/usb/SteamHidProtocol.kt:19-22`); hid-steam names it `REPORT_ID_FEATURES_DONGLE = 2` vs
   `REPORT_ID_FEATURES_CONTROLLER = 1` (`L:318-320`).
8. **SURPRISE**: the IMU block does not "appear when enabled / grow the report to >= 46 bytes"
   (`A/parser/SteamReportParser.kt:65-69`, `A/parser/SteamControllerState.kt:22-24`). Report `0x45`
   is a fixed 45-byte payload that always contains the IMU struct (`SDLS:631-650`, `SDLI:755-756`
   `report_length = 45`; hid-steam requires `size == 46` incl. id, `L:2571-2573`). Android's
   `hasImu = report.size >= 46` is therefore always true over BLE (45 + re-attached id). Whether
   the IMU fields are zero/stale while `IMU_MODE == 0` is **UNKNOWN**.

Controller naming found in source: "SC2026" (`A/protocol/SteamCommands.kt:4`), "Ibex"
(`A/protocol/SteamCommands.kt:134`, `L:62` `STEAM_QUIRK_IBEX`), "Triton"
(`A/protocol/SteamCommands.kt:161`, `SDLS:157`, `refs/SDL/src/joystick/usb_ids.h:196-197`
`USB_PRODUCT_VALVE_STEAM_TRITON 0x1302`, `..._TRITON_BLE 0x1303`). Product string "Steam Controller"
(`SDLT:479`). VID `0x28DE` (`A/usb/UsbConnectionManager.kt:38`). PIDs: `0x1302` wired, `0x1303` BLE,
`0x1304` puck/"Proteus" dongle, `0x1305` "Nereid" dongle (`S/SteamController.h:13-16`,
`refs/SDL/src/joystick/usb_ids.h:196-199`).

---

## 1. Byte framing

### 1.1 Logical command message (transport-independent)

```
offset 0   cmd      u8    command id (0x80..)
offset 1   length   u8    number of payload bytes that follow
offset 2.. payload  u8[length]
```
Valve header struct: `FeatureReportHeader { unsigned char type; unsigned char length; }`
(`SDLS:29-33`). All multi-byte payload fields are **little-endian**.

A SET_SETTINGS payload is a packed array of 3-byte records
`ControllerSetting { unsigned char settingNum; unsigned short settingValue; }` under `#pragma pack(1)`
(`SDLS:24,36-40`); i.e. `[key, value_lo, value_hi]` repeated. Android encoder:

```kotlin
// A/protocol/SteamCommands.kt:74-82
fun settingsPayload(vararg settings: Pair<Int, Int>): ByteArray {
    val buf = ByteArray(settings.size * 3)
    settings.forEachIndexed { i, (key, value) ->
        buf[i * 3] = key.toByte()
        buf[i * 3 + 1] = (value and 0xFF).toByte()
        buf[i * 3 + 2] = ((value shr 8) and 0xFF).toByte()
    }
    return buf
}
```
Max records per message: `(64 - 2) / 3 = 20` (`SDLS:52`). Android limit: payload <= 61 bytes
(`A/protocol/SteamCommands.kt:64`).

### 1.2 USB / HID framing as Android sends it (the only framing this repo has working)

```
byte 0     feature report id   0x01  (FEATURE_REPORT_CMD;  0x02 used as a "fallback")
byte 1     cmd
byte 2     payload length
byte 3..   payload
...        zero padding up to exactly 64 bytes total (FEATURE_REPORT_SIZE = 64)
```
Source: `A/protocol/SteamCommands.kt:20-21,47,58-71`:

```kotlin
val buf = ByteArray(if (padded) FEATURE_REPORT_SIZE else payload.size + 3)
buf[0] = featureReportId.toByte()
buf[1] = cmd.toByte()
buf[2] = payload.size.toByte()
payload.copyInto(buf, 3)
```
Total length on the wire: **64 bytes including the report-id byte**. (Same in Steamless `BuildCmd`,
`S/SteamController.cpp:13-21`; OpenSteamController `decorate_packet`, `OSC:95-100`; SDL
`Uint8 buffer[HID_FEATURE_REPORT_BYTES] = { 1 }` with `HID_FEATURE_REPORT_BYTES 64`, `SDLT:135`,
`SDLS:26`.)

Transfer: HID class SET_REPORT on the control pipe (`A/usb/SteamHidProtocol.kt:13-32`):

| Field | Value |
|---|---|
| bmRequestType | `0x21` (host-to-device, class, interface) |
| bRequest | `0x09` (SET_REPORT) |
| wValue | `(0x03 << 8) | reportId` = `0x0301` (feature, id 1); `0x0302` for id 2 |
| wIndex | `0` (hard-coded; **not** the claimed interface number) |
| data / wLength | the 64-byte buffer **including** byte 0 = report id |
| timeout | 1000 ms (`TIMEOUT_MS`) |
| success test | `controlTransfer(...) >= 0` |

No retry, no delay between commands, and **no GET_REPORT ever** (section 8).

`padded = false` exists as an option on four builders (`clearDigitalMappings`, `disableTrackpadModes`,
`restoreDefaultMappings`, `loadDefaultSettings`; `A/protocol/SteamCommands.kt:87,93-96,118,121`) and
yields `3 + payload` bytes, but **no caller passes `padded = false`** anywhere in the tree (grep of
all `SteamCommands.` call sites: only `A/usb/SteamHidProtocol.kt:52,60,65,78,79,84,91,92,103` and
`A/bt/BluetoothHidManager.kt:285`). `setImuMode` has no `padded` parameter at all, so it is always
64 bytes (`A/protocol/SteamCommands.kt:108-115`).

### 1.3 BLE framing as Android does it (mostly a record of failures)

There is exactly one BLE write path, `enqueueWrite(payload, writeType)` ->
`pumpWriteQueue()` -> `BluetoothGatt.writeCharacteristic(featureWriteChar)`
(`A/bt/BluetoothHidManager.kt:129-163`). The bytes are written verbatim; nothing is prepended.

Target characteristic (`featureWriteChar`) is chosen at discovery time
(`A/bt/BluetoothHidManager.kt:356-377`):

- service `100f6c32-1735-4313-b402-38567131e5f3` (`:27`)
- iterate `valve.characteristics` in the order Android returns them
- take the **first** one whose UUID ends in `-1735-4313-b402-38567131e5f3` (`:511-515`), whose first
  8 hex digits are in `0x100f6cb5 .. 0x100f6cbe` inclusive (`:30-31`), and which has property
  WRITE or WRITE_NO_RESPONSE (`:367-369,374-376`).

Which UUID that actually resolves to is **UNKNOWN** (depends on the device's attribute order; the repo
only logs it at runtime, `:378`). **INFERRED**: most likely `100f6cb5-...` (lowest in range).

What the repo records about that characteristic (all "repo comment", hardware-dated 2026-09-20):

| Bytes written | Length | Result recorded | Cite |
|---|---|---|---|
| any 64-byte padded USB-style command | 64 | rejected, "GATT status 7" | `A/protocol/SteamCommands.kt:52-56` |
| `01 81 00` (unpadded USB-style clear-mappings) | 3 | accepted; controller **buzzes continuously** | `A/bt/BluetoothHidManager.kt:251-256,486-490` |
| `8F side on_lo on_hi off_lo off_hi rep_lo rep_hi` | 8 | **vibrates** | `A/bt/BluetoothHidManager.kt:171` |
| `8F 08 pad dur(2) interval(2) count(2) gain` | 10 | accepted, nothing | `:172` |
| `81 side on(2) off(2) repeat(2) gain_i16(2)` | 10 | accepted, nothing | `:173` |
| `80 type intensity(2) l_speed(2) l_gain r_speed(2) r_gain` | 10 | accepted, nothing | `:174` |

The repo's conclusion: "the vendor characteristic is a raw command channel, not a HID feature-report
one" (`:258-262`), commands look like `[cmd | args...]` with "no report id, no size byte, no padding"
(`A/protocol/SteamCommands.kt:150-158`), and `rawCommand(cmd, vararg args)` was written for that
(`A/protocol/SteamCommands.kt:163-167`) - but **`rawCommand` has no callers**.

Reader's note (not from refs): in the Bluetooth ATT error table `0x07` is "Invalid Offset" and
`0x0D` is "Invalid Attribute Value Length"; the repo comment glosses status 7 as "invalid attribute
length". Either way the 64-byte write was refused.

### 1.4 BLE framing per SDL's CoreBluetooth backend (cross-check; this is what resolves 1.3)

`SDLI` is Valve-authored (`SDLI:3`) and is the only reference here that drives this controller
through CoreBluetooth.

Characteristics in service `100F6C32-1735-4313-B402-38567131E5F3` (`SDLI:77`):

| UUID (suffix `-1735-4313-B402-38567131E5F3`) | Role | Cite |
|---|---|---|
| `100F6C34` | **feature report** characteristic, READ/WRITE ("VALVE_REPORT_CHAR") | `SDLI:84-85,766-769` |
| `100F6C7A` | input report `0x45`, 45-byte notifications (Triton BLE, pid `0x1303`) | `SDLI:81,752-757` |
| `100F6C7C` | input report `0x47`, 45-byte notifications (Triton BLE, pid `0x1303`) | `SDLI:82,759-764` |
| `100F6C33` | input for the 2015 controller (pid `0x1106`) - not this device | `SDLI:80,745-750` |
| `100F6C(35+N)` for `N >= 0x80` | **output report `N`**; write the report body **without** the id byte | `SDLI:771-785,607-616` |

```objc
// SDLI:773-783
if ( sscanf( UUIDString.UTF8String, "100F6C%x", &report_id ) == 1 && report_id > 0x35 )
{
    report_id -= 0x35;
    if (report_id >= 0x80) {
        // An output report
        [_outputReports setObject:aChar forKey:[NSNumber numberWithInt:report_id]];
    }
}
```
So: `100F6CB5` = output report `0x80` (rumble), `100F6CB6` = `0x81` (pulse), `100F6CB7` = `0x82`
(haptic command), `100F6CB8` = `0x83`, `100F6CB9` = `0x84`, `100F6CBA` = `0x85`. The same `+0x35`
rule independently matches the Android repo's own observations for input characteristics:
`100f6c78` carries a 14-byte battery payload (`A/bt/BluetoothHidManager.kt:43-53`) = report `0x43`
= `sizeof(TritonBatteryStatus_t)` 14 (`SDLS:687-697`), and `100f6c79` = report `0x44` (5-byte
status, `S/SteamController.h:41`).

Feature report write over BLE:

```objc
// SDLI:635  (length is the caller's full buffer length, 64 for the Triton driver)
[_bleSteamController writeValue:[NSData dataWithBytes:&report->segment length:MIN(length, 64)]
              forCharacteristic:_bleCharacteristicReport type:CBCharacteristicWriteWithResponse];
```
with `hidFeatureReport { uint8_t id; bluetoothSegment segment; }` packed (`SDLI:89-110`), so the
write starts at caller-buffer offset 1. For the Triton driver the caller buffer is
`{ 0x01, cmd, len, payload..., 0... }` of 64 bytes (`SDLT:135-149`). Therefore **on the wire to
`100F6C34`: `[cmd, len, payload..., zero padding]`, 64 bytes, WriteWithResponse, report id NOT sent.**

- SURPRISE / minor SDL bug: `MIN(64, 64)` bytes starting at offset 1 of a 64-byte buffer reads one
  byte past the caller's buffer, so byte 63 of the write is undefined in SDL. An implementer should
  send a clean zero-padded 64-byte buffer. Whether shorter writes (e.g. `2 + len` bytes) are
  accepted on `100F6C34` is **UNKNOWN**.
- No BLE "segment header" (`0xC0 | seq`, `SDLI:74-75`) is added for the Triton: the Triton driver
  puts `cmd` directly after the id byte (`SDLT:136-138`). (The `bluetoothSegment.segmentHeader`
  field name is a leftover of the 2015 controller; for Triton that slot holds `cmd`.) INFERRED from
  the two code paths; consistent with section 1.3's "0x01 lands in the command slot" observation.
- The write is fire-and-forget: SDL does not wait for `didWriteValueForCharacteristic`
  (`SDLI:632-638`, comment: "all Steam Controller BLE send_feature_report's are ignored, except
  errors").

Output report write over BLE (`SDLI:607-616`): look up the characteristic by `data[0]` (report id),
write `data[1..]` (length - 1 bytes) with `CBCharacteristicWriteWithResponse`.

### 1.5 INFERRED explanation of the Android BLE haptic results

If Android's `featureWriteChar` is `100f6cb5` (output report `0x80`, body =
`MsgHapticRumble { u8 type; u16 intensity; {u16 speed; i8 gain} left, right; }`, 9 bytes,
`SDLS:163-173`), then the 8-byte "pulse" `8F pad hi(2) lo(2) rep(2)` is parsed as:

| Body offset | Rumble field | Android byte |
|---|---|---|
| 0 | type | `0x8F` |
| 1-2 | intensity | `pad`, `high_period & 0xFF` |
| 3-4 | left.speed | `high_period >> 8`, `low_period & 0xFF` |
| 5 | left.gain | `low_period >> 8` |
| 6-7 | right.speed | `repeat` = `0xFFFF` (or `0x0000` for the stop packet) |
| 8 | right.gain | (absent) |

i.e. "right speed = max, left speed = garbage" on every non-zero write and all-zero speeds on the
stop write. That matches every symptom the repo documents: only the 8-byte form does anything (the
three 10-byte probes exceed the 9-byte body), intensity is not monotonic and "volume cannot be set"
(`A/bt/BluetoothHidManager.kt:182-186`), `repeat = 0` stops it (`:211-216`), and a 64-byte write is
refused. This is a hypothesis, not proven; the alternative (a genuine `0x8F` raw-command channel)
cannot be excluded from source. **Consequence for us: do not copy the Android BLE haptic format;
write real output-report bodies to the per-report characteristics (section 6.2).**

---

## 2. Command ids

### 2.1 Defined in the Android repo (`A/protocol/SteamCommands.kt:23-30`) - complete list

| Constant | Hex | Meaning (repo comment) | Used by Android? | Valve name (`SDLC:57-72`, `L:92-107`) |
|---|---|---|---|---|
| `CMD_SET_DIGITAL_MAPPINGS` | `0x80` | - | no (constant only) | `ID_SET_DIGITAL_MAPPINGS` |
| `CMD_CLEAR_DIGITAL_MAPPINGS` | `0x81` | "lizard OFF" | USB yes | `ID_CLEAR_DIGITAL_MAPPINGS` |
| `CMD_GET_DIGITAL_MAPPINGS` | `0x82` | - | no | `ID_GET_DIGITAL_MAPPINGS` |
| `CMD_SET_DEFAULT_MAPPINGS` | `0x85` | "lizard ON" | USB yes | `ID_SET_DEFAULT_DIGITAL_MAPPINGS` |
| `CMD_SET_SETTINGS` | `0x87` | - | USB yes | `ID_SET_SETTINGS_VALUES` |
| `CMD_GET_SETTINGS` | `0x89` | - | no | `ID_GET_SETTINGS_VALUES` |
| `CMD_LOAD_DEFAULT_SETTINGS` | `0x8E` | "restore settings for lizard ON" | USB yes | `ID_LOAD_DEFAULT_SETTINGS` |

Feature report ids: `FEATURE_REPORT_CMD = 0x01`, `FEATURE_REPORT_CMD2 = 0x02`
(`A/protocol/SteamCommands.kt:20-21`).

Output report ids (`A/protocol/SteamCommands.kt:42-44`): `OUT_HAPTIC_RUMBLE = 0x80`,
`OUT_HAPTIC_PULSE = 0x81` (never sent by Android), `OUT_HAPTIC_COMMAND = 0x82` (never sent by Android).

Ad-hoc literal, not a named constant: `0x8F` used as byte 0 of the BLE haptic write
(`A/bt/BluetoothHidManager.kt:216,240`); it equals `ID_TRIGGER_HAPTIC_PULSE` (`SDLC:72`).

Not in the Android repo but in its upstream: `CMD_TURN_OFF_CONTROLLER = 0x9F`, payload ASCII `off!`
(`S/SteamController.h:63`, `S/SteamController.cpp:284-288`, `OSC:374-389`).

### 2.2 Full Valve feature-report command enum (cross-reference; `SDLC:55-111`, identical values `L:91-144`)

| Hex | Name | Hex | Name |
|---|---|---|---|
| `0x80` | ID_SET_DIGITAL_MAPPINGS | `0xAD` | ID_ENABLE_PAIRING |
| `0x81` | ID_CLEAR_DIGITAL_MAPPINGS | `0xAE` | ID_GET_STRING_ATTRIBUTE |
| `0x82` | ID_GET_DIGITAL_MAPPINGS | `0xAF` | ID_RADIO_ERASE_RECORDS |
| `0x83` | ID_GET_ATTRIBUTES_VALUES | `0xB0` | ID_RADIO_WRITE_RECORD |
| `0x84` | ID_GET_ATTRIBUTE_LABEL | `0xB1` | ID_SET_DONGLE_SETTING |
| `0x85` | ID_SET_DEFAULT_DIGITAL_MAPPINGS | `0xB2` | ID_DONGLE_DISCONNECT_DEVICE |
| `0x86` | ID_FACTORY_RESET (**never send**) | `0xB3` | ID_DONGLE_COMMIT_DEVICE |
| `0x87` | ID_SET_SETTINGS_VALUES | `0xB4` | ID_DONGLE_GET_WIRELESS_STATE |
| `0x88` | ID_CLEAR_SETTINGS_VALUES | `0xB5` | ID_CALIBRATE_GYRO |
| `0x89` | ID_GET_SETTINGS_VALUES | `0xB6` | ID_PLAY_AUDIO |
| `0x8A` | ID_GET_SETTING_LABEL | `0xB7` | ID_AUDIO_UPDATE_START |
| `0x8B` | ID_GET_SETTINGS_MAXS | `0xB8` | ID_AUDIO_UPDATE_DATA |
| `0x8C` | ID_GET_SETTINGS_DEFAULTS | `0xB9` | ID_AUDIO_UPDATE_COMPLETE |
| `0x8D` | ID_SET_CONTROLLER_MODE | `0xBA` | ID_GET_CHIPID |
| `0x8E` | ID_LOAD_DEFAULT_SETTINGS | `0xBF` | ID_CALIBRATE_JOYSTICK |
| `0x8F` | ID_TRIGGER_HAPTIC_PULSE (legacy, pre-Ibex) | `0xC0` | ID_CALIBRATE_ANALOG_TRIGGERS |
| `0x9F` | ID_TURN_OFF_CONTROLLER | `0xC1` | ID_SET_AUDIO_MAPPING |
| `0xA1` | ID_GET_DEVICE_INFO | `0xC2` | ID_CHECK_GYRO_FW_LOAD |
| `0xA7` | ID_CALIBRATE_TRACKPADS | `0xC3` | ID_CALIBRATE_ANALOG |
| `0xA8` | ID_RESERVED_0 | `0xC4` | ID_DONGLE_GET_CONNECTED_SLOTS |
| `0xA9` | ID_SET_SERIAL_NUMBER (**never send**) | `0xCE` | ID_RESET_IMU |
| `0xAA` | ID_GET_TRACKPAD_CALIBRATION | `0xEA` | ID_TRIGGER_HAPTIC_CMD (Deck only) |
| `0xAB` | ID_GET_TRACKPAD_FACTORY_CALIBRATION | `0xEB` | ID_TRIGGER_RUMBLE_CMD (Deck only) |
| `0xAC` | ID_GET_TRACKPAD_RAW_DATA | | |

Which of these the 2026 firmware honours beyond `0x81, 0x83, 0x85, 0x87, 0x8E, 0x9F, 0xAE, 0xB4`
(the ones some reference actually sends to an Ibex) is **UNKNOWN**.

### 2.3 Output (haptic) report ids for Ibex/Triton (`SDLS:224-232`, `L:328-334`)

| Id | Name | Total bytes incl. id | Body struct (packed, LE) | BLE characteristic (per `SDLI:773-783`) |
|---|---|---|---|---|
| `0x80` | HAPTIC_RUMBLE | 10 (`SDLS:173`) | `u8 type; u16 intensity; {u16 speed; i8 gain} left; {u16 speed; i8 gain} right;` (`SDLS:163-172`, `L:367-375`) | `100F6CB5` |
| `0x81` | HAPTIC_PULSE | 8 (`SDLS:183`) | `u8 side; u16 on_us; u16 off_us; u16 repeat_count;` (`SDLS:176-182`, `L:377-383`) | `100F6CB6` |
| `0x82` | HAPTIC_COMMAND | 4 (`SDLS:191`) | `u8 side; u8 command; i8 gain_db;` (`SDLS:185-190`) | `100F6CB7` |
| `0x83` | HAPTIC_LFO_TONE | 10 (`SDLS:202`) | `u8 side; i8 gain_db; u16 frequency; u16 duration_ms; u16 lfo_freq; u8 lfo_depth;` | `100F6CB8` |
| `0x84` | HAPTIC_LOG_SWEEP | 9 (`SDLS:214`) | `u8 side; i8 gain_db; u16 duration_ms; u16 start_freq; u16 end_freq;` | `100F6CB9` |
| `0x85` | HAPTIC_SCRIPT | 4 (`SDLS:222`) | `u8 side; u8 script_id; i8 gain_db;` | `100F6CBA` |

`command` values for `0x82`: `HAPTIC_TYPE_OFF 0, TICK 1, CLICK 2, TONE 3, RUMBLE 4, NOISE 5,
SCRIPT 6, LOG_SWEEP 7` (`SDLS:86-95`); Steamless uses TICK=1 and CLICK=2 (`S/SteamController.cpp:48-49`).

---

## 3. Setting / register ids

### 3.1 Defined in the Android repo (`A/protocol/SteamCommands.kt:32-39`) - complete list

| Android constant | Hex | Android value constants | Valve's real name for that id |
|---|---|---|---|
| `SETTING_RIGHT_TRACKPAD_MODE` | `0x07` | `TRACKPAD_NONE = 0x0000` | **`SETTING_LEFT_TRACKPAD_MODE`** (`SDLC:430`, `L:156`) |
| `SETTING_LEFT_TRACKPAD_MODE` | `0x08` | `TRACKPAD_NONE = 0x0000` | **`SETTING_RIGHT_TRACKPAD_MODE`** (`SDLC:431`, `L:157`) |
| `SETTING_IMU_MODE` | `0x30` | `IMU_MODE_OFF = 0x0000`, `IMU_MODE_RAW_ACCEL_GYRO = 0x0018` | `SETTING_IMU_MODE` (48) (`SDLC:479`, `L:205`) |

The swap and the `TRACKPAD_NONE = 0` value are inherited verbatim from Steamless
(`S/SteamController.h:71-74`). Valve trackpad mode enum (`SDLC:401-412`, `L:304-314`):
`0 ABSOLUTE_MOUSE, 1 RELATIVE_MOUSE, 2 DPAD_FOUR_WAY_DISCRETE, 3 DPAD_FOUR_WAY_OVERLAP,
4 DPAD_EIGHT_WAY, 5 RADIAL_MODE, 6 ABSOLUTE_DPAD, 7 NONE, 8 GESTURE_KEYBOARD`.

IMU mode bitmask (`SDLC:536-544`, `L:293-301`):
`0x0000 OFF, 0x0001 STEERING, 0x0002 TILT, 0x0004 SEND_ORIENTATION, 0x0008 SEND_RAW_ACCEL,
0x0010 SEND_RAW_GYRO`.

### 3.2 Full Valve settings enum (cross-reference; values computed from `SDLC:421-525`, same order `L:147-247`)

| Hex | Name | Hex | Name |
|---|---|---|---|
| `0x00` | MOUSE_SENSITIVITY | `0x29` | HAPTIC_INTENSITY_MOUSE_MODE |
| `0x01` | MOUSE_ACCELERATION | `0x2A` | LEFT_DPAD_REQUIRES_CLICK |
| `0x02` | TRACKBALL_ROTATION_ANGLE | `0x2B` | RIGHT_DPAD_REQUIRES_CLICK |
| `0x03` | HAPTIC_INTENSITY_UNUSED | `0x2C` | LED_BASELINE_BRIGHTNESS |
| `0x04` | LEFT_GAMEPAD_STICK_ENABLED | `0x2D` | LED_USER_BRIGHTNESS |
| `0x05` | RIGHT_GAMEPAD_STICK_ENABLED | `0x2E` | ENABLE_RAW_JOYSTICK |
| `0x06` | USB_DEBUG_MODE | `0x2F` | ENABLE_FAST_SCAN |
| `0x07` | **LEFT_TRACKPAD_MODE** | `0x30` | **IMU_MODE** |
| `0x08` | **RIGHT_TRACKPAD_MODE** | `0x31` | WIRELESS_PACKET_VERSION |
| `0x09` | **LIZARD_MODE** (0 = off, 1 = on; `SDLC:414-418`) | `0x32` | SLEEP_INACTIVITY_TIMEOUT |
| `0x0A` | DPAD_DEADZONE | `0x33` | TRACKPAD_NOISE_THRESHOLD |
| `0x0B` | MINIMUM_MOMENTUM_VEL | `0x34` | LEFT_TRACKPAD_CLICK_PRESSURE |
| `0x0C` | MOMENTUM_DECAY_AMOUNT | `0x35` | RIGHT_TRACKPAD_CLICK_PRESSURE |
| `0x0D` | TRACKPAD_RELATIVE_MODE_TICKS_PER_PIXEL | `0x36` | LEFT_BUMPER_CLICK_PRESSURE |
| `0x0E` | HAPTIC_INCREMENT | `0x37` | RIGHT_BUMPER_CLICK_PRESSURE |
| `0x0F` | DPAD_ANGLE_SIN | `0x38` | LEFT_GRIP_CLICK_PRESSURE |
| `0x10` | DPAD_ANGLE_COS | `0x39` | RIGHT_GRIP_CLICK_PRESSURE |
| `0x11` | MOMENTUM_VERTICAL_DIVISOR | `0x3A` | LEFT_GRIP2_CLICK_PRESSURE |
| `0x12` | MOMENTUM_MAXIMUM_VELOCITY | `0x3B` | RIGHT_GRIP2_CLICK_PRESSURE |
| `0x13` | TRACKPAD_Z_ON | `0x3C` | PRESSURE_MODE |
| `0x14` | TRACKPAD_Z_OFF | `0x3D` | CONTROLLER_TEST_MODE |
| `0x15` | SENSITIVITY_SCALE_AMOUNT | `0x3E` | TRIGGER_MODE |
| `0x16` | LEFT_TRACKPAD_SECONDARY_MODE | `0x3F` | TRACKPAD_Z_THRESHOLD |
| `0x17` | RIGHT_TRACKPAD_SECONDARY_MODE | `0x40` | FRAME_RATE |
| `0x18` | SMOOTH_ABSOLUTE_MOUSE | `0x41` | TRACKPAD_FILT_CTRL |
| `0x19` | STEAMBUTTON_POWEROFF_TIME | `0x42` | TRACKPAD_CLIP |
| `0x1A` | UNUSED_1 | `0x43` | DEBUG_OUTPUT_SELECT |
| `0x1B` | TRACKPAD_OUTER_RADIUS | `0x44` | TRIGGER_THRESHOLD_PERCENT |
| `0x1C` | TRACKPAD_Z_ON_LEFT | `0x45` | TRACKPAD_FREQUENCY_HOPPING |
| `0x1D` | TRACKPAD_Z_OFF_LEFT | `0x46` | HAPTICS_ENABLED |
| `0x1E` | TRACKPAD_OUTER_SPIN_VEL | `0x47` | **STEAM_WATCHDOG_ENABLE** |
| `0x1F` | TRACKPAD_OUTER_SPIN_RADIUS | `0x48` | TIMP_TOUCH_THRESHOLD_ON |
| `0x20` | TRACKPAD_OUTER_SPIN_HORIZONTAL_ONLY | `0x49` | TIMP_TOUCH_THRESHOLD_OFF |
| `0x21` | TRACKPAD_RELATIVE_MODE_DEADZONE | `0x4A` | FREQ_HOPPING |
| `0x22` | TRACKPAD_RELATIVE_MODE_MAX_VEL | `0x4B` | TEST_CONTROL |
| `0x23` | TRACKPAD_RELATIVE_MODE_INVERT_Y | `0x4C` | HAPTIC_MASTER_GAIN_DB |
| `0x24` | TRACKPAD_DOUBLE_TAP_BEEP_ENABLED | `0x4D` | THUMB_TOUCH_THRESH |
| `0x25` | TRACKPAD_DOUBLE_TAP_BEEP_PERIOD | `0x4E` | DEVICE_POWER_STATUS |
| `0x26` | TRACKPAD_DOUBLE_TAP_BEEP_COUNT | `0x4F` | HAPTIC_INTENSITY |
| `0x27` | TRACKPAD_OUTER_RADIUS_RELEASE_ON_TRANSITION | `0x50` | STABILIZER_ENABLED |
| `0x28` | RADIAL_MODE_ANGLE | `0x51` | TIMP_MODE_MTE |

`SETTING_ALL = 0xFF` is reserved for callbacks, "should not be set/get explicitly" (`SDLC:523-524`).
Caution: hid-steam's `steam_write_settings` varargs helper terminates on `reg == 0`, so it cannot
write setting `0x00` (`L:603-606`); irrelevant to raw byte arrays.

---

## 4. Exact bytes on the wire - Android as shipped (USB, feature report id `0x01`)

All are 64 bytes; bytes not shown are `0x00`. Computed from `buildCommand`/`settingsPayload`
(`A/protocol/SteamCommands.kt:58-82`).

| Operation | Builder (cite) | Bytes 0.. | Unpadded core |
|---|---|---|---|
| Clear digital mappings ("lizard off" step 1) | `clearDigitalMappings` `:87-88` | `01 81 00` | 3 bytes |
| Trackpad modes := 0 (step 2) | `disableTrackpadModes` `:93-105` | `01 87 06 07 00 00 08 00 00` | 9 bytes |
| IMU raw accel+gyro ON | `setImuMode(true)` `:108-115` | `01 87 03 30 18 00` | 6 bytes |
| IMU OFF | `setImuMode(false)` `:108-115` | `01 87 03 30 00 00` | 6 bytes |
| Restore default mappings ("lizard on" step 1) | `restoreDefaultMappings` `:118-119` | `01 85 00` | 3 bytes |
| Load default settings ("lizard on" step 2) | `loadDefaultSettings` `:121-122` | `01 8E 00` | 3 bytes |

Note the record order in `disableTrackpadModes` is key `0x07` first, then `0x08`
(`:99-102`). Steamless sends them in the other order (`08 00 00 07 00 00`,
`S/SteamController.cpp:238-241`) - order is irrelevant to the firmware as far as any source shows.

### 4.1 Disable lizard mode (USB) - `A/usb/SteamHidProtocol.kt:51-69`

1. SET_REPORT(feature, id 1): `01 81 00 ...` (64 bytes).
   - If the transfer fails (`< 0`): latch `featureReportId = 0x02` and resend `02 81 00 ...`
     (wValue `0x0302`). If that fails too: return false (and step 2 is skipped).
2. SET_REPORT(feature, latched id): `0X 87 06 07 00 00 08 00 00 ...`. Failure is only logged.

No delay between the two. Called once, immediately after the USB interface is claimed and before the
read loop starts (`A/service/ControllerService.kt:371-391`). Android does **not** wait for a state
report first (Steamless does: "current firmware may reject feature commands until the active slot
has produced an input report", `S/SteamController.h:176-179`) and does **not** send the IMU-off
step that Steamless inserts between 1 and 2 (`S/SteamController.cpp:227-236`).

### 4.2 Keepalive (USB) - `A/usb/SteamHidProtocol.kt:77-80`, `A/service/ControllerService.kt:380-385`

Every `KEEPALIVE_INTERVAL_MS = 2000` ms (`A/protocol/SteamCommands.kt:174`), first one 2000 ms
after start (delay precedes the send): resend both packets of 4.1, in the same order, return values
ignored. Reason (repo comment): "The firmware silently reverts to lizard mode after a spell without
host feature reports" (`A/protocol/SteamCommands.kt:169-173`). The revert timeout itself is
**UNKNOWN** ("a few seconds", `S/SteamController.h:236-238`); SDL refreshes every 3000 ms
(`SDLT:502`), Steamless and Android every 2000 ms.

### 4.3 Re-enable lizard mode (USB) - `A/usb/SteamHidProtocol.kt:90-94`

Called from `onDestroy` (`A/service/ControllerService.kt:603-617`) after the reader is stopped and
before the USB connection is closed:

1. `01 85 00 ...` (SET_DEFAULT_DIGITAL_MAPPINGS)
2. `01 8E 00 ...` (LOAD_DEFAULT_SETTINGS)

Return values ignored; no IMU-off first (Steamless does `SetImuEnabled(false)` first,
`S/SteamController.cpp:300-321`). Same two-command sequence in hid-steam (`L:885-889`).
`LOAD_DEFAULT_SETTINGS` also resets `IMU_MODE` (INFERRED from its name and from Steamless' comment
`S/SteamController.cpp:307-311`).

### 4.4 Disable / re-enable lizard mode (BLE) - Android sends nothing

- Disable: nothing (`A/bt/BluetoothHidManager.kt:449-492`). Repo comment rationale: on Android the
  controller emitted 0 events on its own HOGP keyboard/mouse nodes over BLE in all three test phases,
  so "There is nothing to disable over BLE" (`:461-480`). Whether that holds on iOS (where iOS, not
  Android, owns the `0x1812` HID service) is **UNKNOWN**.
- Keepalive: `sendHeartbeat()` is an empty body, still invoked every 2000 ms
  (`A/bt/BluetoothHidManager.kt:267-269`, `A/service/ControllerService.kt:431-436`).
- Restore: `restoreLizardMode()` = `stopAllHaptics()` only (`A/bt/BluetoothHidManager.kt:289-293`).

---

## 5. What the other references send to an Ibex/Triton for the same jobs (cross-check)

Logical messages `[cmd, len, payload]`; prefix `0x01` for USB/HID, no prefix for BLE `100F6C34`.

| Job | SDL (Valve) | hid-steam (Linux) | Steamless / Android (USB) | OpenSteamController |
|---|---|---|---|---|
| Lizard off | `87 03 09 00 00` (`SDLT:138-141`) | `81` then `87 06 09 00 00 47 00 00` (`L:891-900`) | `81 00` then `87 06 07 00 00 08 00 00` | `87 03 09 00 00` (`OSC:84-86`) |
| Keepalive period | 3000 ms (`SDLT:502`) | none (watchdog setting `0x47` := 0 instead) | 2000 ms | "frequently" (`OSC:82-83`) |
| IMU on | `87 03 30 18 00` (`SDLT:683-687`), and thereafter folded into the keepalive as `87 06 09 00 00 30 18 00` (`SDLT:143-147`) | `87 03 30 18 00` (`L:958-960`) | `87 03 30 18 00` (never called in Android) | - |
| IMU off | `87 03 30 00 00` (`SDLT:689`) | `87 03 30 00 00` (`L:975`) | `87 03 30 00 00` | - |
| Lizard on | nothing: "Lizard mode id automatically re-enabled by watchdog" (`SDLT:702-705`) | `85` then `8E` (`L:885-889`) | `85 00` then `8E 00` | - |
| Power off | - | - | `9F 04 6F 66 66 21` (Steamless only) | `9F 04 6F 66 66 21` (`OSC:374-389`) |

hid-steam detail: `steam_send_report_byte(cmd)` sends a 1-byte command with the rest of the
64-byte report zero, so the length byte is implicitly `0x00` (`L:536-542,588-591`).

**INFERRED**: because SDL re-sends `IMU_MODE` inside every 3 s maintenance packet once sensors are
enabled, the IMU setting is subject to the same watchdog revert as lizard mode and must be
re-asserted periodically (or the watchdog disabled via setting `0x47 := 0` as hid-steam does).

---

## 6. Haptics / rumble

### 6.1 Android USB rumble - output report `0x80` (works per repo comment `A/protocol/SteamCommands.kt:139`)

`SteamCommands.rumble(leftSpeed, rightSpeed)` (`A/protocol/SteamCommands.kt:131-148`), 10 bytes:

| Offset | Value |
|---|---|
| 0 | `0x80` report id |
| 1 | `0x00` type |
| 2-3 | `intensity` = `max(left, right)` u16 LE |
| 4-5 | left speed u16 LE (0..0xFFFF) |
| 6 | `0x00` left gain |
| 7-8 | right speed u16 LE |
| 9 | `0x00` right gain |

Examples: stop `80 00 00 00 00 00 00 00 00 00`; full `80 00 FF FF FF FF 00 FF FF 00`;
L=0x8000,R=0x4000 `80 00 00 80 00 80 00 00 40 00`.

Differences between references for the same report: SDL and Steamless send `intensity = 0`
(`SDLT:612-618`, `S/SteamController.cpp:508-515`); hid-steam sends `intensity = 0, left gain = 2,
right gain = 0` (`L:839-840`). The KDoc above the Android function still describes "two speeds as
UInt16 LE" (`A/protocol/SteamCommands.kt:124-130`) but the code sends the struct above - trust the code.

Transport (`A/usb/SteamHidProtocol.kt:97-117`): `bulkTransfer` on the interface's first OUT endpoint
(bulk or interrupt, `A/usb/UsbConnectionManager.kt:153-163`), 10 bytes, timeout 1000 ms. Fallback
when there is no OUT endpoint: SET_REPORT with wValue `(0x02 << 8) | 0x80 = 0x0280` - which the repo
says this controller refuses (`A/usb/UsbConnectionManager.kt:21-24`).

Cadence (`A/service/ControllerService.kt:267-293`): values scaled by user intensity percent, then
sent at most every 50 ms when changed and every 200 ms when unchanged; the uinput FF poll runs every
20 ms (`A/uinput/UInputGamepad.kt:177-193`). **CONTRADICTION**: SDL says "Steam Controller hardware
safety timeout is around 50ms, so we resend rumble every 40ms" (`SDLT:44-45,507-510`); Steamless also
re-drives every 40 ms (`S/SteamController.cpp:556-557`); hid-steam every 50 ms (`L:855-856`).
Android's 200 ms refresh would then produce gaps. Use 40 ms.

### 6.2 Android BLE "rumble" - as shipped (`A/bt/BluetoothHidManager.kt:204-246`)

`sendRumble(strong, weak)` enqueues two writes, both `WRITE_TYPE_NO_RESPONSE`, to `featureWriteChar`:
`pulsePayload(0, strong)` then `pulsePayload(1, weak)`.

`pulsePayload(padId, magnitude)` - 8 bytes:

| Offset | Value |
|---|---|
| 0 | `0x8F` |
| 1 | `padId` (0 then 1; repo comment: 0 = left, 1 = right) |
| 2-3 | `highPeriod` u16 LE (microseconds on) |
| 4-5 | `lowPeriod` u16 LE (microseconds off) |
| 6-7 | `repeat` u16 LE = `0xFFFF` ("continuous"); `0x0000` = stop |

Math (integer arithmetic, `:229-238`): `mag = clamp(magnitude, 0, 0xFFFF)`; if `mag == 0` the packet
is `8F pad 00 00 00 00 00 00`; else `totalPeriodUs = 6250`, `dutyPct = 25 + mag * 72 / 0xFFFF`,
`highPeriod = clamp(6250 * dutyPct / 100, 1, 6249)`, `lowPeriod = 6250 - highPeriod`.

| mag | duty | Bytes (pad 0) |
|---|---|---|
| `0x0000` | - | `8F 00 00 00 00 00 00 00` |
| `0x0001` | 25 | `8F 00 1A 06 50 12 FF FF` |
| `0x8000` | 61 | `8F 00 E4 0E 86 09 FF FF` |
| `0xFFFF` | 97 | `8F 00 AE 17 BC 00 FF FF` |

`stopAllHaptics()` = the `mag == 0` packet for pad 0 then pad 1 (`:278-281`); sent once on reaching
READY (`:458-459`) and from `restoreLizardMode()`.

See 1.5: this format is very likely a misrouted write into the `0x80` rumble characteristic. **Do not
port it.**

### 6.3 Correct BLE haptics per SDL (cross-check, recommended)

Write the report **body without the id byte**, WriteWithResponse (`SDLI:607-616`):

- Rumble -> `100F6CB5`, 9 bytes: `00, int_lo, int_hi, L_lo, L_hi, L_gain, R_lo, R_hi, R_gain`
  (SDL: type 0, intensity 0, gains 0; left = low-frequency, right = high-frequency, `SDLT:612-618`).
  Resend every 40 ms while non-zero; send one all-zero packet to stop.
- Pulse -> `100F6CB6`, 7 bytes: `side, on_lo, on_hi, off_lo, off_hi, rep_lo, rep_hi`.
- Command (tick/click) -> `100F6CB7`, 3 bytes: `side, command, gain_db`.

`side` encoding is in **conflict** between references: Steamless measured on hardware
`0 = left pad, 1 = right pad, 2 = both, 3 = nothing` (`S/SteamController.cpp:453-474`); hid-steam
XORs the pad with 1 before sending ("Left and right are swapped on this report for legacy reasons",
`L:756-758`, with `STEAM_PAD_LEFT 0`, `L:394-396`) i.e. sends 1 for left; OpenSteamController sends
`Left => 1, Right => 0, Both => 2` (`OSC:412-416`). Treat as **UNKNOWN**, test on hardware.

Whether `CBCharacteristicWriteWithoutResponse` is supported on those characteristics is **UNKNOWN**
(Android accepts either property, `A/bt/BluetoothHidManager.kt:367-369`; SDL always uses
WithResponse). Check `characteristic.properties` at runtime.

---

## 7. BLE connection sequence, write types, ordering and delays (Android)

State machine `IDLE -> CONNECTING -> MTU_REQUESTED -> DISCOVERING -> SUBSCRIBING -> READY`
(`A/bt/BluetoothHidManager.kt:56`):

1. Device must already be bonded; it is found by name substring, case-insensitive, among
   `"Steam Ctrl", "Steam Controller", "SteamController", "Valve"` (`:35,77-88`). (SDL iOS matches
   name prefix `"Steam"`, `SDLI:364,488`.)
2. `connectGatt(context, autoConnect=false, callback, TRANSPORT_LE)` (`:99`).
3. On connected: `requestConnectionPriority(CONNECTION_PRIORITY_HIGH)` then `requestMtu(100)`
   (`DESIRED_MTU = 100`, `:37,304-315`). The granted MTU is logged, not checked - **UNKNOWN**.
4. `onMtuChanged` (first call only) -> `discoverServices()` (`:331-338`).
5. In service `100f6c32-...`: collect every NOTIFY characteristic with short id in
   `0x100f6c75..0x100f6c7a` (`:28-29,371-373`), i.e. input reports `0x40..0x45` by the `+0x35` rule.
   **Note** this range excludes `100F6C7C` (report `0x47`) that SDL also accepts (`SDLI:82`).
6. Subscribe one at a time: `setCharacteristicNotification(ch, true)`, write CCCD
   `00002902-0000-1000-8000-00805f9b34fb` (`:33`) = `ENABLE_NOTIFICATION_VALUE` (`01 00`), wait for
   `onDescriptorWrite`, then next (`:385-392,494-508`). A failed/missing CCCD is skipped.
7. After the last subscription: `state = READY`, `stopAllHaptics()` (2 writes), nothing else
   (`:450-492`).
8. Every 2000 ms: `sendHeartbeat()` - no-op.
9. Shutdown (`A/service/ControllerService.kt:610-617`): `restoreLizardMode()` (enqueue 2 stop
   writes) then immediately `disconnect()`, which clears the write queue (`:102-118`).
   INFERRED: the second stop write (pad 1) is normally discarded before it is sent.

Write discipline (`:129-163,394-402`):

- `enqueueWrite` silently drops everything unless `state == READY`.
- One write in flight; next is issued from `onCharacteristicWrite`. Queue capacity
  `MAX_QUEUED_WRITES = 8`; when full the **oldest** entry is dropped (`:39-40,135`).
- Default write type `WRITE_TYPE_DEFAULT` (with response) - only `setImuEnabled` (never called)
  would use it. All haptic writes use `WRITE_TYPE_NO_RESPONSE`.
- A non-zero `status` in `onCharacteristicWrite` is logged and otherwise ignored; no retry.
- No explicit delays between writes anywhere.

Incoming notifications (`:405-446`): BLE notifications carry no report id. Android re-attaches one by
**length**, not by characteristic: any notification `>= 40` bytes gets `0x45` prepended; a 14-byte
notification on `100f6c78` becomes `[0x43, data[0], data[1]]` (charge state, percent); anything else
is forwarded untouched. (SDL instead prepends the id of the characteristic it subscribed to,
`SDLI:589-597`.)

USB ordering for comparison is in 4.1-4.3.

---

## 8. Responses / read-back

**The Android repo never reads a response to any command, on either transport.**

- USB: no GET_REPORT (`bmRequestType 0xA1`) anywhere; the only `controlTransfer` calls are the two
  SET_REPORTs (`A/usb/SteamHidProtocol.kt:28,36`). Success = transfer return `>= 0`.
- BLE: no `readCharacteristic`, no `onCharacteristicRead` override; `onCharacteristicWrite` status is
  only logged (`A/bt/BluetoothHidManager.kt:394-402`).
- `CMD_GET_DIGITAL_MAPPINGS (0x82)` and `CMD_GET_SETTINGS (0x89)` are constants with no users.
- There are **no** get-attributes, serial-number or firmware-version queries in this repo.

One observation that may be an implicit ack channel (repo comment, `A/bt/BluetoothHidManager.kt:48-50`):
`100f6c79` (report `0x44` by the `+0x35` rule) emitted 5-byte notifications alternating
`01 02 00 00 00` / `00 02 00 00 00` "in lockstep with our own heartbeat writes" (at a time when the
heartbeat still wrote to the `6cb5..` characteristic). Meaning **UNKNOWN**.

### 8.1 Query commands and reply layouts (cross-reference only: hid-steam over HID, not BLE-verified)

Exchange = SET_REPORT(feature id 1) followed by GET_REPORT(feature id 1); reply has the same
`[cmd, len, payload]` header and is valid when `reply[0] == cmd && reply[1] >= 1`
(`L:618-652`). hid-steam retries EPIPE up to 50 times with `msleep(20)` (`L:478-485,555-562`) and
the whole exchange up to 5 more times (`L:621,635-649`).

| Query | Send | Reply | Cite |
|---|---|---|---|
| Unit serial | `AE 15 01` (`ID_GET_STRING_ATTRIBUTE`, len `0x15`, `ATTRIB_STR_UNIT_SERIAL = 1`) | `AE len 01 <serial chars>`; `len <= 0x15`; serial starts at reply offset 3 | `L:667-687`, `L:288-291`, `L:399` |
| Board serial | `AE 15 00` (`ATTRIB_STR_BOARD_SERIAL = 0`) | same shape (INFERRED; hid-steam only requests tag 1) | `L:288-291` |
| Attributes | `83 00` (`ID_GET_ATTRIBUTES_VALUES`) | `83 len` then `len/5` records `{ u8 tag; le32 value; }` starting at offset 2 | `L:689-718`, `L:351-354`, `SDLS:43-47` |
| Dongle link state | `B4` on feature id **2** | `B4 len state` (`reply[2]`) - dongle only | `L:720-743` |

Attribute tags (`L:262-285`): `0 UNIQUE_ID (deprecated), 1 PRODUCT_ID, 2 CAPABILITIES,
3 FIRMWARE_VERSION (deprecated), 4 FIRMWARE_BUILD_TIME, 5 RADIO_FIRMWARE_BUILD_TIME,
6 RADIO_DEVICE_ID0, 7 RADIO_DEVICE_ID1, 8 DONGLE_FIRMWARE_BUILD_TIME, 9 HW_ID (board revision),
10 BOOTLOADER_BUILD_TIME, 11 CONNECTION_INTERVAL_IN_US, 12 SECONDARY_FIRMWARE_BUILD_TIME,
13 SECONDARY_BOOTLOADER_BUILD_TIME, 14 SECONDARY_HW_ID, 15 STREAMING, 16 TRACKPAD_ID,
17 SECONDARY_TRACKPAD_ID`. hid-steam uses tag 11 as the sensor update period in microseconds
(`L:710-714`); SDL hard-codes 4032 us (`SDLT:41-42`).

Over BLE the read-back would be: write the query to `100F6C34`, then `readValueForCharacteristic:`
on the same characteristic (`SDLI:663-709`); the returned bytes may or may not start with the report
id (`SDLI:683-694` handles both). The SDL Triton driver never calls `hid_get_feature_report`, so
this path is **UNKNOWN / untested for this controller in every reference**. Do not make startup
depend on it.

---

## 9. `setImuEnabled()` - confirmed defined, never called

Definitions:

- USB: `SteamHidProtocol.setImuEnabled(connection, enabled)` (`A/usb/SteamHidProtocol.kt:83-87`) ->
  SET_REPORT feature, `0X 87 03 30 18 00 ...` (64 bytes; `X` = latched feature id).
- BLE: `BluetoothHidManager.setImuEnabled(enabled)` (`A/bt/BluetoothHidManager.kt:284-286`) ->
  `enqueueWrite(SteamCommands.setImuMode(enabled))`, i.e. the **64-byte, report-id-prefixed USB
  buffer** `01 87 03 30 18 00 ...` with `WRITE_TYPE_DEFAULT` to `featureWriteChar`.

Callers: none. `grep -rn "setImuEnabled\|setImuMode"` over the whole repo returns only the two
definitions, the builder, and one doc comment (`A/parser/SteamControllerState.kt:23`). No UI,
preference, or service code references them.

Consequences:

1. The IMU-enable path is **untested by this project on both transports**. The repo's README says
   the gyro is "parsed and shown in the debug view but not yet routed anywhere"; the debug screen
   comment says the values "stay at zero" until raw output is on
   (`A/ui/DebugScreen.kt:109`) - and nothing ever turns it on.
2. The BLE variant cannot work as written, by the repo's own findings: 64-byte writes to that
   characteristic are rejected (`A/protocol/SteamCommands.kt:52-56`), and a report-id-prefixed
   buffer is misparsed there (`A/bt/BluetoothHidManager.kt:251-256`).
3. The IMU parser offsets in this repo (timestamp u32 @30, accel @34/36/38, gyro @40/42/44,
   `A/parser/SteamReportParser.kt:86-92`) have therefore never been validated against live IMU data
   by this project. They do agree with `TritonMTUNoQuat_t` (`SDLS:586-595,631-650`) and with
   hid-steam's offsets (`L:2431-2438,2492`), so they are credible, but the validation comes from
   those sources, not from Android.
4. Related **CONTRADICTION**: Android/Steamless document the IMU timestamp as "~16us units"
   (`A/parser/SteamControllerState.kt:26`, `S/SteamController.h:141`); SDL treats the 32-bit
   timestamp of reports `0x42/0x45` as microseconds (`SDLT:289-292`) and the 16-bit timestamp of
   report `0x47` as units of 32 us (`SDLT:346-348`). Trust SDL.
5. For reference, the only projects that do enable the IMU are SDL (`SDLT:676-700`) and hid-steam
   (`L:948-963`), both with the same logical bytes `87 03 30 18 00`.

---

## 10. Ready-to-paste C byte arrays

### 10.1 Recommended for the iOS tweak (BLE, CoreBluetooth) - derived from SDL (`SDLT`, `SDLI`)

Target for all `kSCFeat_*`: characteristic `100F6C34-1735-4313-B402-38567131E5F3` in service
`100F6C32-1735-4313-B402-38567131E5F3`, `CBCharacteristicWriteWithResponse`, write all 64 bytes
(remaining bytes zero by C aggregate initialisation). **No report-id byte.**

```c
#define SC_FEATURE_LEN 64

/* SET_SETTINGS { LIZARD_MODE(0x09) = 0, IMU_MODE(0x30) = 0x0018 }
 * This is SDL's maintenance packet with sensors on (SDLT:138-147). Send on connect and every <= 3000 ms. */
static const uint8_t kSCFeat_LizardOff_ImuOn[SC_FEATURE_LEN] = {
    0x87, 0x06,  0x09, 0x00, 0x00,  0x30, 0x18, 0x00
};

/* SET_SETTINGS { LIZARD_MODE = 0 }  (SDLT:138-141) - maintenance packet with sensors off. */
static const uint8_t kSCFeat_LizardOff[SC_FEATURE_LEN] = {
    0x87, 0x03,  0x09, 0x00, 0x00
};

/* SET_SETTINGS { IMU_MODE = SEND_RAW_ACCEL | SEND_RAW_GYRO }  (SDLT:683-687, L:958-960) */
static const uint8_t kSCFeat_ImuOn[SC_FEATURE_LEN] = {
    0x87, 0x03,  0x30, 0x18, 0x00
};

/* SET_SETTINGS { IMU_MODE = OFF }  (SDLT:689, L:975) */
static const uint8_t kSCFeat_ImuOff[SC_FEATURE_LEN] = {
    0x87, 0x03,  0x30, 0x00, 0x00
};

/* hid-steam's Ibex lizard-off pair (L:891-900): clear mappings, then lizard off + Steam watchdog off. */
static const uint8_t kSCFeat_ClearDigitalMappings[SC_FEATURE_LEN] = {
    0x81, 0x00
};
static const uint8_t kSCFeat_LizardOff_WatchdogOff[SC_FEATURE_LEN] = {
    0x87, 0x06,  0x09, 0x00, 0x00,  0x47, 0x00, 0x00
};

/* Hand the controller back (L:885-889; Android/Steamless USB do the same). Send in this order. */
static const uint8_t kSCFeat_SetDefaultDigitalMappings[SC_FEATURE_LEN] = {
    0x85, 0x00
};
static const uint8_t kSCFeat_LoadDefaultSettings[SC_FEATURE_LEN] = {
    0x8E, 0x00
};

/* Power the controller off: payload ASCII "off!" (Steamless S/SteamController.cpp:284-288, OSC:374-389).
 * Not sent by Android or SDL. Use only on explicit user request. */
static const uint8_t kSCFeat_TurnOff[SC_FEATURE_LEN] = {
    0x9F, 0x04,  0x6F, 0x66, 0x66, 0x21
};

/* Queries (reply layout in section 8.1; BLE read-back is UNTESTED in every reference). */
static const uint8_t kSCFeat_GetAttributes[SC_FEATURE_LEN]  = { 0x83, 0x00 };
static const uint8_t kSCFeat_GetUnitSerial[SC_FEATURE_LEN]  = { 0xAE, 0x15, 0x01 };
```

Output-report bodies (id byte removed; one characteristic per report id, `SDLI:607-616,773-783`):

```c
/* Rumble: report 0x80 -> characteristic 100F6CB5-1735-4313-B402-38567131E5F3, 9 bytes.
 * {type, intensity_lo, intensity_hi, left_lo, left_hi, left_gain, right_lo, right_hi, right_gain}
 * SDL: type = 0, intensity = 0, gains = 0; left = low-frequency motor, right = high-frequency (SDLT:612-618).
 * Resend every 40 ms while active (SDLT:44-45). */
static inline void sc_build_rumble_body(uint8_t out[9], uint16_t left, uint16_t right) {
    out[0] = 0x00;
    out[1] = 0x00; out[2] = 0x00;
    out[3] = (uint8_t)(left & 0xFF);  out[4] = (uint8_t)(left >> 8);  out[5] = 0x00;
    out[6] = (uint8_t)(right & 0xFF); out[7] = (uint8_t)(right >> 8); out[8] = 0x00;
}
static const uint8_t kSCOut_RumbleStop[9] = { 0x00, 0x00,0x00, 0x00,0x00,0x00, 0x00,0x00,0x00 };
static const uint8_t kSCOut_RumbleFull[9] = { 0x00, 0x00,0x00, 0xFF,0xFF,0x00, 0xFF,0xFF,0x00 };

/* Pulse: report 0x81 -> 100F6CB6-..., 7 bytes {side, on_us(2), off_us(2), repeat_count(2)} (SDLS:176-183). */
/* Haptic command: report 0x82 -> 100F6CB7-..., 3 bytes {side, command, gain_db}; command 1 = tick, 2 = click
 * (SDLS:185-191, S/SteamController.cpp:48-49). 'side' encoding is disputed - see section 6.3. */
```

### 10.2 USB / HID equivalents (report id included; exactly what Android sends over USB)

SET_REPORT: bmRequestType `0x21`, bRequest `0x09`, wValue `0x0301`, wIndex `0`, wLength 64.

```c
static const uint8_t kSCUsb_ClearDigitalMappings[64] = { 0x01, 0x81, 0x00 };                               /* A/protocol/SteamCommands.kt:87-88   */
static const uint8_t kSCUsb_TrackpadModesZero[64]    = { 0x01, 0x87, 0x06, 0x07,0x00,0x00, 0x08,0x00,0x00 }; /* :93-105 (see section 0 item 6)      */
static const uint8_t kSCUsb_ImuOn[64]                = { 0x01, 0x87, 0x03, 0x30,0x18,0x00 };               /* :108-115, never sent by Android     */
static const uint8_t kSCUsb_ImuOff[64]               = { 0x01, 0x87, 0x03, 0x30,0x00,0x00 };               /* :108-115, never sent by Android     */
static const uint8_t kSCUsb_RestoreDefaultMappings[64] = { 0x01, 0x85, 0x00 };                             /* :118-119                            */
static const uint8_t kSCUsb_LoadDefaultSettings[64]  = { 0x01, 0x8E, 0x00 };                               /* :121-122                            */

/* Rumble output report, 10 bytes, interrupt/bulk OUT endpoint (A/protocol/SteamCommands.kt:131-148). */
static const uint8_t kSCUsb_RumbleStop[10] = { 0x80, 0x00, 0x00,0x00, 0x00,0x00,0x00, 0x00,0x00,0x00 };
static const uint8_t kSCUsb_RumbleFull[10] = { 0x80, 0x00, 0xFF,0xFF, 0xFF,0xFF,0x00, 0xFF,0xFF,0x00 };
```

### 10.3 Android BLE haptic bytes as shipped (documented for completeness; do NOT port - section 1.5)

```c
/* Written to "first writable characteristic in 100f6cb5..100f6cbe", WRITE_NO_RESPONSE.
 * A/bt/BluetoothHidManager.kt:209-246 */
static const uint8_t kAndroidBle_StopPad0[8] = { 0x8F, 0x00, 0x00,0x00, 0x00,0x00, 0x00,0x00 };
static const uint8_t kAndroidBle_StopPad1[8] = { 0x8F, 0x01, 0x00,0x00, 0x00,0x00, 0x00,0x00 };
static const uint8_t kAndroidBle_FullPad0[8] = { 0x8F, 0x00, 0xAE,0x17, 0xBC,0x00, 0xFF,0xFF };
static const uint8_t kAndroidBle_FullPad1[8] = { 0x8F, 0x01, 0xAE,0x17, 0xBC,0x00, 0xFF,0xFF };
```

---

## 11. Suggested command sequence for the tweak (derived; each step cites its basis)

1. Discover service `100F6C32-...`; find `100F6C34` (feature), `100F6C7A` and/or `100F6C7C` (input
   `0x45` / `0x47`), and output characteristics `100F6CB5..` (`SDLI:737-788`).
2. `setNotifyValue:YES` on the input characteristic (`SDLI:919-920`). The first notification is also
   the pairing-accepted signal on iOS (`SDLI:794-805`).
3. After the first state report (Steamless' precaution, `S/SteamController.h:176-179`), write
   `kSCFeat_LizardOff_ImuOn` to `100F6C34` with response (`SDLT:130-155`, `SDLI:635`).
4. Repeat step 3 every 2000-3000 ms for as long as the connection is held (`SDLT:502`,
   `A/protocol/SteamCommands.kt:174`). Optionally also send `kSCFeat_ClearDigitalMappings` +
   `kSCFeat_LizardOff_WatchdogOff` once (`L:891-900`); whether watchdog-off removes the need for the
   keepalive on this firmware is **UNKNOWN**, so keep the keepalive regardless.
5. Rumble via `100F6CB5`, 9-byte body, every 40 ms while non-zero, one zero packet to stop.
6. On teardown: rumble stop, `kSCFeat_ImuOff`, then `kSCFeat_SetDefaultDigitalMappings`,
   `kSCFeat_LoadDefaultSettings` (`S/SteamController.cpp:300-321`, `L:885-889`). If skipped, the
   firmware reverts by itself after its watchdog timeout (`SDLT:702-705`).
7. Serialise writes (one outstanding write-with-response at a time is the safe reading of
   `A/bt/BluetoothHidManager.kt:120-128`; CoreBluetooth queues internally, SDL does not wait).

---

## 12. UNKNOWN list (consolidated)

1. Which UUID Android's `featureWriteChar` resolves to on real hardware (first writable in
   `100f6cb5..100f6cbe`); and hence whether section 1.5's decode is right.
2. Whether the 2026 controller actually exposes `100F6C34` and accepts `[cmd, len, ...]` there - the
   only evidence is SDL's code path (`SDLI:85,635,766-769` + `SDLT:130-155`); no reference contains a
   captured GATT table or a log of it working. The Android repo's attribute dump is runtime-only
   (`A/bt/BluetoothHidManager.kt:348-354`).
3. Accepted write lengths on `100F6C34` (SDL always sends 64; shorter untested).
4. Negotiated ATT MTU (Android asks for 100; iOS negotiates on its own). A 64-byte write needs
   MTU >= 67 or a long write. Reader's note, not from refs: check
   `maximumWriteValueLengthForType:` before assuming a single-PDU write.
5. Whether lizard-mode keyboard/mouse emulation is active over BLE at all (Android repo measured
   none on Android HOGP nodes; SDL still sends LIZARD_MODE off on every transport).
6. Firmware revert/watchdog timeout value (references use 2000 or 3000 ms refresh; "around 50 ms"
   safety timeout applies to rumble only, `SDLT:44`).
7. Whether IMU fields in report `0x45`/`0x47` are zero, frozen or live while `IMU_MODE == 0`.
8. Whether setting `0x47` (watchdog) := 0 is honoured on Ibex over BLE.
9. Effect of Android/Steamless writing trackpad mode `0` to settings `0x07`/`0x08` on this firmware
   (Valve enum says 0 = absolute mouse, 7 = none).
10. Haptic `side` byte encoding (0/1 left/right) - three references disagree (section 6.3).
11. BLE read-back of feature replies on `100F6C34` (serial, attributes, get-settings) - untested for
    this controller everywhere; reply-with-or-without-id is ambiguous even in SDL (`SDLI:683-694`).
12. Meaning of the 5-byte `01 02 00 00 00` / `00 02 00 00 00` notifications on `100f6c79`
    (report `0x44`).
13. Whether output characteristics accept write-without-response.
14. Which of the wider Valve command/setting enums the 2026 firmware implements (section 2.2 / 3.2).
15. Whether feature commands are rejected before the first input report over BLE (Steamless states
    this for the puck, `S/SteamController.h:176-179`).

## 13. INFERRED list (consolidated)

1. `featureWriteChar` is probably `100f6cb5` and the Android "pulse" is a misparsed rumble body (1.5).
2. `100F6C(35+N)` maps to HID report id `N` for input ids too (`6C78`->`0x43`, `6C79`->`0x44`,
   `6C7A`->`0x45`, `6C7C`->`0x47`), extrapolated from `SDLI:773-783` plus matching payload sizes.
3. No BLE segment header for Triton feature writes (1.4).
4. IMU mode must be re-asserted with the keepalive (section 5).
5. `LOAD_DEFAULT_SETTINGS` resets `IMU_MODE` and trackpad/lizard settings (4.3).
6. Android's second stop-haptics write at shutdown is usually dropped (section 7, step 9).
7. `AE 15 00` returns the board serial with the same reply shape as the unit serial (8.1).

## 14. Surprises / contradictions with the assignment's assumptions (consolidated)

- "Feature reports over BLE" in the Android repo do not exist in working form; the assignment's
  premise that this repo shows BLE command framing is false. The working BLE framing comes from SDL.
- The Android repo's BLE write characteristic range is the output-report (haptics) range per SDL,
  not a command channel.
- Android has no "disable lizard" over BLE, no keepalive over BLE, no "clear mappings" over BLE,
  no attribute/serial/firmware query on any transport, and no response read-back at all.
- `SETTING_IMU_MODE = 0x30` / `0x0018` verified; `setImuEnabled()` confirmed dead code (two
  definitions, zero callers), and its BLE variant is wrong on length and on framing.
- Trackpad setting names swapped and `TRACKPAD_NONE` value wrong (0 instead of 7) in
  Android/Steamless.
- Feature report id `0x02` is the dongle's feature report, not a firmware-revision fallback.
- Report `0x45` is fixed 45 bytes + id; IMU presence cannot be detected from length.
- Report id semantics: Android calls `0x45` "current firmware" and `0x42` "pre-update firmware"
  (`A/parser/SteamReportParser.kt:10-11`); SDL/hid-steam define `0x42` as the wired/full report
  (54 bytes with quaternion, `L:2552-2553`, `SDLS:609-629`), `0x45` as the BLE/no-quaternion report,
  and `0x47` as a newer variant with a trackpad timestamp (`SDLS:552-561,652-676`).
- Rumble refresh: Android 200 ms vs SDL/Steamless 40 ms against a ~50 ms hardware safety timeout.
- Android's USB SET_REPORT hard-codes `wIndex = 0` even though it may have claimed a different
  interface (puck interfaces 2..5 are the controller slots per `SDLT:457-461`); not relevant to BLE.
