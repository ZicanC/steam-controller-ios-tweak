# Spec 05 — Cross-check sources: Linux `hid-steam.c`, OpenSteamController, SteamlessController

Scope: three secondary sources used to cross-check the 2026 Steam Controller protocol.
All paths are relative to `refs/`. Citations are `file:line` against the checked-out copies.

Reading coverage (so the reader knows what "not found" means):

- `linux/hid-steam.c`: all 2784 lines read.
- OpenSteamController: `src/devices/steam_controller.rs`, `src/devices/mod.rs`, `src/main.rs`,
  `src/lib.rs`, `src/multi_threading.rs`, `src/virtual_controller/mod.rs`, `windows.rs`, README,
  Cargo.toml, udev rules read in full; `virtual_controller/linux.rs` read for lines 280-468 and
  grep-scanned otherwise; the two tray-UI files not read.
- SteamlessController: `src/steam/SteamController.{h,cpp}`, `src/hid/HidDevice.{h,cpp}`,
  `src/main.cpp`, `src/app/VirtualController.cpp`, README read in full;
  `src/app/ControllerManager.cpp` read for lines 55-400 and 1000-1800 and grep-scanned otherwise;
  probes, `TrackpadConfig.h`, `TrackpadInput.cpp`, `TriggerConfig.h`, `StickConfig.h` read in the
  cited regions; UI/tray/library/launcher files only grep-scanned for protocol keywords.

Legend used throughout:

- **UNKNOWN** = could not be determined from these three sources.
- **INFERRED** = my deduction, not stated verbatim in code.
- **[SDL]** = tie-breaker taken from `SDL/src/joystick/hidapi/SDL_hidapi_steam_triton.c` or
  `SDL/src/joystick/hidapi/steam/controller_structs.h`. SDL is outside this assignment; it is quoted
  only where the three assigned sources disagree, so the implementer can see which side a fourth
  (Valve-maintained) source takes.

## 0. Headline findings

1. **`hid-steam.c` fully supports the 2026 controller.** It is not only an original-SC/Deck driver.
   The kernel codename is **"Ibex"** (`linux/hid-steam.c:62`, `:316`, `:2751-2770`), including a
   dedicated **BLE** device entry (`:2756-2760`, quirk `STEAM_QUIRK_BLE`, `:63`).
2. **Codenames.** Linux: controller = **Ibex**, puck/dongle = **Proteus**, Steam Machine internal
   receiver = **Nereid** (`linux/hid-steam.c:2751-2770`). SteamlessController and SDL call the
   controller **Triton** (`SteamlessController/src/steam/SteamController.h:40` "TritonBatteryStatus_t",
   `:65` "Triton output report IDs"). Ibex and Triton are the same device (identical report IDs
   0x42/0x43/0x45/0x79 and identical byte layout). Marketing name: "Steam Controller (2026)"
   (`linux/hid-steam.c:1254`, `OpenSteamController/README.md:3`).
3. **None of the three sources talks raw GATT.** All three sit on an OS HID stack (Linux HID core,
   hidapi, Win32 HID). The only Bluetooth UUID in any of them is the standard HID-over-GATT service
   `{00001812-0000-1000-8000-00805f9b34fb}` used by SteamlessController purely to classify a Windows
   device path (`SteamlessController/src/steam/SteamController.cpp:86-92`). **No characteristic
   UUIDs, no custom Valve service UUID, no MTU, no pairing detail exist in these three sources →
   UNKNOWN here.** This matters for iOS: these sources prove the pad is a HOGP device on BLE, and
   say nothing about any non-HID GATT service.
4. The three sources **agree byte-for-byte on the input state report** (buttons, triggers, sticks,
   pads, IMU offsets). They **disagree** on: lizard-off recipe, trackpad-mode setting IDs, haptic
   side byte, haptic report lengths, IMU timestamp unit. See §5.

## 0.1 Conventions in this document

- **Offsets include the HID report-ID byte at offset 0** (`buf[0]` = report ID). This is how all
  three sources index (`linux/hid-steam.c:2330-2354` with `data[0]` = id; OpenSC
  `response[0]`; Steamless `buf[0]`).
  - INFERRED (general HOGP knowledge, not from these sources): on a raw GATT HID Report
    characteristic the report ID is NOT in the value; it lives in the Report Reference descriptor.
    If the transport delivers the payload without the ID, **subtract 1 from every offset below**.
- All multi-byte fields are **little-endian** (`linux/hid-steam.c:1893-1898` `get_unaligned_le16`;
  OpenSC `i16::from_le_bytes`, `steam_controller.rs:212`; Steamless `memcpy` on x86,
  `VirtualController.cpp:106-107`).
- VID **0x28DE** (`OpenSteamController/src/devices/steam_controller.rs:13`,
  `SteamlessController/src/steam/SteamController.h:12`). `hid-steam.c` uses the macro
  `USB_VENDOR_ID_VALVE`; its numeric value is in `hid-ids.h`, which is **not in refs → UNKNOWN from
  the Linux file alone**.

| PID | Meaning | Source |
|---|---|---|
| 0x1302 | 2026 controller, wired USB | OpenSC `steam_controller.rs:15`; Steamless `SteamController.h:13`; [SDL] `usb_ids.h:196` `USB_PRODUCT_VALVE_STEAM_TRITON` |
| 0x1303 | 2026 controller, Bluetooth LE | OpenSC `:16`; Steamless `SteamController.h:14` ("Bluetooth LE (HID over GATT)"); [SDL] `usb_ids.h:197` |
| 0x1304 | Puck / wireless dongle ("Steam Controller Puck", Linux "Proteus") | OpenSC `:17`; Steamless `SteamController.h:15`; [SDL] `usb_ids.h:198` |
| 0x1305 | Nereid receiver (Steam Machine internal) | Steamless `SteamController.h:16`; [SDL] `usb_ids.h:199`. **Not known to OpenSC** (`steam_controller.rs:14-18` lists only 3) |

Linux names (`USB_DEVICE_ID_STEAM_CONTROLLER_IBEX`, `_IBEX_BLE`, `_PROTEUS`, `_NEREID`,
`linux/hid-steam.c:2753-2768`) have **UNKNOWN numeric values in this file** (defined in `hid-ids.h`).

---

## 1. Source A — `linux/hid-steam.c` (kernel driver)

### 1.1 Generations and transports

| Device | Quirks | Bus | Line |
|---|---|---|---|
| Steam Controller (2015) wired | none | USB | `:2737-2740` |
| Steam Controller (2015) wireless dongle | `STEAM_QUIRK_WIRELESS` | USB | `:2741-2745` |
| Steam Deck | `STEAM_QUIRK_DECK` | USB | `:2746-2750` |
| **Steam Controller (2026) wired** | `STEAM_QUIRK_IBEX` | USB | `:2751-2755` |
| **Steam Controller (2026) BLE** | `STEAM_QUIRK_IBEX \| STEAM_QUIRK_BLE` | `HID_BLUETOOTH_DEVICE` | `:2756-2760` |
| **Steam Controller (2026) Puck** | `STEAM_QUIRK_IBEX \| STEAM_QUIRK_WIRELESS` | USB | `:2761-2765` |
| **Steam Machine internal receiver (Nereid)** | `STEAM_QUIRK_IBEX \| STEAM_QUIRK_WIRELESS` | USB | `:2766-2770` |

Quirk bits: `WIRELESS = BIT(0)`, `DECK = BIT(1)`, `IBEX = BIT(2)`, `BLE = BIT(3)` (`:60-63`).

Interface selection (`:1589-1631`):

- 2026 wired: "creates 1 unified interface" (`:1606`).
- 2026 puck: 7 interfaces; 0-1 internal comms (not HID), 2-5 four controller slots, 6 "basic pogo
  pin interface" (`:1607-1610`). The pogo interface must be ignored: one collection with usage page
  FF00, usage ID 2 → `hdev->collection[0].usage != 0xFF000002` (`:1615-1616`, `:1626`).
- **BLE: "There is only one BLE HID interface"** → always accepted (`:1619-1621`).

### 1.2 Feature-report command channel

Ibex report IDs (`:316-335`):

```c
/* Feature */
REPORT_ID_FEATURES_CONTROLLER = 1,
REPORT_ID_FEATURES_DONGLE     = 2,
/* Input */
REPORT_ID_INPUT          = 0x42,
REPORT_ID_BATTERY        = 0x43,
REPORT_ID_INPUT2         = 0x45,
REPORT_ID_WIRELESS_EVENT = 0x79,
/* Output */
REPORT_ID_HAPTIC_RUMBLE    = 0x80,
REPORT_ID_HAPTIC_PULSE     = 0x81,
REPORT_ID_HAPTIC_COMMAND   = 0x82,
REPORT_ID_HAPTIC_LFO_TONE  = 0x83,
REPORT_ID_HAPTIC_LOG_SWEEP = 0x84,
REPORT_ID_HAPTIC_SCRIPT    = 0x85,
```

Wire format of a command (Ibex), from `steam_send_report_id` (`:517-573`):

```
byte 0      = report ID (0x01 controller, 0x02 dongle)        :541, :580-583
byte 1      = command ID (enum at :91-144)
byte 2      = payload length in bytes
byte 3..    = payload
remaining   = zero padding up to the feature report length
```

