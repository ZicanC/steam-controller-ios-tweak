# 01 - BLE transport of SteamController-Android, and its CoreBluetooth translation

Scope: the Bluetooth LE transport of `refs/SteamController-Android` (Kotlin), everything
`BluetoothHidManager.kt` calls, and how each step maps to iOS CoreBluetooth.
Cross-checked against Valve's own BLE code in `refs/SDL` because the two disagree in
places that matter (section 12). Report *contents* (buttons, axes, IMU scaling) are only
summarised here; they belong to the parser specs.

Labels used throughout:

- **FACT** - read directly in source, cited `file:line`.
- **INFERRED** - my deduction from cited facts; not stated in any source.
- **UNKNOWN** - could not be determined from the sources in `refs/`.
- **[iOS-KB]** - general iOS/CoreBluetooth platform knowledge, not verifiable from `refs/`
  (only API names/availability were checked against the iPhoneOS27.3 SDK headers).
- **RECOMMENDATION** - design advice for the tweak, not behaviour of any reference.

File aliases (all paths relative to `refs/`):

| Alias | Path |
|---|---|
| BHM | `SteamController-Android/app/src/main/java/com/steamcontroller/android/bt/BluetoothHidManager.kt` |
| CS | `SteamController-Android/app/src/main/java/com/steamcontroller/android/service/ControllerService.kt` |
| CMD | `SteamController-Android/app/src/main/java/com/steamcontroller/android/protocol/SteamCommands.kt` |
| PARSER | `SteamController-Android/app/src/main/java/com/steamcontroller/android/parser/SteamReportParser.kt` |
| STATE | `SteamController-Android/app/src/main/java/com/steamcontroller/android/parser/SteamControllerState.kt` |
| BATT | `SteamController-Android/app/src/main/java/com/steamcontroller/android/parser/BatteryStatus.kt` |
| ALR | `SteamController-Android/app/src/main/java/com/steamcontroller/android/service/AutoLaunchReceiver.kt` |
| MAIN | `SteamController-Android/app/src/main/java/com/steamcontroller/android/MainActivity.kt` |
| USBP | `SteamController-Android/app/src/main/java/com/steamcontroller/android/usb/SteamHidProtocol.kt` |
| USBM | `SteamController-Android/app/src/main/java/com/steamcontroller/android/usb/UsbConnectionManager.kt` |
| USBR | `SteamController-Android/app/src/main/java/com/steamcontroller/android/usb/HidReportReader.kt` |
| MANIFEST | `SteamController-Android/app/src/main/AndroidManifest.xml` |
| ANDREADME | `SteamController-Android/README.md` |
| SDLIOS | `SDL/src/hidapi/ios/hid.m` |
| SDLJAVA | `SDL/android-project/app/src/main/java/org/libsdl/app/HIDDeviceBLESteamController.java` |
| SDLMGR | `SDL/android-project/app/src/main/java/org/libsdl/app/HIDDeviceManager.java` |
| TRITON | `SDL/src/joystick/hidapi/SDL_hidapi_steam_triton.c` |
| SDLSTRUCT | `SDL/src/joystick/hidapi/steam/controller_structs.h` |
| SDLCONST | `SDL/src/joystick/hidapi/steam/controller_constants.h` |
| LINUX | `linux/hid-steam.c` |

Reference commit of SteamController-Android: `af6a602149c64b69062ac2b6c4702949a971a667`
(`SteamController-Android/.git/logs/HEAD`, cloned from `github.com/SonicDX12/SteamController-Android`).
SDL: `c33a56404d798efd154986203736bce13d13b5e1`.

---

## 0. Names

- FACT: the Android app calls the device "SC2026" / "Steam Controller 2026 (Valve, codename *Ibex*)" (BHM:13, ANDREADME:3).
- FACT: Valve's own code (SDL) calls it **Triton**: `TRITON_BLE_PID 0x1303` (SDLIOS:66, SDLJAVA:51), `USB_PRODUCT_VALVE_STEAM_TRITON 0x1302`, `USB_PRODUCT_VALVE_STEAM_TRITON_BLE 0x1303`, `USB_PRODUCT_VALVE_STEAM_PROTEUS_DONGLE 0x1304`, `USB_PRODUCT_VALVE_STEAM_NEREID_DONGLE 0x1305` (`SDL/src/joystick/usb_ids.h:196-199`); product string "Steam Controller" (SDLIOS:958). SDL also uses "Ibex" for the newer packet format ("New Ibex packet", SDLSTRUCT:652). The Linux driver uses `STEAM_QUIRK_IBEX` and `USB_DEVICE_ID_STEAM_CONTROLLER_IBEX_BLE` (LINUX:2756-2760).
- FACT: Vendor ID `0x28DE` (USBM:38, SDLIOS:64). Over BLE the Android app never reads VID/PID; a comment mentions the HOGP node as `28de:1303 (bus 0005)` (BHM:462).
- FACT: Bluetooth device name of the 2026 controller starts with `"Steam Ctrl"` (SDLJAVA:705-707 "We're a newer Triton device"; SDLMGR:548). The 2015 controller's name is exactly `"SteamController"` (SDLMGR:548). UNKNOWN: the full advertised name (any suffix after "Steam Ctrl").

---

## 1. Summary and the surprises that contradict the assignment's assumptions

1. **The Android app never scans.** Discovery is "list OS-bonded devices whose name contains a hint string" (BHM:77-88). There is no scan filter, no advertised-service check, no manufacturer-data check, no VID/PID check. (`BLUETOOTH_SCAN` is requested, MANIFEST:26, MAIN:335-337, but no scan API is called anywhere in the app.)
2. **There is no "lizard off" step over BLE.** The state machine's last step is named "send disable lizard" in the header comment and log line (BHM:17, BHM:452) but the code sends only two haptic-stop writes (BHM:459). No lizard command and no keepalive is ever written over BLE (BHM:267-269, BHM:461-491).
3. **The Android app never enables the IMU, on any transport.** `BluetoothHidManager.setImuEnabled` (BHM:284-286) and `SteamHidProtocol.setImuEnabled` (USBP:83-87) have **no callers** (grep over `app/src`: only the two definitions). The README confirms gyro is "parsed and shown in the debug view but not yet routed anywhere" (ANDREADME:161). The BLE variant would also send a 64-byte padded buffer (CMD:108-115, `padded` defaults to true at CMD:62) that the app's own comment says the characteristic rejects (CMD:52-56). **So this reference contains no working recipe for turning the gyro on over BLE.** The recipe must come from SDL (section 12.3).
4. **The Android app does not know which characteristic is which.** It subscribes to *every* notify characteristic whose UUID prefix is in `0x100f6c75..0x100f6c7a` and writes to *the first* writable one in `0x100f6cb5..0x100f6cbe` (BHM:364-377). It identifies reports by payload length, not by characteristic (BHM:415-440).
5. **Valve's SDL code gives the real map** (section 5.2): characteristic `100F6Cxx` carries HID report id `xx - 0x35`; `100F6C34` is the feature-report (command) characteristic; `100F6C7A` = input report 0x45; `100F6C7C` = input report 0x47; `100F6CB5..` = output reports 0x80.. (haptics). The Android app's "feature write char" is therefore almost certainly an *output-report (haptic)* characteristic, not a command channel (INFERRED, section 12.2), which explains every "mystery" in its comments, and the Android app never touches `100F6C34` at all.
6. **The Android app's notify range excludes `100F6C7C` (report 0x47)**, the newer state packet with a different layout (SDLSTRUCT:652-676). On firmware that only exposes 0x47 the Android app would receive no state reports. UNKNOWN which of 0x45 / 0x47 a given firmware exposes.
7. **No retries, delays or timeouts exist anywhere in the Android BLE path.** Any missing callback hangs the state machine silently (section 4.4).
8. **No reconnect logic in the manager.** A disconnect stops the whole service; a manifest broadcast receiver restarts it on the next ACL connection (section 10).
9. Report-rate claims disagree inside the same repo: "~66 Hz over Bluetooth" (ANDREADME:47) vs "BT=~150Hz" (CS:110); SteamlessController measured "~157 Hz" (`SteamlessController/src/probe/StickRestProbe.cpp:23`).
10. The app's comment calls GATT status 7 "invalid attribute length" (CMD:54). ATT error 0x07 is *Invalid Offset*; *Invalid Attribute Value Length* is 0x0D (`CBATTErrorInvalidOffset = 0x07`, `CBATTErrorInvalidAttributeValueLength = 0x0D` in the iPhoneOS27.3 SDK `CoreBluetooth.framework/Headers/CBError.h:62,68`). INFERRED: the 64-byte write was sent as a long/prepared write and the offset ran past a short fixed-size attribute.

---

## 2. Discovery (Android app)

FACT - the complete discovery code (BHM:77-88):

```kotlin
fun listPairedSteamControllers(): List<BluetoothDevice> {
    val a = adapter ?: return emptyList()
    return try {
        a.bondedDevices.orEmpty().filter { dev ->
            val n = dev.name ?: return@filter false
            NAME_HINTS.any { hint -> n.contains(hint, ignoreCase = true) }
        }
    } catch (t: SecurityException) { ... emptyList() }
}
```

with (BHM:35)

```kotlin
val NAME_HINTS = listOf("Steam Ctrl", "Steam Controller", "SteamController", "Valve")
```

| Question | Answer | Source |
|---|---|---|
| Scan? | No. No `BluetoothLeScanner`/`startScan` call exists in the app. | grep over `app/src`; BHM whole file |
| Scan filter / advertised service UUIDs / manufacturer data | Not used. UNKNOWN what the SC2026 advertises. | - |
| Source of candidates | `BluetoothAdapter.bondedDevices` (OS pairing list) | BHM:80 |
| Match rule | device name non-null and contains (case-insensitive substring) any of the 4 hints | BHM:81-82 |
| VID/PID check | None over BLE | - |
| Device type check (LE vs classic) | None in the app (SDL does check `DEVICE_TYPE_LE`, SDLMGR:542-545) | - |
| Selection | User picks from the list; the MAC address string is persisted in SharedPreferences; default = previously saved address if still present, else the first match | MAIN:361-368, `Prefs.kt:142-147` |
| How the device object is obtained at connect time | `BluetoothAdapter.getRemoteDevice(savedAddress)` - no check that it is still bonded or in range | CS:400-415 |
| Precondition shown to the user | "Pair the controller in Android settings first" / "Pair it in Android Bluetooth settings, then refresh." | `ui/HomeScreen.kt:167,177`; ANDREADME:70 |
| Pairing-mode gesture on the controller | "Bluetooth - hold B + R1 + Steam, chime + blue LED." | `ui/HomeScreen.kt:229` |

