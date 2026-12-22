// SCLayout — what every control of the controller does: the data, its defaults, and its
// form as "key = value" settings.
//
// Modelled on Steam Input's layout editor. The controls are grouped into sources (a stick,
// a trackpad, a trigger, ...). A source has a behavior (a trackpad can be a d-pad, four
// buttons, a stick, ...) with settings of its own, and inputs (its click, its touch, its
// directions, ...). An input carries commands; a command is a kind of press (regular, long,
// double, ...) with its own settings and the targets it presses on the game's controller.
//
// Plain C without globals, so that the tweak, the test app and the tests share it. SCEngine
// turns a layout and the controller's reports into the controller the game sees.
//
// The keys are part of SCTweak.conf's format:
//   rightPad = asJoystick                      behavior of a source
//   rightPadSensitivity = 120                  a setting of a source
//   mapL4 = a                                  a command: L4 presses A
//   mapR5 = lb+rb                              ... or several buttons at once
//   mapB = b | long(time=600): x | double: y   several commands on one input
// The keys of version 0.1.0 (leftPad = leftSwipe, padSwipeRadius, ...) are still understood.

#ifndef SCLAYOUT_H
#define SCLAYOUT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#pragma mark - Controls

typedef enum {
    SCSourceButtons,        // the plain buttons; nothing to choose
    SCSourceDpad,
    SCSourceLeftTrigger, SCSourceRightTrigger,
    SCSourceLeftStick, SCSourceRightStick,
    SCSourceLeftPad, SCSourceRightPad,
    SCSourceCount
} SCSource;

typedef enum {
    SCBehaviorNone,             // the source does nothing
    SCBehaviorButtons,          // SCSourceButtons only
    SCBehaviorDirectionalPad,
    SCBehaviorButtonPad,        // four buttons in a diamond
    SCBehaviorSingleButton,     // a trackpad as one button
    SCBehaviorJoystick,         // position = deflection; on a trackpad optionally centred where the thumb lands
    SCBehaviorAsJoystick,       // a trackpad's movement, like a mouse's, turned into deflection of a stick
    SCBehaviorTrigger,
    SCBehaviorCount
} SCBehavior;

typedef enum {
    // SCSourceButtons
    SCInputA, SCInputB, SCInputX, SCInputY,
    SCInputLB, SCInputRB,
    SCInputL4, SCInputR4, SCInputL5, SCInputR5,
    SCInputLGrip, SCInputRGrip,
    SCInputView, SCInputMenu, SCInputSteam, SCInputQAM,
    // SCSourceDpad
    SCInputDpadUp, SCInputDpadDown, SCInputDpadLeft, SCInputDpadRight,
    // The triggers: past the threshold, and pulled all the way
    SCInputLTSoft, SCInputLTFull,
    SCInputRTSoft, SCInputRTFull,
    // The sticks. The directions exist while the stick is a directional pad.
    SCInputLStickClick, SCInputLStickTouch, SCInputLStickRing,
    SCInputLStickUp, SCInputLStickDown, SCInputLStickLeft, SCInputLStickRight,
    SCInputRStickClick, SCInputRStickTouch, SCInputRStickRing,
    SCInputRStickUp, SCInputRStickDown, SCInputRStickLeft, SCInputRStickRight,
    // The trackpads. The directions exist while the pad is a directional pad or a button pad.
    SCInputLPadClick, SCInputLPadTouch, SCInputLPadRing,
    SCInputLPadUp, SCInputLPadDown, SCInputLPadLeft, SCInputLPadRight,
    SCInputRPadClick, SCInputRPadTouch, SCInputRPadRing,
    SCInputRPadUp, SCInputRPadDown, SCInputRPadLeft, SCInputRPadRight,
    SCInputCount
} SCInput;

