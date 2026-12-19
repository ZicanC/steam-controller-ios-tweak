# 04 - SDL3: 2026 Steam Controller ("Triton") driver + iOS BLE HID backend

Source tree: `refs/SDL` (shallow clone, HEAD `c33a56404d798efd154986203736bce13d13b5e1`, 2026-12-19).
All `file:line` citations are relative to `refs/SDL/`.

Files read completely:

| File | Role |
|---|---|
| `src/hidapi/ios/hid.m` (1145 lines) | iOS/tvOS "hidapi" backend = CoreBluetooth client for Valve controllers |
| `src/joystick/hidapi/SDL_hidapi_steam_triton.c` (726 lines) | Driver for the 2026 controller |
| `src/joystick/hidapi/steam/controller_structs.h` (706 lines) | Packed wire structs (Valve-authored) |
| `src/joystick/hidapi/steam/controller_constants.h` (588 lines) | Message IDs, setting numbers, IMU mode bits |

Partially read for comparison: `SDL_hidapi_steam.c` (2015 controller), `SDL_hidapi_steamdeck.c`,
`SDL_hidapi_steam_hori.c`, `src/joystick/apple/SDL_mfijoystick.m`, `SDL_gamepad.c`, `SDL_joystick.c`,
`usb_ids.h`, `controller_list.h`, `SDL_hidapi.c`, `SDL_hidapi_rumble.c`, `include/SDL3/SDL_sensor.h`.

Legend: **UNKNOWN** = not determinable from SDL source. **INFERRED** = my deduction, not stated in source.
**SURPRISE** = contradicts the assignment's assumptions or is a likely SDL bug.

---

## 0. Naming

- SDL calls the 2026 controller **"Triton"** everywhere (driver `SDL_HIDAPI_DriverSteamTriton`,
  `k_eControllerType_SteamControllerTriton = 10` at `src/joystick/controller_type.h:42`).
- **"Ibex"** appears exactly once, as the name of a newer packet format:
  `// New Ibex packet that adds a timestamp to the trackpad sampling` (`steam/controller_structs.h:652`).
- "Proteus" and "Nereid" are the names of the two proprietary USB dongles (`usb_ids.h:198-199`).
- User-visible device name set by the driver: `"Steam Controller"` (`SDL_hidapi_steam_triton.c:479`).
- Codenames of the older generation (for contrast): `D0G_PID 0x1102`, `D0G_BLE_PID 0x1105`,
  `D0G_BLE2_PID 0x1106`, `D0GGLE_PID 0x1142`, `JUPITER_PID 0x1205` (Deck)
  (`steam/controller_constants.h:40-52`).

### Product IDs (`src/joystick/usb_ids.h:69,195-199`)

```c
#define USB_VENDOR_VALVE        0x28de
#define USB_PRODUCT_VALVE_STEAM_CONTROLLER_DONGLE         0x1142
#define USB_PRODUCT_VALVE_STEAM_TRITON                    0x1302
#define USB_PRODUCT_VALVE_STEAM_TRITON_BLE                0x1303
#define USB_PRODUCT_VALVE_STEAM_PROTEUS_DONGLE            0x1304
#define USB_PRODUCT_VALVE_STEAM_NEREID_DONGLE             0x1305
```

All four 0x1302..0x1305 map to `k_eControllerType_SteamControllerTriton`
(`src/joystick/controller_list.h:683-686`), gamepad type `SDL_GAMEPAD_TYPE_STEAM`
(`src/joystick/SDL_joystick.c:4240-4246`).

Driver match rule (`SDL_hidapi_steam_triton.c:457-465`): dongle PIDs 0x1304/0x1305 only on USB
interface numbers 2..5; any other Triton VID/PID (0x1302 wired, 0x1303 BLE) always.

---

## 1. `src/hidapi/ios/hid.m` - the iOS BLE backend

### 1.1 Does it cover the 2026 controller over BLE? YES.

It supports two generations, distinguished purely by which input characteristic exists in the Valve
service (`hid.m:745-765`):

| Generation | PID assigned | Input characteristic | report_id prepended | report_length (GATT value bytes) |
|---|---|---|---|---|
| 2015 Steam Controller, BLE firmware ("D0G BLE2") | `0x1106` | `100F6C33-...` | `0x03` | 19 |
| 2026 Steam Controller ("Triton") | `0x1303` | `100F6C7A-...` | `0x45` | 45 |
| 2026 Steam Controller, newer "Ibex" packet | `0x1303` | `100F6C7C-...` | `0x47` | 45 |

VID is hard-coded `0x28DE`, bus type `HID_API_BUS_BLUETOOTH` (`hid.m:956-960`). The file comment
"We currently only support the Steam Controller" (`hid.m:952`).

### 1.2 UUIDs and constants (verbatim, `hid.m:64-85`)

```objc
#define VALVE_USB_VID       0x28DE
#define D0G_BLE2_PID        0x1106
#define TRITON_BLE_PID	    0x1303
...
#define REPORT_SEGMENT_DATA_FLAG	0x80
#define REPORT_SEGMENT_LAST_FLAG	0x40

#define VALVE_SERVICE		@"100F6C32-1735-4313-B402-38567131E5F3"

// (READ/NOTIFICATIONS)
#define VALVE_INPUT_CHAR_0x1106	@"100F6C33-1735-4313-B402-38567131E5F3"
#define VALVE_INPUT_CHAR_0x1303_0x45 @"100F6C7A-1735-4313-B402-38567131E5F3"
#define VALVE_INPUT_CHAR_0x1303_0x47 @"100F6C7C-1735-4313-B402-38567131E5F3"

//  (READ/WRITE)
#define VALVE_REPORT_CHAR	@"100F6C34-1735-4313-B402-38567131E5F3"
```

Other UUID used: `@"180A"` (Device Information Service) - only as the filter for
`retrieveConnectedPeripheralsWithServices:` (`hid.m:356`).

### 1.3 Characteristic UUID <-> HID report ID rule (output reports)

Any other characteristic in the Valve service is parsed as hex after the `100F6C` prefix, and
`report_id = value - 0x35`; it is registered as an output-report characteristic only if
`report_id >= 0x80` (`hid.m:771-785`):

```objc
NSString *UUIDString = [aChar.UUID UUIDString];
int report_id = 0;
if ( sscanf( UUIDString.UTF8String, "100F6C%x", &report_id ) == 1 && report_id > 0x35 )
{
    report_id -= 0x35;
    if (report_id >= 0x80) {
        // An output report
        [_outputReports setObject:aChar forKey:[NSNumber numberWithInt:report_id]];
    }
}
```

So UUID fourth byte = report ID + 0x35. This is consistent with the two hard-coded Triton input
chars: 0x7A - 0x35 = 0x45, 0x7C - 0x35 = 0x47.

INFERRED from that formula (SDL never spells these UUIDs out):

| Report | ID | Characteristic UUID (INFERRED) | Used by hid.m? |
|---|---|---|---|
| controller state (USB id) | 0x42 | `100F6C77-1735-4313-B402-38567131E5F3` | no |
| battery status | 0x43 | `100F6C78-...` | **no - never subscribed** |
| controller state BLE | 0x45 | `100F6C7A-...` (hard-coded) | yes |
| wireless status X | 0x46 | `100F6C7B-...` | no |
| controller state + timestamps | 0x47 | `100F6C7C-...` (hard-coded) | yes |
| haptic rumble (output) | 0x80 | `100F6CB5-...` | yes, via `_outputReports` |
| haptic pulse (output) | 0x81 | `100F6CB6-...` | yes |
| haptic command (output) | 0x82 | `100F6CB7-...` | yes |
| haptic LFO tone (output) | 0x83 | `100F6CB8-...` | yes |
| haptic log sweep (output) | 0x84 | `100F6CB9-...` | yes |
| haptic script (output) | 0x85 | `100F6CBA-...` | yes |

Cross-check (outside SDL, for confidence only):
`refs/SteamController-Android/.../bt/BluetoothHidManager.kt:28-31,52-53` uses notify range
`100f6c75..100f6c7a`, write range `100f6cb5..100f6cbe`, and battery char `100f6c78` with 14-byte
payloads - 14 == `sizeof(TritonBatteryStatus_t)` and 0x78 - 0x35 == 0x43 == `ID_TRITON_BATTERY_STATUS`.
The formula holds.

SURPRISE: hid.m keeps a single `bleCharacteristicInput`. If a peripheral exposes both `6C7A` and
`6C7C`, whichever is enumerated LAST in `service.characteristics` wins (`hid.m:752-765`, both
branches overwrite `pid/report_id/bleCharacteristicInput`). Whether real firmware exposes one or
both: **UNKNOWN** from SDL. INFERRED: with handle-ordered discovery `6C7C` (0x47) wins when present,
so the implementer must be able to parse BOTH layouts (section 2.3).