- Sent as HID `SET_REPORT`, type Feature (`:556-558`).
- Length sent = `max(size + 1, len)` where `len = hid_report_len(r)`; **must be ≥ 64 or the driver
  refuses** (`:532-534`). For non-Ibex devices `len += 1` ("hid_report_len() is not counting the
  report ID", `:463-470`, `:546-547`); for Ibex no `+1` is applied — INFERRED: because Ibex uses a
  numbered report (ID 1) whose length already counts the ID. INFERRED: total = **64 bytes including the ID byte**
  (OpenSC `steam_controller.rs:98` and Steamless `SteamController.cpp:13-21` both build exactly 64;
  [SDL] `controller_structs.h:26` `HID_FEATURE_REPORT_BYTES 64`, buffer `{ 1 }` at
  `SDL_hidapi_steam_triton.c:135`).
- Retry: on `-EPIPE` retry up to **50 times with `msleep(20)`** (`:522`, `:555-562`). Comment: this
  is for the (2015) wireless controller.
- Reply (GET_REPORT Feature, `:433-515`): returned buffer has the report ID stripped (`:486-491`);
  then `data[0]` = command echo, `data[1]` = payload length, payload follows; must satisfy
  `ret >= data[1] + 2` (`:505-513`). `steam_exchange_report_id` retries up to 5 extra times on
  `-EPROTO` or a non-matching echo (`:618-652`).
- Single-byte commands (`steam_send_report_byte`, `:588-591`) send just the command; the length byte
  is 0 from the zeroed buffer.

Settings write (`steam_write_settings`, `:593-616`):

```
0x87, len, (reg, valLo, valHi) * N        len = 3*N      ":596 Send: 0x87 len (reg valLo valHi)*"
```

Several settings can be packed in one report. Values are 16-bit LE.

#### Command IDs (`:91-144`) — byte 1 of the feature report

| Hex | Name | Hex | Name |
|---|---|---|---|
| 0x80 | ID_SET_DIGITAL_MAPPINGS | 0xAD | ID_ENABLE_PAIRING |
| 0x81 | ID_CLEAR_DIGITAL_MAPPINGS | 0xAE | ID_GET_STRING_ATTRIBUTE |
| 0x82 | ID_GET_DIGITAL_MAPPINGS | 0xAF | ID_RADIO_ERASE_RECORDS |
| 0x83 | ID_GET_ATTRIBUTES_VALUES | 0xB0 | ID_RADIO_WRITE_RECORD |
| 0x84 | ID_GET_ATTRIBUTE_LABEL | 0xB1 | ID_SET_DONGLE_SETTING |
| 0x85 | ID_SET_DEFAULT_DIGITAL_MAPPINGS | 0xB2 | ID_DONGLE_DISCONNECT_DEVICE |
| 0x86 | ID_FACTORY_RESET | 0xB3 | ID_DONGLE_COMMIT_DEVICE |
| 0x87 | ID_SET_SETTINGS_VALUES | 0xB4 | ID_DONGLE_GET_WIRELESS_STATE |
| 0x88 | ID_CLEAR_SETTINGS_VALUES | 0xB5 | ID_CALIBRATE_GYRO |
| 0x89 | ID_GET_SETTINGS_VALUES | 0xB6 | ID_PLAY_AUDIO |
| 0x8A | ID_GET_SETTING_LABEL | 0xB7 | ID_AUDIO_UPDATE_START |
| 0x8B | ID_GET_SETTINGS_MAXS | 0xB8 | ID_AUDIO_UPDATE_DATA |
| 0x8C | ID_GET_SETTINGS_DEFAULTS | 0xB9 | ID_AUDIO_UPDATE_COMPLETE |
| 0x8D | ID_SET_CONTROLLER_MODE | 0xBA | ID_GET_CHIPID |
| 0x8E | ID_LOAD_DEFAULT_SETTINGS | 0xBF | ID_CALIBRATE_JOYSTICK |
| 0x8F | ID_TRIGGER_HAPTIC_PULSE | 0xC0 | ID_CALIBRATE_ANALOG_TRIGGERS |
| 0x9F | ID_TURN_OFF_CONTROLLER | 0xC1 | ID_SET_AUDIO_MAPPING |
| 0xA1 | ID_GET_DEVICE_INFO | 0xC2 | ID_CHECK_GYRO_FW_LOAD |
| 0xA7 | ID_CALIBRATE_TRACKPADS | 0xC3 | ID_CALIBRATE_ANALOG |
| 0xA8 | ID_RESERVED_0 | 0xC4 | ID_DONGLE_GET_CONNECTED_SLOTS |
| 0xA9 | ID_SET_SERIAL_NUMBER | 0xCE | ID_RESET_IMU |
| 0xAA | ID_GET_TRACKPAD_CALIBRATION | 0xEA | ID_TRIGGER_HAPTIC_CMD |
| 0xAB | ID_GET_TRACKPAD_FACTORY_CALIBRATION | 0xEB | ID_TRIGGER_RUMBLE_CMD |
| 0xAC | ID_GET_TRACKPAD_RAW_DATA | | |

**Trap:** feature *command* IDs 0x80/0x81/0x82 (mappings) share numeric values with *output report*
IDs 0x80/0x81/0x82 (rumble/pulse/haptic command). They are different channels.

The driver only ever *sends* to Ibex: 0x81, 0x85, 0x87, 0x8E, 0x83, 0xAE, and (dongle, report ID 2)
0xB4. 0x9F is defined but never sent.

#### Setting IDs (`:147-247`) — sequential enum starting at 0. Indices computed by counting.

| Dec | Hex | Name | Dec | Hex | Name |
|---|---|---|---|---|---|
| 0 | 0x00 | SETTING_MOUSE_SENSITIVITY | 41 | 0x29 | SETTING_HAPTIC_INTENSITY_MOUSE_MODE |
| 1 | 0x01 | SETTING_MOUSE_ACCELERATION | 42 | 0x2A | SETTING_LEFT_DPAD_REQUIRES_CLICK |
| 2 | 0x02 | SETTING_TRACKBALL_ROTATION_ANGLE | 43 | 0x2B | SETTING_RIGHT_DPAD_REQUIRES_CLICK |
| 3 | 0x03 | SETTING_HAPTIC_INTENSITY_UNUSED | 44 | 0x2C | SETTING_LED_BASELINE_BRIGHTNESS |
| 4 | 0x04 | SETTING_LEFT_GAMEPAD_STICK_ENABLED | 45 | 0x2D | SETTING_LED_USER_BRIGHTNESS |
| 5 | 0x05 | SETTING_RIGHT_GAMEPAD_STICK_ENABLED | 46 | 0x2E | SETTING_ENABLE_RAW_JOYSTICK |
| 6 | 0x06 | SETTING_USB_DEBUG_MODE | 47 | 0x2F | SETTING_ENABLE_FAST_SCAN |
| **7** | **0x07** | **SETTING_LEFT_TRACKPAD_MODE** | **48** | **0x30** | **SETTING_IMU_MODE** |
| **8** | **0x08** | **SETTING_RIGHT_TRACKPAD_MODE** | 49 | 0x31 | SETTING_WIRELESS_PACKET_VERSION |
| **9** | **0x09** | **SETTING_LIZARD_MODE** | 50 | 0x32 | SETTING_SLEEP_INACTIVITY_TIMEOUT |
| 10 | 0x0A | SETTING_DPAD_DEADZONE | 51 | 0x33 | SETTING_TRACKPAD_NOISE_THRESHOLD |
| 11 | 0x0B | SETTING_MINIMUM_MOMENTUM_VEL | 52 | 0x34 | SETTING_LEFT_TRACKPAD_CLICK_PRESSURE |
| 12 | 0x0C | SETTING_MOMENTUM_DECAY_AMMOUNT | 53 | 0x35 | SETTING_RIGHT_TRACKPAD_CLICK_PRESSURE |
| 13 | 0x0D | SETTING_TRACKPAD_RELATIVE_MODE_TICKS_PER_PIXEL | 54 | 0x36 | SETTING_LEFT_BUMPER_CLICK_PRESSURE |
| 14 | 0x0E | SETTING_HAPTIC_INCREMENT | 55 | 0x37 | SETTING_RIGHT_BUMPER_CLICK_PRESSURE |
| 15 | 0x0F | SETTING_DPAD_ANGLE_SIN | 56 | 0x38 | SETTING_LEFT_GRIP_CLICK_PRESSURE |
| 16 | 0x10 | SETTING_DPAD_ANGLE_COS | 57 | 0x39 | SETTING_RIGHT_GRIP_CLICK_PRESSURE |
| 17 | 0x11 | SETTING_MOMENTUM_VERTICAL_DIVISOR | 58 | 0x3A | SETTING_LEFT_GRIP2_CLICK_PRESSURE |
| 18 | 0x12 | SETTING_MOMENTUM_MAXIMUM_VELOCITY | 59 | 0x3B | SETTING_RIGHT_GRIP2_CLICK_PRESSURE |
| 19 | 0x13 | SETTING_TRACKPAD_Z_ON | 60 | 0x3C | SETTING_PRESSURE_MODE |
| 20 | 0x14 | SETTING_TRACKPAD_Z_OFF | 61 | 0x3D | SETTING_CONTROLLER_TEST_MODE |
| 21 | 0x15 | SETTING_SENSITIVY_SCALE_AMMOUNT | 62 | 0x3E | SETTING_TRIGGER_MODE |
| 22 | 0x16 | SETTING_LEFT_TRACKPAD_SECONDARY_MODE | 63 | 0x3F | SETTING_TRACKPAD_Z_THRESHOLD |
| 23 | 0x17 | SETTING_RIGHT_TRACKPAD_SECONDARY_MODE | 64 | 0x40 | SETTING_FRAME_RATE |
| 24 | 0x18 | SETTING_SMOOTH_ABSOLUTE_MOUSE | 65 | 0x41 | SETTING_TRACKPAD_FILT_CTRL |
| 25 | 0x19 | SETTING_STEAMBUTTON_POWEROFF_TIME | 66 | 0x42 | SETTING_TRACKPAD_CLIP |
| 26 | 0x1A | SETTING_UNUSED_1 | 67 | 0x43 | SETTING_DEBUG_OUTPUT_SELECT |
| 27 | 0x1B | SETTING_TRACKPAD_OUTER_RADIUS | 68 | 0x44 | SETTING_TRIGGER_THRESHOLD_PERCENT |
| 28 | 0x1C | SETTING_TRACKPAD_Z_ON_LEFT | 69 | 0x45 | SETTING_TRACKPAD_FREQUENCY_HOPPING |
| 29 | 0x1D | SETTING_TRACKPAD_Z_OFF_LEFT | 70 | 0x46 | SETTING_HAPTICS_ENABLED |
| 30 | 0x1E | SETTING_TRACKPAD_OUTER_SPIN_VEL | **71** | **0x47** | **SETTING_STEAM_WATCHDOG_ENABLE** |
| 31 | 0x1F | SETTING_TRACKPAD_OUTER_SPIN_RADIUS | 72 | 0x48 | SETTING_TIMP_TOUCH_THRESHOLD_ON |
| 32 | 0x20 | SETTING_TRACKPAD_OUTER_SPIN_HORIZONTAL_ONLY | 73 | 0x49 | SETTING_TIMP_TOUCH_THRESHOLD_OFF |
| 33 | 0x21 | SETTING_TRACKPAD_RELATIVE_MODE_DEADZONE | 74 | 0x4A | SETTING_FREQ_HOPPING |
| 34 | 0x22 | SETTING_TRACKPAD_RELATIVE_MODE_MAX_VEL | 75 | 0x4B | SETTING_TEST_CONTROL |
| 35 | 0x23 | SETTING_TRACKPAD_RELATIVE_MODE_INVERT_Y | 76 | 0x4C | SETTING_HAPTIC_MASTER_GAIN_DB |
| 36 | 0x24 | SETTING_TRACKPAD_DOUBLE_TAP_BEEP_ENABLED | 77 | 0x4D | SETTING_THUMB_TOUCH_THRESH |
| 37 | 0x25 | SETTING_TRACKPAD_DOUBLE_TAP_BEEP_PERIOD | 78 | 0x4E | SETTING_DEVICE_POWER_STATUS |
| 38 | 0x26 | SETTING_TRACKPAD_DOUBLE_TAP_BEEP_COUNT | 79 | 0x4F | SETTING_HAPTIC_INTENSITY |
| 39 | 0x27 | SETTING_TRACKPAD_OUTER_RADIUS_RELEASE_ON_TRANSITION | 80 | 0x50 | SETTING_STABILIZER_ENABLED |
| 40 | 0x28 | SETTING_RADIAL_MODE_ANGLE | 81 | 0x51 | SETTING_TIMP_MODE_MTE |

IMU_MODE bitmask values (`:294-301`): `OFF=0`, `STEERING=BIT(0)=0x01`, `TILT=BIT(1)=0x02`,
`SEND_ORIENTATION=BIT(2)=0x04`, `SEND_RAW_ACCEL=BIT(3)=0x08`, `SEND_RAW_GYRO=BIT(4)=0x10`.

Trackpad mode values (`:304-314`): `ABSOLUTE_MOUSE=0`, `RELATIVE_MOUSE=1`,
`DPAD_FOUR_WAY_DISCRETE=2`, `DPAD_FOUR_WAY_OVERLAP=3`, `DPAD_EIGHT_WAY=4`, `RADIAL_MODE=5`,
`ABSOLUTE_DPAD=6`, **`TRACKPAD_NONE=7`**, `GESTURE_KEYBOARD=8`.

Read-only attributes (`:263-285`): 0 UNIQUE_ID, 1 PRODUCT_ID, 2 PRODUCT_REVISON (= CAPABILITIES),
3 FIRMWARE_VERSION, 4 FIRMWARE_BUILD_TIME, 5 RADIO_FIRMWARE_BUILD_TIME, 6 RADIO_DEVICE_ID0,
7 RADIO_DEVICE_ID1, 8 DONGLE_FIRMWARE_BUILD_TIME, 9 HW_ID, 10 BOOTLOADER_BUILD_TIME,
**11 CONNECTION_INTERVAL_IN_US**, 12 SECONDARY_FIRMWARE_BUILD_TIME, 13 SECONDARY_BOOTLOADER_BUILD_TIME,
14 SECONDARY_HW_ID, 15 STREAMING, 16 TRACKPAD_ID, 17 SECONDARY_TRACKPAD_ID.
Attribute record on the wire: `u8 tag; __le32 value;` packed, 5 bytes (`:351-354`).
String attributes (`:288-291`): 0 BOARD_SERIAL, 1 UNIT_SERIAL.

### 1.3 Connect sequence the kernel performs for Ibex (`steam_register`, `:1372-1426`)

In order, all on feature report ID 1:

1. Serial: send `AE 16 01` — `{ID_GET_STRING_ATTRIBUTE, sizeof(steam->serial_no), ATTRIB_STR_UNIT_SERIAL}`
   (`:674`), where `serial_no` is `char[STEAM_SERIAL_LEN + 1]` = 0x16 bytes (`:399`, `:414`). **The
   comment above it says "Send: 0xae 0x15 0x01" (`:669-672`); code and comment differ by one — the
   code value 0x16 is what goes on the wire.** Reply `AE <len> 01 <serial ASCII>`; rejected if
   `reply[1] > 0x16` or `reply[2] != 1` (`:680`). Failure is tolerated ("XXXXXXXXXX", `:1392-1394`).
2. Attributes: send `83 00`, reply `83 <len> (tag u8, value le32)*`; only tag 11
   (CONNECTION_INTERVAL_IN_US) is consumed (`:689-718`). Failure tolerated (`:1396-1400`).
3. `steam_set_lizard_mode(steam, lizard_mode)` with module param default `true` → **lizard ON**:
   `85` then `8E` (`:1406`, `:885-889`).
4. Battery power-supply registered for Ibex (`:1410-1411`).

For puck/Nereid (`STEAM_QUIRK_WIRELESS`) the probe first asks connection state: cmd `B4` on
**feature report ID 2** (`:720-743`, `:727-728`), reply `B4 <len≥1> <state>`; connected iff state ==
`WIRELESS_EVENT_CONNECT` (2) (`:1800-1811`). Not done for BLE or wired.

### 1.4 Lizard mode (`steam_set_lizard_mode`, `:880-907`)

```c
if (enable) {
        /* enable esc, enter, cursors */
        steam_send_report_byte(steam, ID_SET_DEFAULT_DIGITAL_MAPPINGS);   // 0x85
        /* reset settings */
        steam_send_report_byte(steam, ID_LOAD_DEFAULT_SETTINGS);          // 0x8E
} else {
        /* disable esc, enter, cursor */
        steam_send_report_byte(steam, ID_CLEAR_DIGITAL_MAPPINGS);         // 0x81
        if (steam->quirks & (STEAM_QUIRK_DECK | STEAM_QUIRK_IBEX))
                steam_write_settings(steam,
                        /* disable lizard mode */
                        SETTING_LIZARD_MODE, 0,
                        /* disable watchdog that tests if Steam is active */
                        SETTING_STEAM_WATCHDOG_ENABLE, 0,
                        0);
        else
                steam_write_settings(steam,
                        SETTING_LEFT_TRACKPAD_MODE, TRACKPAD_NONE, /* disable mouse */
                        SETTING_RIGHT_TRACKPAD_MODE, TRACKPAD_NONE, /* disable mouse */
                        0);
}
```

Exact bytes for the 2026 controller, each zero-padded to the feature report length:

| Purpose | Bytes (ID first) |
|---|---|
| Lizard OFF step 1 | `01 81 00` |
| Lizard OFF step 2 | `01 87 06 09 00 00 47 00 00` |
| Lizard ON step 1 | `01 85 00` |
| Lizard ON step 2 | `01 8E 00` |

- Order is mandatory as written: `0x81` first, then the settings write.
- **No keepalive anywhere in this file** (no "heartbeat"/"keepalive" strings). The kernel instead
  turns the firmware watchdog off (`SETTING_STEAM_WATCHDOG_ENABLE = 0`). Whether that setting
  survives a reconnect/power cycle is UNKNOWN.
- The 2015 path (trackpad modes = 7) is **not** used for Ibex.
- Kernel policy, not protocol: for Deck and Ibex the driver does *not* disable lizard on open
  (`:915-920`). It toggles "gamepad mode" when the **Menu/Start bit (byte 2 bit 6) is held for
  450 ms** (`45 * HZ / 100`, `:2447-2455`), and drops all input and IMU events while in lizard mode
  (`:2457-2458`, `:2489-2490`). After a toggle it plays pulses: right pad `(on=0x190, off=0,
  count=1)`; left pad `(0x14D, 0x14D, 0x2D)` when entering gamepad mode or `(0x1F4, 0x1F4, 0x1E)`
  when leaving (`:1580-1586`).

### 1.5 Input reports — 2026 controller (`steam_raw_event`, `:2546-2620`)

Only `HID_INPUT_REPORT` type is parsed (`:2548`). Size checks are **exact and include the ID byte**:

| Report ID | Name | Required `size` | Line |
|---|---|---|---|
| 0x42 | REPORT_ID_INPUT | **54** | `:2552-2553` |
| 0x45 | REPORT_ID_INPUT2 | **46** | `:2571-2572` |
| 0x43 | REPORT_ID_BATTERY | **15** | `:2590-2591` |
| 0x79 | REPORT_ID_WIRELESS_EVENT | **2** | `:2605-2606` |

Any other size is silently dropped. Both state IDs are parsed by the same functions; the driver
does not tie either ID to a transport.

State report layout, verbatim from the kernel comment (`:2324-2354`); "payload is 53 in
REPORT_ID_INPUT and 45 in REPORT_ID_INPUT2"; `*` = only in 0x42:

| Offset | Type | Meaning | evdev mapping |
|---|---|---|---|
| 0 | u8 | report ID (0x42 / 0x45) | |
| 1 | u8 | sequence number | |
| 2-5 | u32 | buttons | see below |
| 6-7 | s16 | left trigger (uncalibrated) | ABS_HAT2Y, range 0..32767 (`:1168`) |
| 8-9 | s16 | right trigger (uncalibrated) | ABS_HAT2X, range 0..32767 (`:1169`) |
| 10-11 | s16 | left joystick X | ABS_X = +raw |
| 12-13 | s16 | left joystick Y | ABS_Y = **−raw** |
| 14-15 | s16 | right joystick X | ABS_RX = +raw |
| 16-17 | s16 | right joystick Y | ABS_RY = **−raw** |
| 18-19 | s16 | left pad X | ABS_HAT0X = +raw (only if touched, else 0) |
| 20-21 | s16 | left pad Y | ABS_HAT0Y = +raw (not negated) |
| 22-23 | u16 | left pad pressure | unmapped |
| 24-25 | s16 | right pad X | ABS_HAT1X = +raw (only if touched, else 0) |
| 26-27 | s16 | right pad Y | ABS_HAT1Y = +raw (not negated) |
| 28-29 | u16 | right pad pressure | unmapped |
| 30-33 | u32 | IMU timestamp | MSC_TIMESTAMP, passed through unscaled (`:2492-2493`) |
| 34-35 | s16 | accelerometer X | IMU ABS_X = +raw |
| 36-37 | s16 | accelerometer Y | IMU ABS_Z = **−raw** |
| 38-39 | s16 | accelerometer Z | IMU ABS_Y = +raw |
| 40-41 | s16 | gyro X | IMU ABS_RX = +raw |
| 42-43 | s16 | gyro Y | IMU ABS_RZ = **−raw** |
| 44-45 | s16 | gyro Z | IMU ABS_RY = +raw |
| 46-47 | s16 | * quaternion W | unmapped |
| 48-49 | s16 | * quaternion X | unmapped |
| 50-51 | s16 | * quaternion Y | unmapped |
| 52-53 | s16 | * quaternion Z | unmapped |

Axis sign tables in code: `steam_ibex_axis_mappings` (`:2421-2429`), `steam_ibex_imu_mappings`
(`:2431-2439`). `steam_le16` clamps −32768 to −32767 so negation is safe (`:1893-1898`).

Pad-touched gates (`:2460-2461`): `lpad_touched = data[5] & BIT(1)`, `rpad_touched = data[4] & BIT(5)`.

Buttons, verbatim (`:2356-2391`) with the code table (`:2393-2419`):

| byte.bit | u32 LE mask | Kernel description | evdev |
|---|---|---|---|
| 2.0 | 0x00000001 | button A | BTN_A |
| 2.1 | 0x00000002 | button B | BTN_B |
| 2.2 | 0x00000004 | button X | BTN_X |
| 2.3 | 0x00000008 | button Y | BTN_Y |
| 2.4 | 0x00000010 | quick access button | BTN_BASE |
| 2.5 | 0x00000020 | right joystick clicked | BTN_THUMBR |
| 2.6 | 0x00000040 | menu | BTN_START |
| 2.7 | 0x00000080 | right top grip button | BTN_GRIPR |
| 3.0 | 0x00000100 | right bottom grip button | BTN_GRIPR2 |
| 3.1 | 0x00000200 | right shoulder | BTN_TR |
| 3.2 | 0x00000400 | left-pad down (= D-pad down) | BTN_DPAD_DOWN |
| 3.3 | 0x00000800 | left-pad right (= D-pad right) | BTN_DPAD_RIGHT |
| 3.4 | 0x00001000 | left-pad left (= D-pad left) | BTN_DPAD_LEFT |
| 3.5 | 0x00002000 | left-pad up (= D-pad up) | BTN_DPAD_UP |
| 3.6 | 0x00004000 | view | BTN_SELECT |
| 3.7 | 0x00008000 | left joystick clicked | BTN_THUMBL |
| 4.0 | 0x00010000 | steam logo | BTN_MODE |
| 4.1 | 0x00020000 | left top grip button | BTN_GRIPL |
| 4.2 | 0x00040000 | left bottom grip button | BTN_GRIPL2 |
| 4.3 | 0x00080000 | left shoulder | BTN_TL |
| 4.4 | 0x00100000 | right joystick touched | — |
| 4.5 | 0x00200000 | right pad touched | — |
| 4.6 | 0x00400000 | right pad pressed | BTN_THUMB2 |
| 4.7 | 0x00800000 | right trigger fully pressed | BTN_TR2 |
| 5.0 | 0x01000000 | left joystick touched | — |
| 5.1 | 0x02000000 | left pad touched | — |
| 5.2 | 0x04000000 | left pad pressed | BTN_THUMB |
| 5.3 | 0x08000000 | left trigger fully pressed | BTN_TL2 |
| 5.4 | 0x10000000 | right grip touch | — |
| 5.5 | 0x20000000 | left grip touch | — |
| 5.6 | 0x40000000 | unmapped | — |
| 5.7 | 0x80000000 | unmapped | — |

(The kernel comment text "left-pad up/down…" at `:2369-2372` is copied from the 2015 table; on the
2026 pad these four bits are the physical D-pad — Steamless `SteamController.h:97-100`, OpenSC
`steam_controller.rs:58-61`.)

Battery report 0x43 (`:356-365`, parsed from `&data[1]`, `:2596-2597`, `:2499-2528`):

| Offset | Type | Field | Unit (from `:1016-1024`) |
|---|---|---|---|
| 0 | u8 | report ID 0x43 | |
| 1 | u8 | charge_state | 1 DISCHARGING, 2 CHARGING, 4 CHARGING_DONE (`:338-342`); else UNKNOWN |
| 2 | u8 | battery_level | percent |
| 3-4 | le16 | battery_voltage | mV |
| 5-6 | le16 | system_voltage | unused by driver; INFERRED mV |
| 7-8 | le16 | input_voltage | unused by driver; INFERRED mV |
| 9-10 | le16 | battery_current | mA |
| 11-12 | le16 | input_current | unused by driver; INFERRED mA |
| 13-14 | le16 | temperature | "thousandths °C" (driver divides by 100 for tenths °C) |

Wireless event 0x79 (`:345-349`, `:2605-2616`): `data[1]` = 1 DISCONNECT, 2 CONNECT, 3 PAIR
(3 defined but ignored).

### 1.6 IMU: enabling, scale, orientation

- Enable (`steam_sensor_open`, `:948-963`):
  `steam_write_settings(steam, SETTING_IMU_MODE, SEND_RAW_ACCEL | SEND_RAW_GYRO, 0)` →
  **`01 87 03 30 18 00`**. Disable (`:965-976`): **`01 87 03 30 00 00`**.
- When it is needed (`:1249-1271`), verbatim comment:
  ```
  - Steam Controller (2015): Always
  - Steam Deck: Never
  - Steam Controller (2026): Only when wireless/BLE
  ```
  i.e. **on BLE (and puck) the IMU must be explicitly enabled; on wired 2026 USB it is not
  toggled**. INFERRED: wired streams IMU fields without the command.
- Scale constants (`:75-83`), shared by all generations:
  ```c
  /* Accelerometer has 16 bit resolution and a range of +/- 2g */
  #define STEAM_ACCEL_RES_PER_G 16384
  #define STEAM_ACCEL_RANGE 32768
  /* Gyroscope has 16 bit resolution and a range of +/- 2000 dps */
  #define STEAM_GYRO_RES_PER_DPS 16
  #define STEAM_GYRO_RANGE 32768
  ```
  → accel: **16384 LSB per g** (±2 g full scale). gyro: **±2000 °/s over ±32768**; the kernel's
  integer "16 LSB/dps" is a rounding of 32768/2000 = 16.384 (INFERRED). [SDL] confirms the exact
  forms `raw / 32768 * 2000 °/s` and `raw / 32768 * 2 g`
  (`SDL_hidapi_steam_triton.c:294-301`).
- Timestamp: u32 LE at 30-33 is passed straight to `MSC_TIMESTAMP` (`:2492-2493`). INFERRED:
  microseconds (evdev `MSC_TIMESTAMP` convention; [SDL] names the delta `delta_us`,
  `SDL_hidapi_steam_triton.c:290-292`). For non-Ibex devices the driver synthesises time from
  `sensor_update_rate_us` (default 9000 µs non-Deck, 4000 µs Deck, `:1776-1780`); unused for Ibex.
- Orientation remap to the evdev motion frame (`:2431-2439`), identical for accel and gyro:
  `out.X = +raw.X`, `out.Y = +raw.Z`, `out.Z = −raw.Y`.

### 1.7 Haptics (output reports, not feature reports, for Ibex)

Structs (`:367-391`):

```c
struct steam_ibex_haptic_rumble {
        u8 type;
        __le16 intensity;
        struct { __le16 speed; u8 gain; } __packed left, right;
} __packed;                                  /* static_assert == 9 */

struct steam_ibex_haptic_pulse {
        u8 side;
        __le16 on_us;
        __le16 off_us;
        __le16 repeat_count;
} __packed;                                  /* static_assert == 7 */

struct steam_ibex_output_report { u8 id; union { rumble; pulse; }; } __packed;
```

Rumble (`:793-815`) — `hid_hw_output_report(..., 10)`:

| Offset | Field | Value the kernel sends |
|---|---|---|
| 0 | id | 0x80 |
| 1 | type | 0 (zeroed alloc) |
| 2-3 | intensity le16 | 0 |
| 4-5 | left.speed le16 | `strong_magnitude` (0..65535) (`:865`) |
| 6 | left.gain | **2** (`:839-840`) |
| 7-8 | right.speed le16 | `weak_magnitude` (`:866`) |
| 9 | right.gain | **0** |

Throttled to 20 Hz and re-sent every `HZ/20` = **50 ms while either speed is non-zero**
(`:844-857`, comment `:868-871` "Steam throttles it to 20 Hz"). A zero report is sent when both
reach 0 (the coalesce callback fires once more with zeros and does not reschedule).

Pulse (`:751-775`) — `hid_hw_output_report(..., 8)`; **no gain byte on Ibex**:

| Offset | Field |
|---|---|
| 0 | id 0x81 |
| 1 | side |
| 2-3 | on_us le16 (duration, µs) |
| 4-5 | off_us le16 (interval, µs) |
| 6-7 | repeat_count le16 |

Side byte (`:394-396`, `:756-758`): constants `STEAM_PAD_LEFT 0`, `STEAM_PAD_RIGHT 1`,
`STEAM_PAD_BOTH 2`, then

```c
/* Left and right are swapped on this report for legacy reasons */
if (pad < STEAM_PAD_BOTH)
        pad ^= 1;
```

so the kernel puts **1 on the wire for LEFT and 0 for RIGHT** on report 0x81, also for Ibex. This
contradicts SteamlessController's hardware measurement on report 0x82 (§3.7, §5).

0x82 COMMAND, 0x83 LFO_TONE, 0x84 LOG_SWEEP, 0x85 SCRIPT are named only (`:331-334`); no layout.

### 1.8 BLE-specific handling in the kernel

Only two behaviours depend on `STEAM_QUIRK_BLE`: interface acceptance (`:1619-1621`) and the
sensor open/close enable (`:1258-1260`). Report IDs, layouts, feature report ID 1, output report
IDs and sizes are **the same as USB**. There is no MTU, fragmentation or GATT code (HOGP is handled
below this driver).

### 1.9 Legacy formats in the same file (not the target; for disambiguation only)

Legacy framing (2015 SC, Deck), `:2622-2640`: every message is 64 bytes; `data[0..1] = 01 00`,
`data[2]` = type, `data[3]` = payload length, payload from `data[4]`. Types (`:250-260`): 1 STATE,
2 DEBUG, 3 WIRELESS, 4 STATUS, 5 DEBUG2, 6 SECONDARY_STATE, **7 BLE_STATE (defined, never parsed)**,
9 DECK_STATE. Feature reports use report ID 0.

2015 controller state (type 0x01, payload 60), `:1932-1996`:

| Offset | Type | Meaning |
|---|---|---|
| 4-7 | u32 | sequence number |
| 8-10 | 24 bit | buttons |
| 11 / 12 | u8 | left / right trigger |
| 16-17 / 18-19 | s16 | X / Y (stick or left pad, selected by bits 10.3 and 10.7) |
| 20-21 / 22-23 | s16 | right pad X / Y |
| 24-25 / 26-27 | s16 | left / right trigger (not sent wirelessly) |
| 28-33 | 3×s16 | accelerometer X, Y, Z |
| 34-39 | 3×s16 | gyro X, Y, Z |
| 40-47 | 4×s16 | quaternion W, X, Y, Z |
| 50-53 | 2×s16 | triggers uncalibrated |
| 54-57 | 2×s16 | joystick X, Y uncalibrated |
| 58-61 | 2×s16 | left pad X, Y |
| 62-63 | u16 | battery voltage |

2015 buttons: 8.0 RT full, 8.1 LT full, 8.2 RB, 8.3 LB, 8.4 Y, 8.5 B, 8.6 X, 8.7 A, 9.0-9.3 pad
up/right/left/down, 9.4 view, 9.5 steam, 9.6 menu, 9.7 left grip, 10.0 right grip, 10.1 lpad click,
10.2 rpad click, 10.3 lpad touched, 10.4 rpad touched, 10.6 stick click, 10.7 lpad_and_joy.
IMU mapping (`:2028-2036`): X=+28, Z=−30, Y=+32, RX=+34, **RZ=+36**, RY=+38 (gyro Y sign differs
from Deck/Ibex).

Deck state (type 0x09, payload 56), `:2091-2188`: seq 4-7; buttons u64 8-15; lpad 16-19; rpad 20-23;
accel 24-29; gyro 30-35; quaternion 36-43; triggers u16 44-47; left stick 48-51; right stick 52-55;
pad pressure 56-59. IMU mapping (`:2228-2236`): X=+24, Z=−26, Y=+28, RX=+30, RZ=−32, RY=+34.

Legacy haptics are **feature** commands: pulse `8F 08 pad durLo durHi intLo intHi cntLo cntHi gain`
(`:777-787`); rumble `EB 09 00 intensLo intensHi leftLo leftHi rightLo rightHi leftGain rightGain`
(`:817-828`). Legacy battery (type 0x04): voltage mV at 12-13, percent at 14 (`:2297-2322`).

---

## 2. Source B — OpenSteamController (Rust, v1.3.0, `Cargo.toml:3`)

### 2.1 Generation and transport

- **2026 controller only** ("Steam Controller (2026)", `README.md:3`). VID 0x28DE, PIDs
  0x1302 cable / 0x1303 Bluetooth / 0x1304 puck (`src/devices/steam_controller.rs:13-18`;
  udev rules `99-open-steam-controller.rules:1-7`).
- Transport: **`hidapi` 2.6.6 only** (`Cargo.toml:13`). No BLE/GATT code, no USB code. "Bluetooth"
  support means the OS exposes the pad as a HID device with PID 0x1303.
- Enumeration quirk (`src/devices/mod.rs:120-128`): on Linux/macOS it takes every 3rd matching
  hidapi entry — "every 3rd device is a new controller; 0-2 is first; 3-5 is second". INFERRED:
  hidapi lists three entries (top-level collections) per controller and the first one works for
  both input and feature reports. On Windows it instead probes each entry with a 500 ms read and
  keeps those that return data (`mod.rs:158-190`).
- Read buffer 256 bytes (`mod.rs:39`); passive read timeout 2 s (`mod.rs:14`, `:649-662`).

### 2.2 Input parsing (`steam_controller.rs:20-39`, `:323-364`)

```rust
const FEATURE_REPORT: u8 = 0x01;
const SET_SETTING_CMD: u8 = 0x87;
const RESPONSE_INPUT_EVENT: [u8; 2] = [0x45, 0x42];
const RESPONSE_STATUS_EVENT: u8 = 0x43;
const RESPONSE_CONNECTION_EVENT: u8 = 0x79;
const BUTTON_LOCATION: Range<usize> = 2..6;
const TRIGGER_LOCATION: Range<usize> = 6..10;
const JOYSTICK_LOCATION: Range<usize> = 10..18;
const TRACKPAD_LOCATION: Range<usize> = 18..30;
const ANALOG_MAX: f32 = 0b01111111_11111111 as f32;      // 32767
```

Dispatch on `response[0]`: 0x43 → status, 0x45 or 0x42 → input, 0x79 → connection; anything else is
only debug-printed (`:325-357`). No length checks.

| Offset | Parsed as | Line |
|---|---|---|
| 0 | report ID | `:325` |
| 1 | not read | |
| 2-5 | buttons, `u32::from_le_bytes` | `:141` |
| 6-7, 8-9 | left, right trigger: `i16 LE / 32767.0` | `:232-239` |
| 10-13 | left stick X, Y: `i16 LE / 32767.0` | `:242-249` |
| 14-17 | right stick X, Y | `:242-249` |
| 18-23 | left pad X, Y, force (all `i16 LE / 32767.0`) | `:252-261` |
| 24-29 | right pad X, Y, force | `:252-261` |
| 30+ | **not parsed** | |

Button bit numbers (`:45-79`) — identical to the kernel masks in §1.5:

```
A=0 B=1 X=2 Y=3 Menu=4 ThumbRight=5 Start=6 R4=7 R5=8 R1=9 DpadDown=10 DpadRight=11
DpadLeft=12 DpadUp=13 Select=14 ThumbLeft=15 Steam=16 L4=17 L5=18 L1=19 ThumbRightTouch=20
PadRightTouch=21 PadRightClick=22 R2=23 ThumbLeftTouch=24 PadLeftTouch=25 PadLeftClick=26
L2=27 GripRight=28 GripLeft=29
```

Naming difference only: OpenSC "Menu" (bit 4) is the kernel's "quick access button" / Steamless
`BTN_QAM`; OpenSC "Start" (bit 6) is the kernel's "menu"; OpenSC "Select" (bit 14) is "view".

Stick/pad sign in consumers: the Linux uinput backend negates stick Y before emitting
(`src/virtual_controller/linux.rs:393`, `:414`) and negates pad Y for mouse movement (`:360`); the
Windows XInput backend passes stick Y through unnegated (`windows.rs:92-96`). Consistent with raw
**+Y = up** (XInput is +Y up; evdev is +Y down).

### 2.3 The "bytes 34-45 change with rotation" comment — exact text

`steam_controller.rs:335-341`, inside the call that parses the triggers:

```rust
events.append(&mut SteamController::handle_triggers(
    // 34-35 rotate left down
    // 36-37 rotate bottom down
    // 42-43 rotate right down
    // 44-45 rotate left
    response[TRIGGER_LOCATION].try_into().unwrap(),
));
```

- These are **reverse-engineering notes only. OpenSC does not parse, scale or forward any IMU
  data.** "Read and send gyro/accelerometer events" is listed under *Planned Feature*
  (`README.md:43`). OpenSC also **never sends an IMU-enable command**; it only ever writes setting
  0x09. So the author saw bytes 34-45 move without enabling the IMU (transport used for that
  observation: UNKNOWN; consistent with the kernel's "wired needs no enable", §1.6).
- Mapping the notes onto the kernel/Steamless layout: 34-35 = accel X, 36-37 = accel Y,
  42-43 = gyro Y, 44-45 = gyro Z. Bytes 38-41 (accel Z, gyro X) are not mentioned.
- INFERRED physical axes from those notes: accel X reacts to roll ("left down") → X is the
  left-right axis; accel Y reacts to pitch ("bottom down") → Y runs near-edge ↔ far-edge;
  gyro Y reacts to roll rate → Y is the roll axis (consistent); gyro Z reacts to yaw ("rotate
  left") → Z is normal to the face. Signs are **not** stated.

### 2.4 Status 0x43 and connection 0x79 (`steam_controller.rs:263-307`)

- `response[1]` charge: `1` NotCharging, `2` "charging with puck" → Charging, `3` Charging,
  `4` FullyCharged, other → ChargeError (`:266-275`). **Value 3 is asserted only here.**
- `response[2]` battery percent ("values 92-96, sudden jump to 100?", `:276-277`).
- Bytes 3-14 are listed as unknown with observed ranges (`:278-291`): [3] 1-256, [4] 15-16,
  [5] 4-184, [6] static 16, [7] 0-252, [8] 0-19, [9] 0-245, [10] 0-1, [11] 0-212, [12] 0-1,
  [13] 56-248, [14] 98-104, [15..] zeros. INFERRED: these ranges fit the kernel struct exactly
  (3-4 battery mV ≈ 3840-4351; 5-6 system mV ≈ 4100-4280; 7-8 input mV 0-5116 i.e. USB 5 V;
  9-10 battery mA; 11-12 input mA; 13-14 temperature ≈ 25.1-26.9 °C in 1/1000 °C).
- A 0x43 report is treated as the "connected" signal (`:264-265`, `:293`); 0x79 with
  `response[1] == 1` = disconnected, `== 2` ignored on purpose "to avoid detecting the puck itself
  as a controller" (`:296-307`).

### 2.5 Commands

Packet builder (`:93-100`): `[0x01, command, payload.len(), payload…]` zero-padded to **64 bytes**,
sent with `hid_device.send_feature_report` (`mod.rs:328-352`; the doc comment there talks about
`write()` fallback but the code calls `send_feature_report` first and only).

| Purpose | Bytes | Line |
|---|---|---|
| Disable lizard | `01 87 03 09 00 00` + 58 zero bytes | `:84-86` |
| Turn off | `01 9F 04 6F 66 66 21` ("off!") + zeros, 64 bytes | `:374-389` |

- Comment: "Has to be sent frequently to keep it disabled" (`:83`).
- Cadence (`src/main.rs:156-160`): the handler loop sends it when `run_counter % 300 == 0 &&
  connected == Some(true)`, i.e. **every 300 loop iterations** where one iteration = one received
  report (or a 2 s timeout). At ~250 reports/s that is ≈1.2 s; at ~157/s ≈1.9 s (INFERRED from
  Steamless rates). The first send happens only after a 0x43 status report has set `connected`.
- OpenSC **never sends 0x81** (clear digital mappings), never touches setting 0x47 (watchdog),
  and never restores lizard mode on exit (relies on the firmware reverting).
- Steam+Y → turn off; Steam+A → toggle A/B X/Y swap (host-side only) (`:111-134`).

### 2.6 Haptics (`steam_controller.rs:391-429`) — both via `send_output_report`

Rumble, **9 bytes**:

```rust
vec![0x80u8, intensity as u8, (intensity >> 8) as u8,
     left_speed as u8, (left_speed >> 8) as u8, left_gain,
     right_speed as u8, (right_speed >> 8) as u8, right_gain]
```

No `type` byte after the ID — one byte shorter than the kernel struct and Steamless. **This path
is dead code**: nothing ever constructs `ControllerOutput::Rumble` (grep: only the match arms at
`main.rs:201` and `mod.rs:757`), and "Support rumble/haptics" is still under *Planned*
(`README.md:50`). Treat the 9-byte layout as unverified and probably wrong.

Pulse, **9 bytes**:

```rust
vec![0x81u8, match pad { Left => 1u8, Right => 0u8, Both => 2u8 },
     duration as u8, (duration >> 8) as u8,
     interval as u8, (interval >> 8) as u8,
     count as u8, (count >> 8) as u8, gain]
```

This one is exercised on Linux for trackpad feedback with
`duration=0x000A, interval=0x0000, count=0x0001, gain=0xff`
(`src/virtual_controller/linux.rs:308-314`, `:350-356`, `:377-383`). Side: **Left = 1, Right = 0,
Both = 2** — same as the kernel after its XOR, opposite to Steamless.

### 2.7 BLE-specific framing

None. The only BLE fact is PID 0x1303.

---

## 3. Source C — SteamlessController (C++, Windows, ViGEm)

### 3.1 Generation and transport

- **2026 controller only** ("SC2026"). PIDs 0x1302 wired, 0x1303 BT LE, 0x1304 dongle, 0x1305
  Nereid (`src/steam/SteamController.h:12-16`; enumerated in `SteamController.cpp:64-71`).
- Transport: Win32 HID (`CreateFileW`/`ReadFile`/`WriteFile`/`HidD_SetFeature`), `src/hid/HidDevice.cpp`.
  Bluetooth is whatever Windows exposes after pairing in Windows settings (`README.md:28`).
- Interface filter: vendor usage page **0xFF00**, usage **0x0001** = controller; usage **0x0002** =
  receiver dock interface, "Carries no game input" (`SteamController.h:24-29`). Matches the kernel's
  `0xFF000002` pogo interface.
- Transport classification from the Windows path (`SteamController.cpp:82-100`): contains
  `{00001812-0000-1000-8000-00805f9b34fb}` or `bthledevice` or `bthenum` → Bluetooth (checked
  first, "the BT path also embeds a PID token"); `pid_1304`/`pid_1305` → dongle;
  `pid_1302`/`pid_1303` → wired.
- Report sizes are taken from `HIDP_CAPS` (defaults 64/64/64) (`HidDevice.cpp:149-160`,
  `HidDevice.h:83-85`). Feature writes are padded to `FeatureReportByteLength`
  (`HidDevice.cpp:277-288`); output writes go through `WriteFile` padded to
  `OutputReportByteLength` (`:236-275`).

### 3.2 Report IDs (`SteamController.h:37-47`)

```cpp
static constexpr uint8_t REPORT_STATE         = 0x45;  // BLE/no-quaternion state report
static constexpr uint8_t REPORT_STATE_LEGACY  = 0x42;  // USB/full state report (same layout)
static constexpr uint8_t REPORT_BATTERY_STATUS = 0x43; // TritonBatteryStatus_t
static constexpr uint8_t REPORT_STATUS         = 0x44; //  5 bytes: battery / connection
static constexpr uint8_t REPORT_UNKNOWN_7B     = 0x7B; // 12 bytes: TBD
static constexpr uint8_t REPORT_UNKNOWN_79     = 0x79; //  1 byte:  TBD

static constexpr uint8_t CHARGE_STATE_DISCHARGING   = 1;
static constexpr uint8_t CHARGE_STATE_CHARGING      = 2;
static constexpr uint8_t CHARGE_STATE_CHARGING_DONE = 4;
```

- Both 0x45 and 0x42 are accepted as state (`:172-174`).
- 0x44 and 0x7B are declared and **never parsed** (single-source, layout UNKNOWN). 0x79 is "TBD"
  here but is the wireless connect/disconnect event per the kernel and OpenSC.
- A further ID **0x40** appears only in a probe: the firmware's "haptic-fired notification", sent
  when the firmware itself plays a pad haptic (i.e. in lizard mode)
  (`src/probe/TrackpadDirectionProbe.cpp:22-32`, `:386-393`). Payload layout UNKNOWN; "The 0x40 id
  came from one capture session" (`:417`).
- Battery 0x43: `buf[1]` = charge state, `buf[2]` = percent, "on every transport, not the
  [percent, chargeState] originally assumed" (`src/app/ControllerManager.cpp:1506-1522`).

### 3.3 State report layout (`SteamController.h:78-147`) — the header the README calls the reference

| Offset | Steamless name / comment |
|---|---|
| 0 | report ID 0x45 or 0x42 |
| 1 | "8-bit sequence counter (wraps 0xFF → 0x00)" (`:82`) |
| 2 | `BTN_A 0x01`, `BTN_B 0x02`, `BTN_X 0x04`, `BTN_Y 0x08`, `BTN_QAM 0x10` ("..." quick-access), `BTN_RS 0x20`, `BTN_MENU 0x40` (≡ Menu/Start), `BTN_R4 0x80` (`:84-92`) |
| 3 | `BTN_R5 0x01`, `BTN_RB 0x02`, `BTN_DPAD_DN 0x04`, `BTN_DPAD_RT 0x08`, `BTN_DPAD_LT 0x10`, `BTN_DPAD_UP 0x20`, `BTN_VIEW 0x40` (View/Back), `BTN_LS 0x80` (`:94-102`) |
| 4 | `BTN_STEAM 0x01`, `BTN_L4 0x02`, `BTN_L5 0x04`, `BTN_LB 0x08`, `BTN_RS_TOUCH 0x10`, `BTN_TP_RT 0x20` ("right trackpad active (touch or click)"), `BTN_TP_RT_CLICK 0x40`, `BTN_RT_FULL 0x80` (`:104-112`) |
| 5 | `BTN_LS_TOUCH 0x01`, `BTN_TP_LT 0x02`, `BTN_TP_LT_CLICK 0x04`, `BTN_LT_FULL 0x08`, `FLAG_GRIP_RT 0x10`, `FLAG_GRIP_LT 0x20`, "other bits TBD" (`:114-121`) |
| 6-7 | left trigger, s16 LE, 0x0000 released – 0x7FFF full (`:123`) |
| 8-9 | right trigger, same (`:124`) |
| 10-11 | left stick X, s16; "+0x7FFF = right, −0x8000 = left" (`:126`) |
| 12-13 | left stick Y, s16; "**+0x7FFF = up**, −0x8000 = down" (`:127`) |
| 14-15 | right stick X (`:128`) |
| 16-17 | right stick Y, + = up (`:129`) |
| 18-19 | left pad X, s16, "0x0000 when not touching" (`:131`) |
| 20-21 | left pad Y, s16 (`:132`) |
| 22-23 | left pad "contact area", u16, "0 = no contact; higher = more area/pressure" (`:133`) |
| 24-25 | right pad X (`:135`) |
| 26-27 | right pad Y (`:136`) |
| 28-29 | right pad contact area (`:137`) |
| 30-33 | IMU timestamp, u32 LE, "(units ~16 µs)" (`:141`) |
| 34-35 / 36-37 / 38-39 | accelerometer X / Y / Z, s16 LE (`:142-144`) |
| 40-41 / 42-43 / 44-45 | gyroscope X / Y / Z, s16 LE (`:145-147`) |

Header claim (`:139-140`): "IMU data — only present when IMU is enabled … Report length grows to
≥ 46 bytes." The parser gates IMU on `n >= 46` (`src/app/VirtualController.cpp:506`) and the mouse
path on `n >= 30` (`ControllerManager.cpp:1536-1539`). The kernel instead requires exactly 46/54
always. Whether a short (<46) state report actually exists on any transport is **UNKNOWN**
(Steamless only logs `len` at runtime, `ControllerManager.cpp:1531-1535`).

Measured facts recorded in comments (single-source, hardware-derived):

- Pad coordinate space is square, each axis saturates at ±32767 (`src/app/TrackpadConfig.h:192-195`);
  "Pad Y grows upward" (`src/app/TrackpadInput.cpp:352`).
- Pad touch bit means "pad active" and is always set before/with a click
  (`ControllerManager.cpp:114-118`). The firmware click bit reports only ~9 of 20 presses; contact
  area ≥ **1800** for 2 frames is used instead. Area bands: resting 259-381, missed presses
  2840-3921, firmware-click 4026-4427, held 4671-14784 (`TrackpadConfig.h:204-246`).
- Triggers: rest reads exactly 0; a full pull reaches exactly 100 %; firmware full-pull bits fire at
  95-100 % and release near 80 % (`src/app/TriggerConfig.h:9-17`, `:78-79`). Converted to 8 bit with
  `raw >> 7` (`VirtualController.cpp:105-109`).
- Sticks: resting offset up to 5.9 % of range, jitter < 0.5 %; an 8 % radial deadzone is applied
  (`src/app/StickConfig.h:20-33`).
- Report rate: USB and puck ≈ **250 Hz**; Bluetooth ≈ **157 Hz, batched**
  (`src/probe/TriggerProbe.cpp:37-39`; frame-count comments "at 250Hz",
  `ControllerManager.cpp:241`, `:268-269`). The README's "54-byte report (ID 0x42) at ~60 Hz"
  (`README.md:90`) is stale against the code.

### 3.4 Commands (`SteamController.h:49-76`, `SteamController.cpp:13-21`)

```cpp
static constexpr uint8_t FEATURE_REPORT_CMD  = 0x01;
static constexpr uint8_t FEATURE_REPORT_CMD2 = 0x02;  // fallback if 0x01 fails
static constexpr uint8_t CMD_SET_DIGITAL_MAPPINGS   = 0x80;
static constexpr uint8_t CMD_CLEAR_DIGITAL_MAPPINGS = 0x81;  // ← lizard off
static constexpr uint8_t CMD_GET_DIGITAL_MAPPINGS   = 0x82;
static constexpr uint8_t CMD_SET_DEFAULT_MAPPINGS   = 0x85;  // ← lizard on
static constexpr uint8_t CMD_SET_SETTINGS           = 0x87;
static constexpr uint8_t CMD_GET_SETTINGS           = 0x89;
static constexpr uint8_t CMD_LOAD_DEFAULT_SETTINGS  = 0x8E;  // ← restore settings for lizard on
static constexpr uint8_t CMD_TURN_OFF_CONTROLLER    = 0x9F;  // payload "off!" — powers the pad down

static constexpr uint8_t  SETTING_RIGHT_TRACKPAD_MODE = 0x07;
static constexpr uint8_t  SETTING_LEFT_TRACKPAD_MODE  = 0x08;
static constexpr uint8_t  SETTING_IMU_MODE            = 0x30;
static constexpr uint8_t  TRACKPAD_NONE               = 0x00;
static constexpr uint16_t IMU_MODE_OFF                = 0x0000;
static constexpr uint16_t IMU_MODE_RAW_ACCEL_GYRO     = 0x0018;
```

`BuildCmd`: 64-byte buffer `[0x01 | cmd | payloadSize | payload…]`, zero-filled
(`SteamController.cpp:13-21`). Report ID 0x02 is only tried by `PowerOffProbe`
(`src/probe/PowerOffProbe.cpp:58-67`); the app always uses 0x01. (Per the kernel, ID 2 is the
*dongle's* feature report, not a "fallback".)

**Two discrepancies against the kernel's enum:** Steamless has LEFT/RIGHT trackpad-mode IDs swapped
(kernel LEFT=7, RIGHT=8) and defines `TRACKPAD_NONE` as 0 (kernel NONE=7, 0=ABSOLUTE_MOUSE). Because
Steamless always writes the same value to both IDs, the swap is harmless in its own code, but the
value it writes is 0, not 7.

### 3.5 Lizard-mode handling

Ordering constraint (`SteamController.h:176-178`; `ControllerManager.cpp:1122-1139`): **wait for a
state report before sending any feature command** — "current firmware may reject feature commands
until the active slot has produced an input report" (observed on puck slots, which exist even when
empty). Probe waits: 25 ms quick pass, then the caller's full timeout (`ControllerManager.cpp:511-515`);
250 ms for a late-arriving slot (`:1106`); a slot found silent is not retried for 1500 ms (`:1126`).

Disable (`DisableLizardMode`, `SteamController.cpp:215-255`) — three feature reports, in this order,
no delays between them:

| # | Bytes | Meaning |
|---|---|---|
| 1 | `01 81 00` | CLEAR_DIGITAL_MAPPINGS |
| 2 | `01 87 03 30 00 00` | IMU_MODE = 0 ("Keep IMU disabled until a virtual output mode that needs it explicitly enables it") |
| 3 | `01 87 06 08 00 00 07 00 00` | setting 0x08 = 0, setting 0x07 = 0 |

Keepalive (`SendKeepalive`, `SteamController.cpp:257-277`): re-send **#1 and #3** (not #2).
Cadence **every 2 s** (`ControllerManager.cpp:1409-1418`, `src/main.cpp:304`, `:444`). The README's
"every 800 ms" (`README.md:92`) is stale. Rationale (`SteamController.h:210-213`): "The firmware
silently reverts to lizard mode — including its autonomous click haptics — after a period without
host feature reports." Revert time is described only as "several seconds"
(`ControllerManager.cpp:346-348`); exact timeout UNKNOWN. The keepalive must run even when no input
arrives (`ControllerManager.cpp:1412-1413`).

Enable / restore (`EnableLizardMode`, `SteamController.cpp:300-321`): stop rumble; rumble (0,0);
`01 87 03 30 00 00` (IMU off); then `01 85 00`; then `01 8E 00`. Comment: `0x85` alone "leaves the
trackpad modes we overrode (raw mode) in place, so firmware mouse emulation stayed dead until the
firmware's own revert timeout reloaded defaults". Also sent on device open when not in game mode
"in case a previous session crashed" (`ControllerManager.cpp:1109-1110`) and from the crash filter
(`SteamController.cpp:291-298`).

Read loop timing (`ControllerManager.cpp:1452`, `:1406`): 32 ms read timeout; "no reports for 4 s"
is treated as a stall (battery dead / asleep / link drop).

### 3.6 IMU

- Enable: `01 87 03 30 18 00`; disable: `01 87 03 30 00 00` (`SteamController.cpp:335-350`).
- Enabled only when emulating a DualShock 4, after lizard-off and after the virtual pad exists
  (`ControllerManager.cpp:1238-1239`).
- **No scale constants.** Raw s16 values are copied into the DS4 report unscaled. The only numeric
  hint: "gravity (~±0x4000 region) on one accel axis" (`src/main.cpp:285-287`) = 16384 LSB/g,
  matching the kernel. Gyro scale: not stated (UNKNOWN from this source).
- Axis remap to the DS4 frame (`VirtualController.cpp:526-532`):
  ```cpp
  // SC → DS4 axis remapping: SC Y↔Z swapped, Y negated.
  r.wGyroX  = gyroX;   r.wGyroY  = gyroZ;   r.wGyroZ  = NegI16(gyroY);
  r.wAccelX = accelX;  r.wAccelY = accelZ;  r.wAccelZ = NegI16(accelY);
  ```
  Identical to the kernel's remap (§1.6).
- Timestamp: header says "units ~16 µs" (`SteamController.h:141`); the DS4 timestamp is advanced by
  `max(1, delta / 16)` only when the u32 changes (`VirtualController.cpp:518-524`). No derivation is
  given. Conflicts with kernel/[SDL] microseconds (§5).
- A live IMU is recognised by "an incrementing timestamp"; "Frozen constants = not streaming"
  (`src/main.cpp:285-287`).

### 3.7 Haptics (`SteamController.h:65-68`, `SteamController.cpp:505-548`)

```cpp
static constexpr uint8_t OUT_HAPTIC_RUMBLE   = 0x80;  // continuous two-channel haptic
static constexpr uint8_t OUT_HAPTIC_PULSE    = 0x81;  // one-shot pulse (on/off/repeat/gain)
static constexpr uint8_t OUT_HAPTIC_COMMAND  = 0x82;  // named command (tick/click + gain)
```

Rumble, 10 bytes (`:505-519`): `[0]=0x80, [1]=0x00, [2-3]=intensity 0x0000 ("unused field"),
[4-5]=leftSpeed LE, [6]=left gain 0, [7-8]=rightSpeed LE, [9]=right gain 0`. Same layout as the
kernel struct.

- Left = large/low-frequency motor side, right = small/high-frequency (`:355-360`).
- Speed curve used: minimum audible speed 0x1200 (0x2200 for the attack boost), exponent 0.68, input
  deadzone 6/255 (`:33-46`, `:362-410`) — tuning, not protocol.
- **Must be re-sent while active**: `RumbleLoop` period **40 ms**; one explicit zero frame when it
  goes quiet (`:551-603`). Comment: "LRA actuators … need continuous output to sustain vibration".
  [SDL] agrees: "hardware safety timeout is around 50ms, so we resend rumble every 40ms"
  (`SDL_hidapi_steam_triton.c:44-45`).

Haptic command, 4 bytes (`:537-548`): `[0]=0x82, [1]=side, [2]=command, [3]=gain dB (int8)`.
Commands: `HAPTIC_COMMAND_TICK = 1`, `HAPTIC_COMMAND_CLICK = 2` (`:48-49`). Gain 0 used.
Minimum spacing 50 ms per pad for ticks (`:451`), 40 ms for trigger clicks (`:58`): "The firmware
queues haptic waveforms — sending faster than they play builds a backlog".

Side byte, hardware-measured (`:453-474`), verbatim:

```
//   0  left pad only
//   1  right pad only
//   2  BOTH pads
//   3  nothing at all
//
// The same for every command — a tick on side 2 buzzes both pads exactly as a
// click does — so this indexes the actuator and is not a per-command quirk or
// a bitmask.
```

`HAPTIC_SIDE_LEFT = 0x00`, `HAPTIC_SIDE_RIGHT = 0x01` (`:473-474`). The comment also records that an
earlier version used 2 for "left", which silently buzzed both.

Pulse, 10 bytes (`SendTrackpadPulseOutput`, `:521-535`): `[0]=0x81, [1]=side, [2-3]=onUs,
[4-5]=offUs, [6-7]=repeatCount, [8-9]=gainDb (int16)`. **Never called anywhere** (grep) → the 2-byte
gain tail is unverified.

### 3.8 Power off (`SteamController.cpp:279-289`, `SteamController.h:226-231`)

`01 9F 04 6F 66 66 21` ("off!"). "Confirmed on a puck slot with payload "off!" (also accepted with
no payload or a bare "off")." Meaningless on a USB cable (pad stays powered). The app triggers it
on Steam + Y (byte 4 bit 0 and byte 2 bit 3) on non-wired transports, zeroes rumble first, and
ignores the pad's input for a 3 s grace period (`ControllerManager.cpp:1548-1588`).

### 3.9 BLE-specific notes

- 0x45 is labelled the "BLE/no-quaternion" state report, 0x42 the "USB/full" one
  (`SteamController.h:38-39`). Which ID each transport really emits is logged at runtime only.
- BT input ≈157 Hz and batched (`TriggerProbe.cpp:37-39`).
- "a Bluetooth link in trouble can hold [a write] for seconds" → all haptic writes are queued off
  the read thread (`SteamController.h:252-255`).
- On power-off "over Bluetooth, [the pad] drops its connection" (`PowerOffProbe.cpp:16-18`);
  reconnect by pressing the Steam button (`ControllerManager.cpp:1043-1046`).
- No GATT, no MTU, no characteristic handling.

---

## 4. Unified report table (all three agree unless noted)

Offsets include the report-ID byte. LE throughout.

| Off | Size | Field | Linux | OpenSC | Steamless |
|---|---|---|---|---|---|
| 0 | 1 | report ID 0x42 (54 bytes, +quaternion) / 0x45 (46 bytes) | yes | yes | yes |
| 1 | 1 | sequence counter | "sequence number" | ignored | "8-bit sequence counter" |
| 2-5 | 4 | buttons (masks in §1.5) | yes | yes | yes |
| 6-7 | s16 | left trigger 0..0x7FFF | yes | yes | yes |
| 8-9 | s16 | right trigger 0..0x7FFF | yes | yes | yes |
| 10-11 | s16 | left stick X, + = right | yes | yes | yes |
| 12-13 | s16 | left stick Y, **+ = up** | negated for evdev | negated for evdev, raw for XInput | "+ = up" |
| 14-15 | s16 | right stick X | yes | yes | yes |
| 16-17 | s16 | right stick Y, + = up | yes | yes | yes |
| 18-19 | s16 | left pad X | yes | yes | yes |
| 20-21 | s16 | left pad Y, + = up | not negated | — | "grows upward" |
| 22-23 | u16 | left pad pressure / contact area | "pressure" u16 | "force" as i16 | "contact area" u16 |
| 24-25 | s16 | right pad X | yes | yes | yes |
| 26-27 | s16 | right pad Y | yes | negated for mouse | yes |
| 28-29 | u16 | right pad pressure / contact area | yes | yes | yes |
| 30-33 | u32 | IMU timestamp | yes (µs INFERRED) | not parsed | "~16 µs" units |
| 34-39 | 3×s16 | accel X, Y, Z | yes | notes only (34-37) | yes |
| 40-45 | 3×s16 | gyro X, Y, Z | yes | notes only (42-45) | yes |
| 46-53 | 4×s16 | quaternion W, X, Y, Z (0x42 only) | yes | not parsed | mentioned as "no-quaternion" for 0x45 only |

---

## 5. Comparison across the three sources

### 5.1 Agreements

| Topic | Agreed value |
|---|---|
| Feature report ID for controller commands | 0x01 |
| Feature frame | `[0x01, cmd, len, payload…]`, zero-padded, 64 bytes total |
| SET_SETTINGS command | 0x87, payload = `(id, valLo, valHi)*` |
| Turn-off command ID | 0x9F (Linux: name only; OpenSC + Steamless: payload `6F 66 66 21`) |
| State report IDs | 0x42 and 0x45, same layout through byte 45 |
| Battery report | 0x43, `[1]` charge state, `[2]` percent |
| Wireless event | 0x79, 1 = disconnect, 2 = connect (Linux, OpenSC; Steamless "TBD") |
| Button bits, bytes 2-5 | identical in all three |
| Analog offsets 6-29 | identical in all three |
| IMU offsets 30-45 | Linux = Steamless; OpenSC's notes are consistent |
| IMU enable | setting 0x30 = 0x0018 (Linux, Steamless) |
| IMU remap to DualShock-style frame | X = X, Y = Z, Z = −Y for accel and gyro (Linux, Steamless; [SDL] same) |
| Accel scale | 16384 LSB/g (Linux explicit; Steamless "~0x4000" at rest) |
| Lizard restore | `0x85` then `0x8E` (Linux, Steamless) |
| Output report IDs | 0x80 rumble, 0x81 pulse (all three); 0x82 command (Linux name, Steamless use) |
| Pulse field order | side, on, off, repeat (all three) |
| Charge states | 1 discharging, 2 charging, 4 full (Linux, Steamless; OpenSC adds 3) |
| VID / PIDs | 0x28DE; 0x1302/0x1303/0x1304 (OpenSC, Steamless); 0x1305 (Steamless) |

### 5.2 Disagreements

| # | Topic | Linux `hid-steam.c` | OpenSteamController | SteamlessController | Note / tie-breaker |
|---|---|---|---|---|---|
| D1 | Lizard-off recipe | `81`, then `87 06 09 00 00 47 00 00` (LIZARD_MODE=0, WATCHDOG=0), one-shot | `87 03 09 00 00` only, repeated | `81`, `87 03 30 00 00`, `87 06 08 00 00 07 00 00`, repeated | [SDL] sends `87` with 0x09=0 (+0x30=0x18) every 3000 ms (`SDL_hidapi_steam_triton.c:130-155`, `:502`). Three different recipes all reported to work. |
| D2 | Keepalive | none (watchdog disabled via 0x47) | every 300 loop iterations | every 2 s (README says 800 ms) | [SDL] every 3 s and relies on the watchdog to restore lizard on close (`:704`). Firmware timeout value UNKNOWN. |
| D3 | Trackpad-mode setting IDs | LEFT = 0x07, RIGHT = 0x08 | not used | RIGHT = 0x07, LEFT = 0x08 | Steamless swapped vs. the Valve enum. |
| D4 | `TRACKPAD_NONE` value | 7 (0 = ABSOLUTE_MOUSE) | not used | 0 | Steamless writes 0. Effect of 0 on 2026 firmware UNKNOWN; the kernel does not touch these settings for Ibex at all. |
| D5 | Haptic side byte | 0x81: LEFT→1, RIGHT→0 ("swapped … for legacy reasons"), BOTH→2 | 0x81: Left→1, Right→0, Both→2 | 0x82 measured: 0 = left, 1 = right, 2 = both, 3 = none; "same for every command" | **Unresolved.** Possibly 0x81 and 0x82 differ; Steamless only ever sends 0x82. Must be tested on hardware. |
| D6 | Rumble 0x80 length/layout | 10 bytes, `type` byte at [1] | 9 bytes, no `type` byte (dead code) | 10 bytes, [1] = 0 | [SDL] 10 bytes (`controller_structs.h:163-173`). OpenSC is the outlier and untested. |
| D7 | Rumble gains | left 2, right 0 | caller-supplied | 0, 0 | [SDL] 0, 0 (`:616-618`). Gain unit dB per the kernel comment (`:749`, "-24 to +6") INFERRED to apply. |
| D8 | Rumble resend | 50 ms (20 Hz) | none | 40 ms | [SDL] 40 ms, "safety timeout around 50ms". 50 ms sits on the stated timeout. |
| D9 | Pulse 0x81 length | 8 bytes, no gain | 9 bytes, u8 gain (0xff) | 10 bytes, int16 gain (unused code) | [SDL] 8 bytes (`controller_structs.h:176-183`). |
| D10 | IMU timestamp unit | raw u32 → MSC_TIMESTAMP (µs INFERRED) | — | "~16 µs", divides delta by 16 | [SDL] µs for 0x42/0x45 (`:290-292`); a separate report 0x47 uses a u16 in 32 µs units (`:346-348`). |
| D11 | State report length | exactly 54 / 46 or dropped | none checked | "grows to ≥ 46" when IMU on; handles <30 and <46 | UNKNOWN whether short reports exist. |
| D12 | Which transport sends which ID | not stated | not stated | 0x45 = BLE, 0x42 = USB | [SDL] names 0x45 `ID_TRITON_CONTROLLER_STATE_BLE`. |
| D13 | Feature report ID 0x02 | dongle feature report (wireless state `B4`) | — | "fallback if 0x01 fails" | Kernel meaning is the documented one. |
| D14 | Charge state 3 | not defined | "charging" (2 = "charging with puck") | not defined | Single-source. |
| D15 | IMU needs enabling? | BLE/puck yes; wired no | never enables, yet saw 34-45 move | always explicit (and explicitly off at lizard-off) | Consistent if OpenSC's observation was wired. |
| D16 | Trigger semantics | "(uncalibrated)" | plain analog | rest exactly 0, full exactly 0x7FFF | No conflict in use. |
| D17 | Report rate | — (9000 µs default unused for Ibex) | — | 250 Hz USB/puck, ~157 Hz BT; README "~60 Hz" | [SDL] `TRITON_SENSOR_UPDATE_INTERVAL_US 4032` (≈248 Hz). |
| D18 | 0x1305 Nereid | supported | unknown PID | supported | — |

### 5.3 Per-source capability matrix

| Capability | Linux | OpenSC | Steamless |
|---|---|---|---|
| Generations | 2015 SC, Deck, **2026 (Ibex)** | 2026 only | 2026 only |
| Transports | USB, puck, Nereid, **BLE (via HID core)** | hidapi (USB, puck, BT) | Win32 HID (USB, puck, Nereid, BT) |
| Raw GATT / CoreBluetooth-style access | no | no | no |
| Parses IMU | yes | no | yes (DS4 mode) |
| Gives IMU scale | accel + gyro | no | accel hint only |
| Rumble | yes (FF) | dead code | yes |
| Pad haptics | pulse 0x81 | pulse 0x81 | command 0x82 |
| Power off | no | yes | yes |
| Battery detail | full struct | charge + percent | charge + percent |

---

## 6. Facts about the 2026 controller asserted by only one source

**Linux only**

- `SETTING_STEAM_WATCHDOG_ENABLE` (0x47) = 0 disables the firmware's "is Steam alive" watchdog
  (`:898-899`).
- Full battery struct fields and units (voltages, currents, temperature) (`:356-365`, `:1016-1024`).
- Exact report sizes 54 / 46 / 15 / 2 (`:2553`, `:2572`, `:2591`, `:2606`).
- Quaternion W,X,Y,Z at 46-53 in report 0x42 (`:2351-2354`).
- Wireless event value 3 = PAIR (`:348`).
- Feature report ID 2 belongs to the dongle; wireless state query `B4` (`:320`, `:720-743`).
- Serial query `AE 16 01` (comment says 0x15, code sends 0x16; §1.3); attribute query `83 00`;
  attribute 11 = connection interval in µs.
- Puck has 7 USB interfaces, slots on 2-5; BLE has exactly one HID interface (`:1606-1621`).
- IMU must be enabled on BLE/puck but not on wired (`:1249-1266`).
- Gyro full scale ±2000 dps (`:80-81`).
- Output report IDs 0x83 LFO_TONE, 0x84 LOG_SWEEP, 0x85 SCRIPT exist (`:332-334`).
- Pulse side is swapped "for legacy reasons" (`:756-758`) — shared with OpenSC's values.
- Complete command / setting / attribute enumerations.

**OpenSteamController only**

- Charge state 3 = charging, 2 = charging on the puck (`steam_controller.rs:266-270`).
- hidapi shows 3 entries per controller on Linux/macOS (`mod.rs:125-128`).
- Lizard can be held off with setting 0x09 alone, without `0x81` (`steam_controller.rs:84-86`).
- A 0x79 "connect" (2) also fires for the puck itself, so 0x43 is the reliable "controller present"
  signal (`:299-301`).
- Pulse 0x81 with a trailing u8 gain byte, values `0x000A / 0 / 1 / 0xff`, is accepted and felt
  (`linux.rs:308-314`). (Accepted ≠ gain byte honoured: UNKNOWN.)

**SteamlessController only**

- Haptic command report 0x82 layout `[side, command, gain_dB]`, commands 1 = TICK, 2 = CLICK
  (`SteamController.cpp:48-49`, `:537-548`). ([SDL] has the same struct, `controller_structs.h:185-191`.)
- Side byte semantics 0/1/2/3 measured on hardware (`:453-474`).
- Report IDs 0x44 (5 bytes "battery / connection"), 0x7B (12 bytes), and 0x40 (firmware haptic
  notification) exist (`SteamController.h:41-42`, `TrackpadDirectionProbe.cpp:22-32`).
- Firmware rejects feature commands on a slot that has not yet produced an input report
  (`SteamController.h:176-178`).
- Firmware reverts to lizard (with autonomous pad click haptics) "several seconds" after host
  feature reports stop (`SteamController.h:210-213`, `ControllerManager.cpp:346-348`).
- Power-off also accepted with empty payload or "off" (`SteamController.h:226-231`).
- Trackpad modes set to 0 as part of lizard-off; `0x85` alone does not restore pad mouse emulation
  (`SteamController.cpp:307-311`).
- BT ≈157 Hz batched vs. 250 Hz USB/puck (`TriggerProbe.cpp:37-39`).
- Hardware measurements: pad contact-area bands, click-bit unreliability, trigger rest/full values,
  full-pull bit hysteresis (95 % / 80 %), stick rest offset ≤ 5.9 % (§3.3).
- Vendor usage page 0xFF00 usage 1 = controller, usage 2 = dock (`SteamController.h:24-29`)
  (Linux independently confirms usage 2 = pogo interface).
- IMU timestamp "~16 µs" unit (`SteamController.h:141`) — contradicted, see D10.

---

## 7. UNKNOWN (not determinable from these three sources)

1. **Any BLE GATT detail**: service/characteristic UUIDs other than HOGP 0x1812, whether a Valve
   vendor GATT service exists, MTU, connection interval, bonding/encryption requirements, whether
   report IDs are present in notifications. (Critical for iOS, where CoreBluetooth does not expose
   the HID service to apps — INFERRED platform knowledge, not from these sources.)
2. How feature report 0x01 and output reports 0x80-0x82 map onto GATT characteristics.
3. Numeric values of the kernel's `USB_DEVICE_ID_STEAM_CONTROLLER_IBEX*` / `USB_VENDOR_ID_VALVE`
   (in `hid-ids.h`, not in refs); taken from OpenSC/Steamless/SDL instead.
4. Firmware lizard-watchdog timeout in seconds, and whether setting 0x47 = 0 persists.
5. Which haptic side value is correct for 0x81 vs. 0x82 (D5).
6. Whether report 0x45 is ever shorter than 46 bytes (D11), and whether IMU fields are zero or
   frozen when IMU mode is off on BLE.
7. Absolute sign of each IMU axis (which direction is +X/+Y/+Z, and sign of rotation). Only the
   relative remap (X, Z, −Y) is established. INFERRED from SDL's sensor convention applied to that
   remap: lying flat face-up, raw accel Z ≈ +16384.
8. IMU timestamp unit with certainty (D10) and its epoch.
9. Layout of reports 0x40, 0x44, 0x7B; of output reports 0x83-0x85.
10. Meaning/units of rumble `type`, `intensity`, and `gain` on Ibex (kernel comment "-24 to +6" dB
    is written for the pulse function, `:745-750`).
11. Effect of trackpad-mode value 0 vs. 7 on 2026 firmware (D4).
12. Whether `0x81` CLEAR_DIGITAL_MAPPINGS is required (OpenSC and SDL work without it).
13. Sample rate of the IMU over BLE specifically.

---

## 8. Surprises / contradictions with the assignment's assumptions

- The assignment asked whether `hid-steam.c` "knows the 2026 controller at all". **It does, in
  full, including BLE**, and it is Valve-authored (`MODULE_AUTHOR … Vicki Pfau`, `:53`; "Copyright
  (c) 2022 Valve Software", `:6`). It is the most authoritative of the three and should outrank
  the two hobby projects wherever they differ.
- The project brief says codename "Ibex"/"Triton". Both are real: **Ibex** in the kernel,
  **Triton** in SDL and Steamless. Neither OpenSC nor Steamless source ever uses "Ibex".
- OpenSC's "bytes 34-45" comment is four lines of lab notes inside the trigger parser, not an IMU
  implementation. OpenSC has **no IMU code, no IMU scale, no BLE code**.
- SteamlessController is a faithful byte-layout reference for input, but its **command-side
  constants are partly wrong** against the Valve enum (trackpad IDs swapped, NONE = 0), its README
  is stale (60 Hz, 800 ms, 54 bytes), and it has **no gyro scale**.
- The three "lizard off" recipes are mutually different (D1). There is no single agreed sequence.
- "Haptics" splits across two channels: 2015/Deck use feature commands 0x8F/0xEB; the 2026 pad uses
  **output reports** 0x80/0x81/0x82. Feature command IDs 0x80-0x82 mean something else entirely.
- Haptic left/right is contradictory between sources (D5).
- Rumble does not latch: it must be refreshed every ≤40-50 ms or the pad stops (Steamless, SDL).
- The kernel deliberately leaves the 2026 pad in lizard mode until the user holds Menu for 450 ms.
  That is driver policy, not a protocol requirement.

---

## 9. Implementation guidance distilled from this cross-check

Ranked by source authority (Linux/Valve > SDL/Valve > Steamless measurements > OpenSC).

Feature reports (64 bytes, first byte = report ID 0x01, zero padded):

| Action | Bytes | Backing |
|---|---|---|
| Lizard off + watchdog off | `01 81 00` then `01 87 06 09 00 00 47 00 00` | Linux `:892-900` |
| Lizard off + IMU on in one write (alternative) | `01 87 06 09 00 00 30 18 00` | [SDL] `:138-147`; format Linux `:596` |
| IMU on | `01 87 03 30 18 00` | Linux `:958-960`; Steamless `SteamController.cpp:335-350` |
| IMU off | `01 87 03 30 00 00` | Linux `:975`; Steamless |
| Lizard on (restore) | `01 85 00` then `01 8E 00` | Linux `:887-889`; Steamless `:315-320` |
| Power off | `01 9F 04 6F 66 66 21` | OpenSC `:374-389`; Steamless `:279-289` |

Recommended safety net given D1/D2: after the one-shot sequence, also re-send the settings write
(`87` with 0x09 = 0 and 0x30 = 0x18) every 2-3 s. All sources that keep-alive use 2-3 s or less;
none reports harm from repeating it.

Ordering: wait for the first state report (0x42/0x45) before the first feature write (Steamless);
send `0x81` before `0x87` (Linux, Steamless); enable IMU after or together with lizard-off.

IMU conversion (Linux constants, [SDL] exact form):

```
accel_g      = raw / 16384.0                      (±2 g)
gyro_deg_s   = raw * 2000.0 / 32768.0             (±2000 °/s)
DualShock/SDL-style frame:  X = rawX,  Y = rawZ,  Z = -rawY      (accel and gyro)
timestamp    = u32 LE at offset 30, treat as microseconds; use deltas, expect wrap
```

State parsing: accept 0x42 (54 bytes) and 0x45 (46 bytes) with or without the leading ID byte
depending on transport; ignore pad X/Y unless the pad-touched bit is set (Linux `:2460-2477`);
stick Y and pad Y are + = up.

Output reports (2026):

```
Rumble : 80 00 00 00 LL LL lg RR RR rg     (10 bytes; resend every 40 ms while non-zero; send one all-zero frame to stop)
Pulse  : 81 sd on on of of rp rp           (8 bytes)
Command: 82 sd cc gg                       (4 bytes; cc 1 = tick, 2 = click; gg = int8 dB)
```

`sd` must be verified on hardware (D5): try 0 and 1 and note which pad fires, separately for 0x81
and 0x82.
