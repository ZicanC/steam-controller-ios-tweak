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
//   mapA = a | chord(with=L4): y               ... another one while L4 is held
//   gyro = tilt                                the gyro is a source like the others
//   gyroButtons = L4+RPadTouch                 a setting that is a group of controls
// The keys of earlier versions (leftPad = leftSwipe, padSwipeRadius, gyroStick, ...) are still
// understood.
//
// A game can have several layouts, and layers over them: see SCProfile.h.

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
    SCSourceGyro,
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
    SCBehaviorSwipe,            // a quick movement to one side taps a button; the gyro: a quick turn
    SCBehaviorWheel,            // circling is a wheel with notches, each of them a tap
    SCBehaviorFlickStick,       // pushing it out turns the camera that way, circling turns it along
    SCBehaviorGyroCamera,       // SCSourceGyro only: how fast the controller turns is the deflection of a stick
    SCBehaviorGyroTilt,         // ... how far it is tilted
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
    // The sticks. The directions exist while the stick is a directional pad, the two senses
    // of rotation (...Counter: counterclockwise) while it is a wheel.
    SCInputLStickClick, SCInputLStickTouch, SCInputLStickRing,
    SCInputLStickUp, SCInputLStickDown, SCInputLStickLeft, SCInputLStickRight,
    SCInputLStickClockwise, SCInputLStickCounter,
    SCInputRStickClick, SCInputRStickTouch, SCInputRStickRing,
    SCInputRStickUp, SCInputRStickDown, SCInputRStickLeft, SCInputRStickRight,
    SCInputRStickClockwise, SCInputRStickCounter,
    // The trackpads. The directions exist while the pad is a directional pad, a button pad or
    // for swipes.
    SCInputLPadClick, SCInputLPadTouch, SCInputLPadRing,
    SCInputLPadUp, SCInputLPadDown, SCInputLPadLeft, SCInputLPadRight,
    SCInputLPadClockwise, SCInputLPadCounter,
    SCInputRPadClick, SCInputRPadTouch, SCInputRPadRing,
    SCInputRPadUp, SCInputRPadDown, SCInputRPadLeft, SCInputRPadRight,
    SCInputRPadClockwise, SCInputRPadCounter,
    // The gyro: tilted that way (directional pad), or turned that way quickly (swipe)
    SCInputGyroUp, SCInputGyroDown, SCInputGyroLeft, SCInputGyroRight,
    // No control at all: held as long as the layout is in use.
    SCInputAlways,
    SCInputCount
} SCInput;

#define SC_MAX_SETS   8         // layouts of one game: SCProfile.h
#define SC_MAX_LAYERS 8         // over each of them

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
    // What the controls do from then on. Each of these is the first of several: the set or
    // layer with that number, counted from 0 here and from 1 in the text. Layers are those of
    // the set the command belongs to.
    SCTargetSet,                                                // changes to a set; all layers end
    SCTargetAddLayer = SCTargetSet + SC_MAX_SETS,               // puts a layer on, and leaves it on
    SCTargetRemoveLayer = SCTargetAddLayer + SC_MAX_LAYERS,     // takes it off
    SCTargetHoldLayer = SCTargetRemoveLayer + SC_MAX_LAYERS,    // on for as long as the command is
    SCTargetCount = SCTargetHoldLayer + SC_MAX_LAYERS
} SCTarget;

#pragma mark - Commands