SURPRISE: because only one input characteristic is ever subscribed, SDL-on-iOS never receives the
battery report (0x43) or wireless status reports over BLE even though the driver can parse them.

### 1.4 Finding the peripheral: BOTH retrieve-connected AND scan

Manager singleton `HIDBLEManager.sharedInstance`, created from `hid_init()` (`hid.m:872-875`,
`260-294`):

- The `CBCentralManager` is created **only if** hint `SDL_HINT_JOYSTICK_HIDAPI_STEAM` is true
  (default false on iOS) - "Bluetooth is currently only used for Steam Controllers, so check that
  hint before initializing Bluetooth, which will prompt the user for permission" (`hid.m:269-271`).
- Delegate queue: a dedicated **serial** queue targeted at the global HIGH priority queue
  (`hid.m:283-289`):
  ```objc
  sharedInstance.bleSerialQueue = dispatch_queue_create( "com.valvesoftware.steamcontroller.ble", DISPATCH_QUEUE_SERIAL );
  dispatch_set_target_queue( sharedInstance.bleSerialQueue, dispatch_get_global_queue( DISPATCH_QUEUE_PRIORITY_HIGH, 0 ) );
  sharedInstance.centralManager = [[CBCentralManager alloc] initWithDelegate:sharedInstance queue:sharedInstance.bleSerialQueue];
  ```
  Rationale comment (`hid.m:276-282`): reports must be consumed at high priority because "iOS on
  slower devices may stop delivery of packets to the app WITHOUT ACTUALLY DISCONNECTING FROM THE
  DEVICE if we don't react quickly enough to their delivery."
- No `CBCentralManagerOptionRestoreIdentifierKey`, no options dict at all.
- `deviceMap`: `NSMapTable` weak key `CBPeripheral*` -> strong `HIDBLEDevice*`, capacity 4 (`hid.m:291`).
  (Note: weak keys; the strong ref to the peripheral is `HIDBLEDevice.bleSteamController`, `hid.m:229,553`.)

Path A - already-connected peripherals (`updateConnectedSteamControllers:`, `hid.m:324-374`):

1. Throttled to once per 5 s unless `bForce` (`hid.m:340`).
2. Does nothing unless `centralManager.state == CBManagerStatePoweredOn` (`hid.m:345`).
3. Does nothing while `nPendingPairs > 0` (`hid.m:353`) - "if a pair is in-flight, the central
   manager may still give it back via retrieveConnected... and cause the SDL layer to attempt to
   initialize it while some of its endpoints haven't yet been established".
4. `[centralManager retrieveConnectedPeripheralsWithServices:@[[CBUUID UUIDWithString:@"180A"]]]`
   (`hid.m:356`) - note: filter is Device Information **0x180A**, NOT the Valve service.
5. Skip peripherals already in `deviceMap`. For the rest: accept iff
   `[peripheral.name hasPrefix:@"Steam"]` (`hid.m:364`), then
   `nPendingPairs += 1`, create `HIDBLEDevice`, store in map,
   `[centralManager connectPeripheral:peripheral options:nil]` (`hid.m:366-369`).

   Called from: `centralManagerDidUpdateState` PoweredOn (`hid.m:436`), every `hid_enumerate`
   (`hid.m:969`), and app-did-become-active with force (`hid.m:320`).

Path B - scan (`startScan:`, `hid.m:377-399`; `didDiscoverPeripheral`, `hid.m:483-496`):

1. `[centralManager scanForPeripheralsWithServices:nil options:nil]` - **no service filter**. Comment
   (`hid.m:438-441`): the Valve service "doesn't currently fit in the base advertising packet", so
   filtering on it would not work.
2. Scan is ref-counted (`nPendingScans`); a timed scan stops itself after `duration` seconds via
   `dispatch_after` on the main queue (`hid.m:393-398`).
3. Started for **20 s** at power-on only if path A found zero devices (`hid.m:436-443`), and for
   20 s on every app-did-become-active (`hid.m:318-322`). Public API `SDL_hid_ble_scan(bool)` ->
   `hid_ble_scan` starts an untimed scan / stops it (`hid.m:882-893`).
   Comment on why not to scan continuously (`hid.m:431-435`): battery, interferes with other
   people's pairing, "may also trigger firmware weirdness when a device attempts to start the
   pairing sequence multiple times concurrently".
4. Match rule: `advertisementData[CBAdvertisementDataLocalNameKey]` has prefix `@"Steam"`
   (`hid.m:485-488`). Then identical to A.5: `nPendingPairs += 1`, new `HIDBLEDevice`, map,
   `connectPeripheral:options:nil`.

Exact advertised local name of the 2026 controller: **UNKNOWN** from SDL (only the prefix "Steam").

### 1.5 Connect -> discover -> subscribe sequence (ordering matters)

1. `centralManager:didConnectPeripheral:` -> `steamController.connected = YES; nPendingPairs -= 1`
   (`hid.m:469-474`).
2. The `connected` setter calls `[_bleSteamController discoverServices:nil]` (`hid.m:576-587`).
3. `peripheral:didDiscoverServices:` -> for the service equal to `VALVE_SERVICE` only:
   `[peripheral discoverCharacteristics:nil forService:service]` (`hid.m:713-723`).
4. `peripheral:didDiscoverCharacteristicsForService:` -> classify each characteristic as in 1.1/1.3;
   for `VALVE_REPORT_CHAR` additionally `discoverDescriptorsForCharacteristic:` (result ignored)
   (`hid.m:737-788`). **No `setNotifyValue:` here.**
5. Notification subscription is requested from the *consumer side*:
   - Every `hid_enumerate()` pass, for a device that is not yet `ready` but has an input char
     (`hid.m:979-989`):
     ```objc
     // attempt to register for input reports. this call will silently fail
     // until the pairing finalizes with user acceptance. oh, apple.
     [device.bleSteamController setNotifyValue:YES forCharacteristic:device.bleCharacteristicInput];
     ```
     i.e. `setNotifyValue:YES` is **re-issued repeatedly** until the first value arrives. (SDL's
     generic discovery polls roughly every 3000 ms, `src/hidapi/SDL_hidapi.c:332`; INFERRED that
     this is the cadence on iOS.)
   - Again in `hid_open_path` (`hid.m:919-920`).
   - `hid_close` calls `setNotifyValue:NO` (`hid.m:1068-1071`).
6. `ready` becomes YES on the **first `didUpdateValueForCharacteristic:` of any characteristic**
   (`hid.m:794-805`): "receiving an input report is the final indicator that the user accepted a
   pairing request and that we successfully established notification. CoreBluetooth has no
   notification of the pairing acknowledgement". At that moment the ring buffer is allocated with
   element size `report_length`, and `nPendingPairs -= 1` again.
7. A device is only enumerated (visible to the driver) when
   `peripheral.state == CBPeripheralStateConnected && connected && ready` (`hid.m:979-980`).
   Comment (`hid.m:973-978`): handing out a half-paired device makes later setup "fail in
   unusual/silent ways and we can actually corrupt the BLE stack for the entire system".
8. Device path = `peripheral.identifier.UUIDString` (`hid.m:955`); `hid_open_path` matches on it
   (`hid.m:913`).

There is **no explicit pairing/bonding, MTU, or connection-parameter code**. INFERRED: the Valve
characteristics require an encrypted link, so iOS raises its own pairing prompt on first access and
`setNotifyValue:` silently no-ops until the user accepts; hence the retry loop in step 5.
ATT MTU needed for a 45-byte notification is >= 48; SDL relies on iOS's automatic MTU exchange
(INFERRED).

SURPRISE (likely SDL bug, harmless to us): `nPendingPairs` is incremented once (discover/retrieve)
but decremented twice (didConnect `hid.m:473`, first value `hid.m:804`), so it goes negative.

Disconnect handling:
- `didDisconnectPeripheral` -> `[device onDisconnect]` (connected=NO, ready=NO, free ring buffer) and
  remove from map (`hid.m:498-506`, `564-574`). **No automatic reconnect call**; reconnection only
  happens through the next path-A poll or a scan.
- `didFailToConnectPeripheral` -> remove from map, `nPendingPairs -= 1` (`hid.m:476-481`).
- App resign-active: unless a pairing is pending, every device gets `onDisconnect` +
  `cancelPeripheralConnection:` and the map is cleared (`hid.m:297-313`). App did-become-active:
  forced path A + 20 s scan (`hid.m:318-322`).

### 1.6 Input reports: ring buffer and framing

```c
#define RingBuffer_nElem    256
typedef struct {
	int _first, _last;
	int _cbElem;
	uint8_t *_data;
	pthread_mutex_t accessLock;
} RingBuffer;
```
(`hid.m:117-124`)

- Fixed-size elements (`_cbElem` = `report_length`), 256 slots, `_first == -1` means empty.
- Writer (`RingBuffer_write`, `hid.m:156-178`): copies exactly `_cbElem` bytes; if the buffer becomes
  full it advances `_first` (drops the **oldest** report) and returns false -> rate-limited log
  "HIDBLE: input report buffer overflow" (`hid.m:814-822`). Effective capacity 255.
