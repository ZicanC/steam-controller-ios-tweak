// SCProtocol — see SCProtocol.h.
//
// Layout and constants follow Valve's SDL driver (SDL_hidapi_steam_triton.c and
// steam/controller_structs.h, zlib licence, Copyright (C) Sam Lantinga and Valve Corporation).

#include "SCProtocol.h"

#include <string.h>

#pragma mark - Offsets into the raw notification value

// Common to both layouts.
enum {
    kOffSeq      = 0,
    kOffButtons  = 1,   // u32
    kOffTrigL    = 5,   // s16
    kOffTrigR    = 7,
    kOffLStickX  = 9,
    kOffLStickY  = 11,
    kOffRStickX  = 13,
    kOffRStickY  = 15,
    kOffAccel    = 33,  // 3 x s16
    kOffGyro     = 39,  // 3 x s16
};

// Layout A (report 0x45): pads directly after the sticks, 32-bit IMU timestamp.
enum {
    kAOffLPadX     = 17,
    kAOffLPadY     = 19,
    kAOffLPadPress = 21,
    kAOffRPadX     = 23,
    kAOffRPadY     = 25,
    kAOffRPadPress = 27,
    kAOffImuTs     = 29,    // u32, microseconds
};

// Layout B (report 0x47): a 16-bit trackpad timestamp pushes the pads back by two bytes and
// the IMU timestamp shrinks to 16 bits to make room.
enum {
    kBOffPadTs     = 17,    // u16, unused
    kBOffLPadX     = 19,
    kBOffLPadY     = 21,
    kBOffLPadPress = 23,
    kBOffRPadX     = 25,
    kBOffRPadY     = 27,
    kBOffRPadPress = 29,
    kBOffImuTs     = 31,    // u16, units of 32 microseconds
};

#define SC_LAYOUT_B_TICK_MICROS 32u

static inline uint16_t rd16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static inline int16_t  rds16(const uint8_t *p) { return (int16_t)rd16(p); }
static inline uint32_t rd32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static inline void wr16(uint8_t *p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
static inline void wr32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24);
}

#pragma mark - Input reports

bool SCParseState(SCReportKind kind, const uint8_t *bytes, size_t len, SCRawState *out) {
    if (!bytes || !out || len != SC_STATE_LEN) return false;
    if (kind != SCReportStateA && kind != SCReportStateB) return false;

    memset(out, 0, sizeof(*out));
    out->kind    = kind;
    out->seq     = bytes[kOffSeq];
    out->buttons = rd32(bytes + kOffButtons);
    out->trigL   = rds16(bytes + kOffTrigL);
    out->trigR   = rds16(bytes + kOffTrigR);
    out->lx      = rds16(bytes + kOffLStickX);
    out->ly      = rds16(bytes + kOffLStickY);
    out->rx      = rds16(bytes + kOffRStickX);
    out->ry      = rds16(bytes + kOffRStickY);

    if (kind == SCReportStateA) {
        out->lpadX        = rds16(bytes + kAOffLPadX);
        out->lpadY        = rds16(bytes + kAOffLPadY);
        out->lpadPressure = rd16(bytes + kAOffLPadPress);
        out->rpadX        = rds16(bytes + kAOffRPadX);
        out->rpadY        = rds16(bytes + kAOffRPadY);
        out->rpadPressure = rd16(bytes + kAOffRPadPress);
        out->imuTimestamp = rd32(bytes + kAOffImuTs);
    } else {
        out->lpadX        = rds16(bytes + kBOffLPadX);
        out->lpadY        = rds16(bytes + kBOffLPadY);
        out->lpadPressure = rd16(bytes + kBOffLPadPress);
        out->rpadX        = rds16(bytes + kBOffRPadX);
        out->rpadY        = rds16(bytes + kBOffRPadY);
        out->rpadPressure = rd16(bytes + kBOffRPadPress);
        out->imuTimestamp = rd16(bytes + kBOffImuTs);
    }

    for (int i = 0; i < 3; i++) {
        out->accel[i] = rds16(bytes + kOffAccel + 2 * i);
        out->gyro[i]  = rds16(bytes + kOffGyro + 2 * i);
    }
    return true;
}

bool SCParseBattery(const uint8_t *bytes, size_t len, SCBattery *out) {
    if (!bytes || !out || len != SC_BATTERY_LEN) return false;
    out->chargeState       = bytes[0];
    out->percent           = bytes[1] > 100 ? 100 : bytes[1];
    out->batteryMillivolts = rd16(bytes + 2);
    return true;
}

