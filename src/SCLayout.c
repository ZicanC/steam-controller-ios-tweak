// SCLayout — see SCLayout.h.

#include "SCLayout.h"

#include <ctype.h>
#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

#define COUNT(array) ((int)(sizeof(array) / sizeof((array)[0])))

#pragma mark - Names

static const char *const kSourceKeys[SCSourceCount] = {
    [SCSourceButtons] = "buttons", [SCSourceDpad] = "dpad",
    [SCSourceLeftTrigger] = "leftTrigger", [SCSourceRightTrigger] = "rightTrigger",
    [SCSourceLeftStick] = "leftStick", [SCSourceRightStick] = "rightStick",
    [SCSourceLeftPad] = "leftPad", [SCSourceRightPad] = "rightPad",
};

static const char *const kBehaviorNames[SCBehaviorCount] = {
    [SCBehaviorNone] = "none", [SCBehaviorButtons] = "buttons", [SCBehaviorDirectionalPad] = "dpad",
    [SCBehaviorButtonPad] = "buttonPad", [SCBehaviorSingleButton] = "singleButton",
    [SCBehaviorJoystick] = "joystick", [SCBehaviorAsJoystick] = "asJoystick", [SCBehaviorTrigger] = "trigger",
};

static const struct { const char *key; uint8_t source; bool left; } kInputs[SCInputCount] = {
    [SCInputA] = { "mapA", SCSourceButtons, false }, [SCInputB] = { "mapB", SCSourceButtons, false },
    [SCInputX] = { "mapX", SCSourceButtons, false }, [SCInputY] = { "mapY", SCSourceButtons, false },
    [SCInputLB] = { "mapLB", SCSourceButtons, true }, [SCInputRB] = { "mapRB", SCSourceButtons, false },
    [SCInputL4] = { "mapL4", SCSourceButtons, true }, [SCInputR4] = { "mapR4", SCSourceButtons, false },
    [SCInputL5] = { "mapL5", SCSourceButtons, true }, [SCInputR5] = { "mapR5", SCSourceButtons, false },
    [SCInputLGrip] = { "mapLGrip", SCSourceButtons, true }, [SCInputRGrip] = { "mapRGrip", SCSourceButtons, false },
    [SCInputView] = { "mapView", SCSourceButtons, true }, [SCInputMenu] = { "mapMenu", SCSourceButtons, false },
    [SCInputSteam] = { "mapSteam", SCSourceButtons, false }, [SCInputQAM] = { "mapQAM", SCSourceButtons, false },
    [SCInputDpadUp] = { "mapDpadUp", SCSourceDpad, true }, [SCInputDpadDown] = { "mapDpadDown", SCSourceDpad, true },
    [SCInputDpadLeft] = { "mapDpadLeft", SCSourceDpad, true }, [SCInputDpadRight] = { "mapDpadRight", SCSourceDpad, true },
    [SCInputLTSoft] = { "mapLTSoft", SCSourceLeftTrigger, true }, [SCInputLTFull] = { "mapLTFull", SCSourceLeftTrigger, true },
    [SCInputRTSoft] = { "mapRTSoft", SCSourceRightTrigger, false }, [SCInputRTFull] = { "mapRTFull", SCSourceRightTrigger, false },
    [SCInputLStickClick] = { "mapLStickClick", SCSourceLeftStick, true }, [SCInputLStickTouch] = { "mapLStickTouch", SCSourceLeftStick, true },
    [SCInputLStickRing] = { "mapLStickRing", SCSourceLeftStick, true },
    [SCInputLStickUp] = { "mapLStickUp", SCSourceLeftStick, true }, [SCInputLStickDown] = { "mapLStickDown", SCSourceLeftStick, true },
    [SCInputLStickLeft] = { "mapLStickLeft", SCSourceLeftStick, true }, [SCInputLStickRight] = { "mapLStickRight", SCSourceLeftStick, true },
    [SCInputRStickClick] = { "mapRStickClick", SCSourceRightStick, false }, [SCInputRStickTouch] = { "mapRStickTouch", SCSourceRightStick, false },
    [SCInputRStickRing] = { "mapRStickRing", SCSourceRightStick, false },
    [SCInputRStickUp] = { "mapRStickUp", SCSourceRightStick, false }, [SCInputRStickDown] = { "mapRStickDown", SCSourceRightStick, false },
    [SCInputRStickLeft] = { "mapRStickLeft", SCSourceRightStick, false }, [SCInputRStickRight] = { "mapRStickRight", SCSourceRightStick, false },
    [SCInputLPadClick] = { "mapLPadClick", SCSourceLeftPad, true }, [SCInputLPadTouch] = { "mapLPadTouch", SCSourceLeftPad, true },
    [SCInputLPadRing] = { "mapLPadRing", SCSourceLeftPad, true },
    [SCInputLPadUp] = { "mapLPadUp", SCSourceLeftPad, true }, [SCInputLPadDown] = { "mapLPadDown", SCSourceLeftPad, true },
    [SCInputLPadLeft] = { "mapLPadLeft", SCSourceLeftPad, true }, [SCInputLPadRight] = { "mapLPadRight", SCSourceLeftPad, true },
    [SCInputRPadClick] = { "mapRPadClick", SCSourceRightPad, false }, [SCInputRPadTouch] = { "mapRPadTouch", SCSourceRightPad, false },
    [SCInputRPadRing] = { "mapRPadRing", SCSourceRightPad, false },
    [SCInputRPadUp] = { "mapRPadUp", SCSourceRightPad, false }, [SCInputRPadDown] = { "mapRPadDown", SCSourceRightPad, false },
    [SCInputRPadLeft] = { "mapRPadLeft", SCSourceRightPad, false }, [SCInputRPadRight] = { "mapRPadRight", SCSourceRightPad, false },
};

static const char *const kTargetNames[SCTargetCount] = {
    [SCTargetNone] = "none",
    [SCTargetA] = "a", [SCTargetB] = "b", [SCTargetX] = "x", [SCTargetY] = "y",
    [SCTargetLB] = "lb", [SCTargetRB] = "rb", [SCTargetLT] = "lt", [SCTargetRT] = "rt",
    [SCTargetL3] = "l3", [SCTargetR3] = "r3",
    [SCTargetDpadUp] = "up", [SCTargetDpadDown] = "down", [SCTargetDpadLeft] = "left", [SCTargetDpadRight] = "right",
    [SCTargetMenu] = "menu", [SCTargetView] = "view", [SCTargetSteam] = "steam",
    [SCTargetLStickUp] = "leftStickUp", [SCTargetLStickDown] = "leftStickDown",
    [SCTargetLStickLeft] = "leftStickLeft", [SCTargetLStickRight] = "leftStickRight",
    [SCTargetRStickUp] = "rightStickUp", [SCTargetRStickDown] = "rightStickDown",
    [SCTargetRStickLeft] = "rightStickLeft", [SCTargetRStickRight] = "rightStickRight",
    [SCTargetPaddleL4] = "paddleL4", [SCTargetPaddleR4] = "paddleR4",
    [SCTargetPaddleL5] = "paddleL5", [SCTargetPaddleR5] = "paddleR5",
    [SCTargetQAM] = "qam", [SCTargetOverlay] = "overlay",
};

static const char *const kPressNames[SCPressTypeCount] = {
    [SCPressRegular] = "press", [SCPressLong] = "long", [SCPressDouble] = "double",
    [SCPressStart] = "start", [SCPressRelease] = "release",
};