- Reader (`RingBuffer_read`, `hid.m:180-201`): pops oldest.
- Both sides take `accessLock` (pthread mutex).

Receive path (`hid.m:807-823`), runs on the BLE serial queue:

```objc
if ( [characteristic.UUID isEqual:_bleCharacteristicInput.UUID] )
{
    NSData *data = [characteristic value];
    if ( _inputReports && data.length != _inputReports->_cbElem )
    {
        NSLog( @"HIDBLE: incoming data is %lu bytes should be exactly %d", (unsigned long)data.length, _inputReports->_cbElem );
    }
    if ( !RingBuffer_write( _inputReports, (const uint8_t *)data.bytes ) )
```

SURPRISE: a length mismatch is only logged; `_cbElem` bytes are still `memcpy`'d from `data.bytes`
(over-read if the notification is shorter than 45). SDL therefore assumes Triton BLE notifications
are **always exactly 45 bytes**. Whether the firmware sends shorter notifications when the IMU is
off: **UNKNOWN** from SDL. Our implementation must length-check.

Read path (`hid_read` -> `hid_read_timeout(...,0)` -> `read_input_report:`, `hid.m:589-597`,
`1106-1136`), runs on the caller's (SDL joystick) thread, strictly non-blocking:

```objc
- (size_t)read_input_report:(uint8_t *)dst
{
	if ( RingBuffer_read( _inputReports, dst+1 ) )
	{
		*dst = self.report_id;
		return _inputReports->_cbElem + 1;
	}
	return 0;
}
```

**The GATT notification value does NOT contain the HID report ID.** hid.m prepends the synthetic
`report_id` (0x45 or 0x47 for Triton, 0x03 for D0G) so that the buffer handed to the driver is
`[report_id][45 bytes]` = 46 bytes. All driver-side offsets are therefore "+1" relative to the raw
BLE value. (No check against the caller's buffer length; the driver passes a 64-byte buffer,
`SDL_hidapi_steam_triton.c:515-516`.)

### 1.7 Output reports (`hid_write` -> `send_report:length:`, `hid.m:599-618`, `1054-1062`)

```objc
if ( self.pid == D0G_BLE2_PID )
{
    [_bleSteamController writeValue:[NSData dataWithBytes:data length:length] forCharacteristic:_bleCharacteristicReport type:CBCharacteristicWriteWithResponse];
    return (int)length;
}

// We need to look up the correct characteristic for this output report
if ( length > 0 )
{
    CBCharacteristic *aChar = [_outputReports objectForKey:[NSNumber numberWithInt:data[0]]];
    if ( aChar != nil )
    {
        [_bleSteamController writeValue:[NSData dataWithBytes:&data[1] length:(length - 1)] forCharacteristic:aChar type:CBCharacteristicWriteWithResponse];
        return (int)length;
    }
}
return -1;
```

For Triton: `data[0]` (report ID, >= 0x80) selects the characteristic (`100F6C{id+0x35}`), and the
value written is `data[1..length-1]` - **report ID stripped**, **write WITH response**.

### 1.8 Feature reports

Send (`hid_send_feature_report` -> `send_feature_report:length:`, `hid.m:620-661`, `1078-1086`):

```c
typedef struct
{
	uint8_t		segmentHeader;
	uint8_t		featureReportMessageID;
	uint8_t		length;
	uint8_t		settingIdentifier;
	union {
		uint16_t	usPayload;
		uint32_t	uPayload;
		uint64_t	ulPayload;
		uint8_t		ucPayload[15];
	};
} bluetoothSegment;

typedef struct {
	uint8_t		id;
	bluetoothSegment segment;
} hidFeatureReport;
```
(`hid.m:89-110`, `#pragma pack(push,1)`)

```objc
// fire-and-forget - we are going to not wait for the response here because all Steam Controller BLE send_feature_report's are ignored,
//  except errors.
[_bleSteamController writeValue:[NSData dataWithBytes:&report->segment length:MIN(length, 64)] forCharacteristic:_bleCharacteristicReport type:CBCharacteristicWriteWithResponse];

// pretend we received a result anybody cares about
return (int)length;
```
(`hid.m:632-638`)

- Characteristic: `VALVE_REPORT_CHAR` = `100F6C34-1735-4313-B402-38567131E5F3`, **write with
  response**, result not awaited.
- Value = caller buffer starting at byte 1 (the HID report-ID byte `data[0]` is skipped), length
  `MIN(length, 64)`.
- **hid.m itself does NO segmentation.** The `segmentHeader` field name is a leftover of the 2015
  controller, whose *driver* (not hid.m) builds 20-byte segments (section 5.1).
- For Triton the driver passes a 64-byte buffer `[0x01][63-byte FeatureReportMsg]`
  (section 3.1), so the bytes written to `6C34` start directly with the message type
  (`0x87 ...`): **no segment header, no report ID on the wire.**

SURPRISE (off-by-one in current SDL): the value starts at `data+1` but its length is the *full*
`length` (64), so SDL writes `data[1..64]` = 63 valid bytes + 1 byte read past the end of the
driver's 64-byte stack buffer. Wire length as sent by SDL = **64 bytes**; the last byte is garbage.
Whether the controller requires the full padded length or accepts a short write (e.g. just
`87 06 09 00 00 30 18 00`): **UNKNOWN** from SDL. Recommended for us: send 63 bytes
(zero-padded message), which is what SDL evidently intended, unless the Android reference shows
otherwise.

Get (`hid_get_feature_report` -> `get_feature_report:into:length:`, `hid.m:663-709`, `1088-1098`):

- `readValueForCharacteristic:` on the same `6C34` characteristic, then busy-wait:
  `while (_connected && state == Waiting) process_pending_events();` where
  `process_pending_events` spins `CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.001, FALSE)`
  (`hid.m:512-520`). The completion flag is set from the BLE serial queue in
  `didUpdateValueForCharacteristic:` (`hid.m:824-836`). No timeout other than disconnect.
- Result framing: if the first byte of the characteristic value equals `buffer[0]` (the requested
  report ID) it is copied as-is; otherwise it is copied to `buffer+1` and the count is +1
  (`hid.m:679-695`).
- The Triton driver **never calls get_feature_report** (no reads anywhere in
  `SDL_hidapi_steam_triton.c`).

### 1.9 Threading model summary

| Context | What runs there |
|---|---|
| `com.valvesoftware.steamcontroller.ble` serial queue (HIGH priority target) | all `CBCentralManagerDelegate` + `CBPeripheralDelegate` callbacks; ring-buffer writes; feature-read completion |
| Caller thread (SDL joystick update thread / rumble thread) | `hid_enumerate`, `hid_open_path`, `hid_read*` (ring-buffer pop, never blocks), `hid_write`, `hid_send_feature_report` (fire and forget), `hid_get_feature_report` (spins) |
| Main queue | only the `dispatch_after` that stops a timed scan |

Shared state protection: ring buffer has a mutex; `_featureReport`, wait-state ivars, `connected`,
`ready`, `nPendingPairs` are unsynchronised (`nonatomic` properties). `onDisconnect` frees the ring
buffer without taking its lock (`hid.m:564-574`) - a race SDL tolerates; do not copy.

Misc hidapi facts: `hid_open(vid,pid,serial)` returns NULL (only `hid_open_path` works,
`hid.m:895-898`); product string `L"Steam Controller"`, manufacturer `L"Valve Corporation"`, serial
`L"12345"` (`hid.m:1009-1028`); `hid_get_report_descriptor` and `hid_get_input_report` return -1.