void SCEncodeState(const SCRawState *state, uint8_t out[SC_STATE_LEN]) {
    memset(out, 0, SC_STATE_LEN);
    out[kOffSeq] = state->seq;
    wr32(out + kOffButtons, state->buttons);
    wr16(out + kOffTrigL, (uint16_t)state->trigL);
    wr16(out + kOffTrigR, (uint16_t)state->trigR);
    wr16(out + kOffLStickX, (uint16_t)state->lx);
    wr16(out + kOffLStickY, (uint16_t)state->ly);
    wr16(out + kOffRStickX, (uint16_t)state->rx);
    wr16(out + kOffRStickY, (uint16_t)state->ry);

    if (state->kind == SCReportStateB) {
        wr16(out + kBOffLPadX, (uint16_t)state->lpadX);
        wr16(out + kBOffLPadY, (uint16_t)state->lpadY);
        wr16(out + kBOffLPadPress, state->lpadPressure);
        wr16(out + kBOffRPadX, (uint16_t)state->rpadX);
        wr16(out + kBOffRPadY, (uint16_t)state->rpadY);
        wr16(out + kBOffRPadPress, state->rpadPressure);
        wr16(out + kBOffImuTs, (uint16_t)state->imuTimestamp);
    } else {
        wr16(out + kAOffLPadX, (uint16_t)state->lpadX);
        wr16(out + kAOffLPadY, (uint16_t)state->lpadY);
        wr16(out + kAOffLPadPress, state->lpadPressure);
        wr16(out + kAOffRPadX, (uint16_t)state->rpadX);
        wr16(out + kAOffRPadY, (uint16_t)state->rpadY);
        wr16(out + kAOffRPadPress, state->rpadPressure);
        wr32(out + kAOffImuTs, state->imuTimestamp);
    }

    for (int i = 0; i < 3; i++) {
        wr16(out + kOffAccel + 2 * i, (uint16_t)state->accel[i]);
        wr16(out + kOffGyro + 2 * i, (uint16_t)state->gyro[i]);
    }
}

uint32_t SCImuTimestampDeltaMicros(SCReportKind kind, uint32_t previous, uint32_t current) {
    if (kind == SCReportStateB) {
        // 16-bit counter: subtract in 16 bits so a wrap gives the right small delta.
        uint16_t ticks = (uint16_t)((uint16_t)current - (uint16_t)previous);
        return (uint32_t)ticks * SC_LAYOUT_B_TICK_MICROS;
    }
    return current - previous;   // unsigned arithmetic handles the 32-bit wrap
}

#pragma mark - Commands

// Appends one {setting, u16 LE value} record to a SET_SETTINGS payload.
static size_t appendSetting(uint8_t *out, size_t at, uint8_t setting, uint16_t value) {
    out[at] = setting;
    wr16(out + at + 1, value);
    return at + 3;
}

size_t SCBuildFeature(SCFeatureMessage message, uint8_t out[SC_FEATURE_LEN]) {
    memset(out, 0, SC_FEATURE_LEN);
    size_t end = 2;     // payload starts after [cmd][len]

    switch (message) {
        case SCFeatureMaintenance:
            out[0] = SC_CMD_SET_SETTINGS;
            end = appendSetting(out, end, SC_SETTING_LIZARD_MODE, 0);
            end = appendSetting(out, end, SC_SETTING_IMU_MODE, SC_IMU_MODE_RAW_ACCEL_GYRO);
            break;
        case SCFeatureLizardOff:
            out[0] = SC_CMD_SET_SETTINGS;
            end = appendSetting(out, end, SC_SETTING_LIZARD_MODE, 0);
            break;
        case SCFeatureImuOff:
            out[0] = SC_CMD_SET_SETTINGS;
            end = appendSetting(out, end, SC_SETTING_IMU_MODE, 0);
            break;
        case SCFeatureLizardOffWatchdogOff:
            out[0] = SC_CMD_SET_SETTINGS;
            end = appendSetting(out, end, SC_SETTING_LIZARD_MODE, 0);
            end = appendSetting(out, end, SC_SETTING_STEAM_WATCHDOG, 0);
            break;
        case SCFeatureClearDigitalMappings:
            out[0] = SC_CMD_CLEAR_DIGITAL_MAPPINGS;
            break;
        case SCFeatureSetDefaultMappings:
            out[0] = SC_CMD_SET_DEFAULT_MAPPINGS;
            break;
        case SCFeatureLoadDefaultSettings:
            out[0] = SC_CMD_LOAD_DEFAULT_SETTINGS;
            break;
        default:
            return 0;
    }
    out[1] = (uint8_t)(end - 2);
    return end;
}

void SCBuildRumble(uint16_t lowFrequency, uint16_t highFrequency, uint8_t out[SC_RUMBLE_LEN]) {
    // { type, u16 intensity, u16 left speed, left gain, u16 right speed, right gain }.
    // Type, intensity and gains stay zero, as SDL sends them.
    memset(out, 0, SC_RUMBLE_LEN);
    wr16(out + 3, lowFrequency);
    wr16(out + 6, highFrequency);
}

void SCBuildPadPulse(SCPadSide pad, uint16_t onMicros, uint16_t offMicros, uint16_t repeat, uint8_t out[SC_PULSE_LEN]) {
    memset(out, 0, SC_PULSE_LEN);
    out[0] = pad == SCPadBoth ? 2 : (uint8_t)(pad ^ 1);     // 0 = right pad, 1 = left pad on the wire
    wr16(out + 1, onMicros);
    wr16(out + 3, offMicros);
    wr16(out + 5, repeat);
}