static const char *const kLevelNames[] = { "off", "low", "medium", "high" };
static const char *const kOverrideNames[] = { "command", "off", "low", "medium", "high" };
static const char *const kDpadLayoutNames[] = { "overlap", "noOverlap", "analog", "crossGate" };
static const char *const kTriggerStyleNames[] = { "simple", "hair", "hipAggressive", "hipNormal", "hipRelaxed", "hipExclusive" };
static const char *const kTriggerOutputNames[] = { "off", "left", "right" };
static const char *const kStickNames[] = { "left", "right" };
static const char *const kAxisNames[] = { "both", "horizontal", "vertical" };
static const char *const kCurveNames[] = { "linear", "quick", "gentle", "soft", "custom" };
static const char *const kCurveStyleNames[] = { "circular", "perAxis" };
static const char *const kDeadZoneSourceNames[] = { "controller", "none", "custom" };
static const char *const kDeadZoneShapeNames[] = { "circle", "cross", "square" };
static const char *const kFrictionNames[] = { "off", "low", "medium", "high", "none" };
static const char *const kDampeningNames[] = { "off", "left", "right", "both" };

const char *SCSourceKey(SCSource source) { return (unsigned)source < SCSourceCount ? kSourceKeys[source] : "?"; }
const char *SCBehaviorName(SCBehavior behavior) { return (unsigned)behavior < SCBehaviorCount ? kBehaviorNames[behavior] : "?"; }
const char *SCInputKey(SCInput input) { return (unsigned)input < SCInputCount ? kInputs[input].key : "?"; }
SCSource SCInputSource(SCInput input) { return (unsigned)input < SCInputCount ? (SCSource)kInputs[input].source : SCSourceButtons; }
bool SCInputIsLeft(SCInput input) { return (unsigned)input < SCInputCount && kInputs[input].left; }
const char *SCTargetName(SCTarget target) { return (unsigned)target < SCTargetCount ? kTargetNames[target] : "?"; }
const char *SCPressName(SCPressType type) { return (unsigned)type < SCPressTypeCount ? kPressNames[type] : "?"; }

#pragma mark - Settings

#define RAW 32767       // full scale of the controller's own units
#define SWITCH(ID, KEY) [ID] = { ID, KEY, SCSettingIsSwitch, 0, 1, 1, "", NULL, 0 }
#define CHOICE(ID, KEY, NAMES) [ID] = { ID, KEY, SCSettingIsChoice, 0, COUNT(NAMES) - 1, 1, "", NAMES, COUNT(NAMES) }
#define NUMBER(ID, KEY, MIN, MAX, STEP, UNIT) [ID] = { ID, KEY, SCSettingIsNumber, MIN, MAX, STEP, UNIT, NULL, 0 }

static const SCSettingInfo kSettings[SCSettingCount] = {
    SWITCH(SCSetRequiresClick, "RequiresClick"),
    SWITCH(SCSetButtonRequiresClick, "ButtonRequiresClick"),
    CHOICE(SCSetHaptics, "Haptics", kOverrideNames),
    CHOICE(SCSetDpadLayout, "Layout", kDpadLayoutNames),
    // Below 45 degrees there would be gaps between the directions.
    NUMBER(SCSetOverlap, "Overlap", 8192, 16000, 100, ""),
    NUMBER(SCSetDeadZone, "DeadZone", 0, RAW, 100, ""),
    NUMBER(SCSetPulseInterval, "PulseInterval", 40, 500, 10, "ms"),
    NUMBER(SCSetPulseShare, "PulseShare", 10, 90, 5, "%"),
    NUMBER(SCSetButtonRadius, "ButtonRadius", 2000, RAW, 100, ""),
    NUMBER(SCSetButtonDistance, "ButtonDistance", 2000, RAW, 100, ""),
    NUMBER(SCSetRingRadius, "RingRadius", 0, RAW, 100, ""),
    SWITCH(SCSetRingInvert, "RingInvert"),
    CHOICE(SCSetTriggerStyle, "Style", kTriggerStyleNames),
    NUMBER(SCSetTriggerThreshold, "Threshold", 0, RAW, 100, ""),
    SWITCH(SCSetTriggerRepeat, "Repeat"),
    NUMBER(SCSetTriggerRepeatInterval, "RepeatInterval", 40, 1000, 10, "ms"),
    CHOICE(SCSetTriggerOutput, "Output", kTriggerOutputNames),
    NUMBER(SCSetRangeStart, "RangeStart", 0, RAW, 100, ""),
    NUMBER(SCSetRangeEnd, "RangeEnd", 0, RAW, 100, ""),
    CHOICE(SCSetOutputStick, "Output", kStickNames),
    CHOICE(SCSetOutputAxis, "Axis", kAxisNames),
    CHOICE(SCSetCurve, "Curve", kCurveNames),
    NUMBER(SCSetCurveExponent, "CurveExponent", 25, 400, 5, "%"),
    CHOICE(SCSetCurveStyle, "CurveStyle", kCurveStyleNames),
    NUMBER(SCSetScaleX, "ScaleX", 0, 100, 1, "%"),
    NUMBER(SCSetScaleY, "ScaleY", 0, 100, 1, "%"),
    SWITCH(SCSetInvertX, "InvertX"),
    SWITCH(SCSetInvertY, "InvertY"),
    NUMBER(SCSetRotation, "Rotation", -180, 180, 1, "°"),
    CHOICE(SCSetDeadZoneSource, "DeadZoneSource", kDeadZoneSourceNames),
    NUMBER(SCSetInnerDeadZone, "InnerDeadZone", 0, 95, 1, "%"),
    NUMBER(SCSetOuterDeadZone, "OuterDeadZone", 5, 100, 1, "%"),
    CHOICE(SCSetDeadZoneShape, "DeadZoneShape", kDeadZoneShapeNames),
    NUMBER(SCSetAntiDeadZone, "AntiDeadZone", 0, RAW, 100, ""),
    NUMBER(SCSetAntiDeadZoneBuffer, "AntiDeadZoneBuffer", 0, RAW, 100, ""),
    SWITCH(SCSetFloating, "Floating"),
    NUMBER(SCSetFloatingArea, "FloatingArea", 0, RAW, 100, ""),
    NUMBER(SCSetFloatingRange, "FloatingRange", 1638, RAW, 100, ""),
    CHOICE(SCSetSlideHaptics, "SlideHaptics", kLevelNames),
    NUMBER(SCSetSensitivity, "Sensitivity", 10, 500, 5, "%"),
    NUMBER(SCSetVerticalScale, "VerticalScale", 0, 200, 5, "%"),
    NUMBER(SCSetPrecision, "Precision", 1, 100, 1, ""),
    NUMBER(SCSetMoveThreshold, "MoveThreshold", 0, 5000, 50, ""),
    NUMBER(SCSetMinOutputX, "MinOutputX", 0, 20000, 100, ""),
    NUMBER(SCSetMinOutputY, "MinOutputY", 0, 20000, 100, ""),
    CHOICE(SCSetFriction, "Friction", kFrictionNames),
    NUMBER(SCSetVerticalFriction, "VerticalFriction", 0, 200, 5, "%"),
    NUMBER(SCSetEdgeSpin, "EdgeSpin", 0, 100, 1, "%"),
    NUMBER(SCSetEdgeRadius, "EdgeRadius", 0, RAW, 100, ""),
    CHOICE(SCSetDampening, "Dampening", kDampeningNames),
    NUMBER(SCSetDampeningAmount, "DampeningAmount", 0, 100, 5, "%"),
};

const SCSettingInfo *SCSettingInfoFor(SCSettingID setting) {
    return (unsigned)setting < SCSettingCount ? &kSettings[setting] : NULL;
}

int SCSettingChoiceCount(SCSource source, SCSettingID setting) {
    // The buttons of the d-pad itself know no distance to pulse by and no angle for a gate.
    if (source == SCSourceDpad && setting == SCSetDpadLayout) return SCDpadNoOverlap + 1;
    return kSettings[setting].choiceCount;
}