Info.plist: SDL's iOS notes ask for `NSBluetoothPeripheralUsageDescription`
(`docs/README-ios.md:248`); modern iOS needs `NSBluetoothAlwaysUsageDescription` (INFERRED - relevant
because inside LiveContainer the *host* app's Info.plist decides this).

---

## 2. Triton input reports (`SDL_hidapi_steam_triton.c` + `steam/controller_structs.h`)

### 2.1 Report IDs (verbatim, `controller_structs.h:550-567`)

```c
// Triton and derivatives do not use the ValveInReport_t structure

enum ETritonReportIDTypes
{
    ID_TRITON_CONTROLLER_STATE	= 0x42,
    ID_TRITON_BATTERY_STATUS	= 0x43,
    ID_TRITON_CONTROLLER_STATE_BLE = 0x45,
    ID_TRITON_WIRELESS_STATUS_X = 0x46,
    ID_TRITON_CONTROLLER_STATE_TIMESTAMP = 0x47,

    ID_TRITON_WIRELESS_STATUS   = 0x79,
};

enum ETritonWirelessState
{
    k_ETritonWirelessStateDisconnect = 1,
	k_ETritonWirelessStateConnect = 2,
};
```

Dispatch on `data[0]` (`SDL_hidapi_steam_triton.c:531-572`):

| `data[0]` | Payload struct at `&data[1]` | Min total length `r` | Handler |
|---|---|---|---|
| 0x42 (USB / dongle) or 0x45 (BLE) | `TritonMTUNoQuat_t` (45 B) | 46 | `HandleState` |
| 0x47 ("Ibex" timestamp packet) | `TritonMTUNoQuat32TS_t` (45 B) | 46 | `HandleState_Timestamp` |
| 0x43 | `TritonBatteryStatus_t` (14 B) | 15 | battery |
| 0x46 or 0x79 | `TritonWirelessStatus_t` (1 B) | 2 | dongle connect/disconnect |

0x42 and 0x45 are parsed **identically** - the only USB-vs-BLE difference in the state report is the
ID byte. Reports are read with `SDL_hid_read(device->dev, data, 64)` (`:515-516`).

### 2.2 Structs (verbatim; file has `#pragma pack(1)` at `controller_structs.h:24`)

`controller_structs.h:569-607`:
```c
typedef struct
{
    uint32_t timestamp;
    short sAccelX;
    short sAccelY;
    short sAccelZ;

    short sGyroX;
    short sGyroY;
    short sGyroZ;

    short sGyroQuatW;
    short sGyroQuatX;
    short sGyroQuatY;
    short sGyroQuatZ;
} TritonMTUIMU_t;

typedef struct {
	uint32_t timestamp;
	short sAccelX;
	short sAccelY;
	short sAccelZ;

	short sGyroX;
	short sGyroY;
	short sGyroZ;
} TritonMTUIMUNoQuat_t;

typedef struct
{
    uint16_t timestamp;
    short sAccelX;
    short sAccelY;
    short sAccelZ;

    short sGyroX;
    short sGyroY;
    short sGyroZ;
} TritonMTUIMUNoQuat32usTS_t;
```

`controller_structs.h:631-650` (the one used for 0x42 / 0x45):
```c
typedef struct {
	uint8_t seq_num;
	uint32_t buttons;
	short sTriggerLeft;
	short sTriggerRight;

	short sLeftStickX;
	short sLeftStickY;
	short sRightStickX;
	short sRightStickY;

	short sLeftPadX;
	short sLeftPadY;
	unsigned short unPressureLeft;

	short sRightPadX;
	short sRightPadY;
	unsigned short unPressureRight;
	TritonMTUIMUNoQuat_t imu;
} TritonMTUNoQuat_t;
```

`controller_structs.h:652-676` (the one used for 0x47):
```c
// New Ibex packet that adds a timestamp to the trackpad sampling
// and reduces the size of the IMU timestamp.  Timestamps are now 16 bits
typedef struct
{
    uint8_t seq_num;
    uint32_t buttons;
    short sTriggerLeft;
    short sTriggerRight;

    short sLeftStickX;
    short sLeftStickY;
    short sRightStickX;
    short sRightStickY;

    unsigned short unTrackpadTimestamp;
    short sLeftPadX;
    short sLeftPadY;
    unsigned short unPressureLeft;

    short sRightPadX;
    short sRightPadY;
    unsigned short unPressureRight;

    TritonMTUIMUNoQuat32usTS_t imu;
} TritonMTUNoQuat32TS_t;
```

`TritonMTUFull_t` (`controller_structs.h:609-629`, same as `TritonMTUNoQuat_t` but with
`TritonMTUIMU_t imu` incl. quaternion, 53 bytes) is defined but **not referenced by the driver**.

`controller_structs.h:678-702`:
```c
enum EChargeState
{
    k_EChargeStateReset,
    k_EChargeStateDischarging,
    k_EChargeStateCharging,
    k_EChargeStateSrcValidate,
    k_EChargeStateChargingDone,
};

typedef struct
{
    unsigned char ucChargeState; // EChargeState
    unsigned char ucBatteryLevel;
    unsigned short sBatteryVoltage;
    unsigned short sSystemVoltage;
    unsigned short sInputVoltage;
    unsigned short sCurrent;
    unsigned short sInputCurrent;
    unsigned short sTemperature;
} TritonBatteryStatus_t;

typedef struct
{
    unsigned char state;
} TritonWirelessStatus_t;
```
Battery: `ucBatteryLevel` is passed straight to `SDL_SendJoystickPowerInfo` as percent; charge
state 1=discharging, 2=charging, 4=charged, others unknown (`SDL_hidapi_steam_triton.c:366-388`).
Units of the voltage/current/temperature fields: **UNKNOWN** (unused).

### 2.3 Byte offsets (verified)

I verified every offset/size below with `_Static_assert` + `offsetof` on verbatim copies of the
packed structs (clang `-fsyntax-only`; nothing from refs was built or run).
Endianness: the driver casts the byte buffer to the packed struct with no byte swapping
(`SDL_hidapi_steam_triton.c:541,553`), so every multi-byte field is **little-endian** (INFERRED
from "works on LE hosts"; consistent with all other references).

Two offset columns: **raw** = offset inside the 45-byte BLE notification value (what our
CoreBluetooth code sees); **+ID** = offset in the hid_read buffer where byte 0 is the report ID
(what SDL's driver and the USB references see).

Report 0x42 (USB) / 0x45 (BLE) - `TritonMTUNoQuat_t`, 45 bytes (46 with ID):

| Field | Type | raw | +ID |
|---|---|---|---|
| seq_num | u8 | 0 | 1 |
| buttons | u32 LE | 1..4 | 2..5 |
| sTriggerLeft | i16 LE | 5 | 6 |
| sTriggerRight | i16 LE | 7 | 8 |
| sLeftStickX | i16 LE | 9 | 10 |
| sLeftStickY | i16 LE | 11 | 12 |
| sRightStickX | i16 LE | 13 | 14 |
| sRightStickY | i16 LE | 15 | 16 |
| sLeftPadX | i16 LE | 17 | 18 |
| sLeftPadY | i16 LE | 19 | 20 |
| unPressureLeft | u16 LE | 21 | 22 |
| sRightPadX | i16 LE | 23 | 24 |
| sRightPadY | i16 LE | 25 | 26 |
| unPressureRight | u16 LE | 27 | 28 |
| imu.timestamp | **u32 LE** | 29..32 | **30..33** |
| imu.sAccelX / Y / Z | i16 LE | 33 / 35 / 37 | **34 / 36 / 38** |
| imu.sGyroX / Y / Z | i16 LE | 39 / 41 / 43 | **40 / 42 / 44** |

Report 0x47 - `TritonMTUNoQuat32TS_t`, 45 bytes (46 with ID):

| Field | Type | raw | +ID |
|---|---|---|---|
| seq_num | u8 | 0 | 1 |
| buttons | u32 LE | 1..4 | 2..5 |
| sTriggerLeft / Right | i16 LE | 5 / 7 | 6 / 8 |
| sLeftStickX / Y | i16 LE | 9 / 11 | 10 / 12 |
| sRightStickX / Y | i16 LE | 13 / 15 | 14 / 16 |
| **unTrackpadTimestamp** | u16 LE | 17 | 18 |
| sLeftPadX / Y | i16 LE | 19 / 21 | 20 / 22 |
| unPressureLeft | u16 LE | 23 | 24 |
| sRightPadX / Y | i16 LE | 25 / 27 | 26 / 28 |
| unPressureRight | u16 LE | 29 | 30 |
| imu.timestamp | **u16 LE** | 31..32 | **32..33** |
| imu.sAccelX / Y / Z | i16 LE | 33 / 35 / 37 | 34 / 36 / 38 |
| imu.sGyroX / Y / Z | i16 LE | 39 / 41 / 43 | 40 / 42 / 44 |

Useful invariant: accel and gyro sit at the **same** offsets in both formats; everything up to and
including the sticks (raw 0..16) is identical (that is why the driver casts the 0x47 struct to
`TritonMTUNoQuat_t` for the common part, `SDL_hidapi_steam_triton.c:157-159,316`). Only the pads,
pressures and the IMU timestamp differ.

`seq_num`: not used by SDL. `unTrackpadTimestamp`: not used by SDL; unit **UNKNOWN**.

### 2.4 Button bits (verbatim, `SDL_hidapi_steam_triton.c:61-101`)

```c
typedef enum
{

    TRITON_LBUTTON_A            = 0x00000001,
    TRITON_LBUTTON_B            = 0x00000002,
    TRITON_LBUTTON_X            = 0x00000004,
    TRITON_LBUTTON_Y            = 0x00000008,

    TRITON_HBUTTON_QAM          = 0x00000010,
    TRITON_LBUTTON_R3           = 0x00000020,
    TRITON_LBUTTON_VIEW         = 0x00000040,
    TRITON_HBUTTON_R4           = 0x00000080,

    TRITON_LBUTTON_R5           = 0x00000100,
    TRITON_LBUTTON_R            = 0x00000200,
    TRITON_LBUTTON_DPAD_DOWN    = 0x00000400,
    TRITON_LBUTTON_DPAD_RIGHT   = 0x00000800,

    TRITON_LBUTTON_DPAD_LEFT    = 0x00001000,
    TRITON_LBUTTON_DPAD_UP      = 0x00002000,
    TRITON_LBUTTON_MENU         = 0x00004000,
    TRITON_LBUTTON_L3           = 0x00008000,

    TRITON_LBUTTON_STEAM        = 0x00010000,
    TRITON_HBUTTON_L4           = 0x00020000,
    TRITON_LBUTTON_L5           = 0x00040000,
    TRITON_LBUTTON_L            = 0x00080000,

    TRITON_RIGHT_JOYSTICK_TOUCH = 0x00100000,
    TRITON_RIGHT_TOUCHPAD_TOUCH = 0x00200000,
    TRITON_RIGHT_TOUCHPAD_CLICK = 0x00400000,
    TRITON_RIGHT_TRIGGER_CLICK  = 0x00800000,

    TRITON_LEFT_JOYSTICK_TOUCH  = 0x01000000,
    TRITON_LEFT_TOUCHPAD_TOUCH  = 0x02000000,
    TRITON_LEFT_TOUCHPAD_CLICK  = 0x04000000,
    TRITON_LEFT_TRIGGER_CLICK   = 0x08000000,

    TRITON_RIGHT_GRIP_TOUCH     = 0x10000000,
    TRITON_LEFT_GRIP_TOUCH      = 0x20000000,
} TritonButtons;
```
Bits 0x40000000 and 0x80000000: undefined in SDL (**UNKNOWN**).

Mapping to SDL (`SDL_hidapi_steam_triton.c:161-232`; SDL joystick button indices from
`:47-59` and `include/SDL3/SDL_gamepad.h:181-191`):

| Mask | SDL joystick button index | SDL meaning |
|---|---|---|
| 0x00000001 A | 0 | SOUTH |
| 0x00000002 B | 1 | EAST |
| 0x00000004 X | 2 | WEST |
| 0x00000008 Y | 3 | NORTH |
| 0x00004000 MENU | 4 | BACK |
| 0x00010000 STEAM | 5 | GUIDE |
| 0x00000040 VIEW | 6 | START |
| 0x00008000 L3 | 7 | LEFT_STICK |
| 0x00000020 R3 | 8 | RIGHT_STICK |
| 0x00080000 L | 9 | LEFT_SHOULDER |
| 0x00000200 R | 10 | RIGHT_SHOULDER |
| 0x00000010 QAM | 11 | misc1 |
| 0x00000080 R4 | 12 | paddle1 (RIGHT_PADDLE1) |
| 0x00020000 L4 | 13 | paddle2 (LEFT_PADDLE1) |
| 0x00000100 R5 | 14 | paddle3 (RIGHT_PADDLE2) |
| 0x00040000 L5 | 15 | paddle4 (LEFT_PADDLE2) |
| 0x00400000 right pad click | 16 | misc2 |
| 0x04000000 left pad click | 17 | touchpad |
| 0x08000000 left trigger click | 18 | misc3 |
| 0x00800000 right trigger click | 19 | misc4 |
| 0x00002000 / 0x00000400 / 0x00001000 / 0x00000800 | hat 0 | D-pad up / down / left / right |
| 0x00100000 / 0x01000000 | capsense | right / left stick touch |
| 0x10000000 / 0x20000000 | capsense | right / left grip touch |
| 0x00200000 / 0x02000000 | (touchpad finger down) | right / left pad touch |

Gamepad mapping string suffix for Triton (`src/joystick/SDL_gamepad.c:1414-1416`):
`"misc1:b11,paddle1:b12,paddle2:b13,paddle3:b14,paddle4:b15,touchpad:b17,misc2:b16,misc3:b18,misc4:b19,type:steam,"`
appended to the standard
`"a:b0,b:b1,back:b4,dpdown:h0.4,dpleft:h0.8,dpright:h0.2,dpup:h0.1,guide:b5,leftshoulder:b9,leftstick:b7,lefttrigger:a4,leftx:a0,lefty:a1,rightshoulder:b10,rightstick:b8,righttrigger:a5,rightx:a2,righty:a3,start:b6,x:b2,y:b3,"` (`:1405`).

SURPRISE / verify on hardware: SDL maps the bit named `MENU` (0x4000) to **BACK** and the bit named
`VIEW` (0x40) to **START** - the opposite of Xbox naming (View=Back, Menu=Start). SDL's intent is
unambiguous in code (`:178-181`) but which physical button carries which bit is **UNKNOWN** from
SDL; cross-check with the Android reference.

### 2.5 Analog fields (`SDL_hidapi_steam_triton.c:237-248`, `261-287`)

| Field | SDL conversion | INFERRED raw meaning |
|---|---|---|
| sTriggerLeft/Right | `(int)v * 2 - 32768` -> SDL axis -32768..32767 | raw 0 (released) .. 32767 (full) |
| sLeftStickX, sRightStickX | passed through | -32768..32767, + = right |
| sLeftStickY, sRightStickY | **negated** (`-v`) | raw + = up (SDL wants + = down) |
| sLeftPadX, sRightPadX | `x / 65536.0f + 0.5f` -> 0..1 | -32768..32767, + = right, 0 = centre |
| sLeftPadY, sRightPadY | `-(float)y / 65536.0f + 0.5f` -> 0..1 (0 = top) | raw + = up |
| unPressureLeft/Right | `p / 32768.0f` | 0..32768 = full pressure |

Pad coordinates are only updated while the corresponding `*_TOUCHPAD_TOUCH` bit is set; on release
the last position is re-sent with down=false.
(Note `-pTritonReport->sLeftStickY` on a `short` of -32768 yields +32768 as int and is then
truncated by SDL's Sint16 axis parameter - clamp in our code.)

### 2.6 IMU: scale, units, timestamp, rate, axis remap  (THE KEY SECTION)

Code, 0x42/0x45 path (`SDL_hidapi_steam_triton.c:289-305`):

```c
if (ctx->report_sensors && pTritonReport->imu.timestamp != ctx->last_sensor_tick32) {
    Uint32 delta_us = (pTritonReport->imu.timestamp - ctx->last_sensor_tick32);

    ctx->sensor_timestamp_ns += SDL_US_TO_NS(delta_us);

    values[0] = (pTritonReport->imu.sGyroX / 32768.0f) * (2000.0f * (SDL_PI_F / 180.0f));
    values[1] = (pTritonReport->imu.sGyroZ / 32768.0f) * (2000.0f * (SDL_PI_F / 180.0f));
    values[2] = (-pTritonReport->imu.sGyroY / 32768.0f) * (2000.0f * (SDL_PI_F / 180.0f));
    SDL_SendJoystickSensor(timestamp, joystick, SDL_SENSOR_GYRO, ctx->sensor_timestamp_ns, values, 3);

    values[0] = (pTritonReport->imu.sAccelX / 32768.0f) * 2.0f * SDL_STANDARD_GRAVITY;
    values[1] = (pTritonReport->imu.sAccelZ / 32768.0f) * 2.0f * SDL_STANDARD_GRAVITY;
    values[2] = (-pTritonReport->imu.sAccelY / 32768.0f) * 2.0f * SDL_STANDARD_GRAVITY;
    SDL_SendJoystickSensor(timestamp, joystick, SDL_SENSOR_ACCEL, ctx->sensor_timestamp_ns, values, 3);

    ctx->last_sensor_tick32 = pTritonReport->imu.timestamp;
}
```

Code, 0x47 path (`SDL_hidapi_steam_triton.c:346-363`) - identical scaling and remap, different
timestamp handling:

```c
if (ctx->report_sensors && pTritonReport->imu.timestamp != ctx->last_sensor_tick16) {
    // The timestamp is in units of 32 microseconds
    Uint32 delta_us = (Uint32)(pTritonReport->imu.timestamp - ctx->last_sensor_tick16) * 32;
```

#### Gyro scale

- Full scale **+-2000 deg/s** over the int16 range (divisor 32768).
- 1 count = 2000/32768 = **0.06103515625 deg/s** = **1.0652644e-3 rad/s**
  (= 0.06103515625 * pi/180; full scale +-34.9066 rad/s). `SDL_PI_F = 3.14159265358979...F`
  (`include/SDL3/SDL_stdinc.h:4706`).
- SDL sensor output unit: rad/s.
- No bias/calibration applied by the driver.

#### Accel scale

- Full scale **+-2 g** over the int16 range.
- 1 count = 2/32768 g = **1/16384 g = 6.103515625e-5 g** = **5.9855042e-4 m/s^2**
  (`SDL_STANDARD_GRAVITY = 9.80665f`, `include/SDL3/SDL_sensor.h:76`). 1 g = 16384 counts.
- SDL sensor output unit: m/s^2, gravity included.

These are literally the same constants as the Steam Deck driver
(`SDL_hidapi_steamdeck.c:250-257`) and the 2015 controller driver (`SDL_hidapi_steam.c:1522-1529`).
They are the values Valve-contributed code uses; SDL contains no datasheet reference for the Triton
IMU part, so "+-2000 dps / +-2 g" is **as coded, not independently confirmed** (sanity check on
hardware: at rest |accel| should be ~16384 counts).

#### Axis remap (identical for gyro and accel)

```
SDL.x =  raw.X
SDL.y =  raw.Z
SDL.z = -raw.Y
```

SDL's sensor frame (`include/SDL3/SDL_sensor.h:98-123`), for "game controllers held in front of
you": `-X ... +X : left ... right`, `-Y ... +Y : bottom ... top`, `-Z ... +Z : farther ... closer`;
gyro `values[0]` = pitch (about X), `values[1]` = yaw (about Y), `values[2]` = roll (about Z),
"positive in the counter-clockwise direction ... an observer looking from a positive location on one
of the axes would see positive rotation on that axis when it appeared to be rotating
counter-clockwise" (right-hand rule); accelerometer at rest reads `+SDL_STANDARD_GRAVITY` on +Y.

INFERRED from remap + SDL convention - the controller's **raw** IMU frame is right-handed:

| raw axis | physical direction (controller held normally, facing the screen) |
|---|---|
| raw +X | to the player's right |
| raw +Y | away from the player / toward the screen ("farther") |
| raw +Z | up (out of the top face) |

INFERRED consequences (handy hardware checks):
- Controller lying flat, face up, at rest: raw accel ~ (0, 0, **+16384**).
- raw gyro X > 0: pitch "nose up" (the far edge, the one toward the screen, lifting).
- raw gyro Z > 0: yaw to the left (counter-clockwise seen from above).
- raw gyro Y > 0: roll clockwise as seen by the player (right side dipping) [SDL roll = -raw.Y].

Comparison with the other Valve drivers in SDL:

| Driver | gyro (x,y,z) = | accel (x,y,z) = | cite |
|---|---|---|---|
| Triton (2026) | ( gX, gZ, **-gY** ) | ( aX, aZ, -aY ) | `SDL_hidapi_steam_triton.c:294-301` |
| Steam Deck | ( gX, gZ, **-gY** ) | ( aX, aZ, -aY ) | `SDL_hidapi_steamdeck.c:250-257` |
| Steam Controller 2015 | ( gX, gZ, **+gY** ) | ( aX, aZ, -aY ) | `SDL_hidapi_steam.c:1522-1529` |
| HORI Steam | (-g[16..17], -g[12..13], -g[14..15]) at 2048 dps FS | 8 g FS | `SDL_hidapi_steam_hori.c:298-310` |

Triton == Deck exactly. The 2015 driver does not negate gyro Y (so do not copy the legacy remap).

#### IMU timestamp

| Report | Field | Unit per SDL | Wrap |
|---|---|---|---|
| 0x42 / 0x45 | u32 LE | **1 microsecond** - INFERRED from code: the raw delta is named `delta_us` and fed to `SDL_US_TO_NS` unscaled (`:290-292`); there is no explanatory comment | 2^32 us ~ 71.6 min; `Uint32` subtraction wraps correctly |
| 0x47 | u16 LE | **32 microseconds** - explicit comment "The timestamp is in units of 32 microseconds" (`:347`); struct is literally named `TritonMTUIMUNoQuat32usTS_t` | 65536 * 32 us = 2.097 s |

SURPRISE (SDL bug on the 0x47 path): `(Uint32)(pTritonReport->imu.timestamp - ctx->last_sensor_tick16) * 32`
subtracts two `Uint16` values after integer promotion to `int`; on wrap-around (every ~2.1 s) the
difference is negative and the cast yields a delta of ~4.29e9 us (~71.5 minutes). Correct form for
us: `(uint16_t)(ts - last) * 32u`.

Other timestamp behaviour: the sensor timeline is an accumulated sum of deltas starting from 0 (the
first delta equals the raw first timestamp because `last_sensor_tick*` starts at 0 -
`SDL_calloc`'d context, `:472`). A report whose IMU timestamp equals the previous one is **not**
forwarded as a new sensor sample (de-duplication of repeated IMU data, `:289,346`).

#### Sensor update rate

```c
// Always 1kHz according to USB descriptor, but actually about 4 ms.
#define TRITON_SENSOR_UPDATE_INTERVAL_US 4032
```
(`SDL_hidapi_steam_triton.c:41-42`) -> advertised rate `1000000.0f / 4032` = **248.016 Hz**
(`:578,587-588`). Same constant for USB and BLE; the actual BLE notification rate is **UNKNOWN**
from SDL (hid.m imposes none). Consistency check for the timestamp unit: at ~4032 us per sample, a
1 us tick gives deltas ~4032; a 32 us tick (0x47) gives ~126.

#### Quaternion

Not delivered in the reports SDL parses (the "NoQuat" structs). SDL never sets
`SETTING_GYRO_MODE_SEND_ORIENTATION`. Quaternion scale: **UNKNOWN**.

---

## 3. Host -> controller commands

### 3.1 Feature report framing and the settings message

`controller_structs.h:26-53` (packed):
```c
#define HID_FEATURE_REPORT_BYTES 64

// Header for all host <==> target messages
typedef struct
{
	unsigned char type;
	unsigned char length;
} FeatureReportHeader;

// Generic controller settings structure
typedef struct
{
	unsigned char settingNum;
	unsigned short settingValue;
} ControllerSetting;
...
typedef struct
{
	ControllerSetting settings[ ( HID_FEATURE_REPORT_BYTES - sizeof( FeatureReportHeader ) ) / sizeof( ControllerSetting ) ];
} MsgSetSettingsValues, MsgGetSettingsValues, MsgGetSettingsDefaults, MsgGetSettingsMaxs;
```
`sizeof(ControllerSetting) == 3` (u8 number, u16 LE value); max 20 settings per message.

Constants (`controller_constants.h`): `ID_SET_SETTINGS_VALUES = 0x87` (`:64`);
`SETTING_LIZARD_MODE` = **9 = 0x09** (10th enumerator, `:432`); `SETTING_IMU_MODE` = **48 = 0x30**
(`:479`, 9th entry of the "// 40" block starting at `:471`);
`SETTING_STEAM_WATCHDOG_ENABLE` = 71 = 0x47 (`:508`, not used by the Triton driver);
`LIZARD_MODE_OFF = 0`, `LIZARD_MODE_ON = 1` (`:414-418`); IMU mode bits (`:535-544`):

```c
typedef enum
{
	SETTING_GYRO_MODE_OFF				= 0x0000,
	SETTING_GYRO_MODE_STEERING			= 0x0001,
	SETTING_GYRO_MODE_TILT				= 0x0002,
	SETTING_GYRO_MODE_SEND_ORIENTATION	= 0x0004,
	SETTING_GYRO_MODE_SEND_RAW_ACCEL	= 0x0008,
	SETTING_GYRO_MODE_SEND_RAW_GYRO		= 0x0010,
} SettingGyroMode;
```

Triton buffer layout: `Uint8 buffer[HID_FEATURE_REPORT_BYTES] = { 1 };` and the message starts at
`buffer + 1` (`SDL_hidapi_steam_triton.c:135-136`, `680-681`). So:

- **Feature report ID = 0x01**, total buffer **64 bytes** (ID + 63 message bytes), rest zero.
- Contrast: Deck uses a 65-byte buffer with report ID 0 (`SDL_hidapi_steamdeck.c:98`); the 2015
  controller uses 65 bytes with ID 0 on USB (`SDL_hidapi_steam.c:443-456`).

### 3.2 Disable lizard mode + enable IMU: `MaintainTritonState` (verbatim, `:130-155`)

```c
static bool MaintainTritonState(SDL_HIDAPI_Device *device)
{
    SDL_DriverSteamTriton_Context *ctx = (SDL_DriverSteamTriton_Context *)device->context;

    int rc;
    Uint8 buffer[HID_FEATURE_REPORT_BYTES] = { 1 };
    FeatureReportMsg *msg = (FeatureReportMsg *)(buffer + 1);

    msg->header.type = ID_SET_SETTINGS_VALUES;
    msg->header.length = 1 * sizeof(ControllerSetting);
    msg->payload.setSettingsValues.settings[0].settingNum = SETTING_LIZARD_MODE;
    msg->payload.setSettingsValues.settings[0].settingValue = LIZARD_MODE_OFF;

    if (ctx->report_sensors) {
        msg->header.length += 1 * sizeof(ControllerSetting);
        msg->payload.setSettingsValues.settings[1].settingNum = SETTING_IMU_MODE;
        msg->payload.setSettingsValues.settings[1].settingValue = (SETTING_GYRO_MODE_SEND_RAW_ACCEL | SETTING_GYRO_MODE_SEND_RAW_GYRO);
    }

    rc = SDL_hid_send_feature_report(device->dev, buffer, sizeof(buffer));
```

Exact bytes (derived):

| Case | USB feature report (64 B, zero padded) | BLE value written to `100F6C34` by hid.m (report ID stripped) |
|---|---|---|
| lizard off only | `01 87 03 09 00 00` + zeros | `87 03 09 00 00` + zeros |
| lizard off + IMU on | `01 87 06 09 00 00 30 18 00` + zeros | `87 06 09 00 00 30 18 00` + zeros |

**Cadence / ordering** (`:500-505`): sent from `UpdateDevice` only while `ctx->connected` and the
joystick is open, immediately on the first update (`last_maintenance_update == 0`) and then
whenever `>= 3000 ms` have elapsed. It is a keep-alive: "Lizard mode id automatically re-enabled by
watchdog. Nothing to do here." (`CloseJoystick`, `:702-705`) - i.e. the controller reverts to lizard
mode by itself if the host stops refreshing. The watchdog timeout value itself: **UNKNOWN**
(SDL only tells us 3000 ms refresh is sufficient). The IMU setting is re-sent with every refresh
while sensors are enabled.

What the Triton driver does NOT do (unlike Deck / 2015 drivers): no `ID_CLEAR_DIGITAL_MAPPINGS`
(0x81), no `ID_LOAD_DEFAULT_SETTINGS` (0x8E), no trackpad-mode settings, no
`SETTING_STEAM_WATCHDOG_ENABLE`, no attribute query, no response read, no delays/sleeps anywhere.
There is no init handshake at all: `InitDevice` just names the device and marks it connected
(`:468-487`).

### 3.3 IMU on/off: `SetSensorsEnabled` (`:676-700`)

Single-setting message, sent immediately when the app enables/disables sensors, then
`ctx->report_sensors = enabled`:

| | USB | BLE (`6C34`) |
|---|---|---|
| enable | `01 87 03 30 18 00` + zeros | `87 03 30 18 00` + zeros |
| disable | `01 87 03 30 00 00` + zeros | `87 03 30 00 00` + zeros |

Value 0x0018 = `SEND_RAW_ACCEL (0x0008) | SEND_RAW_GYRO (0x0010)`, little-endian `18 00`.
SDL never requests orientation (0x0004), steering or tilt.

### 3.4 Rumble (`:601-624`, structs `controller_structs.h:157-173,224-247`)

```c
// Output Report Haptic Messages for Triton
typedef struct
{
    uint8_t type;
    uint16_t intensity;
    struct
    {
        uint16_t speed;
        int8_t gain;
    } left, right;
} MsgHapticRumble;
#define HID_RUMBLE_OUTPUT_REPORT_BYTES 10
```
```c
msg->report_id = ID_OUT_REPORT_HAPTIC_RUMBLE;
msg->payload.hapticRumble.type = 0;
msg->payload.hapticRumble.intensity = 0;
msg->payload.hapticRumble.left.speed = low_frequency_rumble;
msg->payload.hapticRumble.left.gain = 0;
msg->payload.hapticRumble.right.speed = high_frequency_rumble;
msg->payload.hapticRumble.right.gain = 0;
```

HID output report, 10 bytes including the ID:

| Byte | Field | Value sent by SDL |
|---|---|---|
| 0 | report id | `0x80` |
| 1 | type (u8) | 0 |
| 2..3 | intensity (u16 LE) | 0 |
| 4..5 | left.speed (u16 LE) | SDL low-frequency rumble 0..65535 |
| 6 | left.gain (i8, dB) | 0 |
| 7..8 | right.speed (u16 LE) | SDL high-frequency rumble 0..65535 |
| 9 | right.gain (i8, dB) | 0 |

Over iOS BLE (via 1.7): **9 bytes** `data[1..9]` written with response to the characteristic for
report 0x80 (`100F6CB5-...`, INFERRED UUID).

Timing (`:44-45`, `:507-511`):
```c
// Steam Controller hardware safety timeout is around 50ms, so we resend rumble every 40ms
#define TRITON_RUMBLE_RESEND_INTERVAL_MS 40
```
While either magnitude is non-zero the same packet is re-sent every >= 40 ms from `UpdateDevice`.
Stop = one packet with both speeds 0 (not repeated). Packets go through SDL's rumble thread, which
calls `SDL_hid_write` and then sleeps 10 ms (`src/joystick/hidapi/SDL_hidapi_rumble.c:84,92-93`); a
pending un-sent packet with the same ID/size is overwritten in place rather than queued
(`SDL_hidapi_rumble.c:263-269`).
Meaning of `type` and `intensity` values other than 0: **UNKNOWN**.

### 3.5 Other haptic output reports (pass-through only, `:631-674`)

IDs (`controller_structs.h:224-232`): `0x80` rumble, `0x81` pulse, `0x82` command, `0x83` LFO tone,
`0x84` log sweep, `0x85` script. `SendJoystickEffect` forwards app-built packets if the size
matches exactly (sizes include the ID byte): 0x81 -> 8, 0x82 -> 4, 0x83 -> 10, 0x84 -> 9,
0x85 -> 4 via `SDL_hid_write`; a 64-byte blob is forwarded as a feature report. Payload structs
(packed, after the ID byte):

```c
typedef struct { uint8_t side; uint16_t on_us; uint16_t off_us; uint16_t repeat_count; } MsgHapticPulse;      // 0x81
typedef struct { uint8_t side; uint8_t command; int8_t gain_db; } MsgHapticCommand;                           // 0x82
typedef struct { uint8_t side; int8_t gain_db; uint16_t frequency; uint16_t duration_ms;
                 uint16_t lfo_freq; uint8_t lfo_depth; } MsgHapticLfoTone;                                    // 0x83
typedef struct { uint8_t side; int8_t gain_db; uint16_t duration_ms;
                 struct { uint16_t frequency; } start, end; } MsgHapticLogSweep;                              // 0x84
typedef struct m { uint8_t side; uint8_t script_id; int8_t gain_db; } MsgHapticScript;                        // 0x85
```
(`controller_structs.h:176-222`, reformatted only in whitespace.) Header comment: "Triton and
derivatives utilize output reports for haptic commands. This is a snapshot from Nov 2024 -- things
may change." (`:157-158`). `side` encoding for these structs is not documented next to them; the
Deck-era `MsgTriggerHaptic` comment says `0x01 = L, 0x02 = R, 0x03 = Both` (`:106`) - applying that
to the Triton structs is INFERRED. `command` values presumably `haptic_type_t` (`:86-95`: 0 off,
1 tick, 2 click, 3 tone, 4 rumble, 5 noise, 6 script, 7 log sweep) - INFERRED.

---

## 4. BLE vs USB differences (as SDL sees them)

| Aspect | USB wired (0x1302) / dongle (0x1304, 0x1305) | BLE (0x1303) through hid.m |
|---|---|---|
| State report ID | `0x42` | `0x45` (char `6C7A`) or `0x47` (char `6C7C`) |
| State payload | `TritonMTUNoQuat_t` | same for 0x45; `TritonMTUNoQuat32TS_t` for 0x47 |
| Report ID on the wire | yes (HID) | **no** - hid.m synthesises `data[0]` |
| Offsets in driver buffer | "+ID" column of 2.3 | identical after hid.m prepends the ID; raw GATT value = "+ID" minus 1 |
| Feature report | HID feature report ID `0x01`, 64 bytes | bytes after the ID written to `100F6C34`, with response, not awaited |
| Output (haptic) reports | HID output report, ID first | ID stripped, written with response to `100F6C{ID+0x35}` |
| Battery (0x43) | parsed | never received (char not subscribed) |
| Connection state | dongle: reports 0x46/0x79 with state 1/2; a state report also implies connected (`:534-539`) | device simply appears/disappears in enumeration |
| Segmentation | none | none for Triton (see 5.1 for the 2015 scheme) |
| Driver enabled | hint `SDL_JOYSTICK_HIDAPI_STEAM`, default = `SDL_JOYSTICK_HIDAPI` default | same hint; on iOS the default is **false** (`SDL_hidapijoystick_c.h:62-68`, `hid.m:271`, `include/SDL3/SDL_hints.h:1993-2008`) |

The Triton driver contains **no `is_bluetooth` branch at all**; every difference above lives in
hid.m or in the report-ID switch.

---

## 5. Legacy / sibling drivers (comparison only - do NOT implement for the 2026 controller)

### 5.1 2015 Steam Controller over BLE (`SDL_hidapi_steam.c`)

- Feature messages are chopped by the *driver* into 20-byte segments
  (`MAX_REPORT_SEGMENT_PAYLOAD_SIZE 18`, `MAX_REPORT_SEGMENT_SIZE 20`, `BLE_REPORT_NUMBER 0x03`,
  `:152,178-182`): `[0x03][header][18 payload bytes]`, header = `0x80 | segment# (0..7)`, plus
  `0x40` on the last segment (`:200-208`, `:293-326`). hid.m strips byte 0 and writes the rest to
  `6C34`.
- Responses are read back from `6C34` segment by segment with up to 8 retries
  (`BLE_MAX_READ_RETRIES 8`, `:291,347-396`).
- Init sequence (`ResetSteamController`, `:441-563`): `ID_GET_ATTRIBUTES_VALUES (0x83)` -> read
  response -> `ID_CLEAR_DIGITAL_MAPPINGS (0x81)` -> `ID_LOAD_DEFAULT_SETTINGS (0x8E)` ->
  `ID_SET_SETTINGS_VALUES (0x87)` with `SETTING_WIRELESS_PACKET_VERSION=2`,
  `SETTING_LEFT_TRACKPAD_MODE=TRACKPAD_NONE(7)`, `SETTING_RIGHT_TRACKPAD_MODE=TRACKPAD_NONE`,
  `SETTING_SMOOTH_ABSOLUTE_MOUSE=0`.
- IMU enable uses the same setting/value: `ADD_SETTING(SETTING_IMU_MODE, SETTING_GYRO_MODE_SEND_RAW_ACCEL | SETTING_GYRO_MODE_SEND_RAW_GYRO)` (`:1311`).
- Input is a variable-length chunked BLE packet (`EBLEOptionDataChunksBitmask`,
  `controller_structs.h:533-548`) - entirely different from Triton.
- Sensor timestamps are synthesised from the update interval, not read from the packet (`:1520`).

### 5.2 Steam Deck (`SDL_hidapi_steamdeck.c`)

- Same gyro/accel scale and remap as Triton (`:250-257`); fixed `update_rate_us = 4000` (`:334`).
- Lizard handling is different: `ID_CLEAR_DIGITAL_MAPPINGS` + trackpad settings, re-fed every ~200
  updates (`:95-158`, `:370-374`). Sensors always on.

---

## 6. Comparison against the project notes

Notes under test: "service 100f6c32-1735-4313-b402-38567131e5f3; IMU enable = setting 0x30 value
0x0018; IMU timestamp u32 LE at bytes 30-33 (~16us units); accel i16 LE at 34/36/38; gyro i16 LE at
40/42/44".

| # | Note | SDL says | Verdict |
|---|---|---|---|
| 1 | service `100f6c32-1735-4313-b402-38567131e5f3` | `VALVE_SERVICE @"100F6C32-1735-4313-B402-38567131E5F3"` (`hid.m:77`) | **MATCH** |
| 2 | IMU enable = setting 0x30, value 0x0018 | `SETTING_IMU_MODE` = 48 = 0x30; value `0x0008 | 0x0010` = 0x0018; message `87 03 30 18 00` (or combined with lizard-off: `87 06 09 00 00 30 18 00`) | **MATCH** (note: must be re-sent - SDL refreshes it every 3 s together with lizard-off) |
| 3a | IMU timestamp u32 LE at bytes 30-33 | True for reports 0x42/0x45 **only when byte 0 is the report ID**. In the raw BLE notification value (no ID byte) it is bytes **29-32**. | **MATCH with caveat** (off-by-one risk in a CoreBluetooth implementation) |
| 3b | (same, for the newer packet) | Report 0x47 (char `6C7C`): timestamp is **u16 LE at +ID 32-33 / raw 31-32**, preceded by a new `unTrackpadTimestamp` u16 and with pad fields shifted by 2 | **MISMATCH / missing from notes** |
| 3c | timestamp unit "~16 us" | 0x42/0x45: treated as **1 us** per count (`delta_us` used unscaled, `SDL_hidapi_steam_triton.c:290-292`). 0x47: **32 us** per count (explicit comment `:347`). Nothing in SDL says 16 us. | **MISMATCH** - resolve on hardware: consecutive distinct timestamps should differ by ~4032 (1 us), ~252 (16 us) or ~126 (32 us, 0x47 only) at the ~248 Hz IMU rate |
| 4 | accel i16 LE at 34/36/38 | +ID offsets 34/36/38 in BOTH formats; raw BLE value offsets **33/35/37** | **MATCH with the same ID-byte caveat** |
| 5 | gyro i16 LE at 40/42/44 | +ID offsets 40/42/44 in BOTH formats; raw BLE value offsets **39/41/43** | **MATCH with the same ID-byte caveat** |

Origin of the "~16 us" claim (context, not SDL):
`refs/SteamController-Android/.../parser/SteamControllerState.kt:26` and
`refs/SteamlessController/src/steam/SteamController.h:141` both say "~16us"; SDL's Valve-authored
structs/driver disagree. Treat the unit as unresolved until measured; if only deltas between
consecutive samples are needed, prefer a host clock or the nominal 4032 us interval as a fallback.

---

## 7. Other surprises worth knowing

1. **Apple GameController may already know this controller.** SDL's MFi/GCController backend has
   `IsControllerSteam()` = `[controller.vendorName hasPrefix:@"Steam Controller"]`
   (`src/joystick/apple/SDL_mfijoystick.m:147-153`) and maps such a GCController to
   VID 0x28DE / PID `USB_PRODUCT_VALVE_STEAM_TRITON` (0x1302) (`:490-492`), with the comment "The
   Steam Controller doesn't have a gamepad HID collection, so it isn't seen by IOKit" (`:578-581`).
   So on some Apple OS versions GameController.framework natively exposes a "Steam Controller".
   Which OS versions / transports, and whether it exposes `GCMotion` for it: **UNKNOWN** from SDL.
   Relevant to the tweak: (a) check whether the target iPadOS already surfaces the controller, and
   (b) beware of a duplicate (native + fake) GCController.
2. The Triton driver is registered inside `#ifdef SDL_JOYSTICK_HIDAPI_STEAMDECK`
   (`src/joystick/hidapi/SDL_hidapijoystick.c:76-78`) although its own guard is
   `SDL_JOYSTICK_HIDAPI_STEAM_TRITON` - harmless copy/paste slip.
3. hid.m off-by-one over-read on feature writes (section 1.8), `nPendingPairs` double decrement
   (1.5), unchecked notification length (1.6), single input characteristic (1.3).
4. 0x47 timestamp wrap bug (2.6).
5. hid.m uses **write-with-response for everything**, including 40 ms rumble refreshes.
6. SDL's own GCMotion -> SDL-sensor conversion (useful when we go the other way and synthesise
   `GCMotion` / CoreMotion values) is (`SDL_mfijoystick.m:1159-1168`):
   ```objc
   GCRotationRate rate = motion.rotationRate;
   data[0] = rate.x;
   data[1] = rate.z;
   data[2] = -rate.y;
   ...
   GCAcceleration accel = motion.acceleration;
   data[0] = -accel.x * SDL_STANDARD_GRAVITY;
   data[1] = -accel.y * SDL_STANDARD_GRAVITY;
   data[2] = -accel.z * SDL_STANDARD_GRAVITY;
   ```
   INFERRED by composing this with the Triton remap (i.e. "what GCMotion values would make SDL see
   the same numbers it computes from the raw report"):
   - `rotationRate.(x,y,z)` [rad/s] = raw gyro `(X, Y, Z)` * 1.0652644e-3  (identity axis mapping)
   - `acceleration.(x,y,z)` [g] = `(-aX, -aZ, +aY)` / 16384
   This is a derivation, not something SDL states, and SDL's GCMotion gyro and accel mappings are
   not the same rotation (the code above was presumably tuned on PlayStation pads). Use it as a
   first guess to be validated in a real game, not as ground truth.

---

## 8. UNKNOWN list (not answerable from SDL)

- Exact BLE advertised local name of the 2026 controller (SDL only checks prefix `"Steam"`).
- Whether firmware exposes `6C7A` (0x45), `6C7C` (0x47), or both, and what selects between them.
- Whether BLE state notifications are always 45 bytes (e.g. when IMU mode is off).
- True unit of the 32-bit IMU timestamp (SDL code implies 1 us; other references say ~16 us).
- Unit of `unTrackpadTimestamp`; meaning of `seq_num` beyond a counter; button bits 30/31.
- Lizard-mode watchdog timeout (only that a 3000 ms refresh works).
- Whether the controller needs the padded 63/64-byte length on `6C34` writes or accepts short ones.
- Whether `6C34` / the haptic characteristics accept write-without-response.
- Real BLE report rate; required ATT MTU / connection interval; bonding requirements (handled
  implicitly by iOS in SDL).
- IMU part number / true full-scale ranges (SDL hard-codes +-2000 dps and +-2 g, same as the Deck).
- Quaternion format/scale; meaning of `MsgHapticRumble.type` / `.intensity`; `side` encoding of the
  Triton haptic structs; units of the battery report's voltage/current/temperature fields.
- Which physical buttons carry the `MENU` (0x4000) and `VIEW` (0x40) bits.
- Which Apple OS versions natively expose the controller through GameController.framework.