// What a command can press.
typedef enum {
    SCTargetNone,
    SCTargetA, SCTargetB, SCTargetX, SCTargetY,
    SCTargetLB, SCTargetRB, SCTargetLT, SCTargetRT,
    SCTargetL3, SCTargetR3,
    SCTargetDpadUp, SCTargetDpadDown, SCTargetDpadLeft, SCTargetDpadRight,
    SCTargetMenu, SCTargetView, SCTargetSteam,
    SCTargetLStickUp, SCTargetLStickDown, SCTargetLStickLeft, SCTargetLStickRight,
    SCTargetRStickUp, SCTargetRStickDown, SCTargetRStickLeft, SCTargetRStickRight,
    SCTargetPaddleL4, SCTargetPaddleR4, SCTargetPaddleL5, SCTargetPaddleR5,     // the back buttons' own elements
    SCTargetQAM,            // the Quick Access button's own element (only with `qamButton`)
    SCTargetOverlay,        // opens and closes the tweak's floating menu; the game sees nothing
    SCTargetCount
} SCTarget;

#pragma mark - Commands

typedef enum {
    SCPressRegular,     // while the input is held
    SCPressLong,        // once it has been held for `pressTime`, until it is let go
    SCPressDouble,      // with the second press within `pressTime` of the first, until it is let go
    SCPressStart,       // a tap when the input goes down
    SCPressRelease,     // a tap when the input is let go
    SCPressTypeCount
} SCPressType;

typedef enum { SCHapticOff, SCHapticLow, SCHapticMedium, SCHapticHigh, SCHapticLevelCount } SCHapticLevel;

#define SC_MAX_COMMANDS 6       // per input
#define SC_MAX_TARGETS  8       // per command
#define SC_NAME_BYTES   48      // of a command's name, with the terminating zero

typedef struct {
    uint8_t  type;                      // SCPressType
    uint8_t  targetCount;
    uint8_t  targets[SC_MAX_TARGETS];   // SCTarget
    uint8_t  haptics;                   // SCHapticLevel: a pulse when the command turns on and when it turns off
    bool     interruptable;             // regular and release only: waits until a long or double press on the same input is ruled out
    bool     toggle;                    // stays on after the release until the next activation
    bool     cycle;                     // each activation presses the next target instead of all of them
    bool     invert;                    // active while the input is not
    bool     repeat;                    // regular, long and double: pressed again and again while held
    uint16_t repeatInterval;            // ms from one press to the next
    uint16_t startDelay, endDelay;      // ms
    uint16_t pressTime;                 // ms: what counts as long, or how far apart a double press may be
    char     name[SC_NAME_BYTES];       // the player's own name for it (UTF-8), or empty
} SCCommand;

typedef struct {
    uint8_t   count;
    SCCommand commands[SC_MAX_COMMANDS];
} SCCommandList;

#pragma mark - Settings of a source

typedef enum {
    // Directional pad and button pad
    SCSetRequiresClick,         // trackpad as directional pad: only while pressed, not merely touched
    SCSetButtonRequiresClick,   // the same as button pad (a setting of its own, because it starts out the other way)
    SCSetHaptics,               // SCHapticOverride: instead of what the commands say
    SCSetDpadLayout,            // SCDpadLayout
    SCSetOverlap,               // half the angle of a direction, 16384 = 90 degrees
    SCSetDeadZone,              // distance from the centre
    SCSetPulseInterval,         // ms, analog emulation
    SCSetPulseShare,            // %, how much of it a direction is held just past the dead zone
    SCSetButtonRadius, SCSetButtonDistance,
    // Outer ring command
    SCSetRingRadius, SCSetRingInvert,
    // Trigger
    SCSetTriggerStyle,          // SCTriggerStyle
    SCSetTriggerThreshold,
    SCSetTriggerRepeat, SCSetTriggerRepeatInterval,
    SCSetTriggerOutput,         // SCTriggerOutput
    SCSetRangeStart, SCSetRangeEnd,
    // Stick output (joystick and as joystick), and the curve of a trigger
    SCSetOutputStick,           // 0 left, 1 right
    SCSetOutputAxis,            // SCOutputAxis
    SCSetCurve,                 // SCCurve
    SCSetCurveExponent,         // %, 100 = linear, for SCCurveCustom
    SCSetCurveStyle,            // SCCurveStyle
    SCSetScaleX, SCSetScaleY,   // %
    SCSetInvertX, SCSetInvertY,
    SCSetRotation,              // degrees, clockwise
    SCSetDeadZoneSource,        // SCDeadZoneSource
    SCSetInnerDeadZone, SCSetOuterDeadZone,     // %: no output up to here, full output from here
    SCSetDeadZoneShape,         // SCDeadZoneShape
    SCSetAntiDeadZone, SCSetAntiDeadZoneBuffer, // raw units
    SCSetFloating,              // trackpads: the stick's centre is where the thumb lands
    SCSetFloatingArea,          // ... if it lands this close to the pad's centre
    SCSetFloatingRange,         // thumb travel for full deflection
    SCSetSlideHaptics,          // SCHapticLevel: ticks while sliding
    // As joystick
    SCSetSensitivity, SCSetVerticalScale,       // %
    SCSetPrecision,             // 1..100: how gently a slow movement starts
    SCSetMoveThreshold,         // travel before anything happens
    SCSetMinOutputX, SCSetMinOutputY,           // deflection the slowest movement starts at
    SCSetFriction,              // SCFriction: how the trackball runs on after a flick
    SCSetVerticalFriction,      // %, 100 = like horizontal
    SCSetEdgeSpin,              // % of full deflection while the thumb rests at the edge
    SCSetEdgeRadius,
    SCSetDampening,             // SCDampening: less movement while a trigger is being pulled
    SCSetDampeningAmount,       // %
    SCSettingCount
} SCSettingID;