static bool isTrigger(SCSource s) { return s == SCSourceLeftTrigger || s == SCSourceRightTrigger; }
static bool isStick(SCSource s) { return s == SCSourceLeftStick || s == SCSourceRightStick; }
static bool isPad(SCSource s) { return s == SCSourceLeftPad || s == SCSourceRightPad; }

// Whether a source of this kind uses the setting while it has `behavior`.
static bool behaviorUses(SCSource source, SCBehavior behavior, SCSettingID setting) {
    bool pad = isPad(source), dpad = source == SCSourceDpad;
    switch (behavior) {
        case SCBehaviorDirectionalPad:
            switch (setting) {
                case SCSetDpadLayout: case SCSetHaptics: return true;
                // The buttons of the d-pad itself know no distance and no angle in between.
                case SCSetPulseInterval: case SCSetPulseShare: case SCSetOverlap: case SCSetDeadZone:
                case SCSetRingRadius: case SCSetRingInvert: return !dpad;
                case SCSetRequiresClick: return pad;
                default: return false;
            }
        case SCBehaviorButtonPad:
            switch (setting) {
                case SCSetHaptics: return true;
                case SCSetButtonRequiresClick: case SCSetButtonRadius: case SCSetButtonDistance: return pad;
                default: return false;
            }
        case SCBehaviorJoystick:
            switch (setting) {
                case SCSetOutputStick: return true;
                case SCSetOutputAxis: case SCSetCurve: case SCSetCurveExponent: case SCSetCurveStyle:
                case SCSetScaleX: case SCSetScaleY: case SCSetInvertX: case SCSetInvertY: case SCSetRotation:
                case SCSetDeadZoneSource: case SCSetInnerDeadZone: case SCSetOuterDeadZone: case SCSetDeadZoneShape:
                case SCSetAntiDeadZone: case SCSetAntiDeadZoneBuffer: case SCSetRingRadius: case SCSetRingInvert:
                case SCSetSlideHaptics: return !dpad;
                case SCSetFloating: case SCSetFloatingArea: case SCSetFloatingRange: return pad;
                default: return false;
            }
        case SCBehaviorAsJoystick:
            switch (setting) {
                case SCSetSensitivity: case SCSetVerticalScale: case SCSetCurve: case SCSetCurveExponent: case SCSetPrecision:
                case SCSetOutputStick: case SCSetInvertX: case SCSetInvertY: case SCSetRotation: case SCSetMoveThreshold:
                case SCSetMinOutputX: case SCSetMinOutputY: case SCSetFriction: case SCSetVerticalFriction:
                case SCSetEdgeSpin: case SCSetEdgeRadius: case SCSetDampening: case SCSetDampeningAmount:
                case SCSetSlideHaptics: return true;
                default: return false;
            }
        case SCBehaviorTrigger:
            switch (setting) {
                case SCSetTriggerStyle: case SCSetTriggerThreshold: case SCSetTriggerRepeat: case SCSetTriggerRepeatInterval:
                case SCSetTriggerOutput: case SCSetRangeStart: case SCSetRangeEnd: case SCSetCurve: case SCSetCurveExponent: return true;
                default: return false;
            }
        default: return false;
    }
}

int SCSourceBehaviors(SCSource source, SCBehavior *out, int capacity) {
    static const SCBehavior pad[] = { SCBehaviorAsJoystick, SCBehaviorJoystick, SCBehaviorDirectionalPad, SCBehaviorButtonPad,
                                      SCBehaviorSingleButton, SCBehaviorNone };
    static const SCBehavior stick[] = { SCBehaviorJoystick, SCBehaviorDirectionalPad, SCBehaviorNone };
    static const SCBehavior dpad[] = { SCBehaviorDirectionalPad, SCBehaviorButtonPad, SCBehaviorJoystick, SCBehaviorNone };
    static const SCBehavior trigger[] = { SCBehaviorTrigger, SCBehaviorNone };
    static const SCBehavior buttons[] = { SCBehaviorButtons };
    const SCBehavior *list = buttons;
    int count = COUNT(buttons);
    if (isPad(source)) { list = pad; count = COUNT(pad); }
    else if (isStick(source)) { list = stick; count = COUNT(stick); }
    else if (isTrigger(source)) { list = trigger; count = COUNT(trigger); }
    else if (source == SCSourceDpad) { list = dpad; count = COUNT(dpad); }
    for (int i = 0; i < count && i < capacity; i++) out[i] = list[i];
    return count;
}

static bool sourceOffers(SCSource source, SCBehavior behavior) {
    SCBehavior list[SCBehaviorCount];
    int count = SCSourceBehaviors(source, list, SCBehaviorCount);
    for (int i = 0; i < count; i++) if (list[i] == behavior) return true;
    return false;
}

SCBehavior SCSourceDefaultBehavior(SCSource source) {
    switch (source) {
        case SCSourceDpad: case SCSourceLeftPad: return SCBehaviorDirectionalPad;
        case SCSourceLeftTrigger: case SCSourceRightTrigger: return SCBehaviorTrigger;
        case SCSourceLeftStick: case SCSourceRightStick: return SCBehaviorJoystick;
        case SCSourceRightPad: return SCBehaviorAsJoystick;
        default: return SCBehaviorButtons;
    }
}

bool SCSourceHasSetting(SCSource source, SCSettingID setting) {
    if ((unsigned)source >= SCSourceCount || (unsigned)setting >= SCSettingCount) return false;
    SCBehavior list[SCBehaviorCount];
    int count = SCSourceBehaviors(source, list, SCBehaviorCount);
    for (int i = 0; i < count; i++) if (behaviorUses(source, list[i], setting)) return true;
    return false;
}

int SCSettingDefault(SCSource source, SCSettingID setting) {
    bool pad = isPad(source);
    switch (setting) {
        // A touch is enough on the d-pad (Steam asks for a click): a thumb can then roll over
        // it without pressing. Face buttons that go off at a touch would be a nuisance.
        case SCSetRequiresClick: return 0;
        case SCSetButtonRequiresClick: return 1;
        case SCSetHaptics: return SCOverrideCommand;
        case SCSetDpadLayout: return SCDpadOverlap;
        case SCSetOverlap: return 12288;                    // 67.5 degrees: eight equal directions
        case SCSetDeadZone: return pad ? 8192 : 10000;
        case SCSetPulseInterval: return 200;
        case SCSetPulseShare: return 30;
        case SCSetButtonRadius: return 18000;
        case SCSetButtonDistance: return 20000;
        case SCSetRingRadius: return 25000;
        case SCSetRingInvert: return 0;
        case SCSetTriggerStyle: return SCTriggerHair;
        case SCSetTriggerThreshold: return 10000;
        case SCSetTriggerRepeat: return 0;
        case SCSetTriggerRepeatInterval: return 100;
        case SCSetTriggerOutput: return source == SCSourceRightTrigger ? SCTriggerOutputRight : SCTriggerOutputLeft;
        case SCSetRangeStart: return 1000;
        case SCSetRangeEnd: return 32000;
        case SCSetOutputStick: return source == SCSourceRightStick || source == SCSourceRightPad;
        case SCSetOutputAxis: return SCAxisBoth;
        case SCSetCurve: return SCCurveLinear;
        case SCSetCurveExponent: return 100;
        case SCSetCurveStyle: return SCCurveCircular;
        case SCSetScaleX: case SCSetScaleY: return 100;
        case SCSetInvertX: case SCSetInvertY: case SCSetRotation: return 0;
        case SCSetDeadZoneSource: return pad ? SCDeadZoneCustom : SCDeadZoneController;
        case SCSetInnerDeadZone: return pad ? 12 : 0;
        case SCSetOuterDeadZone: return 88;
        case SCSetDeadZoneShape: return SCDeadZoneCircle;
        case SCSetAntiDeadZone: case SCSetAntiDeadZoneBuffer: return 0;
        case SCSetFloating: return 0;
        case SCSetFloatingArea: return RAW;
        case SCSetFloatingRange: return 11468;              // 0.35 of the pad's half-width
        case SCSetSlideHaptics: return pad ? SCHapticLow : SCHapticOff;
        case SCSetSensitivity: case SCSetVerticalScale: return 100;
        case SCSetPrecision: return 75;
        case SCSetMoveThreshold: return 0;
        case SCSetMinOutputX: case SCSetMinOutputY: return 10000;
        case SCSetFriction: return SCFrictionMedium;
        case SCSetVerticalFriction: return 100;
        case SCSetEdgeSpin: return 0;
        case SCSetEdgeRadius: return 25000;
        case SCSetDampening: return SCDampeningOff;
        case SCSetDampeningAmount: return 50;
        case SCSettingCount: break;
    }
    return 0;
}