For comparison (FACT, Valve code):

- SDL Android: iterate `getBondedDevices()`, accept if type has `DEVICE_TYPE_LE` and name `equals("SteamController") || startsWith("Steam Ctrl")` (SDLMGR:412-419, 531-549); also reacts to `ACTION_ACL_CONNECTED` / `ACTION_ACL_DISCONNECTED` (SDLMGR:81-103).
- SDL iOS: `retrieveConnectedPeripheralsWithServices:@[180A]` + `peripheral.name hasPrefix:@"Steam"` (SDLIOS:356-370), plus a 20 s unfiltered scan matching `CBAdvertisementDataLocalNameKey hasPrefix:@"Steam"` (SDLIOS:389, 442, 483-496). Comment: the Valve service "doesn't currently fit in the base advertising packet" so a service-filtered scan is not used (SDLIOS:438-441; written for the 2015 controller, UNKNOWN for SC2026).

---

## 3. Pairing / bonding / encryption (Android app)

- FACT: the app requires the controller to be **already bonded at OS level** (it only lists `bondedDevices`, BHM:80; UI text above). It never calls `createBond()`, never handles bond-state broadcasts, never sets a PIN.
- FACT: the app never requests encryption explicitly. With an existing bond Android encrypts the link on its own; the source has no handling of `GATT_INSUFFICIENT_AUTHENTICATION` / `..._ENCRYPTION`.
- UNKNOWN: whether the Valve vendor characteristics (or their CCCDs) *require* an encrypted/bonded link. Hints that they do (Valve code, written for the 2015 controller and reused for Triton): "receiving an input report is the final indicator that the user accepted a pairing request and that we successfully established notification" (SDLIOS:794-796) and "attempt to register for input reports. this call will silently fail until the pairing finalizes with user acceptance" (SDLIOS:984-986).
- FACT: the OS also binds its own HID-over-GATT driver to the bonded controller: "The standard HID service 0x1812 is claimed by the OS and requires BLUETOOTH_PRIVILEGED" (BHM:14); "It advertises the profiles (BATTERY,Hogp; a Mouse and a Keyboard node both exist) and emits on neither" (BHM:472-473). The vendor GATT service is used in parallel with the OS HID connection, on the same LE link.
- FACT: Android permissions used: `BLUETOOTH_CONNECT`, `BLUETOOTH_SCAN` (neverForLocation) on API 31+; legacy `BLUETOOTH`, `BLUETOOTH_ADMIN`, `ACCESS_FINE_LOCATION` up to API 30 (MANIFEST:25-32). Runtime request code 9002 (MAIN:329-351).

---

## 4. Connection sequence and state machine (Android app)

### 4.1 States

FACT (BHM:56): `private enum class State { IDLE, CONNECTING, MTU_REQUESTED, DISCOVERING, SUBSCRIBING, READY }`

Header comment (BHM:16-19):

> GATT operations are serialized via a small state machine:
> CONNECTED -> request MTU -> discover services -> subscribe N chars one-by-one -> send disable lizard -> READY
> Each step waits for its own callback before triggering the next. Duplicate callbacks
> (Android Bluetooth stack sometimes fires onMtuChanged twice) are ignored.

### 4.2 Exact sequence

| # | Trigger | Action | New state | Source |
|---|---|---|---|---|
| 0 | `ControllerService.initBluetooth()` | checks adapter enabled; loads saved MAC; `getRemoteDevice(address)`; calls `btManager.connect(device, onReport, onConnectionChange)`; then starts a coroutine that calls `btManager.sendHeartbeat()` every `KEEPALIVE_INTERVAL_MS = 2000` ms (the call is a no-op, section 9) | - | CS:395-438, CMD:174 |
| 1 | `connect()` | stores callbacks; `state = CONNECTING`; `device.connectGatt(context, /*autoConnect*/ false, gattCallback, BluetoothDevice.TRANSPORT_LE)` | CONNECTING | BHM:90-100 |
| 2 | `onConnectionStateChange(newState = STATE_CONNECTED)` | (a) `onConnectionChange(true)` is invoked immediately - "connected" is reported before the link is usable; (b) `g.requestConnectionPriority(BluetoothGatt.CONNECTION_PRIORITY_HIGH)` - result only logged, no callback awaited; (c) only if `state == CONNECTING`: `state = MTU_REQUESTED`; `g.requestMtu(100)` | MTU_REQUESTED | BHM:300-315 |
| 2' | `requestMtu` returns false | log; `state = DISCOVERING`; `g.discoverServices()` | DISCOVERING | BHM:310-314 |
| 3 | `onMtuChanged(mtu, status)` | ignored unless `state == MTU_REQUESTED` (duplicate-callback guard). **Neither `mtu` nor `status` is checked.** `state = DISCOVERING`; `g.discoverServices()` | DISCOVERING | BHM:331-338 |
| 4 | `onServicesDiscovered(status)` | ignored unless `state == DISCOVERING`. If `status != GATT_SUCCESS`: log and **return (stuck)**. Logs every service and characteristic with properties. `g.getService(VALVE_SERVICE_UUID)`; if null: log and **return (stuck)**. Builds `pendingSubs` and `featureWriteChar` (section 5.1). `subsIndex = 0`; `state = SUBSCRIBING`; `subscribeNext(g)` | SUBSCRIBING | BHM:340-383 |
| 5 | `subscribeNext` (per characteristic) | `g.setCharacteristicNotification(ch, true)`; get descriptor `00002902-0000-1000-8000-00805f9b34fb`; if missing: skip to next; `cccd.value = ENABLE_NOTIFICATION_VALUE`; `g.writeDescriptor(cccd)`; if that returns false: skip to next (the characteristic is lost) | SUBSCRIBING | BHM:494-508 |
| 6 | `onDescriptorWrite(status)` | **status is not checked**; if `state == SUBSCRIBING` call `subscribeNext(g)` | SUBSCRIBING | BHM:385-392 |
| 7 | `subscribeNext` with `subsIndex >= pendingSubs.size` | `state = READY`; if `featureWriteChar == null`: log and return; else `stopAllHaptics()` = two queued writes `8F 00 00 00 00 00 00 00` and `8F 01 00 00 00 00 00 00`, write type NO_RESPONSE. **Nothing else is sent.** | READY | BHM:450-492, 278-281, 216 |
| 8 | `onCharacteristicChanged` (any time, **no state check**) | forward payload (section 8) | - | BHM:405-446 |
| 9 | `onConnectionStateChange(newState = STATE_DISCONNECTED)` | `onConnectionChange(false)`; `g.close()`; null out gatt/char; clear subs and write queue; `state = IDLE` | IDLE | BHM:317-327 |

Notes:

- FACT: `status` in `onConnectionStateChange` is logged but not used (BHM:298-299). A failed connect arrives as `STATE_DISCONNECTED` and takes path 9.
- FACT: notifications can be forwarded while still SUBSCRIBING (step 8 has no state guard).
- FACT: writes are refused unless `state == READY` (BHM:133).
- Android SDK constants used but not defined in `refs/` (general Android knowledge): `TRANSPORT_LE = 2` (also SDLJAVA:56), `CONNECTION_PRIORITY_HIGH = 1`, `ENABLE_NOTIFICATION_VALUE = {0x01, 0x00}`, `WRITE_TYPE_DEFAULT = 2`, `WRITE_TYPE_NO_RESPONSE = 1`.

### 4.3 Connection priority

FACT (BHM:302-305):

```kotlin
// Request a tight connection interval (11.25–15ms) to minimize input latency.
// Default is ~50ms which is fine for sensors but laggy for gamepads.
val priOk = g.requestConnectionPriority(BluetoothGatt.CONNECTION_PRIORITY_HIGH)
```

README: "Connection priority is bumped to HIGH after connect to bring the BLE interval from ~50 ms down to ~11 ms." (ANDREADME:119).

### 4.4 Delays, retries, timeouts

FACT: **none** in the BLE path. Exhaustive list of what exists and what is missing:

| Item | Value |
|---|---|
| Delay between connect and MTU request | none |
| Delay before/between CCCD writes | none (next write issued from `onDescriptorWrite`) |
| Connect timeout | none in app (`autoConnect=false`; Android's own direct-connect timeout applies) |
| Timeout on MTU / discovery / descriptor-write callbacks | none - a missing callback leaves the state machine stuck in MTU_REQUESTED / DISCOVERING / SUBSCRIBING forever |
| Retry on discovery failure or missing Valve service | none (log + return, BHM:343-346, 357-360) |
| Retry on failed CCCD write | none (skip, BHM:505-508); CCCD write *status* is ignored (BHM:390-391) |
| Retry on failed characteristic write | none (payload dropped, BHM:154-158) |
| "Heartbeat" timer | every 2000 ms, calls an empty function (CS:431-436, BHM:267-269) |
| Rumble throttle (service layer) | at most one send per 50 ms if magnitudes changed, per 200 ms if unchanged (CS:264-279) |
| Test rumble duration | 5000 ms (CS:51) |

For contrast, Valve's SDL Android code has: a 500 ms delay before the CCCD write and a 1000 ms re-check that retries the CCCD write once if no `onDescriptorWrite` arrived (or proceeds anyway if input reports were already seen) (SDLJAVA:486-520, "Amazon Fire TV devices"); re-queue of a failed GATT operation at the head of the queue (SDLJAVA:434-437); `requestMtu(517)` for Triton issued from `onServicesDiscovered` with no wait for the callback (SDLJAVA:575-582).

---

## 5. GATT layout

### 5.1 What the Android app uses (FACT)

```kotlin
val VALVE_SERVICE_UUID: UUID = UUID.fromString("100f6c32-1735-4313-b402-38567131e5f3")   // BHM:27
private const val VALVE_NOTIFY_LOW: Long  = 0x100f6c75L                                   // BHM:28
private const val VALVE_NOTIFY_HIGH: Long = 0x100f6c7aL                                   // BHM:29
private const val VALVE_WRITE_LOW: Long   = 0x100f6cb5L                                   // BHM:30
private const val VALVE_WRITE_HIGH: Long  = 0x100f6cbeL                                   // BHM:31
val CCCD_UUID: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")             // BHM:33
private const val VALVE_BATTERY_CHAR: Long = 0x100f6c78L                                  // BHM:52
private const val VALVE_BATTERY_REPORT_LEN = 14                                           // BHM:53
```

Characteristic selection (BHM:364-377), for each characteristic of the Valve service in the order Android returns them:

```kotlin
val short = shortUuid(ch.uuid) ?: continue
val canNotify = (ch.properties and BluetoothGattCharacteristic.PROPERTY_NOTIFY) != 0
val canWrite = (ch.properties and (
        BluetoothGattCharacteristic.PROPERTY_WRITE or
        BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE)) != 0

if (canNotify && short in VALVE_NOTIFY_LOW..VALVE_NOTIFY_HIGH) {
    pendingSubs.add(ch)
}
if (canWrite && short in VALVE_WRITE_LOW..VALVE_WRITE_HIGH && featureWriteChar == null) {
    featureWriteChar = ch
}
```

`shortUuid` (BHM:511-515): the UUID string must end with `-1735-4313-b402-38567131e5f3`; the result is the first 8 hex digits parsed as a 32-bit number.

So, per the Android app:

| UUID (`XXXXXXXX-1735-4313-b402-38567131e5f3`) | Required property | Role in the app | What the app knows about it |
|---|---|---|---|
| `100f6c32` | - | Valve vendor service | BHM:27 |
| `100f6c75` .. `100f6c7a` (6 UUIDs, inclusive) | NOTIFY (INDICATE is not considered) | all are subscribed | BHM:371-373 |
| ... `100f6c78` | NOTIFY | battery: 14-byte payload, `data[0]` = charge state, `data[1]` = percent (0x5d = 93; `04 64` while charging) | BHM:42-53, 426-434 |
| ... `100f6c79` | NOTIFY | not used: 5-byte payloads alternating `01 02 00 00 00` / `00 02 00 00 00` "in lockstep with our own heartbeat writes" (when a heartbeat was still being sent) | BHM:48-50 |
| ... whichever one delivers payloads of >= 40 bytes | NOTIFY | controller state | BHM:416-421 (identified by length only) |
| first of `100f6cb5` .. `100f6cbe` (10 UUIDs, inclusive) having WRITE or WRITE_NO_RESPONSE | WRITE / WRITE_NR | the single "feature-write" characteristic; all commands go here | BHM:374-376 |

UNKNOWN from the Android source: which UUIDs in those ranges actually exist on hardware, and the property bits of each. The app logs them at runtime (BHM:349-354) but the list is not recorded in the repository. The app itself says "another writable characteristic in the 100f6cb5-be range carrying the output-report channel; nothing confirms one exists" (BHM:188-189).

### 5.2 The authoritative map (Valve's SDL code) - FACT

```objc
#define VALVE_SERVICE                @"100F6C32-1735-4313-B402-38567131E5F3"   // SDLIOS:77
// (READ/NOTIFICATIONS)
#define VALVE_INPUT_CHAR_0x1106      @"100F6C33-1735-4313-B402-38567131E5F3"   // SDLIOS:80  (2015 controller, report id 0x03, 19 bytes)
#define VALVE_INPUT_CHAR_0x1303_0x45 @"100F6C7A-1735-4313-B402-38567131E5F3"   // SDLIOS:81
#define VALVE_INPUT_CHAR_0x1303_0x47 @"100F6C7C-1735-4313-B402-38567131E5F3"   // SDLIOS:82
//  (READ/WRITE)
#define VALVE_REPORT_CHAR            @"100F6C34-1735-4313-B402-38567131E5F3"   // SDLIOS:85
```

Same four UUIDs in SDLJAVA:60-64. Rule for every other characteristic (SDLIOS:773-784, identical logic in SDLJAVA:374-386):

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

**Formula (FACT): characteristic UUID = `100F6C` + hex(`reportId + 0x35`) + `-1735-4313-B402-38567131E5F3`.**

Resulting table. "Android" column = consistent independent observation in the Android app.

| UUID prefix | HID report id | Direction | Meaning | Payload on the characteristic (no report-id byte) | Source |
|---|---|---|---|---|---|
| `100F6C32` | - | - | service | - | SDLIOS:77, BHM:27 |
| `100F6C34` | (feature) | read + write | **command / feature-report channel** | section 12.3 | SDLIOS:85, 635, 666; SDLJAVA:64, 761, 800 |
| `100F6C7A` | 0x45 `ID_TRITON_CONTROLLER_STATE_BLE` | notify | controller state, `TritonMTUNoQuat_t` | 45 bytes (`report_length = 45`) | SDLIOS:752-758; SDLSTRUCT:556, 631-650. Android: >= 40-byte payload, "45B BLE" (BHM:416, ANDREADME:84) |
| `100F6C7C` | 0x47 `ID_TRITON_CONTROLLER_STATE_TIMESTAMP` | notify | controller state, `TritonMTUNoQuat32TS_t` ("New Ibex packet") | 45 bytes (`report_length = 45`) | SDLIOS:759-765; SDLSTRUCT:558, 652-676. **Outside the Android app's range.** |
| `100F6C78` | 0x43 `ID_TRITON_BATTERY_STATUS` | notify | `TritonBatteryStatus_t` | 14 bytes | formula + SDLSTRUCT:555, 687-697 (struct is 14 bytes). Android: 14-byte battery payload on 0x78 (BHM:42-53) |
| `100F6C79` | 0x44 | notify | UNKNOWN meaning. Android names 0x44 "REPORT_STATUS ... 5 bytes, connection status" (PARSER:13) | 5 bytes observed | BHM:48-50. Not in SDL's `ETritonReportIDTypes`. |
| `100F6C7B` | 0x46 `ID_TRITON_WIRELESS_STATUS_X` | notify (INFERRED) | wireless status, 1 byte `state` (1 = disconnect, 2 = connect) | UNKNOWN if present over BLE | formula + SDLSTRUCT:557, 563-567, 699-702 |
| `100F6C77` | 0x42 `ID_TRITON_CONTROLLER_STATE` | - | USB-side state id | UNKNOWN if present over BLE | formula + SDLSTRUCT:554 |
| `100F6C75`, `100F6C76` | 0x40, 0x41 | - | UNKNOWN | UNKNOWN | formula only |
| `100F6CB5` | 0x80 `ID_OUT_REPORT_HAPTIC_RUMBLE` | write | `MsgHapticRumble` | 9 bytes | formula + SDLSTRUCT:162-173, 226 |
| `100F6CB6` | 0x81 `ID_OUT_REPORT_HAPTIC_PULSE` | write | `MsgHapticPulse` | 7 bytes | SDLSTRUCT:176-183, 227 |
| `100F6CB7` | 0x82 `ID_OUT_REPORT_HAPTIC_COMMAND` | write | `MsgHapticCommand` | 3 bytes | SDLSTRUCT:185-191, 228 |
| `100F6CB8` | 0x83 `ID_OUT_REPORT_HAPTIC_LFO_TONE` | write | `MsgHapticLfoTone` | 9 bytes | SDLSTRUCT:193-202, 229 |
| `100F6CB9` | 0x84 `ID_OUT_REPORT_HAPTIC_LOG_SWEEP` | write | `MsgHapticLogSweep` | 8 bytes | SDLSTRUCT:204-214, 230 |
| `100F6CBA` | 0x85 `ID_OUT_REPORT_HAPTIC_SCRIPT` | write | `MsgHapticScript` | 3 bytes | SDLSTRUCT:216-222, 231 |
| `100F6CBB` .. `100F6CBE` | 0x86 .. 0x89 | write (INFERRED) | UNKNOWN | UNKNOWN | only the Android range constant (BHM:31) |

The `HID_*_REPORT_BYTES` defines in SDL "include +1 for the OR ID" (SDLSTRUCT:160): rumble 10, pulse 8, command 4, LFO 10, sweep 9, script 4. The table above lists the on-air payload = define minus 1.

The three independent agreements (0x78 = 14-byte battery = report 0x43; 0x79 = report 0x44; 0x7A = state 0x45) confirm that the `+0x35` formula applies to input reports as well as output reports (INFERRED; SDL only applies the formula to ids >= 0x80).

UNKNOWN: whether a given SC2026 firmware exposes `100F6C7A`, `100F6C7C`, or both. SDL takes whichever it finds; if both exist the one enumerated last wins, because each match overwrites `bleCharacteristicInput` / `mInputCharacteristic` (SDLIOS:752-765, SDLJAVA:358-367).

UNKNOWN: exact property bits of every characteristic (SDL's comments say "(READ/NOTIFICATIONS)" for inputs and "(READ/WRITE)" for `100F6C34`, SDLIOS:79, 84; SDL Android handles NOTIFY or INDICATE for the input CCCD, SDLJAVA:143-153).

---

## 6. Subscription (CCCD) sequencing - Android app

FACT (BHM:449-509):

1. Order = the order characteristics appear in `valve.characteristics` (GATT handle order; UNKNOWN on hardware), restricted to the 0x75..0x7a range with NOTIFY.
2. Strictly one at a time. For each: `setCharacteristicNotification(ch, true)` (local routing), then write `01 00` to descriptor `0x2902`, then wait for `onDescriptorWrite`.
3. `onDescriptorWrite` advances to the next regardless of status (BHM:390-391).
4. A characteristic with no CCCD, or whose `writeDescriptor` returns false, is skipped immediately (BHM:497-508).
5. After the last one: `state = READY`, then the two haptic-stop writes (section 7.3).
6. Never unsubscribes; on teardown it just disconnects and closes (BHM:102-118).

SDL subscribes to exactly **one** characteristic, the chosen input characteristic (SDLJAVA:395-403; SDLIOS:920, 986), and nothing else (no battery, no status).

---

## 7. Writes - Android app

### 7.1 Queue (FACT, BHM:120-163)

> GATT allows exactly one outstanding write per connection: issuing a second one
> before onCharacteristicWrite lands silently drops it. Every command therefore goes
> through this queue, which is drained one write per callback. The queue is bounded -
> rumble updates arrive faster than BLE can carry them, and a backlog is worse than a
> dropped frame, so the oldest entries are discarded when it fills.

- `MAX_QUEUED_WRITES = 8` (BHM:40). When full, **the oldest entry is dropped** (BHM:135).
- Entries are `(payload, writeType)`. Default write type parameter is `WRITE_TYPE_DEFAULT` (with response) (BHM:131).
- One write in flight (`AtomicBoolean writeInFlight`). The next is issued from `onCharacteristicWrite`, which Android delivers for both write types; a non-zero status is logged only (BHM:394-402).
- If `writeCharacteristic` returns false the payload is dropped and the pump continues (BHM:154-158). On an exception the flag is cleared and pumping stops until the next enqueue (BHM:159-162).
- All writes go to the single `featureWriteChar`.

### 7.2 Write type per command (FACT)

| Call | Payload | Write type | Called from | Source |
|---|---|---|---|---|
| `sendRumble(strong, weak)` | two 8-byte pulse payloads, pad 0 = strong, pad 1 = weak | `WRITE_TYPE_NO_RESPONSE` | CS:283 | BHM:204-207 |
| `stopAllHaptics()` | two 8-byte stop payloads | `WRITE_TYPE_NO_RESPONSE` | BHM:459 (on READY), BHM:292 (on shutdown) | BHM:278-281 |
| `setImuEnabled(enabled)` | 64-byte padded `01 87 03 30 18 00 00...` (on) / `01 87 03 30 00 00 00...` (off) | `WRITE_TYPE_DEFAULT` (with response) | **never called** | BHM:284-286, CMD:58-71, 108-115 |
| `sendHeartbeat()` | nothing | - | CS:434 every 2000 ms | BHM:267-269 |
| `restoreLizardMode()` | = `stopAllHaptics()` | NO_RESPONSE | CS:612 | BHM:289-293 |

### 7.3 Pulse payload bytes (FACT, BHM:192-197, 209-246)

```
byte 0    : 0x8F
byte 1    : pad id (0 = left, 1 = right)
bytes 2-3 : high period, u16 LE, microseconds (actuator ON time per cycle)
bytes 4-5 : low  period, u16 LE, microseconds (actuator OFF time per cycle)
bytes 6-7 : repeat count, u16 LE (0xFFFF = continuous, 0 = stop)
```

Computation: `mag` clamped to 0..0xFFFF. `mag == 0` -> `8F <pad> 00 00 00 00 00 00`. Otherwise `totalPeriodUs = 6250`, `dutyPct = 25 + (mag * (97 - 25) / 0xFFFF)` (integer division), `highPeriod = (6250 * dutyPct / 100).coerceIn(1, 6249)`, `lowPeriod = 6250 - highPeriod`, `repeat = 0xFFFF`. Worked example `mag = 0xFFFF`: duty 97, high = 6062 = 0x17AE, low = 188 = 0x00BC -> `8F <pad> AE 17 BC 00 FF FF`.

The app's field notes on this write (BHM:168-190) - quoted because they matter for section 12.2:

> Four framings were tried on hardware (2026-09-20, BLE); exactly one produces vibration:
>
>   [0x8F, side, on_us, off_us, repeat]                       8B   VIBRATES
>   [0x8F, 8, pad, dur, interval, count, gain]               10B   nothing
>   [0x81, side, on_us, off_us, repeat, gain_i16]            10B   nothing
>   [0x80, type, intensity, l_speed, l_gain, r_speed, r_gain] 10B  nothing
>
> All four were accepted by the GATT write with no error, so "accepted" says nothing here.

and the README consequence: "the only haptic command reachable over BLE is a pulse with no amplitude field, so the intensity slider barely changes the strength there" (ANDREADME:159).

### 7.4 MTU

- FACT: `DESIRED_MTU = 100` (BHM:37), requested once right after connect (BHM:309). The granted value is logged and otherwise ignored (BHM:331-337).
- FACT (Valve): SDL Android requests **517** for Triton only: "Android will not properly play well with Data Length Extensions without manually requesting a large MTU, and Triton controllers require DLE support. 517 is basically a 'magic number' ... It is functionally 'please enable data length extensions' on some Android builds." (SDLJAVA:575-582).
- INFERRED: a 45-byte notification needs ATT_MTU >= 48 (3-byte ATT header). With the default ATT_MTU of 23 a notification is truncated to 20 bytes, which the Android app would silently treat as an "unrecognized short report" (BHM:435-439). That is why some MTU request is mandatory on Android.

---

## 8. Notification payload framing

### 8.1 Android app (FACT, BHM:405-446)

```kotlin
val data = ch.value ?: return
reportCounter++
// BLE strips the HID report ID, so re-attach it before the parsers see the
// data and they can work on the same shape they do over USB. Anything we
// cannot identify is forwarded untouched, and logged so it can be identified.
val short = shortUuid(ch.uuid)
val toForward: ByteArray = when {
    data.size >= 40 -> {
        val withId = ByteArray(data.size + 1)
        withId[0] = SteamReportParser.REPORT_STATE.toByte()      // 0x45
        System.arraycopy(data, 0, withId, 1, data.size)
        withId
    }
    short == VALVE_BATTERY_CHAR && data.size == VALVE_BATTERY_REPORT_LEN -> {
        ...
        byteArrayOf(SteamReportParser.REPORT_BATTERY_STATUS.toByte(), data[0], data[1])   // 0x43, chargeState, percent
    }
    else -> { ...log...; data }
}
...
onReport?.invoke(toForward)
```

Answers:

| Question | Answer | Source |
|---|---|---|
| Is there a report-id byte or any header in the notification? | **No.** The characteristic value is the HID report body with the report id stripped. Byte 0 of a state notification is the sequence counter. | BHM:411-413; PARSER:46-47; SDLIOS:589-597 (`read_input_report` prepends `report_id`) |
| How does the app tell reports apart? | By length only: >= 40 bytes on *any* subscribed characteristic is "state" and gets `0x45` prepended; exactly 14 bytes on `100f6c78` is battery; everything else is forwarded unchanged and then ignored by the service because its first byte is not a known id (CS:440-451) | BHM:415-440 |
| State notification length | README: "45B BLE" (vs "54B USB") (ANDREADME:84). SDL: exactly 45 for both 0x45 and 0x47 (SDLIOS:756, 763); SDL logs if a notification is not exactly `report_length` (SDLIOS:810-813). 45 = `sizeof(TritonMTUNoQuat_t)` = `sizeof(TritonMTUNoQuat32TS_t)` (packed, SDLSTRUCT:24, 631-676). | - |
| Battery notification length | 14 (BHM:53) = `sizeof(TritonBatteryStatus_t)` (SDLSTRUCT:687-697) | - |
| Can one report span several notifications? | **No reassembly exists** in the Android app (one notification = one report, BHM:405-446) or in SDL's Triton path (one 45-byte ring-buffer element per notification, SDLIOS:807-814). The segment header machinery in SDL (`REPORT_SEGMENT_DATA_FLAG 0x80`, `REPORT_SEGMENT_LAST_FLAG 0x40`, 18-byte payload segments, `BLE_REPORT_NUMBER 0x03`) belongs to the **2015** controller's feature reports only (`SDL/src/joystick/hidapi/SDL_hidapi_steam.c:152-182, 299-375`); the Triton driver never uses it. | - |
| Is the report id inferable from the characteristic? | Yes: `id = uuidByte - 0x35` (section 5.2). The Android app does not do this; it hardcodes 0x45. | - |

### 8.2 State layout as the Android parser reads it (FACT; offsets are into the buffer **with** the prepended id, i.e. notification offset + 1) (PARSER:57-93, STATE:3-33)

| Offset (with id) | Offset in notification | Type | Field |
|---|---|---|---|
| 0 | - | u8 | report id (synthesised 0x45) |
| 1 | 0 | u8 | sequence counter, ignored |
| 2-5 | 1-4 | u32 LE | buttons |
| 6-7 | 5-6 | u16 LE | left trigger (comment: range 0-32767) |
| 8-9 | 7-8 | u16 LE | right trigger |
| 10-11, 12-13 | 9-12 | s16 LE x2 | left stick X, Y |
| 14-15, 16-17 | 13-16 | s16 LE x2 | right stick X, Y |
| 18-19, 20-21 | 17-20 | s16 LE x2 | left pad X, Y |
| 22-23 | 21-22 | u16 LE | left pad contact/pressure |
| 24-25, 26-27 | 23-26 | s16 LE x2 | right pad X, Y |
| 28-29 | 27-28 | u16 LE | right pad contact/pressure |
| 30-33 | 29-32 | u32 LE | IMU timestamp |
| 34-39 | 33-38 | s16 LE x3 | accel X, Y, Z |
| 40-45 | 39-44 | s16 LE x3 | gyro X, Y, Z |

This equals SDL's `TritonMTUNoQuat_t` (SDLSTRUCT:631-650) = report 0x45 / 0x42. Minimum accepted length 40 with id (PARSER:15, 24); IMU fields are read only if length >= 46 with id (PARSER:21, 69).

Pitfalls for the implementer:

- **Report 0x47 (`100F6C7C`) has a different layout**: a `u16 unTrackpadTimestamp` is inserted after the right stick (notification offset 17), shifting both pads by 2, and the IMU timestamp shrinks to `u16` in units of 32 microseconds (SDLSTRUCT:652-676; TRITON:346-348). Total is still 45. The Android parser would mis-parse it. Pick the layout from the characteristic UUID.
- The Android parser's "IMU valid iff length >= 46" rule (PARSER:65-69) is meaningless over BLE: the BLE notification is 45 bytes (46 with id) whether or not the IMU was enabled (INFERRED from "45B BLE" at ANDREADME:84 combined with the fact that the app never enables the IMU). SDL instead treats an IMU sample as new only when `imu.timestamp` changed (TRITON:289, 346). Use SDL's rule.
- Timestamp unit disagreement for 0x45: Android comment says "~16us units" (STATE:26); SDL uses the u32 delta directly as microseconds (TRITON:290-292). Not resolved here.

### 8.3 Battery (FACT)

Notification on `100f6c78`, 14 bytes: `[0]` charge state, `[1]` percent 0-100, rest "still unidentified" by the app (BHM:427-433). SDL names the rest (all u16 LE): battery voltage, system voltage, input voltage, current, input current, temperature (SDLSTRUCT:687-697). Charge state enum: 0 reset, 1 discharging, 2 charging, 3 source-validate, 4 charging-done (SDLSTRUCT:678-685); Android: 1 discharging, 2 charging, 4 = "on external power", percent pinned to 100 while on the charger (BATT:16-36).

---

## 9. Why the lizard keepalive is deliberately NOT sent over BLE

FACT - verbatim, BHM:248-269:

```kotlin
/**
 * Lizard-mode keepalive — DISABLED over BLE, deliberately.
 *
 * Dropping the 64-byte padding got these writes accepted (no more GATT status 7), and
 * the firmware promptly started buzzing continuously: it is reading the buffer as
 * something else entirely. That makes sense next to the one format known to work on
 * this characteristic, V2's haptic pulse, which is [0x8F, padId, args...] — command id
 * in byte 0, no feature-report wrapper and no size byte. Our [0x01, 0x81, 0x00] puts
 * 0x01 in the command slot, and 0x81 — OUT_HAPTIC_PULSE — right behind it.
 *
 * So the vendor characteristic is a raw command channel, not a HID feature-report one,
 * and the encapsulation upstream documents (which it drives over HID-over-GATT on
 * Windows) does not apply here. Sending nothing is the safe state: the firmware simply
 * stays in lizard mode, which is where it already was — the bare 0x85 V2 sent is
 * SET_DEFAULT_MAPPINGS, i.e. lizard ON.
 *
 * Next thing to try, one write at a time with a finger ready on the power button:
 * [0x81] alone, then [0x87, size, key, lo, hi, ...] for the trackpad settings.
 */
fun sendHeartbeat() {
    // Intentionally empty until the raw command format is confirmed on hardware.
}
```

FACT - verbatim, BHM:461-491 (inside `subscribeNext`, at the point the header comment calls "send disable lizard"):

```kotlin
// There is nothing to disable over BLE: the controller never sends HID
// reports on this transport at all. Measured on 28de:1303 (bus 0005), the
// HOGP nodes Android creates for it, across three phases:
//
//   fresh BLE connection, service never started   0 events
//   service running, controller provably in hand  0 events
//   service stopped, lizard explicitly restored   0 events
//
// The middle phase is the one that counts — our virtual pad took 26 BTN_TL,
// 24 BTN_TR and 123 trigger events over the same window, so the controller
// was being worked the whole time while its own nodes stayed silent. It
// advertises the profiles (BATTERY,Hogp; a Mouse and a Keyboard node both
// exist) and emits on neither.
//
// So the cursor that drove this whole investigation was always ours, from
// the trackpad mouse mode — 1545 REL events on our uinput node in that same
// phase. Nothing to send, nothing to forbid, and no reason to keep probing
// this characteristic for a lizard command.
//
// The keepalive therefore stays empty over BLE by choice, not as a fallback.
//
// USB is a separate story and also needs no fix: claimInterface(force = true)
// detaches the kernel driver from the controller's single HID interface, so
// its nodes stop existing at service start — 5637 events before, none after.
//
// One probe result survives from the earlier attempts, judged by feel:
// [0x01, 0x81, 0x00] makes the controller buzz, which puts 0x81
// (OUT_HAPTIC_PULSE) in the command slot. The byte after the report id is
// read as the command here, so the wrapped USB feature-report envelope does
// not apply to this characteristic.
```

Supporting comments: the padded-vs-unpadded history (CMD:52-56), "raw command" theory (CMD:150-162), and the shutdown path "Nothing to restore: we never took the controller out of lizard mode over BLE" (BHM:290-291).

Summary of the app's reasoning: (1) 64-byte feature-style writes to its write characteristic were rejected with GATT status 7; (2) unpadded `[0x01, 0x81, 0x00]` was accepted but made the controller buzz continuously; (3) the Android-side HOGP keyboard/mouse nodes of the controller emit zero events over BLE in every phase, so there is nothing visible to suppress; therefore send nothing.

How far to trust it: observation (3) is a hardware measurement and stands. The *explanations* in (1)-(2) ("raw command channel", "0x81 in the command slot") are contradicted by SDL: see section 12.2. Important consequence for us: "lizard is harmless over BLE on Android" does **not** imply that the lizard/IMU settings write is unnecessary. Valve's driver sends `SETTING_LIZARD_MODE = LIZARD_MODE_OFF` (plus `SETTING_IMU_MODE` when sensors are wanted) every 3000 ms on every transport including BLE (TRITON:130-155, 500-505), and "Lizard mode id automatically re-enabled by watchdog" (TRITON:704). Since the IMU setting travels in that same message, the gyro requirement forces us to use the real command channel (`100F6C34`).

---

## 10. Disconnect and reconnection (Android app)

FACT:

- `BluetoothHidManager` has **no reconnect logic**. On `STATE_DISCONNECTED` it closes the GATT object and returns to IDLE (BHM:317-327).
- `connectGatt(..., autoConnect = false, ...)` (BHM:99): a one-shot direct connection attempt, not a background auto-reconnect.
- The service reacts to `onConnectionChange(false)` by stopping itself: "Controller switched off or out of range: drop the virtual pad like a real one being unplugged. AutoLaunchReceiver brings us back on reconnection." (CS:423-428).
- Reconnection path: manifest receiver for `android.bluetooth.device.action.ACL_CONNECTED` (MANIFEST:83-91) -> `AutoLaunchReceiver.onReceive` checks the auto-launch preference, that transport is BLUETOOTH, and that the device address equals the saved one (case-insensitive) (ALR:23-30) -> `startForegroundService(ControllerService)` (ALR:34) -> the whole sequence of section 4 runs again from scratch. README: "the virtual pad appears about half a second after the controller connects" (ANDREADME:13). In other words the *OS* (which holds the bond and the HID connection) re-establishes the link when the controller is switched on; the app merely attaches its GATT client to the already-connected device.
- If auto-launch is off, the user must restart the service manually.
- Re-entrancy: a second start intent while running is ignored for initialisation (`initialized` flag, CS:318-322).
- Teardown order in `onDestroy` (CS:603-623): cancel coroutines -> `btManager.restoreLizardMode()` (queues two NO_RESPONSE stop writes) -> `btManager.disconnect()` immediately, which calls `gatt.disconnect()` + `gatt.close()` back to back and **clears the write queue** (BHM:102-118). INFERRED: at most the first stop write (left pad) is actually transmitted; do not copy this ordering.
- `disconnect()` itself invokes `onConnectionChange(false)` (BHM:116).

---

## 11. USB / dongle path - listed only so nothing of it is copied into the BLE code

All FACT:

| Aspect | USB / Puck | BLE vendor service |
|---|---|---|
| Discovery | any USB device with vendor id 0x28DE (USBM:38-43; `res/xml/device_filter.xml:4` vendor 10334) | bonded-device name match |
| Transport label | "USB / Puck" (`Prefs.kt:29`) - the wireless Puck dongle is just a USB HID device to the app | - |
| Input | blocking read of the interrupt/bulk IN endpoint, 64-byte buffer, 100 ms timeout (USBR:17-18, 28) | GATT notifications |
| Report id | **present** as byte 0 (0x45, legacy 0x42, 0x43 battery, 0x44 status) (PARSER:10-13, USBR:33) | **absent**; must be derived from the characteristic |
| State report length | "54B USB" (ANDREADME:84) | 45 |
| Command channel | HID SET_REPORT control transfer: `bmRequestType 0x21`, `bRequest 0x09`, `wValue = (0x03 << 8) or reportId` (feature), `wIndex 0`, timeout 1000 ms (USBP:13-32) | GATT write |
| Command framing | `[featureReportId, cmd, payloadSize, payload...]` zero-padded to 64 bytes; feature report id 0x01, fallback 0x02 latched on first failure (CMD:46-71; USBP:19-24, 51-69) | no report-id byte (section 12.3) |
| Lizard off | `01 81 00 ...` then `01 87 06 07 00 00 08 00 00 ...` (USBP:51-69; CMD:87-105) | not sent by the app |
| Keepalive | the same two feature reports every 2000 ms (USBP:77-80; CS:380-385; CMD:169-174) | empty function |
| Lizard restore on exit | `01 85 00 ...` then `01 8E 00 ...` (USBP:90-94) | not sent |
| IMU enable | `01 87 03 30 18 00 ...` - defined (USBP:83-87) but never called | defined, never called |
| Rumble | output report 0x80, 10 bytes `80 00 <max lo hi> <l lo hi> 00 <r lo hi> 00` on the interrupt OUT endpoint; SET_REPORT(Output) on the control pipe is refused by the controller (CMD:131-148; USBP:97-117; USBM:18-27) | 8-byte `8F ...` pulse on the write characteristic |
| OS driver conflict | `claimInterface(force = true)` detaches the kernel HID driver; all other interfaces of the Puck are claimed too (USBM:29-34, 77-90, 125) | impossible; the OS keeps the HID service |
| Unplug detection | `ACTION_USB_DEVICE_DETACHED` receiver (CS:85-93) | `STATE_DISCONNECTED` |

Do **not** copy from the USB path into BLE code: the leading feature-report-id byte (0x01/0x02), the 0x01->0x02 fallback, control-transfer semantics, and the app's setting numbers `SETTING_RIGHT_TRACKPAD_MODE = 0x07`, `SETTING_LEFT_TRACKPAD_MODE = 0x08`, `TRACKPAD_NONE = 0x0000` (CMD:33-37). Those three contradict Valve's enum, where `SETTING_LEFT_TRACKPAD_MODE = 7`, `SETTING_RIGHT_TRACKPAD_MODE = 8`, `SETTING_LIZARD_MODE = 9` and `TRACKPAD_NONE = 7` (value 0 is `TRACKPAD_ABSOLUTE_MOUSE`) (SDLCONST:401-409, 421-432). For the 2026 controller both SDL and Linux disable lizard through `SETTING_LIZARD_MODE = 0`, not through the trackpad modes (TRITON:138-141; LINUX:893-900).

The values the Android app shares with SDL and that are safe: `CMD_SET_SETTINGS = 0x87`, `CMD_CLEAR_DIGITAL_MAPPINGS = 0x81`, `CMD_SET_DEFAULT_MAPPINGS = 0x85`, `CMD_LOAD_DEFAULT_SETTINGS = 0x8E` (CMD:24-30 vs SDLCONST:57-72), `SETTING_IMU_MODE = 0x30` (CMD:35; = 48 in SDLCONST enum order, lines 421-479), `IMU_MODE_RAW_ACCEL_GYRO = 0x0018` (CMD:39) = `SETTING_GYRO_MODE_SEND_RAW_ACCEL 0x0008 | SETTING_GYRO_MODE_SEND_RAW_GYRO 0x0010` (SDLCONST:542-543), settings encoded as `key u8, value u16 LE` (CMD:74-82 = packed `ControllerSetting`, SDLSTRUCT:36-40).

---

## 12. Cross-check against Valve's SDL code - what to trust

### 12.1 Agreement

Service UUID; no report id on air; 45-byte state notification; state layout for 0x45; 0x78 = 14-byte battery; controller name prefix; setting key 0x30 / value 0x0018 for the IMU; command ids.

### 12.2 The Android app's "feature write characteristic" is most likely a haptic output-report characteristic (INFERRED)

Facts feeding the inference:

1. The app writes to the first writable characteristic in `100f6cb5..100f6cbe` (BHM:374-376).
2. By Valve's formula those UUIDs are HID **output** reports 0x80..0x89, i.e. the haptic reports, each a short fixed-size struct (section 5.2).
3. The real feature/command characteristic is `100F6C34` (SDLIOS:85), which is outside both of the app's ranges and never touched.
4. A 64-byte write was rejected (CMD:52-56); short writes are accepted "with no error" regardless of content (BHM:176).
5. `[0x01, 0x81, 0x00]` made the controller buzz (BHM:486-488); `[0x8F, pad, on, off, repeat]` (8 bytes) vibrates (BHM:171).

Explanation: if the characteristic is `100F6CB5` = output report 0x80 `MsgHapticRumble { u8 type; u16 intensity; { u16 speed; s8 gain; } left, right; }` (SDLSTRUCT:162-172), then **any** short buffer is parsed as a rumble request. `8F 00 AE 17 BC 00 FF FF` becomes type 0x8F, intensity 0xAE00, left speed 0xBC17, left gain 0, right speed 0xFFFF: it vibrates, and "no amplitude parameter" / "intensity not monotonic" (BHM:183-186) follows because the bytes the app varies land in unrelated fields. `01 81 00` becomes type 1, intensity 0x0081: a buzz. Coincidentally, SDL's own Android path writes rumble to this characteristic as 8 bytes, because `Arrays.copyOfRange(report, 1, report.length - 1)` drops the last byte as well as the id (SDLJAVA:776). UNKNOWN: which characteristic Android actually enumerates first; this depends on the handle order on real hardware.

Consequences for the tweak:

- Do not reproduce the `0x8F` pulse-on-first-writable-characteristic scheme.
- Route haptics the way SDL does (section 12.4).
- Send commands (lizard, IMU) to `100F6C34` (section 12.3).

### 12.3 Command / feature channel over BLE per SDL (FACT)

Driver side (TRITON:135-149, lizard off + IMU on; same shape at TRITON:680-692):

```c
Uint8 buffer[HID_FEATURE_REPORT_BYTES] = { 1 };          // 64 bytes, buffer[0] = feature report id 1
FeatureReportMsg *msg = (FeatureReportMsg *)(buffer + 1);
msg->header.type = ID_SET_SETTINGS_VALUES;               // 0x87
msg->header.length = 1 * sizeof(ControllerSetting);      // 3
msg->payload.setSettingsValues.settings[0].settingNum = SETTING_LIZARD_MODE;    // 9
msg->payload.setSettingsValues.settings[0].settingValue = LIZARD_MODE_OFF;      // 0
if (ctx->report_sensors) {
    msg->header.length += 1 * sizeof(ControllerSetting);                         // 6
    msg->payload.setSettingsValues.settings[1].settingNum = SETTING_IMU_MODE;   // 48 = 0x30
    msg->payload.setSettingsValues.settings[1].settingValue = (SETTING_GYRO_MODE_SEND_RAW_ACCEL | SETTING_GYRO_MODE_SEND_RAW_GYRO); // 0x0018
}
rc = SDL_hid_send_feature_report(device->dev, buffer, sizeof(buffer));
```

Sent when a joystick is open: immediately (first update) and then every **3000 ms** (TRITON:500-505).

iOS transport side (SDLIOS:635; `hidFeatureReport` is `{ uint8_t id; bluetoothSegment segment; }` packed, SDLIOS:89-110):

```objc
[_bleSteamController writeValue:[NSData dataWithBytes:&report->segment length:MIN(length, 64)]
              forCharacteristic:_bleCharacteristicReport type:CBCharacteristicWriteWithResponse];
```

So on air, on `100F6C34`, **write with response**, the report-id byte is skipped and the value starts at the message type:

| Purpose | Bytes written to `100F6C34` (then zero padding) |
|---|---|
| Lizard off + IMU raw accel+gyro on (the periodic message when sensors are enabled) | `87 06 09 00 00 30 18 00` |
| Lizard off only | `87 03 09 00 00` |
| IMU on only (`SetSensorsEnabled(true)`) | `87 03 30 18 00` |
| IMU off | `87 03 30 00 00` |

Length actually written: SDL iOS passes `length = 64` and writes `MIN(64, 64) = 64` bytes starting one byte into a 64-byte buffer, i.e. 63 meaningful bytes plus one stray byte past the end (FACT from the code; an over-read in SDL). SDL Android writes `Arrays.copyOfRange(report, 1, report.length - 1)` = **62** bytes (SDLJAVA:759-761). UNKNOWN: whether the firmware accepts an unpadded short write on `100F6C34`. RECOMMENDATION: write 64 bytes, zero padded (matches the iOS path, minus the stray byte); if that fails with an ATT length/offset error try 62.

SDL comment on results: "fire-and-forget - we are going to not wait for the response here because all Steam Controller BLE send_feature_report's are ignored, except errors." (SDLIOS:633-634). Reading a feature report = plain GATT read of `100F6C34` (SDLIOS:663-666).

UNKNOWN (must be verified on hardware): that `100F6C34` exists on the SC2026 and accepts this framing. Evidence it does: SDL Android refuses to register a Triton unless `valveService.getCharacteristic(reportCharacteristic) != null` (SDLJAVA:638-644), and SDL iOS writes Triton feature reports to it unconditionally. The 2015-controller "enter Valve mode" write `C0 87 03 08 07 00` (SDLJAVA:65, 646-650) is explicitly **not** sent for Triton ("For Triton we just mark things registered", SDLJAVA:640-644).

Linux (HOGP, not the vendor service) additionally sends `ID_CLEAR_DIGITAL_MAPPINGS` (0x81) and sets `SETTING_STEAM_WATCHDOG_ENABLE = 0` so no keepalive is needed (LINUX:891-900). `SETTING_STEAM_WATCHDOG_ENABLE` = 71 = 0x47 by SDL's enum order (SDLCONST:421-508; counted, the enum has no explicit values). UNKNOWN whether that works over the vendor characteristic; SDL does not use it.

### 12.4 Haptics over BLE per SDL (FACT)

`send_report` (SDLIOS:599-618): look up the characteristic by `data[0]` (the output report id) in the map built with the `-0x35` rule, then

```objc
[_bleSteamController writeValue:[NSData dataWithBytes:&data[1] length:(length - 1)] forCharacteristic:aChar type:CBCharacteristicWriteWithResponse];
```

Rumble (TRITON:601-624): 10-byte report `80 | type=00 | intensity=00 00 | left.speed u16 LE | left.gain=00 | right.speed u16 LE | right.gain=00`, so the 9 bytes written to `100F6CB5` are `00 00 00 LL LH 00 RL RH 00` (left = low-frequency, right = high-frequency motor value 0..0xFFFF). "Steam Controller hardware safety timeout is around 50ms, so we resend rumble every 40ms" while either value is non-zero (TRITON:44-45, 507-510).

---

## 13. CoreBluetooth translation

### 13.1 Constants for the tweak

```objc
// Service
static NSString * const kSCValveService        = @"100F6C32-1735-4313-B402-38567131E5F3";   // BHM:27, SDLIOS:77
// Command / feature channel (read + write)
static NSString * const kSCFeatureChar         = @"100F6C34-1735-4313-B402-38567131E5F3";   // SDLIOS:85
// Input (notify), report id = 0x45, 45-byte TritonMTUNoQuat_t
static NSString * const kSCInputChar45         = @"100F6C7A-1735-4313-B402-38567131E5F3";   // SDLIOS:81
// Input (notify), report id = 0x47, 45-byte TritonMTUNoQuat32TS_t
static NSString * const kSCInputChar47         = @"100F6C7C-1735-4313-B402-38567131E5F3";   // SDLIOS:82
// Battery (notify), report id = 0x43, 14 bytes
static NSString * const kSCBatteryChar         = @"100F6C78-1735-4313-B402-38567131E5F3";   // BHM:52
// Haptic rumble output report 0x80 (write), 9-byte payload
static NSString * const kSCRumbleChar          = @"100F6CB5-1735-4313-B402-38567131E5F3";   // formula, section 5.2
// Do NOT use for the 2026 controller: 100F6C33 is the 2015 controller's input characteristic (SDLIOS:80)

#define SC_UUID_REPORT_ID_OFFSET   0x35     // uuidByte4 - 0x35 = HID report id (SDLIOS:775-777)
#define SC_STATE_REPORT_LEN        45       // SDLIOS:756, 763
#define SC_BATTERY_REPORT_LEN      14       // BHM:53
#define SC_FEATURE_WRITE_LEN       64       // SDLIOS:635 (62 on SDL Android, SDLJAVA:759)
#define SC_MAINTENANCE_INTERVAL_MS 3000     // TRITON:502
#define SC_RUMBLE_RESEND_MS        40       // TRITON:45
#define SC_VID                     0x28DE
#define SC_PID_BLE                 0x1303
```

`CBUUID.UUIDString` returns upper-case hex, which is what SDL's `sscanf("100F6C%x")` relies on (SDLIOS:773-775).

### 13.2 Step-by-step mapping

| Android step (source) | CoreBluetooth equivalent | Pitfalls |
|---|---|---|
| `BluetoothManager.adapter`, `isEnabled` (BHM:58-59, 75) | `[[CBCentralManager alloc] initWithDelegate:queue:options:]`, then wait for `centralManagerDidUpdateState:` == `CBManagerStatePoweredOn`. Nothing can be retrieved, scanned or connected before that: "it's never already in a powered-on state for a newly launched application" (SDLIOS:286-289). | Creating the manager triggers the system Bluetooth permission prompt for the **host process** (SDLIOS:269-270). The host Info.plist must contain `NSBluetoothAlwaysUsageDescription`, otherwise the process is killed at init [iOS-KB]. FACT: `LiveContainer/LiveContainer/Info.plist:96-99` has it; `LiveContainer/LiveProcess/Info.plist` does **not** (grep finds only `UIBackgroundModes` there, lines 122-125) - INFERRED risk when the guest runs inside the LiveProcess extension; must be tested. Handle `CBManagerStateUnauthorized` gracefully. Use a dedicated serial queue targeted at high priority, as Valve does: "we need to consume reports at a high priority to avoid the OS thinking we aren't really listening to the BLE device, as iOS on slower devices may stop delivery of packets to the app WITHOUT ACTUALLY DISCONNECTING FROM THE DEVICE if we don't react quickly enough" (SDLIOS:276-284). The guest app may own its own `CBCentralManager`; a second manager in the same process is fine [iOS-KB]. |
| `adapter.bondedDevices` filtered by name (BHM:77-88) | There is no bonded-device list API. Use, in this order: (1) `retrievePeripheralsWithIdentifiers:` with an `NSUUID` saved from a previous session; (2) `retrieveConnectedPeripheralsWithServices:`; (3) a scan. | (2) is the essential one for a controller already paired and connected in iPadOS Settings: such a device is **not advertising**, so a scan never finds it. SDL uses `retrieveConnectedPeripheralsWithServices:@[ [CBUUID UUIDWithString:@"180A"] ]` and keeps peripherals whose `name` has prefix `@"Steam"` (SDLIOS:356-370). RECOMMENDATION: pass `@[kSCValveService, @"180A"]`; accept by name prefix `"Steam Ctrl"` (SDLJAVA:705) or, if the name is nil, by presence of the Valve service after connecting. The method requires a non-empty service list, and "this set can include peripherals which were connected by other applications, which will need to be connected locally via connectPeripheral:options: before they can be used" (iPhoneOS27.3 SDK `CBCentralManager.h:156-165`). There is no API returning "all connected peripherals" without a service list. Re-poll periodically while nothing is found; SDL rate-limits this to once per 5 s (SDLIOS:339-341). A MAC address is never available on iOS; persist `peripheral.identifier` instead (it replaces Android's saved address, `Prefs.kt:142-147`) [iOS-KB]. |
| (no scan in the Android app) | `scanForPeripheralsWithServices:nil options:nil`; in `didDiscoverPeripheral` match `advertisementData[CBAdvertisementDataLocalNameKey]` prefix `"Steam"` (SDLIOS:389, 483-496). SDL scans 20 s at power-on only if no connected controller was found, and again on every return to foreground (SDLIOS:318-322, 436-443). | A service-filtered scan is not usable: the Valve service is not in the advertising packet (SDLIOS:438-441; stated for the 2015 controller, UNKNOWN for SC2026). Do not scan continuously: "it drains battery, causes other nearby people to have a hard time pairing their Steam Controllers, and may also trigger firmware weirdness" (SDLIOS:431-435). Scanning is only needed for a controller in pairing mode (B + R1 + Steam, blue LED) that is not yet known to iPadOS. |
| `device.connectGatt(ctx, false, cb, TRANSPORT_LE)` (BHM:99) | Retain the `CBPeripheral` strongly, set `peripheral.delegate`, then `[central connectPeripheral:peripheral options:nil]`; continue in `centralManager:didConnectPeripheral:`. | Required even when the system already holds the link (SDK header text above). The peripheral is deallocated and the connect silently cancelled if nothing retains it [iOS-KB]. A pending `connectPeripheral:` never times out [iOS-KB]: add your own timer if a timeout is wanted, and conversely use this as the reconnect mechanism (below). Transport selection does not exist; CoreBluetooth is LE-only. |
| `requestConnectionPriority(CONNECTION_PRIORITY_HIGH)` (BHM:304) | **No equivalent.** A central app cannot set connection parameters on iOS; the peripheral requests them and iOS accepts within Apple's limits [iOS-KB]. | Expect whatever interval the controller negotiates. UNKNOWN report rate on iPad; references measured 66-157 Hz over BLE on other hosts (section 1 item 9). |
| `requestMtu(100)` + `onMtuChanged` (BHM:309, 331-338) | **No equivalent and no callback.** iOS negotiates ATT MTU (and data length extension) on its own right after connecting [iOS-KB]. Drop the MTU_REQUESTED state. | Sanity checks instead: `[peripheral maximumWriteValueLengthForType:CBCharacteristicWriteWithoutResponse]` returns ATT_MTU - 3; it must be >= 45 for full state notifications and >= 64 for single-PDU feature writes. If a state notification arrives shorter than 45 bytes, log it and drop it (SDL logs "incoming data is %lu bytes should be exactly %d", SDLIOS:810-813). Valve notes "Triton controllers require DLE support" (SDLJAVA:576-577). |
| `discoverServices()` + `onServicesDiscovered` (BHM:336-383) | `[peripheral discoverServices:@[valveServiceUUID]]` -> `peripheral:didDiscoverServices:` -> `[peripheral discoverCharacteristics:nil forService:service]` -> `peripheral:didDiscoverCharacteristicsForService:error:`. SDL passes nil to both (SDLIOS:581, 720). | Two-stage on iOS (services, then characteristics per service). Check the `error` argument and the "Valve service not found" case, and fail with a timeout instead of hanging as the Android app does (section 4.4). The HID service 0x1812 is not exposed to apps by CoreBluetooth [iOS-KB], which is the same situation as on Android (BHM:14) and the reason the vendor service is the only route. iOS caches the GATT database of bonded devices; implement `peripheral:didModifyServices:` and rediscover [iOS-KB]. |
| Characteristic selection by UUID range + property (BHM:364-377) | Select by exact UUID per section 13.1: input = `100F6C7A` or `100F6C7C` (remember which, it decides the parser layout and the report id), feature = `100F6C34`, outputs = every `100F6Cxx` with `xx - 0x35 >= 0x80`, optional battery = `100F6C78`. | Do not copy the Android range logic (sections 1.4-1.6, 12.2). Check `characteristic.properties` (`CBCharacteristicPropertyNotify 0x10`, `...Indicate 0x20`, `...Write 0x08`, `...WriteWithoutResponse 0x04`; SDK `CBCharacteristic.h:35-40`) and log the full table once: the property bits of the real device are UNKNOWN. |
| `setCharacteristicNotification` + write `01 00` to CCCD 0x2902, one at a time, wait for `onDescriptorWrite` (BHM:494-508, 385-392) | `[peripheral setNotifyValue:YES forCharacteristic:ch]` -> `peripheral:didUpdateNotificationStateForCharacteristic:error:`. Never write the 0x2902 descriptor yourself; CoreBluetooth rejects direct CCCD writes [iOS-KB]. | CoreBluetooth serialises GATT operations internally, so several `setNotifyValue:` calls may be issued back to back; no manual queue is needed [iOS-KB]. Do check `error` and `ch.isNotifying` in the callback. Valve's experience: the call "will silently fail until the pairing finalizes with user acceptance", so SDL simply **re-issues `setNotifyValue:YES` on every enumeration pass until the first input report arrives** (SDLIOS:979-988) and treats the first input notification as the readiness signal (SDLIOS:794-805). RECOMMENDATION: retry `setNotifyValue:YES` on a timer (for example every 1 s) until the first state notification; the interval is my choice, SDL's cadence is whatever its caller's polling rate is. |
| Bond must pre-exist; no pairing code (section 3) | No pairing API exists. iOS starts pairing by itself when an attribute that requires encryption is accessed, typically the first `setNotifyValue:` / read / write, and shows the system pairing alert [iOS-KB]. If the controller is already paired in Settings > Bluetooth, the link is already encrypted and no prompt appears. | "CoreBluetooth has no notification of the pairing acknowledgement" (SDLIOS:794-796). While the pairing alert is up the app receives `UIApplicationWillResignActive`; SDL keeps a `nPendingPairs` counter specifically so that it does **not** tear down connections in that case (SDLIOS:297-301). Errors to expect in the delegate callbacks before pairing completes: `CBATTErrorInsufficientAuthentication 0x05`, `CBATTErrorInsufficientEncryption 0x0F` (SDK `CBError.h:60, 70`); after the user removed the pairing on one side: `CBErrorPeerRemovedPairingInformation = 14` (SDK `CBError.h:43`), which requires "Forget This Device" in Settings. UNKNOWN whether the SC2026's vendor characteristics require encryption at all. Valve warns that handing a not-yet-ready device to higher layers "can actually corrupt the BLE stack for the entire system" (SDLIOS:973-978): send nothing before the first input report. |
| READY, then two haptic-stop writes (BHM:453-459) | On the first state notification: mark ready, start the 3000 ms maintenance timer, and send the settings message of section 12.3 immediately. | This is where the tweak must differ from the Android app: lizard-off + IMU-on go to `100F6C34`. Optionally send a zero rumble (`00 00 00 00 00 00 00 00 00` on `100F6CB5`) to stop a stale effect. |
| `onCharacteristicChanged` (BHM:405-446) | `peripheral:didUpdateValueForCharacteristic:error:`; use `characteristic.value` (copy the bytes immediately) and branch on `characteristic.UUID`. | The same callback also delivers the result of `readValueForCharacteristic:` (SDLIOS:824-836), so always branch on UUID. No report id on air: either prepend `uuidByte - 0x35` as SDL does (SDLIOS:589-597) or parse directly with notification offsets (section 8.2, column 2). Runs on the manager's queue; hand the sample to the GameController/CoreMotion shim through a lock-free or mutex-protected latest-state slot, never by blocking this queue. One notification = one report; no reassembly. |
| Write queue, 1 in flight, max 8, drop oldest (BHM:129-163) | With response: `writeValue:forCharacteristic:type:CBCharacteristicWriteWithResponse` -> `peripheral:didWriteValueForCharacteristic:error:`. Without response: check `peripheral.canSendWriteWithoutResponse`; if NO, wait for `peripheralIsReadyToSendWriteWithoutResponse:` (SDK `CBPeripheral.h:106-112, 200-201, 463`). | Unlike Android, CoreBluetooth queues with-response writes itself, so a second write is not silently dropped [iOS-KB]. A without-response write has **no** completion callback on iOS (Android's `onCharacteristicWrite` pump has no direct analogue). Keep the Android idea of a small bounded "latest value wins" slot for rumble so a backlog cannot build up. SDL uses `CBCharacteristicWriteWithResponse` for everything (SDLIOS:603, 613, 635); choose by the characteristic's property bits. |
| `sendHeartbeat()` no-op every 2000 ms (BHM:267-269; CS:431-436) | Timer every 3000 ms writing the settings message to `100F6C34` (TRITON:500-505). | Opposite of the Android app, see section 9. If the timer stops (app suspended) the firmware watchdog restores lizard mode and presumably drops the IMU setting ("Lizard mode id automatically re-enabled by watchdog", TRITON:704); resend immediately on return to foreground. |
| `sendRumble` 8-byte `8F` pulse, NO_RESPONSE (BHM:204-246) | 9-byte `MsgHapticRumble` body to `100F6CB5`, resend every 40 ms while non-zero (section 12.4). | Do not port the pulse math. |
| `STATE_DISCONNECTED` -> stop service; `ACL_CONNECTED` broadcast -> restart (section 10) | `centralManager:didDisconnectPeripheral:error:` -> clear characteristic references, mark not ready, stop timers, then immediately call `connectPeripheral:options:` again on the same retained `CBPeripheral`. The request stays pending indefinitely and completes when the controller is switched on again [iOS-KB]. | Characteristic and service objects are invalid after a disconnect: rediscover everything on each `didConnectPeripheral` [iOS-KB]. Alternatives present in the SDK: `CBConnectPeripheralOptionEnableAutoReconnect` (iOS 17+, `CBCentralManagerConstants.h:222`) with `centralManager:didDisconnectPeripheral:timestamp:isReconnecting:error:` (`CBCentralManager.h:367`); and, as the nearest analogue of `ACL_CONNECTED`, `registerForConnectionEventsWithOptions:` with `CBConnectionEventMatchingOptionServiceUUIDs` / `...PeripheralUUIDs` -> `centralManager:connectionEventDidOccur:forPeripheral:` (`CBCentralManager.h:242, 379`; `CBCentralManagerConstants.h:197, 209`) - INFERRED usable to learn that the system connected the controller; untested. Also handle `didFailToConnectPeripheral` (SDLIOS:476-481) and `CBManagerStatePoweredOff`/`Resetting` (all peripherals become invalid; retrieve again after the next PoweredOn) [iOS-KB]. |
| `gatt.disconnect(); gatt.close()` (BHM:102-118) | `[central cancelPeripheralConnection:peripheral]`. Optionally `setNotifyValue:NO` first (SDL does on close, SDLIOS:1068-1071). | This only drops the app's logical connection; the physical link stays up while iPadOS uses the controller [iOS-KB]. Let any final write complete before cancelling (the Android app gets this wrong, section 10). |
| Foreground service + manifest receiver (CS, ALR) | Nothing comparable is needed: the tweak lives inside the game process. | See 13.3. |

### 13.3 State restoration and background behaviour

- FACT: SDL does **not** use state restoration (no `CBCentralManagerOptionRestoreIdentifierKey`; manager created with `initWithDelegate:queue:` only, SDLIOS:289).
- FACT: SDL's background policy: on `UIApplicationWillResignActiveNotification`, unless a pairing is pending, call `onDisconnect` + `cancelPeripheralConnection:` for every controller and empty the device map (SDLIOS:297-313); on `UIApplicationDidBecomeActiveNotification`, force `updateConnectedSteamControllers` and start a 20 s scan (SDLIOS:318-322).
- FACT: both LiveContainer Info.plists declare the `bluetooth-central` background mode (`LiveContainer/LiveContainer/Info.plist:217-220`, `LiveContainer/LiveProcess/Info.plist:122-125`), so a guest's BLE connection is allowed to keep delivering events in the background.
- RECOMMENDATION: do not use state restoration in the tweak. Reasons [iOS-KB]: passing a restore identifier obliges the delegate to implement `centralManager:willRestoreState:` (SDK `CBCentralManager.h:292`) and makes iOS relaunch the *host* app (LiveContainer) into the background, where the tweak and the guest are not loaded; the identifier is scoped to the host bundle and would be shared by every guest; and a gamepad is useless without a foreground game. Persist only `peripheral.identifier` (in the guest's own defaults) to speed up the next launch.
- RECOMMENDATION for foreground/background: keep the connection across resign-active (the pairing alert, Control Centre and notification banners all cause resign-active); on did-enter-background stop the maintenance and rumble timers and send a zero rumble; on did-become-active re-run `retrieveConnectedPeripheralsWithServices:` if not connected, re-send the settings message, restart timers. Never block the BLE queue: Valve observed iOS silently stopping delivery when the app is slow to consume (SDLIOS:279-281).
- INFERRED iPad-specific risk: because iPadOS itself is connected to the controller's HID service, lizard-mode keyboard/mouse output (if the firmware produces any over BLE) would reach iPadOS as pointer/keyboard input. The Android measurement says the controller's HOGP keyboard and mouse nodes emit nothing over BLE (BHM:461-473), so this is probably a non-issue, but it is UNKNOWN on iPadOS and is one more reason to keep `SETTING_LIZARD_MODE = 0` asserted.

### 13.4 Recommended iOS state machine (RECOMMENDATION; mirrors section 4.2 with the gaps closed)

```
IDLE
  -> (PoweredOn) FINDING      retrievePeripheralsWithIdentifiers / retrieveConnectedPeripheralsWithServices
                              every 5 s; optional 20 s name scan when nothing is found
  -> CONNECTING               connectPeripheral:options:nil            (pending connect = auto-reconnect)
  -> DISCOVERING_SERVICES     discoverServices:@[Valve]                (timeout ~5 s -> cancel + FINDING)
  -> DISCOVERING_CHARS        discoverCharacteristics:nil              (timeout ~5 s)
                              require: input (7A or 7C) and feature (34); else log table + fail
  -> SUBSCRIBING              setNotifyValue:YES on input (+ 78 battery optional);
                              re-issue every ~1 s until first state notification (pairing may be in progress)
  -> READY                    on first 45-byte state notification:
                                write 87 06 09 00 00 30 18 00 (+pad) to 34, then every 3000 ms
                                rumble: 9 bytes to B5, resend every 40 ms while non-zero
  any state -> (didDisconnect / PoweredOff) clear chars, stop timers -> CONNECTING (same peripheral) or FINDING
```

The timeouts and retry periods above are my choices; the reference has none (section 4.4). Values taken from references: 5 s retrieve throttle (SDLIOS:340), 20 s scan (SDLIOS:442), 3000 ms maintenance (TRITON:502), 40 ms rumble resend (TRITON:45).

---

## 14. Consolidated UNKNOWN list

1. Which characteristics actually exist in the Valve service on SC2026 hardware/firmware, their order, and their exact property bits (the Android app logs them at runtime only, BHM:349-354).
2. Whether a given firmware exposes `100F6C7A` (0x45), `100F6C7C` (0x47), or both; and if both, which one streams.
3. Whether `100F6C34` exists on the SC2026 and accepts `[0x87, len, settings...]`; accepted write length (64 vs 62 vs unpadded). Valve's code assumes it does; no hardware confirmation in `refs/`.
4. Whether the IMU fields in the 45-byte BLE notification are populated without `SETTING_IMU_MODE` being set (the Android app never set it and its debug screen only shows whatever arrives).
5. Whether the vendor characteristics/CCCDs require an encrypted, bonded link; whether iPadOS shows a pairing prompt for a controller not yet paired in Settings.
6. What the SC2026 advertises (local name beyond the `"Steam Ctrl"` prefix, service UUIDs, manufacturer data).
7. Meaning of the 5-byte notification on `100F6C79` (report 0x44); purpose of 0x75/0x76/0x77/0x7B and 0xBB..0xBE if present.
8. Which characteristic the Android app's `featureWriteChar` really resolves to on hardware (inferred `100F6CB5`).
9. Real BLE report rate (66 / ~150 / ~157 Hz claims) and what iPadOS will negotiate.
10. Timestamp unit of the u32 IMU timestamp in report 0x45 (Android comment "~16us" vs SDL microseconds).
11. Whether `retrieveConnectedPeripheralsWithServices:` with the Valve service UUID (rather than SDL's 0x180A) returns the system-connected controller; whether `peripheral.name` is populated for it.
12. Whether lizard mode produces any keyboard/mouse input to iPadOS over BLE.
13. Whether CBCentralManager can be created inside LiveContainer's LiveProcess extension, whose Info.plist lacks `NSBluetoothAlwaysUsageDescription`.

## 15. Consolidated INFERRED list

1. The `+0x35` UUID formula also holds for input reports (0x78 -> 0x43, 0x79 -> 0x44, 0x7A -> 0x45).
2. The Android app's write characteristic is the rumble output report (`100F6CB5`), which explains its "raw command channel" observations (section 12.2).
3. GATT status 7 on the 64-byte write was ATT Invalid Offset from a long write to a short attribute, not "invalid attribute length".
4. A 45-byte notification needs ATT_MTU >= 48; hence the mandatory MTU request on Android and the "DLE required" remark in SDL.
5. Over BLE the state notification is always 45 bytes, so length cannot signal IMU validity.
6. The Android shutdown path transmits at most one of its two stop writes.
7. Risk items in 13.2/13.3 marked INFERRED (LiveProcess plist, connection-events API, iPadOS lizard input).