typedef enum { SCOverrideCommand, SCOverrideOff, SCOverrideLow, SCOverrideMedium, SCOverrideHigh } SCHapticOverride;
typedef enum { SCDpadOverlap, SCDpadNoOverlap, SCDpadAnalog, SCDpadCrossGate } SCDpadLayout;
typedef enum { SCTriggerSimple, SCTriggerHair, SCTriggerHipAggressive, SCTriggerHipNormal, SCTriggerHipRelaxed, SCTriggerHipExclusive } SCTriggerStyle;
typedef enum { SCTriggerOutputOff, SCTriggerOutputLeft, SCTriggerOutputRight } SCTriggerOutput;
typedef enum { SCAxisBoth, SCAxisHorizontal, SCAxisVertical } SCOutputAxis;
// The tweak's own curves; Steam's formulas are not published, so they do not carry Steam's names.
typedef enum { SCCurveLinear, SCCurveQuick, SCCurveGentle, SCCurveSoft, SCCurveCustom } SCCurve;
typedef enum { SCCurveCircular, SCCurvePerAxis } SCCurveStyle;
typedef enum { SCDeadZoneController, SCDeadZoneNone, SCDeadZoneCustom } SCDeadZoneSource;
typedef enum { SCDeadZoneCircle, SCDeadZoneCross, SCDeadZoneSquare } SCDeadZoneShape;
typedef enum { SCFrictionOff, SCFrictionLow, SCFrictionMedium, SCFrictionHigh, SCFrictionNone } SCFriction;
typedef enum { SCDampeningOff, SCDampeningLeft, SCDampeningRight, SCDampeningBoth } SCDampening;

typedef enum { SCSettingIsSwitch, SCSettingIsChoice, SCSettingIsNumber } SCSettingType;

typedef struct {
    SCSettingID   id;
    const char   *key;          // the part after the source's name: "Sensitivity"
    SCSettingType type;
    int           minimum, maximum, step;       // SCSettingIsNumber
    const char   *unit;         // "", "%", "ms" or "°"
    const char  *const *choices;                // SCSettingIsChoice: the names of 0, 1, 2, ...
    int           choiceCount;
} SCSettingInfo;

const SCSettingInfo *SCSettingInfoFor(SCSettingID setting);
// How many of a setting's choices make sense on `source`; they come first in the list.
int SCSettingChoiceCount(SCSource source, SCSettingID setting);
// Whether `source` has the setting at all, and what it is there before anyone changes it.
bool SCSourceHasSetting(SCSource source, SCSettingID setting);
int  SCSettingDefault(SCSource source, SCSettingID setting);

#pragma mark - The layout

typedef struct {
    uint8_t behavior[SCSourceCount];            // SCBehavior
    int32_t values[SCSourceCount][SCSettingCount];
    bool    custom[SCInputCount];               // the input's commands were chosen; otherwise they follow the behavior
    SCCommandList commands[SCInputCount];       // meaningful only where `custom`
    bool    plainPadClick[2];   // a pad set with a key of version 0.1.0, whose click pressed nothing unless told to
} SCLayout;