bool SCSettingApplies(const SCLayout *layout, SCSource source, SCSettingID setting) {
    if ((unsigned)source >= SCSourceCount || (unsigned)setting >= SCSettingCount) return false;
    SCBehavior behavior = (SCBehavior)layout->behavior[source];
    if (!behaviorUses(source, behavior, setting)) return false;
    const int32_t *v = layout->values[source];
    bool floating = behavior == SCBehaviorJoystick && isPad(source) && v[SCSetFloating];
    switch (setting) {
        case SCSetOverlap: return v[SCSetDpadLayout] == SCDpadOverlap;
        case SCSetPulseInterval: case SCSetPulseShare: return v[SCSetDpadLayout] == SCDpadAnalog;
        case SCSetTriggerRepeatInterval: return v[SCSetTriggerRepeat] != 0;
        case SCSetRangeStart: case SCSetRangeEnd: return v[SCSetTriggerOutput] != SCTriggerOutputOff;
        case SCSetCurve: return !isTrigger(source) || v[SCSetTriggerOutput] != SCTriggerOutputOff;
        case SCSetCurveExponent:
            return v[SCSetCurve] == SCCurveCustom && (!isTrigger(source) || v[SCSetTriggerOutput] != SCTriggerOutputOff);
        case SCSetCurveStyle: return v[SCSetCurve] != SCCurveLinear;
        case SCSetDeadZoneSource: return !floating;
        case SCSetInnerDeadZone: case SCSetOuterDeadZone: case SCSetDeadZoneShape:
            return !floating && v[SCSetDeadZoneSource] == SCDeadZoneCustom;
        case SCSetAntiDeadZoneBuffer: return v[SCSetAntiDeadZone] > 0;
        case SCSetFloatingArea: case SCSetFloatingRange: return floating;
        case SCSetVerticalFriction: return v[SCSetFriction] != SCFrictionOff && v[SCSetFriction] != SCFrictionNone;
        case SCSetEdgeRadius: return v[SCSetEdgeSpin] > 0;
        case SCSetDampeningAmount: return v[SCSetDampening] != SCDampeningOff;
        default: return true;
    }
}

#pragma mark - Inputs and their commands

typedef enum { RoleButton, RoleSoft, RoleFull, RoleClick, RoleTouch, RoleRing, RoleUp, RoleDown, RoleLeft, RoleRight } Role;

static Role roleOf(SCInput input) {
    switch (input) {
        case SCInputLTSoft: case SCInputRTSoft: return RoleSoft;
        case SCInputLTFull: case SCInputRTFull: return RoleFull;
        case SCInputLStickClick: case SCInputRStickClick: case SCInputLPadClick: case SCInputRPadClick: return RoleClick;
        case SCInputLStickTouch: case SCInputRStickTouch: case SCInputLPadTouch: case SCInputRPadTouch: return RoleTouch;
        case SCInputLStickRing: case SCInputRStickRing: case SCInputLPadRing: case SCInputRPadRing: return RoleRing;
        case SCInputDpadUp: case SCInputLStickUp: case SCInputRStickUp: case SCInputLPadUp: case SCInputRPadUp: return RoleUp;
        case SCInputDpadDown: case SCInputLStickDown: case SCInputRStickDown: case SCInputLPadDown: case SCInputRPadDown: return RoleDown;
        case SCInputDpadLeft: case SCInputLStickLeft: case SCInputRStickLeft: case SCInputLPadLeft: case SCInputRPadLeft: return RoleLeft;
        case SCInputDpadRight: case SCInputLStickRight: case SCInputRStickRight: case SCInputLPadRight: case SCInputRPadRight: return RoleRight;
        default: return RoleButton;
    }
}

bool SCInputExists(SCInput input, SCBehavior behavior) {
    switch (roleOf(input)) {
        case RoleButton: return true;
        case RoleSoft: case RoleFull: return behavior == SCBehaviorTrigger;
        case RoleClick: case RoleTouch: return behavior != SCBehaviorNone;
        case RoleRing: return behavior == SCBehaviorJoystick || behavior == SCBehaviorDirectionalPad;
        default: return behavior == SCBehaviorDirectionalPad || behavior == SCBehaviorButtonPad;
    }
}

SCCommand SCCommandMake(SCInput input, SCPressType type) {
    SCCommand command;
    memset(&command, 0, sizeof(command));
    command.type = (uint8_t)type;
    // The trackpads have no moving parts to feel; the buttons do.
    command.haptics = isPad(SCInputSource(input)) ? SCHapticLow : SCHapticOff;
    command.interruptable = type == SCPressRegular || type == SCPressRelease;
    command.repeatInterval = 100;
    command.pressTime = type == SCPressLong ? 400 : type == SCPressDouble ? 300 : 0;
    return command;
}

void SCCommandSetType(SCCommand *command, SCInput input, SCPressType type) {
    SCCommand fresh = SCCommandMake(input, type);
    command->type = (uint8_t)type;
    command->pressTime = fresh.pressTime;
    command->interruptable = fresh.interruptable;
    if (type == SCPressStart || type == SCPressRelease) command->repeat = false;    // a tap has no time for it
}

static SCTarget ownPaddle(SCInput input) {
    switch (input) {
        case SCInputL4: return SCTargetPaddleL4;
        case SCInputR4: return SCTargetPaddleR4;
        case SCInputL5: return SCTargetPaddleL5;
        case SCInputR5: return SCTargetPaddleR5;
        default: return SCTargetNone;
    }
}

// `old` honours plainPadClick; without it, the answer is what a new layout has.
static SCTarget defaultTarget(const SCLayout *layout, SCInput input, bool old) {
    SCSource source = SCInputSource(input);
    SCBehavior behavior = (SCBehavior)layout->behavior[source];
    switch (input) {
        case SCInputA: return SCTargetA;
        case SCInputB: return SCTargetB;
        case SCInputX: return SCTargetX;
        case SCInputY: return SCTargetY;
        case SCInputLB: return SCTargetLB;
        case SCInputRB: return SCTargetRB;
        case SCInputL4: case SCInputR4: case SCInputL5: case SCInputR5: return ownPaddle(input);
        case SCInputView: return SCTargetView;
        case SCInputMenu: return SCTargetMenu;
        case SCInputSteam: return SCTargetSteam;
        case SCInputQAM: return SCTargetOverlay;
        case SCInputLStickClick: return SCTargetL3;
        case SCInputRStickClick: return SCTargetR3;
        case SCInputLPadClick: case SCInputRPadClick: {
            int side = input == SCInputRPadClick;
            if (behavior == SCBehaviorDirectionalPad || behavior == SCBehaviorButtonPad) return SCTargetNone;
            if (old && layout->plainPadClick[side]) return SCTargetNone;
            return side ? SCTargetR3 : SCTargetL3;
        }
        default: break;
    }
    bool faces = behavior == SCBehaviorButtonPad;
    switch (roleOf(input)) {
        case RoleUp: return faces ? SCTargetY : SCTargetDpadUp;
        case RoleDown: return faces ? SCTargetA : SCTargetDpadDown;
        case RoleLeft: return faces ? SCTargetX : SCTargetDpadLeft;
        case RoleRight: return faces ? SCTargetB : SCTargetDpadRight;
        default: return SCTargetNone;
    }
}

