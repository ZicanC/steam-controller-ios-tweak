// SCProtocol — wire format of the 2026 Steam Controller ("Triton" / "Ibex") over Bluetooth LE.
//
// Plain C, no platform dependencies, so it is unit-tested on the Mac.
//
// Byte layout, command ids and scale factors follow Valve's SDL driver
// (SDL_hidapi_steam_triton.c, steam/controller_structs.h, hidapi/ios/hid.m; zlib licence) and
// were cross-checked against the Linux hid-steam driver, SteamController-Android and
// SteamlessController (both MIT). See docs/spec/00-consolidated.md.
//
// Offsets are into the raw GATT notification value. That value carries NO report-id byte:
// byte 0 is the sequence counter. Tables written for USB/HID are shifted by one.

#ifndef SC_PROTOCOL_H
#define SC_PROTOCOL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#pragma mark - GATT

// Every UUID shares this suffix; only the first 32 bits differ.
#define SC_UUID_SUFFIX          "-1735-4313-B402-38567131E5F3"
#define SC_UUID_SERVICE         "100F6C32" SC_UUID_SUFFIX
#define SC_UUID_INPUT_A         "100F6C7A" SC_UUID_SUFFIX   // report 0x45, notify, 45 bytes
#define SC_UUID_INPUT_B         "100F6C7C" SC_UUID_SUFFIX   // report 0x47, notify, 45 bytes
#define SC_UUID_FEATURE         "100F6C34" SC_UUID_SUFFIX   // commands, read + write
#define SC_UUID_BATTERY         "100F6C78" SC_UUID_SUFFIX   // report 0x43, notify, 14 bytes
#define SC_UUID_RUMBLE          "100F6CB5" SC_UUID_SUFFIX   // output report 0x80, write
#define SC_UUID_PAD_PULSE       "100F6CB6" SC_UUID_SUFFIX   // output report 0x81 (trackpad haptic pulse), write

#define SC_BLE_NAME_PREFIX      "Steam"                     // advertised name starts "Steam Ctrl"

#pragma mark - Input reports

typedef enum {
    SCReportUnknown = 0,
    SCReportStateA  = 0x45,   // characteristic 100F6C7A
    SCReportStateB  = 0x47,   // characteristic 100F6C7C
    SCReportBattery = 0x43,   // characteristic 100F6C78
} SCReportKind;

#define SC_STATE_LEN    45
#define SC_BATTERY_LEN  14

// Button masks of the 32-bit little-endian field at offset 1.
enum {
    SC_BTN_A            = 0x00000001,
    SC_BTN_B            = 0x00000002,
    SC_BTN_X            = 0x00000004,
    SC_BTN_Y            = 0x00000008,
    SC_BTN_QAM          = 0x00000010,   // Quick Access ("...")
    SC_BTN_R3           = 0x00000020,   // right stick click
    SC_BTN_MENU         = 0x00000040,   // right centre button: Menu / Start
    SC_BTN_R4           = 0x00000080,   // right upper back paddle
    SC_BTN_R5           = 0x00000100,   // right lower back paddle
    SC_BTN_RB           = 0x00000200,
    SC_BTN_DPAD_DOWN    = 0x00000400,
    SC_BTN_DPAD_RIGHT   = 0x00000800,
    SC_BTN_DPAD_LEFT    = 0x00001000,
    SC_BTN_DPAD_UP      = 0x00002000,
    SC_BTN_VIEW         = 0x00004000,   // left centre button: View / Back
    SC_BTN_L3           = 0x00008000,   // left stick click
    SC_BTN_STEAM        = 0x00010000,
    SC_BTN_L4           = 0x00020000,   // left upper back paddle
    SC_BTN_L5           = 0x00040000,   // left lower back paddle
    SC_BTN_LB           = 0x00080000,
    SC_BTN_RSTICK_TOUCH = 0x00100000,
    SC_BTN_RPAD_TOUCH   = 0x00200000,
    SC_BTN_RPAD_CLICK   = 0x00400000,
    SC_BTN_RT_FULL      = 0x00800000,   // right trigger fully pulled
    SC_BTN_LSTICK_TOUCH = 0x01000000,
    SC_BTN_LPAD_TOUCH   = 0x02000000,
    SC_BTN_LPAD_CLICK   = 0x04000000,
    SC_BTN_LT_FULL      = 0x08000000,   // left trigger fully pulled
    SC_BTN_RGRIP_TOUCH  = 0x10000000,
    SC_BTN_LGRIP_TOUCH  = 0x20000000,
};