typedef enum {
    SCPressRegular,     // while the input is held
    SCPressLong,        // once it has been held for `pressTime`, until it is let go
    SCPressDouble,      // with the second press within `pressTime` of the first, until it is let go
    SCPressStart,       // a tap when the input goes down
    SCPressRelease,     // a tap when the input is let go
    SCPressChord,       // when the input goes down while `partner` is held, until it is let go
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
    uint8_t  partner;                   // chord only: the SCInput that has to be held
    bool     interruptable;             // regular and release only: waits until a long or double press on the same input is ruled out,
                                        // and stays out of a chord
    bool     toggle;                    // stays on after the release until the next activation
    bool     cycle;                     // each activation presses the next target instead of all of them (SCTargetNone: nothing, once)
    bool     invert;                    // active while the input is not
    bool     repeat;                    // regular, long, double and chord: pressed again and again while held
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
    // Swipe
    SCSetSwipeDistance,         // the way a thumb has to go
    SCSetSwipeRepeat,           // every such way counts, not only the first of a touch
    // Wheel (within SCSetDeadZone of the centre nothing turns)
    SCSetWheelMotion,           // SCWheelMotion, trackpads
    SCSetWheelStep,             // degrees from one notch to the next
    // Flick stick
    SCSetFlickRadius,           // pushed out this far, it flicks
    SCSetFlickSnap,             // SCFlickSnap
    SCSetFlickSensitivity,      // %, how far circling turns the camera; 100 = as far as the stick goes round
    SCSetTurnSpeed,             // degrees/s: how fast the game turns the camera with the stick at its limit
    // ... and whatever else turns the camera
    SCSetCameraStick,           // 0 left, 1 right: a setting of its own, because it is the right one for every source
    SCSetMinOutput,             // deflection the slowest turn starts at
    // Gyro: when it is on
    SCSetGyroEnable,            // SCGyroEnable
    SCSetGyroButtons,           // the controls that switch it: bit i is SCHoldInput(i); none = always on
    SCSetGyroButtonsNeeded,     // 0 any of them, 1 all
    // ... as camera
    SCSetGyroFullSpeed,         // degrees/s for full deflection
    SCSetGyroDeadZone,          // tenths of degrees/s
    SCSetGyroSmoothing,         // %
    SCSetGyroSteer,             // SCGyroSteer: what counts as turning left and right
    // ... tilted
    SCSetTiltAxis,              // SCOutputAxis (starts out another way than SCSetOutputAxis)
    SCSetTiltRange,             // degrees for full deflection
    SCSetTiltDeadZone,          // degrees
    // ... for swipes
    SCSetGyroSwipeSpeed,        // degrees/s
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
typedef enum { SCWheelCircular, SCWheelHorizontal, SCWheelVertical } SCWheelMotion;
#define SC_WHEEL_TRAVEL 90.0    // degrees: sliding from the centre to the edge counts as a quarter turn
// The directions a flick can take: any, one of 8, 6, 4 or 2, or none, so that only circling turns.
typedef enum { SCFlickSnapNone, SCFlickSnapEighths, SCFlickSnapSixths, SCFlickSnapQuarters, SCFlickSnapHalves, SCFlickForwardOnly } SCFlickSnap;
typedef enum { SCGyroWhileHeld, SCGyroUnlessHeld, SCGyroToggled, SCGyroAlways } SCGyroEnable;
typedef enum { SCGyroSteerYaw, SCGyroSteerWorld, SCGyroSteerRoll } SCGyroSteer;

typedef enum { SCSettingIsSwitch, SCSettingIsChoice, SCSettingIsNumber, SCSettingIsControls } SCSettingType;

typedef struct {
    SCSettingID   id;
    const char   *key;          // the part after the source's name: "Sensitivity"
    SCSettingType type;
    int           minimum, maximum, step;       // SCSettingIsNumber
    int           decimals;     // 1: the value counts tenths, which the text shows as "1.5"
    const char   *unit;         // "", "%", "ms", "°" or "°/s"
    const char  *const *choices;                // SCSettingIsChoice: the names of 0, 1, 2, ...
    int           choiceCount;
} SCSettingInfo;

const SCSettingInfo *SCSettingInfoFor(SCSettingID setting);
// How many of a setting's choices make sense on `source`; they come first in the list.
int SCSettingChoiceCount(SCSource source, SCSettingID setting);
// Whether `source` has the setting at all, and what it is there before anyone changes it.
bool SCSourceHasSetting(SCSource source, SCSettingID setting);
int  SCSettingDefault(SCSource source, SCSettingID setting);

// The controls a setting of the type SCSettingIsControls can name, which can be held whatever
// their source does. Its value has bit i for SCHoldInput(i).
#define SC_HOLD_INPUTS 28
SCInput SCHoldInput(int bit);
int     SCHoldMask(SCInput input);              // 0 for one that is none of them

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
const char *SCInputName(SCInput input);             // "L4", as the partner of a chord
SCSource    SCInputSource(SCInput input);
bool        SCInputIsLeft(SCInput input);           // which half of the controller it is on, for haptics
// The same control on the other side: R4 for L4, the right pad's click for the left pad's.
// What has no counterpart is its own.
SCSource    SCSourceOpposite(SCSource source);
SCInput     SCInputOpposite(SCInput input);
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
// Takes SCTargetNone out of the targets where it means nothing: it is a turn without a button
// where they take turns, if there is any button among them.
void SCCommandTidy(SCCommand *command);
// The commands in effect on `input`: the chosen ones, or those its behavior comes with.
void SCLayoutGetCommands(const SCLayout *layout, SCInput input, SCCommandList *out);
// Chooses them. A list equal to the default one counts as not chosen.
void SCLayoutSetCommands(SCLayout *layout, SCInput input, const SCCommandList *list);
void SCLayoutResetCommands(SCLayout *layout, SCInput input);
// Whether any input, with the behaviors as they are, has a command that presses `target`.
bool SCLayoutPresses(const SCLayout *layout, SCTarget target);
bool SCCommandListEqual(const SCCommandList *a, const SCCommandList *b);

// The exponent of the curve that a source's settings choose (SCSetCurve, SCSetCurveExponent).
double SCCurveExponentOf(const int32_t *values);

// Sets a value, limited to the setting's range.
void SCLayoutSetValue(SCLayout *layout, SCSource source, SCSettingID setting, int value);
// Changes what a source does. Everything else about it stays as chosen.
void SCLayoutSetBehavior(SCLayout *layout, SCSource source, SCBehavior behavior);
// Left and right change places: `source` and its opposite do what the other one did, also as
// the partner in a chord and as a button of the gyro. With SCSourceButtons it is the
// bumpers, the back buttons and the grips.
void SCLayoutSwapSides(SCLayout *layout, SCSource source);

#pragma mark - Text form

typedef enum {
    SCKeyUnknown,
    SCKeyLayout,        // `layout` itself
    SCKeyOld,           // one of an earlier version that is none of the following
    SCKeyBehavior,      // of `source`
    SCKeySetting,       // `setting` of `source`
    SCKeyInput,         // the commands of `input`
} SCKeyKind;

typedef struct {
    SCKeyKind   kind;
    SCSource    source;
    SCSettingID setting;
    SCInput     input;
} SCLayoutKey;

// What a key (any capitals) is about.
SCLayoutKey SCLayoutLookUp(const char *key);
// Whether it belongs to a layout, today's keys and those of earlier versions.
bool SCLayoutOwnsKey(const char *key);

// Applies one setting. false when the value is not understood; `problem` then says what is
// wrong and what would be right, and the layout is unchanged. `layout = new` goes back to
// the defaults: the settings after it are the whole layout. `layout = full` is the word of
// version 0.2.0, whose layouts knew no gyro: what other places say about that stays.
bool SCLayoutApply(SCLayout *layout, const char *key, const char *value, char *problem, size_t problemSize);

// Applies several, in the order they have to go in whatever order they are given:
// `layout` first, then the keys of earlier versions, then the rest. Keys that do not belong to
// a layout are skipped. `problem` (may be NULL) is called for each one not understood.
typedef void (*SCLayoutProblem)(void *context, const char *key, const char *value, const char *problem);
void SCLayoutApplyAll(SCLayout *layout, const char *const *keys, const char *const *values, int count,
                      SCLayoutProblem problem, void *context);

// Calls `line` for every setting that differs from the defaults, in a fixed order. Applying
// them to a default layout gives the same layout again.
typedef void (*SCLayoutLine)(void *context, const char *key, const char *value);
void SCLayoutWrite(const SCLayout *layout, SCLayoutLine line, void *context);

// The value of a setting, as it is written: "40", "1.5", "linear", "L4+RPadTouch".
void SCSettingWrite(SCSettingID setting, int value, char *out, size_t size);
// The commands of an input as a value ("a | long: b"), and back.
void SCCommandListWrite(SCInput input, const SCCommandList *list, char *out, size_t size);
bool SCCommandListParse(SCInput input, const char *text, SCCommandList *out, char *problem, size_t problemSize);

bool SCLayoutEqual(const SCLayout *a, const SCLayout *b);

#ifdef __cplusplus
}
#endif

#endif