static void defaultCommands(const SCLayout *layout, SCInput input, bool old, SCCommandList *out) {
    memset(out, 0, sizeof(*out));
    SCTarget target = defaultTarget(layout, input, old);
    if (target == SCTargetNone) return;
    out->count = 1;
    out->commands[0] = SCCommandMake(input, SCPressRegular);
    out->commands[0].targetCount = 1;
    out->commands[0].targets[0] = (uint8_t)target;
}

static bool commandEqual(const SCCommand *a, const SCCommand *b) {
    if (a->type != b->type || a->targetCount != b->targetCount || a->haptics != b->haptics || a->interruptable != b->interruptable ||
        a->toggle != b->toggle || a->cycle != b->cycle || a->invert != b->invert || a->repeat != b->repeat ||
        a->repeatInterval != b->repeatInterval || a->startDelay != b->startDelay || a->endDelay != b->endDelay ||
        a->pressTime != b->pressTime) return false;
    for (int i = 0; i < a->targetCount; i++) if (a->targets[i] != b->targets[i]) return false;
    return strncmp(a->name, b->name, SC_NAME_BYTES) == 0;
}

bool SCCommandListEqual(const SCCommandList *a, const SCCommandList *b) {
    if (a->count != b->count) return false;
    for (int i = 0; i < a->count; i++) if (!commandEqual(&a->commands[i], &b->commands[i])) return false;
    return true;
}

void SCLayoutGetCommands(const SCLayout *layout, SCInput input, SCCommandList *out) {
    if ((unsigned)input >= SCInputCount) { memset(out, 0, sizeof(*out)); return; }
    if (layout->custom[input]) *out = layout->commands[input];
    else defaultCommands(layout, input, true, out);
}

void SCLayoutSetCommands(SCLayout *layout, SCInput input, const SCCommandList *list) {
    if ((unsigned)input >= SCInputCount) return;
    SCCommandList usual;
    defaultCommands(layout, input, false, &usual);
    layout->custom[input] = !SCCommandListEqual(list, &usual);
    if (input == SCInputLPadClick) layout->plainPadClick[0] = false;    // it has been decided now
    if (input == SCInputRPadClick) layout->plainPadClick[1] = false;
    if (layout->custom[input]) layout->commands[input] = *list;
    else memset(&layout->commands[input], 0, sizeof(layout->commands[input]));
}

void SCLayoutResetCommands(SCLayout *layout, SCInput input) {
    if ((unsigned)input >= SCInputCount) return;
    layout->custom[input] = false;
    memset(&layout->commands[input], 0, sizeof(layout->commands[input]));
    if (input == SCInputLPadClick) layout->plainPadClick[0] = false;
    if (input == SCInputRPadClick) layout->plainPadClick[1] = false;
}

bool SCLayoutPresses(const SCLayout *layout, SCTarget target) {
    for (int input = 0; input < SCInputCount; input++) {
        if (!SCInputExists((SCInput)input, (SCBehavior)layout->behavior[SCInputSource((SCInput)input)])) continue;
        SCCommandList list;
        SCLayoutGetCommands(layout, (SCInput)input, &list);
        for (int c = 0; c < list.count; c++) {
            for (int t = 0; t < list.commands[c].targetCount; t++) if (list.commands[c].targets[t] == target) return true;
        }
    }
    return false;
}

#pragma mark - The layout

void SCLayoutSetDefaults(SCLayout *layout) {
    memset(layout, 0, sizeof(*layout));
    for (int source = 0; source < SCSourceCount; source++) {
        layout->behavior[source] = (uint8_t)SCSourceDefaultBehavior((SCSource)source);
        for (int setting = 0; setting < SCSettingCount; setting++) {
            layout->values[source][setting] = SCSettingDefault((SCSource)source, (SCSettingID)setting);
        }
    }
}

void SCLayoutSetValue(SCLayout *layout, SCSource source, SCSettingID setting, int value) {
    if ((unsigned)source >= SCSourceCount || (unsigned)setting >= SCSettingCount) return;
    if (value < kSettings[setting].minimum) value = kSettings[setting].minimum;
    if (value > kSettings[setting].maximum) value = kSettings[setting].maximum;
    layout->values[source][setting] = value;
    // A range that ends before it starts would swallow the trigger or the stick.
    int32_t *v = layout->values[source];
    if (setting == SCSetInnerDeadZone && v[SCSetOuterDeadZone] < value + 5) v[SCSetOuterDeadZone] = value + 5;
    if (setting == SCSetOuterDeadZone && v[SCSetInnerDeadZone] > value - 5) v[SCSetInnerDeadZone] = value - 5;
}

void SCLayoutSetBehavior(SCLayout *layout, SCSource source, SCBehavior behavior) {
    if ((unsigned)source >= SCSourceCount || !sourceOffers(source, behavior)) return;
    layout->behavior[source] = (uint8_t)behavior;
    if (source == SCSourceLeftPad) layout->plainPadClick[0] = false;
    if (source == SCSourceRightPad) layout->plainPadClick[1] = false;
}

bool SCLayoutEqual(const SCLayout *a, const SCLayout *b) {
    for (int source = 0; source < SCSourceCount; source++) {
        if (a->behavior[source] != b->behavior[source]) return false;
        for (int setting = 0; setting < SCSettingCount; setting++) {
            if (a->values[source][setting] != b->values[source][setting]) return false;
        }
    }
    for (int input = 0; input < SCInputCount; input++) {
        SCCommandList x, y;
        SCLayoutGetCommands(a, (SCInput)input, &x);
        SCLayoutGetCommands(b, (SCInput)input, &y);
        if (!SCCommandListEqual(&x, &y)) return false;
    }
    return true;
}

#pragma mark - Text: small pieces

static bool same(const char *a, const char *b) { return strcasecmp(a, b) == 0; }

static void say(char *problem, size_t size, const char *format, ...) __attribute__((format(printf, 3, 4)));
static void say(char *problem, size_t size, const char *format, ...) {
    if (!problem || size == 0) return;
    va_list args;
    va_start(args, format);
    vsnprintf(problem, size, format, args);
    va_end(args);
}

// Appends to a zero-terminated buffer; what does not fit is cut off.
static void append(char *out, size_t size, const char *format, ...) __attribute__((format(printf, 3, 4)));
static void append(char *out, size_t size, const char *format, ...) {
    size_t used = strlen(out);
    if (used + 1 >= size) return;
    va_list args;
    va_start(args, format);
    vsnprintf(out + used, size - used, format, args);
    va_end(args);
}

// A copy of text[0..length) without the blanks at both ends. false if it does not fit.
static bool copyTrimmed(const char *text, size_t length, char *out, size_t size) {
    while (length && isspace((unsigned char)*text)) { text++; length--; }
    while (length && isspace((unsigned char)text[length - 1])) length--;
    if (length + 1 > size) return false;
    memcpy(out, text, length);
    out[length] = 0;
    return true;
}