// One decoded state report. All values are raw device units.
typedef struct {
    SCReportKind kind;          // SCReportStateA or SCReportStateB
    uint8_t  seq;               // rolling counter
    uint32_t buttons;           // SC_BTN_*
    int16_t  trigL, trigR;      // 0 released .. 32767 full
    int16_t  lx, ly, rx, ry;    // sticks, +x right, +y UP
    int16_t  lpadX, lpadY;      // trackpads; meaningful only while the touch bit is set
    uint16_t lpadPressure;
    int16_t  rpadX, rpadY;
    uint16_t rpadPressure;
    uint32_t imuTimestamp;      // layout A: u32, 1 us units. Layout B: u16, 32 us units.
    int16_t  accel[3];          // raw X, Y, Z; 16384 counts = 1 g
    int16_t  gyro[3];           // raw X, Y, Z; 32768 counts = 2000 deg/s
} SCRawState;

enum {
    SC_CHARGE_RESET       = 0,
    SC_CHARGE_DISCHARGING = 1,
    SC_CHARGE_CHARGING    = 2,
    SC_CHARGE_CHECKING    = 3,  // the power source is being looked at
    SC_CHARGE_DONE        = 4,  // full, on external power
};

typedef struct {
    uint8_t  chargeState;       // SC_CHARGE_*
    uint8_t  percent;           // 0..100
    uint16_t batteryMillivolts;
} SCBattery;

// Decodes a state notification. `kind` comes from the characteristic it arrived on, never
// from the length: both layouts are 45 bytes. Returns false unless len == SC_STATE_LEN.
bool SCParseState(SCReportKind kind, const uint8_t *bytes, size_t len, SCRawState *out);

// Decodes a battery notification. Returns false unless len == SC_BATTERY_LEN.
bool SCParseBattery(const uint8_t *bytes, size_t len, SCBattery *out);

// Inverse of SCParseState, used by the synthetic source and the tests. `out` must hold
// SC_STATE_LEN bytes. `state->kind` selects the layout.
void SCEncodeState(const SCRawState *state, uint8_t out[SC_STATE_LEN]);

// Microseconds between two IMU timestamps of the same layout, handling wrap-around.
uint32_t SCImuTimestampDeltaMicros(SCReportKind kind, uint32_t previous, uint32_t current);

#pragma mark - Scale

#define SC_GYRO_DPS_PER_LSB   0.06103515625             // 2000 / 32768
#define SC_GYRO_RAD_PER_LSB   0.0010652644360316951     // the same in rad/s
#define SC_ACCEL_G_PER_LSB    6.103515625e-05           // 1 / 16384

#pragma mark - Commands (feature channel)

// A feature message as written to SC_UUID_FEATURE: [cmd][len][payload], zero padded.
// Over BLE the HID report id is not sent.
#define SC_FEATURE_LEN 64

#define SC_CMD_CLEAR_DIGITAL_MAPPINGS   0x81
#define SC_CMD_SET_DEFAULT_MAPPINGS     0x85
#define SC_CMD_SET_SETTINGS             0x87
#define SC_CMD_LOAD_DEFAULT_SETTINGS    0x8E

#define SC_SETTING_LIZARD_MODE          0x09
#define SC_SETTING_IMU_MODE             0x30
#define SC_SETTING_STEAM_WATCHDOG       0x47
#define SC_IMU_MODE_RAW_ACCEL_GYRO      0x0018

typedef enum {
    SCFeatureMaintenance = 0,     // lizard mode off + IMU raw accel/gyro on. Re-sent every 2 s.
    SCFeatureLizardOff,           // lizard mode off only
    SCFeatureImuOff,
    SCFeatureClearDigitalMappings,
    SCFeatureLizardOffWatchdogOff,
    SCFeatureSetDefaultMappings,
    SCFeatureLoadDefaultSettings,
    SCFeatureCount
} SCFeatureMessage;

// Fills `out` (SC_FEATURE_LEN bytes, zero padded) and returns the number of meaningful
// bytes (2 + payload length), or 0 for an unknown message.
size_t SCBuildFeature(SCFeatureMessage message, uint8_t out[SC_FEATURE_LEN]);

// Rumble output report body for SC_UUID_RUMBLE (9 bytes, no report id).
#define SC_RUMBLE_LEN 9
void SCBuildRumble(uint16_t lowFrequency, uint16_t highFrequency, uint8_t out[SC_RUMBLE_LEN]);

// Trackpad haptic pulse body for SC_UUID_PAD_PULSE (7 bytes, no report id): { u8 side,
// u16 on_us, u16 off_us, u16 repeat_count }, as Linux's steam_haptic_pulse and SDL's
// MsgHapticPulse write it. The firmware gives the pad's actuator `repeat` pulses of
// `onMicros`, `offMicros` apart. On this report left and right are swapped "for legacy
// reasons" (Linux), which SCBuildPadPulse takes care of.
#define SC_PULSE_LEN 7
typedef enum { SCPadLeft = 0, SCPadRight = 1, SCPadBoth = 2 } SCPadSide;
void SCBuildPadPulse(SCPadSide pad, uint16_t onMicros, uint16_t offMicros, uint16_t repeat, uint8_t out[SC_PULSE_LEN]);

#ifdef __cplusplus
}
#endif

#endif