void SCLayoutSetDefaults(SCLayout *layout);

// The behaviors `source` offers, most useful first; returns how many.
int SCSourceBehaviors(SCSource source, SCBehavior *out, int capacity);
SCBehavior SCSourceDefaultBehavior(SCSource source);

const char *SCSourceKey(SCSource source);           // "rightPad"; the behavior's key and the prefix of its settings
const char *SCBehaviorName(SCBehavior behavior);    // "asJoystick"
const char *SCInputKey(SCInput input);              // "mapL4"
SCSource    SCInputSource(SCInput input);
bool        SCInputIsLeft(SCInput input);           // which half of the controller it is on, for haptics
const char *SCTargetName(SCTarget target);          // "lb"
const char *SCPressName(SCPressType type);          // "press", "long", ...

// Whether the input exists while its source has `behavior`.
bool SCInputExists(SCInput input, SCBehavior behavior);
// Whether the setting has an effect with this behavior and the layout's other settings
// (an overlap region matters only to a d-pad layout with overlap, for example).
bool SCSettingApplies(const SCLayout *layout, SCSource source, SCSettingID setting);

// A new command of `type` on `input`, without targets, with the values it starts out with.
SCCommand SCCommandMake(SCInput input, SCPressType type);
// Makes another kind of press of it. The targets and all settings that still apply stay.
void SCCommandSetType(SCCommand *command, SCInput input, SCPressType type);
// The commands in effect on `input`: the chosen ones, or those its behavior comes with.
void SCLayoutGetCommands(const SCLayout *layout, SCInput input, SCCommandList *out);
// Chooses them. A list equal to the default one counts as not chosen.
void SCLayoutSetCommands(SCLayout *layout, SCInput input, const SCCommandList *list);
void SCLayoutResetCommands(SCLayout *layout, SCInput input);
// Whether any input, with the behaviors as they are, has a command that presses `target`.
bool SCLayoutPresses(const SCLayout *layout, SCTarget target);
bool SCCommandListEqual(const SCCommandList *a, const SCCommandList *b);

// Sets a value, limited to the setting's range.
void SCLayoutSetValue(SCLayout *layout, SCSource source, SCSettingID setting, int value);
// Changes what a source does. Everything else about it stays as chosen.
void SCLayoutSetBehavior(SCLayout *layout, SCSource source, SCBehavior behavior);

#pragma mark - Text form

// Whether `key` (any capitals) belongs to a layout, today's keys and those of version 0.1.0.
bool SCLayoutOwnsKey(const char *key);

// Applies one setting. false when the value is not understood; `problem` then says what is
// wrong and what would be right, and the layout is unchanged. `layout = full` goes back to
// the defaults: the settings after it are the whole layout.
bool SCLayoutApply(SCLayout *layout, const char *key, const char *value, char *problem, size_t problemSize);

// Applies several, in the order they have to go in whatever order they are given:
// `layout` first, then the keys of version 0.1.0, then the rest. Keys that do not belong to
// a layout are skipped. `problem` (may be NULL) is called for each one not understood.
typedef void (*SCLayoutProblem)(void *context, const char *key, const char *value, const char *problem);
void SCLayoutApplyAll(SCLayout *layout, const char *const *keys, const char *const *values, int count,
                      SCLayoutProblem problem, void *context);

// Calls `line` for every setting that differs from the defaults, in a fixed order. Applying
// them to a default layout gives the same layout again.
typedef void (*SCLayoutLine)(void *context, const char *key, const char *value);
void SCLayoutWrite(const SCLayout *layout, SCLayoutLine line, void *context);

// The commands of an input as a value ("a | long: b"), and back.
void SCCommandListWrite(SCInput input, const SCCommandList *list, char *out, size_t size);
bool SCCommandListParse(SCInput input, const char *text, SCCommandList *out, char *problem, size_t problemSize);

bool SCLayoutEqual(const SCLayout *a, const SCLayout *b);

#ifdef __cplusplus
}
#endif

#endif