static bool parseInteger(const char *text, long *out) {
    char *end;
    if (!*text) return false;
    long value = strtol(text, &end, 10);
    if (*end) return false;
    *out = value;
    return true;
}

static bool parseSwitch(const char *text, bool *out) {
    if (same(text, "1") || same(text, "true") || same(text, "yes") || same(text, "on")) { *out = true; return true; }
    if (same(text, "0") || same(text, "false") || same(text, "no") || same(text, "off")) { *out = false; return true; }
    return false;
}

static int indexOf(const char *const *names, int count, const char *text) {
    for (int i = 0; i < count; i++) if (same(names[i], text)) return i;
    return -1;
}

static void listNames(char *out, size_t size, const char *const *names, int count) {
    out[0] = 0;
    for (int i = 0; i < count; i++) append(out, size, "%s%s", i ? ", " : "", names[i]);
}

#pragma mark - Text: commands

// Characters that mean something in the value of a command, in a settings file, or in the
// one-line form of one (";" separates settings there) are written as %XX in a name.
static void encodeName(const char *name, char *out, size_t size) {
    out[0] = 0;
    for (const unsigned char *c = (const unsigned char *)name; *c; c++) {
        bool plain = *c >= 0x80 || isalnum(*c) || strchr("-_.!?*/'", *c) != NULL;
        if (plain) append(out, size, "%c", *c);
        else append(out, size, "%%%02X", *c);
    }
}

// Cuts at SC_NAME_BYTES without splitting a character.
static bool decodeName(const char *text, char *out) {
    size_t used = 0;
    char whole[256];
    while (*text && used + 1 < sizeof(whole)) {
        if (*text == '%') {
            if (!isxdigit((unsigned char)text[1]) || !isxdigit((unsigned char)text[2])) return false;
            char hex[3] = { text[1], text[2], 0 };
            int value = (int)strtol(hex, NULL, 16);
            if (value == 0) return false;
            whole[used++] = (char)value;
            text += 3;
        } else {
            whole[used++] = *text++;
        }
    }
    whole[used] = 0;
    if (used >= SC_NAME_BYTES) {
        used = SC_NAME_BYTES - 1;
        while (used && ((unsigned char)whole[used] & 0xC0) == 0x80) used--;
    }
    memset(out, 0, SC_NAME_BYTES);
    memcpy(out, whole, used);
    return true;
}

static bool pressHasTime(int type) { return type == SCPressLong || type == SCPressDouble; }
static bool pressCanWait(int type) { return type == SCPressRegular || type == SCPressRelease; }
static bool pressIsHeld(int type) { return type == SCPressRegular || type == SCPressLong || type == SCPressDouble; }

static bool applyOption(SCCommand *command, const char *name, const char *value, char *problem, size_t size) {
    bool flag = true;
    long number = 0;
    if (same(name, "name")) {
        if (value && decodeName(value, command->name)) return true;
        say(problem, size, "\"name\" needs a text in which blanks and signs are written as %%XX");
        return false;
    }
    if (same(name, "haptics")) {
        int level = value ? indexOf(kLevelNames, COUNT(kLevelNames), value) : -1;
        if (level < 0) { say(problem, size, "\"haptics\" is one of off, low, medium, high"); return false; }
        command->haptics = (uint8_t)level;
        return true;
    }
    static const struct { const char *name; int which; } numbers[] = { { "interval", 0 }, { "delay", 1 }, { "end", 2 }, { "time", 3 } };
    for (int i = 0; i < COUNT(numbers); i++) {
        if (!same(name, numbers[i].name)) continue;
        int which = numbers[i].which, minimum = which == 0 ? 40 : which == 3 ? 50 : 0, maximum = which == 3 ? 5000 : 2000;
        if (!value || !parseInteger(value, &number) || number < minimum || number > maximum) {
            say(problem, size, "\"%s\" is a number of milliseconds from %d to %d", numbers[i].name, minimum, maximum);
            return false;
        }
        if (which == 3 && !pressHasTime(command->type)) {
            say(problem, size, "\"time\" goes with long and double only");
            return false;
        }
        if (which == 0) command->repeatInterval = (uint16_t)number;
        else if (which == 1) command->startDelay = (uint16_t)number;
        else if (which == 2) command->endDelay = (uint16_t)number;
        else command->pressTime = (uint16_t)number;
        return true;
    }
    bool *target = same(name, "interruptable") ? &command->interruptable : same(name, "toggle") ? &command->toggle
                 : same(name, "cycle") ? &command->cycle : same(name, "invert") ? &command->invert
                 : same(name, "repeat") ? &command->repeat : NULL;
    if (!target) {
        say(problem, size, "\"%s\" is not an option of a command (name, haptics, interruptable, toggle, cycle, invert, repeat, "
                           "interval, delay, end, time)", name);
        return false;
    }
    if (value && !parseSwitch(value, &flag)) { say(problem, size, "\"%s\" is on or off", name); return false; }
    if (target == &command->interruptable && !pressCanWait(command->type) && flag) {
        say(problem, size, "\"interruptable\" goes with press and release only");
        return false;
    }
    if (target == &command->repeat && !pressIsHeld(command->type) && flag) {
        say(problem, size, "\"repeat\" goes with press, long and double only");
        return false;
    }
    *target = flag;
    return true;
}

static bool parseTargets(SCInput input, char *text, SCCommand *command, char *problem, size_t size) {
    for (char *rest = text, *piece; (piece = strsep(&rest, "+")) != NULL; ) {
        char name[64];
        if (!copyTrimmed(piece, strlen(piece), name, sizeof(name))) { say(problem, size, "one of its names is too long for a button"); return false; }
        if (!name[0] || same(name, "none")) continue;
        int target = -1;
        if (same(name, "home")) target = SCTargetSteam;
        else if (same(name, "paddle") && ownPaddle(input) != SCTargetNone) target = ownPaddle(input);
        else target = indexOf(kTargetNames, SCTargetCount, name);
        if (target <= 0) {
            char known[400];
            listNames(known, sizeof(known), kTargetNames, SCTargetCount);
            say(problem, size, "\"%s\" is not a button (%s%s)", name, known, ownPaddle(input) != SCTargetNone ? ", paddle" : "");
            return false;
        }
        bool there = false;
        for (int i = 0; i < command->targetCount; i++) there = there || command->targets[i] == target;
        if (there && !command->cycle) continue;
        if (command->targetCount == SC_MAX_TARGETS) { say(problem, size, "more than %d buttons in one command", SC_MAX_TARGETS); return false; }
        command->targets[command->targetCount++] = (uint8_t)target;
    }
    return true;
}

// "long(time=600 haptics=high): a+b", "a"
static bool parseCommand(SCInput input, const char *text, SCCommand *out, char *problem, size_t size) {
    char work[1024];
    if (!copyTrimmed(text, strlen(text), work, sizeof(work))) { say(problem, size, "a command is too long"); return false; }
    if (!work[0]) { say(problem, size, "there is nothing between two \"|\""); return false; }
    char *colon = strchr(work, ':');
    char *targets = work;
    SCCommand command = SCCommandMake(input, SCPressRegular);
    if (colon) {
        *colon = 0;
        targets = colon + 1;
        char *options = strchr(work, '(');
        if (options) {
            char *close = strrchr(work, ')');
            if (!close || close < options) { say(problem, size, "a \"(\" without its \")\""); return false; }
            *close = 0;
            *options++ = 0;
        }
        char type[32];
        if (!copyTrimmed(work, strlen(work), type, sizeof(type))) type[0] = 0;
        int press = type[0] ? indexOf(kPressNames, SCPressTypeCount, type) : (options ? SCPressRegular : -1);
        if (press < 0) { say(problem, size, "\"%s\" is not a kind of press (press, long, double, start, release)", type); return false; }
        command = SCCommandMake(input, (SCPressType)press);
        for (char *rest = options, *piece; rest && (piece = strsep(&rest, " \t,")) != NULL; ) {
            if (!*piece) continue;
            char *equals = strchr(piece, '=');
            if (equals) *equals = 0;
            if (!applyOption(&command, piece, equals ? equals + 1 : NULL, problem, size)) return false;
        }
    } else if (strchr(work, '(')) {
        say(problem, size, "the options of a command are followed by \":\" and the buttons, as in \"long(time=600): a\"");
        return false;
    }
    if (!parseTargets(input, targets, &command, problem, size)) return false;
    *out = command;
    return true;
}

bool SCCommandListParse(SCInput input, const char *text, SCCommandList *out, char *problem, size_t problemSize) {
    SCCommandList list;
    memset(&list, 0, sizeof(list));
    char work[4096];
    if (!copyTrimmed(text, strlen(text), work, sizeof(work))) { say(problem, problemSize, "the value is too long"); return false; }
    if (!work[0] || same(work, "none")) { *out = list; return true; }
    for (char *rest = work, *piece; (piece = strsep(&rest, "|")) != NULL; ) {
        if (list.count == SC_MAX_COMMANDS) { say(problem, problemSize, "more than %d commands on one input", SC_MAX_COMMANDS); return false; }
        if (!parseCommand(input, piece, &list.commands[list.count], problem, problemSize)) return false;
        list.count++;
    }
    // "none+none" and the like, as version 0.1.0 accepted: one plain press that presses nothing.
    SCCommand empty = SCCommandMake(input, SCPressRegular);
    if (list.count == 1 && commandEqual(&list.commands[0], &empty) && !strchr(text, ':')) list.count = 0;
    *out = list;
    return true;
}

static void writeCommand(SCInput input, const SCCommand *command, char *out, size_t size) {
    SCCommand usual = SCCommandMake(input, (SCPressType)command->type);
    char options[400] = "";
#define OPTION(...) do { if (options[0]) append(options, sizeof(options), " "); append(options, sizeof(options), __VA_ARGS__); } while (0)
    if (command->name[0]) {
        char name[3 * SC_NAME_BYTES + 1];
        encodeName(command->name, name, sizeof(name));
        OPTION("name=%s", name);
    }
    if (command->pressTime != usual.pressTime && pressHasTime(command->type)) OPTION("time=%d", command->pressTime);
    if (command->haptics != usual.haptics) OPTION("haptics=%s", kLevelNames[command->haptics < COUNT(kLevelNames) ? command->haptics : 0]);
    if (command->interruptable != usual.interruptable) OPTION("interruptable=%s", command->interruptable ? "on" : "off");
    if (command->toggle) OPTION("toggle");
    if (command->cycle) OPTION("cycle");
    if (command->invert) OPTION("invert");
    if (command->repeat) OPTION("repeat");
    if (command->repeatInterval != usual.repeatInterval) OPTION("interval=%d", command->repeatInterval);
    if (command->startDelay) OPTION("delay=%d", command->startDelay);
    if (command->endDelay) OPTION("end=%d", command->endDelay);
#undef OPTION
    bool plain = command->type == SCPressRegular && !options[0];
    if (!plain || command->targetCount == 0) {
        append(out, size, "%s", SCPressName((SCPressType)command->type));
        if (options[0]) append(out, size, "(%s)", options);
        append(out, size, ": ");
    }
    if (command->targetCount == 0) append(out, size, "none");
    for (int i = 0; i < command->targetCount; i++) {
        SCTarget target = (SCTarget)command->targets[i];
        append(out, size, "%s%s", i ? "+" : "", target != SCTargetNone && target == ownPaddle(input) ? "paddle" : SCTargetName(target));
    }
}

void SCCommandListWrite(SCInput input, const SCCommandList *list, char *out, size_t size) {
    if (size == 0) return;
    out[0] = 0;
    if (list->count == 0) { append(out, size, "none"); return; }
    for (int i = 0; i < list->count; i++) {
        if (i) append(out, size, " | ");
        writeCommand(input, &list->commands[i], out, size);
    }
}

#pragma mark - Text: keys

typedef enum { KeyUnknown, KeyLayout, KeyOld, KeyBehavior, KeySetting, KeyInput } KeyKind;

typedef struct {
    KeyKind kind;
    SCSource source;
    SCSettingID setting;
    SCInput input;
} Key;

static const char *const kOldKeys[] = { "padSwipeRadius", "qamButton", "triggerFloor" };

static Key lookUp(const char *key) {
    Key found = { KeyUnknown, SCSourceButtons, SCSettingCount, SCInputCount };
    if (same(key, "layout")) { found.kind = KeyLayout; return found; }
    if (indexOf(kOldKeys, COUNT(kOldKeys), key) >= 0) { found.kind = KeyOld; return found; }
    for (int input = 0; input < SCInputCount; input++) {
        if (same(key, kInputs[input].key)) { found.kind = KeyInput; found.input = (SCInput)input; return found; }
    }
    // The short names of the stick clicks, like the buttons they press.
    if (same(key, "mapL3")) { found.kind = KeyInput; found.input = SCInputLStickClick; return found; }
    if (same(key, "mapR3")) { found.kind = KeyInput; found.input = SCInputRStickClick; return found; }
    for (int source = SCSourceDpad; source < SCSourceCount; source++) {
        size_t length = strlen(kSourceKeys[source]);
        if (strncasecmp(key, kSourceKeys[source], length) != 0) continue;
        found.source = (SCSource)source;
        if (!key[length]) { found.kind = KeyBehavior; return found; }
        for (int setting = 0; setting < SCSettingCount; setting++) {
            // Two settings share the name "Output"; each source has only one of them.
            if (same(key + length, kSettings[setting].key) && SCSourceHasSetting((SCSource)source, (SCSettingID)setting)) {
                found.kind = KeySetting;
                found.setting = (SCSettingID)setting;
                return found;
            }
        }
    }
    return found;
}

bool SCLayoutOwnsKey(const char *key) { return lookUp(key).kind != KeyUnknown; }

static bool applyBehavior(SCLayout *layout, SCSource source, const char *value, char *problem, size_t size) {
    if (same(value, "default")) {
        SCLayoutSetBehavior(layout, source, SCSourceDefaultBehavior(source));
        return true;
    }
    int behavior = indexOf(kBehaviorNames, SCBehaviorCount, value);
    if (behavior >= 0 && sourceOffers(source, (SCBehavior)behavior)) {
        SCLayoutSetBehavior(layout, source, (SCBehavior)behavior);
        return true;
    }
    if (isPad(source)) {
        int side = source == SCSourceRightPad;
        int32_t *v = layout->values[source];
        if (same(value, "floating")) {
            SCLayoutSetBehavior(layout, source, SCBehaviorJoystick);
            v[SCSetFloating] = 1;
            return true;
        }
        // Version 0.1.0. A pad's click pressed nothing there unless it was given a button.
        if (same(value, "off")) {
            SCLayoutSetBehavior(layout, source, SCBehaviorSingleButton);
            layout->plainPadClick[side] = true;
            return true;
        }
        static const struct { const char *name; int stick, floating; } old[] = {
            { "leftStick", 0, 0 }, { "rightStick", 1, 0 }, { "leftSwipe", 0, 1 }, { "rightSwipe", 1, 1 },
        };
        for (int i = 0; i < COUNT(old); i++) {
            if (!same(value, old[i].name)) continue;
            SCLayoutSetBehavior(layout, source, SCBehaviorJoystick);
            v[SCSetOutputStick] = old[i].stick;
            v[SCSetFloating] = old[i].floating;
            layout->plainPadClick[side] = true;
            return true;
        }
    }
    char known[200] = "";
    SCBehavior list[SCBehaviorCount];
    int count = SCSourceBehaviors(source, list, SCBehaviorCount);
    for (int i = 0; i < count; i++) append(known, sizeof(known), "%s%s", i ? ", " : "", SCBehaviorName(list[i]));
    if (isPad(source)) append(known, sizeof(known), ", floating");
    say(problem, size, "it is one of %s", known);
    return false;
}

static bool applySetting(SCLayout *layout, SCSource source, SCSettingID setting, const char *value, char *problem, size_t size) {
    const SCSettingInfo *info = &kSettings[setting];
    if (same(value, "default")) { SCLayoutSetValue(layout, source, setting, SCSettingDefault(source, setting)); return true; }
    bool flag;
    long number;
    switch (info->type) {
        case SCSettingIsSwitch:
            if (!parseSwitch(value, &flag)) { say(problem, size, "it is on or off"); return false; }
            SCLayoutSetValue(layout, source, setting, flag);
            return true;
        case SCSettingIsChoice: {
            int choices = SCSettingChoiceCount(source, setting), index = indexOf(info->choices, choices, value);
            if (index < 0) {
                char known[200];
                listNames(known, sizeof(known), info->choices, choices);
                say(problem, size, "it is one of %s", known);
                return false;
            }
            SCLayoutSetValue(layout, source, setting, index);
            return true;
        }
        case SCSettingIsNumber:
            if (!parseInteger(value, &number) || number < info->minimum || number > info->maximum) {
                say(problem, size, "it is a whole number from %d to %d", info->minimum, info->maximum);
                return false;
            }
            SCLayoutSetValue(layout, source, setting, (int)number);
            return true;
    }
    return false;
}

static bool applyOld(SCLayout *layout, const char *key, const char *value, char *problem, size_t size) {
    if (same(key, "qamButton")) {
        // The button's own element, which SCGameController puts where this key says.
        if (same(value, "none")) return true;
        SCCommandList list;
        memset(&list, 0, sizeof(list));
        list.count = 1;
        list.commands[0] = SCCommandMake(SCInputQAM, SCPressRegular);
        list.commands[0].targetCount = 1;
        list.commands[0].targets[0] = SCTargetQAM;
        SCLayoutSetCommands(layout, SCInputQAM, &list);
        return true;
    }
    char *end;
    double number = strtod(value, &end);
    bool isNumber = *value && !*end && isfinite(number);
    if (same(key, "padSwipeRadius")) {
        if (!isNumber || number < 0.05 || number > 2.0) { say(problem, size, "it is a number from 0.05 to 2 (the pad is 2 wide)"); return false; }
        int range = (int)lround(fmin(number, 1.0) * RAW);
        SCLayoutSetValue(layout, SCSourceLeftPad, SCSetFloatingRange, range);
        SCLayoutSetValue(layout, SCSourceRightPad, SCSetFloatingRange, range);
        return true;
    }
    if (same(key, "triggerFloor")) {
        if (!isNumber || number < 0 || number > 0.9) { say(problem, size, "it is a number from 0 to 0.9"); return false; }
        SCLayoutSetValue(layout, SCSourceLeftTrigger, SCSetRangeStart, (int)lround(number * RAW));
        SCLayoutSetValue(layout, SCSourceRightTrigger, SCSetRangeStart, (int)lround(number * RAW));
        return true;
    }
    return false;
}

bool SCLayoutApply(SCLayout *layout, const char *key, const char *value, char *problem, size_t problemSize) {
    if (problem && problemSize) problem[0] = 0;
    Key found = lookUp(key);
    char trimmed[4096];
    if (!copyTrimmed(value, strlen(value), trimmed, sizeof(trimmed))) { say(problem, problemSize, "the value is too long"); return false; }
    if (!trimmed[0]) return found.kind != KeyUnknown;       // "key =" sets nothing, as for every other setting
    switch (found.kind) {
        case KeyUnknown: say(problem, problemSize, "no such setting"); return false;
        case KeyLayout:
            if (same(trimmed, "full")) { SCLayoutSetDefaults(layout); return true; }
            if (same(trimmed, "add")) return true;
            say(problem, problemSize, "it is full (what follows is the whole layout) or add (what follows changes the layout there is)");
            return false;
        case KeyOld: return applyOld(layout, key, trimmed, problem, problemSize);
        case KeyBehavior: return applyBehavior(layout, found.source, trimmed, problem, problemSize);
        case KeySetting: return applySetting(layout, found.source, found.setting, trimmed, problem, problemSize);
        case KeyInput: {
            if (same(trimmed, "default")) { SCLayoutResetCommands(layout, found.input); return true; }
            SCCommandList list;
            if (!SCCommandListParse(found.input, trimmed, &list, problem, problemSize)) return false;
            // Kept as chosen even where it equals today's default: the behavior, on which the
            // default depends, may be set by a later line.
            layout->custom[found.input] = true;
            layout->commands[found.input] = list;
            return true;
        }
    }
    return false;
}

// Behaviors go before settings, because a pad mode of version 0.1.0 sets some of them.
static int orderOf(const char *key) {
    switch (lookUp(key).kind) {
        case KeyLayout: return 0;
        case KeyOld: return 1;
        case KeyBehavior: return 2;
        case KeySetting: return 3;
        case KeyInput: return 4;
        case KeyUnknown: break;
    }
    return -1;
}

void SCLayoutApplyAll(SCLayout *layout, const char *const *keys, const char *const *values, int count,
                      SCLayoutProblem problem, void *context) {
    for (int pass = 0; pass <= 4; pass++) {
        for (int i = 0; i < count; i++) {
            if (orderOf(keys[i]) != pass) continue;
            char text[900];
            if (!SCLayoutApply(layout, keys[i], values[i], text, sizeof(text)) && problem) problem(context, keys[i], values[i], text);
        }
    }
    // Choices that turned out to be the default are not choices.
    for (int input = 0; input < SCInputCount; input++) {
        if (!layout->custom[input]) continue;
        SCCommandList list = layout->commands[input];
        SCLayoutSetCommands(layout, (SCInput)input, &list);
    }
}

void SCLayoutWrite(const SCLayout *layout, SCLayoutLine line, void *context) {
    for (int source = SCSourceDpad; source < SCSourceCount; source++) {
        if (layout->behavior[source] != SCSourceDefaultBehavior((SCSource)source)) {
            line(context, kSourceKeys[source], SCBehaviorName((SCBehavior)layout->behavior[source]));
        }
        for (int setting = 0; setting < SCSettingCount; setting++) {
            int value = layout->values[source][setting];
            if (!SCSourceHasSetting((SCSource)source, (SCSettingID)setting) || value == SCSettingDefault((SCSource)source, (SCSettingID)setting)) continue;
            const SCSettingInfo *info = &kSettings[setting];
            char key[64], text[32];
            snprintf(key, sizeof(key), "%s%s", kSourceKeys[source], info->key);
            if (info->type == SCSettingIsChoice) {
                snprintf(text, sizeof(text), "%s", value >= 0 && value < info->choiceCount ? info->choices[value] : "default");
            } else {
                snprintf(text, sizeof(text), "%d", value);
            }
            line(context, key, text);
        }
    }
    for (int input = 0; input < SCInputCount; input++) {
        SCCommandList list, usual;
        SCLayoutGetCommands(layout, (SCInput)input, &list);
        defaultCommands(layout, (SCInput)input, false, &usual);
        if (SCCommandListEqual(&list, &usual)) continue;
        char text[4096];
        SCCommandListWrite((SCInput)input, &list, text, sizeof(text));
        line(context, kInputs[input].key, text);
    }
}
