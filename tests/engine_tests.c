// Tests for SCLayout (what every control does, and its text form), SCProfile (several
// layouts, and layers over them) and SCEngine (reports in, the game's controller out). Built
// and run on the Mac by `make test`.

#include <locale.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "SCEngine.h"
#include "SCLayout.h"
#include "SCMath.h"
#include "SCProfile.h"

static int gChecks, gFailures;

#define CHECK(cond) do { \
    gChecks++; \
    if (!(cond)) { gFailures++; printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond); } \
} while (0)

#define CHECK_NEAR(a, b, tol) do { \
    gChecks++; \
    double _a = (a), _b = (b); \
    if (!(fabs(_a - _b) <= (tol))) { gFailures++; printf("FAIL %s:%d  %s = %g, expected %g\n", __FILE__, __LINE__, #a, _a, _b); } \
} while (0)

#define CHECK_TEXT(a, b) do { \
    gChecks++; \
    const char *_a = (a), *_b = (b); \
    if (strcmp(_a, _b)) { gFailures++; printf("FAIL %s:%d  %s\n     is '%s'\n     not '%s'\n", __FILE__, __LINE__, #a, _a, _b); } \
} while (0)

#pragma mark - Text helpers

typedef struct { char text[200000]; } Buffer;

static void collect(void *context, const char *key, const char *value) {
    Buffer *b = context;
    size_t used = strlen(b->text);
    snprintf(b->text + used, sizeof(b->text) - used, "%s = %s\n", key, value);
}

static const char *written(const SCLayout *layout) {
    static Buffer b;
    b.text[0] = 0;
    SCLayoutWrite(layout, collect, &b);
    return b.text;
}

static void collectProblem(void *context, const char *key, const char *value, const char *problem) {
    char line[6000];
    snprintf(line, sizeof(line), "%s: %s", value, problem);
    collect(context, key, line);
}

static Buffer gProblems;

#define MOST_LINES 4000
static const char *gKeys[MOST_LINES], *gValues[MOST_LINES];

// Takes "key = value" lines apart into gKeys and gValues, and says how many.
static int linesOf(const char *text) {
    static char copy[sizeof(Buffer)];
    int count = 0;
    snprintf(copy, sizeof(copy), "%s", text);
    for (char *rest = copy, *line; (line = strsep(&rest, "\n")) != NULL && count < MOST_LINES; ) {
        char *equals = strstr(line, " = ");
        if (!equals) continue;
        *equals = 0;
        gKeys[count] = line;
        gValues[count++] = equals + 3;
    }
    return count;
}

// Applies them in one go.
static void apply(SCLayout *layout, const char *text) {
    int count = linesOf(text);
    gProblems.text[0] = 0;
    SCLayoutApplyAll(layout, gKeys, gValues, count, collectProblem, &gProblems);
}

static SCLayout layoutOf(const char *text) {
    SCLayout layout;
    SCLayoutSetDefaults(&layout);
    apply(&layout, text);
    return layout;
}

static const char *commandsOf(const SCLayout *layout, SCInput input) {
    static char text[4096];
    SCCommandList list;
    SCLayoutGetCommands(layout, input, &list);
    SCCommandListWrite(input, &list, text, sizeof(text));
    return text;
}

static const char *problemOf(const char *key, const char *value) {
    static char problem[900];
    SCLayout before, layout;
    SCLayoutSetDefaults(&layout);
    before = layout;
    bool ok = SCLayoutApply(&layout, key, value, problem, sizeof(problem));
    CHECK(ok || SCLayoutEqual(&layout, &before));       // a value that is not understood changes nothing
    return ok ? "" : problem;
}

#pragma mark - Layout

static void testDefaults(void) {
    SCLayout layout;
    SCLayoutSetDefaults(&layout);
    CHECK_TEXT(written(&layout), "");
    CHECK(layout.behavior[SCSourceLeftPad] == SCBehaviorDirectionalPad);
    CHECK(layout.behavior[SCSourceRightPad] == SCBehaviorAsJoystick);
    CHECK_TEXT(commandsOf(&layout, SCInputA), "a");
    CHECK_TEXT(commandsOf(&layout, SCInputL4), "paddle");
    CHECK_TEXT(commandsOf(&layout, SCInputLStickClick), "l3");
    CHECK_TEXT(commandsOf(&layout, SCInputQAM), "overlay");
    CHECK_TEXT(commandsOf(&layout, SCInputLGrip), "none");
    CHECK_TEXT(commandsOf(&layout, SCInputDpadUp), "up");
    CHECK_TEXT(commandsOf(&layout, SCInputLPadUp), "up");
    CHECK_TEXT(commandsOf(&layout, SCInputLPadClick), "none");      // the d-pad needs no click
    CHECK_TEXT(commandsOf(&layout, SCInputRPadClick), "r3");
    CHECK_TEXT(commandsOf(&layout, SCInputLTFull), "none");

    // What an input does by default follows the behavior of its source, until it is chosen.
    SCLayoutSetBehavior(&layout, SCSourceLeftPad, SCBehaviorButtonPad);
    CHECK_TEXT(commandsOf(&layout, SCInputLPadUp), "y");
    CHECK_TEXT(commandsOf(&layout, SCInputLPadRight), "b");
    SCLayoutSetBehavior(&layout, SCSourceLeftPad, SCBehaviorJoystick);
    CHECK_TEXT(commandsOf(&layout, SCInputLPadClick), "l3");
    SCLayoutSetBehavior(&layout, SCSourceDpad, SCBehaviorTrigger);      // not offered: ignored
    CHECK(layout.behavior[SCSourceDpad] == SCBehaviorDirectionalPad);

    // Every source offers its default behavior, every setting it has its default within the range.
    for (int source = 0; source < SCSourceCount; source++) {
        SCBehavior list[SCBehaviorCount];
        int count = SCSourceBehaviors((SCSource)source, list, SCBehaviorCount);
        bool there = false;
        for (int i = 0; i < count; i++) there = there || list[i] == SCSourceDefaultBehavior((SCSource)source);
        CHECK(there);
        for (int setting = 0; setting < SCSettingCount; setting++) {
            if (!SCSourceHasSetting((SCSource)source, (SCSettingID)setting)) continue;
            const SCSettingInfo *info = SCSettingInfoFor((SCSettingID)setting);
            int value = SCSettingDefault((SCSource)source, (SCSettingID)setting);
            CHECK(info->id == (SCSettingID)setting);
            CHECK(value >= info->minimum && value <= info->maximum);
            if (info->type == SCSettingIsChoice) CHECK(value < SCSettingChoiceCount((SCSource)source, (SCSettingID)setting));
        }
    }
    // The key of every setting leads back to it, and no key is taken twice.
    for (int source = SCSourceDpad; source < SCSourceCount; source++) {
        for (int setting = 0; setting < SCSettingCount; setting++) {
            if (!SCSourceHasSetting((SCSource)source, (SCSettingID)setting)) continue;
            const SCSettingInfo *info = SCSettingInfoFor((SCSettingID)setting);
            SCLayoutSetDefaults(&layout);
            int usual = SCSettingDefault((SCSource)source, (SCSettingID)setting);
            int other = usual == info->maximum ? info->minimum : info->type == SCSettingIsNumber ? info->maximum : usual + 1;
            SCLayoutSetValue(&layout, (SCSource)source, (SCSettingID)setting, other);
            SCLayout back = layoutOf(written(&layout));
            CHECK_TEXT(gProblems.text, "");
            CHECK(back.values[source][setting] == other);
            CHECK(SCLayoutEqual(&back, &layout));
        }
    }
}

static void testCommandText(void) {
    SCLayout layout = layoutOf("mapL4 = a\n" "mapR5 = lb + RB\n" "mapL5 = none\n" "mapR4 = paddle\n"
                               "mapB = b | long(time=600 haptics=high): x+y | double: up\n"
                               "mapX = press(repeat interval=80): x\n" "mapY = start: y | release(interruptable=off): a\n");
    CHECK_TEXT(gProblems.text, "");
    CHECK_TEXT(written(&layout),
               "mapB = b | long(time=600 haptics=high): x+y | double: up\n"
               "mapX = press(repeat interval=80): x\n"
               "mapY = start: y | release(interruptable=off): a\n"
               "mapL4 = a\n" "mapL5 = none\n" "mapR5 = lb+rb\n");
    SCCommandList list;
    SCLayoutGetCommands(&layout, SCInputB, &list);
    CHECK(list.count == 3 && list.commands[1].type == SCPressLong && list.commands[1].pressTime == 600);
    CHECK(list.commands[1].haptics == SCHapticHigh && list.commands[1].targetCount == 2);
    CHECK(list.commands[0].interruptable && list.commands[2].pressTime == 300);

    // Choosing what is the default anyway is no choice.
    layout = layoutOf("mapA = a\n" "mapRPadClick = r3\n" "mapL4 = PADDLE\n");
    CHECK_TEXT(written(&layout), "");
    // ... unless the behavior makes another default of it, wherever its line stands.
    layout = layoutOf("mapRPadClick = none\n" "rightPad = joystick\n");
    CHECK_TEXT(written(&layout), "rightPad = joystick\n" "mapRPadClick = none\n");
    layout = layoutOf("mapRPadClick = r3\n" "rightPad = dpad\n");
    CHECK_TEXT(written(&layout), "rightPad = dpad\n" "mapRPadClick = r3\n");

    // A name of the player's own, whatever is in it.
    SCCommand named = SCCommandMake(SCInputA, SCPressRegular);
    named.targetCount = 1;
    named.targets[0] = SCTargetA;
    const char *names[] = { "跳跃", "a = b; # c", "50% | x: (y)", "wall-jump/2" };
    for (int i = 0; i < 4; i++) {
        char text[512], problem[300];
        SCCommandList one = { .count = 1 }, back;
        one.commands[0] = named;
        snprintf(one.commands[0].name, SC_NAME_BYTES, "%s", names[i]);
        SCCommandListWrite(SCInputA, &one, text, sizeof(text));
        CHECK(!strpbrk(text, ";#=|") || strchr(text, '=') == strrchr(text, '='));     // only the one after "name"
        CHECK(!strpbrk(text, ";#|"));
        CHECK(SCCommandListParse(SCInputA, text, &back, problem, sizeof(problem)) && SCCommandListEqual(&back, &one));
    }
    // One that is too long is cut between two characters.
    char problem[300];
    CHECK(SCCommandListParse(SCInputA, "press(name=零一二三四五六七八九十零一二三四五六七八九十): a", &list, problem, sizeof(problem)));
    CHECK_TEXT(list.commands[0].name, "零一二三四五六七八九十零一二三");

    // Where they take turns, "none" is a turn without a button. Anywhere else it means nothing.
    layout = layoutOf("mapA = press(cycle): a+none\n" "mapB = press(cycle): none+b+none+b\n" "mapX = press(cycle): none+none\n" "mapY = a+none+b\n" "mapLB = none+none\n" "mapL4 = long(cycle): none+paddle\n");
    CHECK_TEXT(gProblems.text, "");
    CHECK_TEXT(written(&layout), "mapA = press(cycle): a+none\n" "mapB = press(cycle): none+b+none+b\n" "mapX = press(cycle): none\n" "mapY = a+b\n" "mapLB = none\n" "mapL4 = long(cycle): none+paddle\n");
    SCLayoutGetCommands(&layout, SCInputB, &list);
    CHECK(list.count == 1 && list.commands[0].targetCount == 4 && list.commands[0].targets[0] == SCTargetNone && list.commands[0].targets[3] == SCTargetB);
    list.commands[0].cycle = false;
    SCCommandTidy(&list.commands[0]);
    CHECK(list.commands[0].targetCount == 2 && list.commands[0].targets[0] == SCTargetB && list.commands[0].targets[1] == SCTargetB && list.commands[0].targets[2] == SCTargetNone);

    CHECK(strstr(problemOf("mapA", "zz"), "\"zz\" is not a button"));
    CHECK(strstr(problemOf("mapA", "paddle"), "\"paddle\" is not a button"));       // only the back buttons have one
    CHECK_TEXT(problemOf("mapL4", "paddle+a"), "");
    CHECK(strstr(problemOf("mapA", "a | "), "nothing between"));
    CHECK(strstr(problemOf("mapA", "hold: a"), "\"hold\" is not a kind of press"));
    CHECK(strstr(problemOf("mapA", "long(time=9): a"), "\"time\" is a number of milliseconds from 50 to 5000"));
    CHECK(strstr(problemOf("mapA", "press(time=900): a"), "goes with long and double only"));
    CHECK(strstr(problemOf("mapA", "start(repeat): a"), "\"repeat\" goes with"));
    CHECK(strstr(problemOf("mapA", "press(loud): a"), "\"loud\" is not an option"));
    CHECK(strstr(problemOf("mapA", "press(repeat"), "are followed by") || strstr(problemOf("mapA", "press(repeat"), "\"(\""));
    CHECK(strstr(problemOf("mapA", "a|b|x|y|a|b|x"), "more than 6 commands"));
    CHECK(strstr(problemOf("rightPad", "mouse"), "asJoystick, joystick, flickStick, dpad, buttonPad, singleButton, swipe, wheel, none, floating"));
    CHECK(strstr(problemOf("rightStick", "swipe"), "joystick, flickStick, dpad, wheel, none"));
    CHECK(strstr(problemOf("gyro", "joystick"), "camera, tilt, dpad, swipe, none"));
    CHECK(strstr(problemOf("rightPadCurve", "wide"), "linear, quick, gentle, soft, custom"));
    CHECK(strstr(problemOf("rightPadSensitivity", "9000"), "from 10 to 500"));
    CHECK(strstr(problemOf("rightPadSensitivity", "1.5"), "whole number"));
    CHECK(strstr(problemOf("dpadLayout", "analog"), "overlap, noOverlap"));
    CHECK_TEXT(problemOf("leftPadLayout", "analog"), "");
    CHECK(strstr(problemOf("layout", "some"), "new") && strstr(problemOf("layout", "some"), "full"));
    CHECK_TEXT(problemOf("rightPadSensitivity", ""), "");       // "key =" sets nothing

    // Another button that has to be held.
    layout = layoutOf("mapA = a | chord(with=l4): y | chord(with=mapRPadTouch haptics=low): x\n" "mapL4 = chord(with=R4 delay=20): b\n" "mapB = chord(with=L3): a\n");
    CHECK_TEXT(gProblems.text, "");
    CHECK_TEXT(written(&layout), "mapA = a | chord(with=L4): y | chord(with=RPadTouch haptics=low): x\n" "mapB = chord(with=LStickClick): a\n"
                                 "mapL4 = chord(with=R4 delay=20): b\n");
    SCLayoutGetCommands(&layout, SCInputA, &list);
    CHECK(list.commands[1].type == SCPressChord && list.commands[1].partner == SCInputL4 && list.commands[2].partner == SCInputRPadTouch);
    CHECK(SCCommandMake(SCInputA, SCPressChord).partner == SCInputL4 && SCCommandMake(SCInputL4, SCPressChord).partner == SCInputR4);
    CHECK(strstr(problemOf("mapA", "chord: y"), "a chord needs the other control"));
    CHECK(strstr(problemOf("mapA", "chord(haptics=low): y"), "a chord needs the other control"));
    CHECK(strstr(problemOf("mapA", "chord(with=A): y"), "\"with\" is another control"));
    CHECK(strstr(problemOf("mapA", "chord(with=always): y"), "\"with\" is another control"));
    CHECK(strstr(problemOf("mapA", "chord(with): y"), "\"with\" is another control"));
    CHECK(strstr(problemOf("mapA", "chord(with=zz): y"), "\"with\" is another control"));
    CHECK(strstr(problemOf("mapA", "press(with=L4): y"), "\"with\" goes with chord only"));
    CHECK_TEXT(problemOf("mapA", "chord(with=L4 repeat): y"), "");

    // Commands that need no button, and those that change the layout.
    layout = layoutOf("mapAlways = press(repeat): a\n" "mapL4 = set2\n" "mapR4 = HOLDLAYER8+a\n" "mapL5 = addLayer1 | double: removeLayer1\n");
    CHECK_TEXT(gProblems.text, "");
    CHECK_TEXT(written(&layout), "mapL4 = set2\n" "mapR4 = holdLayer8+a\n" "mapL5 = addLayer1 | double: removeLayer1\n" "mapAlways = press(repeat): a\n");
    CHECK(strstr(problemOf("mapA", "set9"), "\"set9\" is not a button (none, a, b"));
    CHECK(strstr(problemOf("mapA", "set9"), "nor set1 to set8"));

    CHECK(SCLayoutOwnsKey("MAPL4") && SCLayoutOwnsKey("rightpadsensitivity") && SCLayoutOwnsKey("padSwipeRadius"));
    CHECK(!SCLayoutOwnsKey("identity") && !SCLayoutOwnsKey("buttons") && !SCLayoutOwnsKey("dpadSensitivity") && !SCLayoutOwnsKey("mapZ"));
    CHECK(!SCLayoutOwnsKey("mapMapA") && !SCLayoutOwnsKey("gyroScale") && !SCLayoutOwnsKey("gyroAutoCalibrate") && !SCLayoutOwnsKey("dpadTiltRange"));
    CHECK(SCLayoutOwnsKey("gyro") && SCLayoutOwnsKey("GYROBUTTONS") && SCLayoutOwnsKey("mapGyroUp") && SCLayoutOwnsKey("mapLPadCounterclockwise"));

    // Values that are a group of controls, and numbers with a decimal.
    layout = layoutOf("gyroButtons = l4 + rpadtouch+LT\n" "gyroSpeedDeadZone = 2.50\n");
    CHECK_TEXT(gProblems.text, "");
    CHECK(layout.values[SCSourceGyro][SCSetGyroButtons] == (SCHoldMask(SCInputL4) | SCHoldMask(SCInputRPadTouch) | SCHoldMask(SCInputLTSoft)));
    CHECK(layout.values[SCSourceGyro][SCSetGyroDeadZone] == 25);
    CHECK_TEXT(written(&layout), "gyroButtons = LTSoft+L4+RPadTouch\n" "gyroSpeedDeadZone = 2.5\n");
    layout = layoutOf("gyroButtons = none\n" "gyroSpeedDeadZone = 0\n");
    CHECK_TEXT(gProblems.text, "");
    CHECK(layout.values[SCSourceGyro][SCSetGyroButtons] == 0 && layout.values[SCSourceGyro][SCSetGyroDeadZone] == 0);
    CHECK_TEXT(written(&layout), "gyroButtons = none\n" "gyroSpeedDeadZone = 0\n");
    CHECK(strstr(problemOf("gyroButtons", "L4+DpadUp"), "\"DpadUp\" is not a control that can be held (A, B, X, Y, LB, RB, LTSoft"));
    CHECK(strstr(problemOf("gyroButtons", "L4++R4"), "\"\" is not a control"));
    CHECK(strstr(problemOf("gyroSpeedDeadZone", "2.55"), "a number from 0 to 20, with 1 decimal at most"));
    CHECK(strstr(problemOf("gyroSpeedDeadZone", "21"), "a number from 0 to 20"));
    CHECK(*problemOf("gyroSpeedDeadZone", "0x10") && *problemOf("gyroSpeedDeadZone", "nan") && *problemOf("gyroSpeedDeadZone", "1.5s"));
    int bits = 0;
    for (int i = 0; i < SC_HOLD_INPUTS; i++) {
        CHECK(SCHoldMask(SCHoldInput(i)) == 1 << i);
        bits |= 1 << i;
    }
    CHECK(SCHoldInput(-1) == SCInputCount && SCHoldInput(SC_HOLD_INPUTS) == SCInputCount && SCHoldMask(SCInputAlways) == 0);
    CHECK(SCSettingInfoFor(SCSetGyroButtons)->maximum == bits);
    SCLayoutSetValue(&layout, SCSourceGyro, SCSetGyroButtons, bits);
    SCLayout everything = layoutOf(written(&layout));
    CHECK_TEXT(gProblems.text, "");
    CHECK(everything.values[SCSourceGyro][SCSetGyroButtons] == bits);
}

static void testOldKeys(void) {
    // Configurations written for version 0.1.0.
    SCLayout layout = layoutOf("rightPad = rightSwipe\n");
    CHECK(layout.behavior[SCSourceRightPad] == SCBehaviorJoystick && layout.values[SCSourceRightPad][SCSetFloating]);
    CHECK(layout.values[SCSourceRightPad][SCSetOutputStick] == 1);
    CHECK_TEXT(commandsOf(&layout, SCInputRPadClick), "none");      // it had to be asked for then
    CHECK_TEXT(written(&layout), "rightPad = joystick\n" "rightPadFloating = 1\n" "mapRPadClick = none\n");
    SCLayout again = layoutOf(written(&layout));
    CHECK(SCLayoutEqual(&layout, &again));

    layout = layoutOf("rightPad = rightSwipe\n" "mapRPadClick = r3\n" "padSwipeRadius = 0.5\n");
    CHECK_TEXT(commandsOf(&layout, SCInputRPadClick), "r3");
    CHECK(layout.values[SCSourceRightPad][SCSetFloatingRange] == 16384 && layout.values[SCSourceLeftPad][SCSetFloatingRange] == 16384);

    layout = layoutOf("leftPad = rightStick\n" "rightPad = off\n");
    CHECK(layout.behavior[SCSourceLeftPad] == SCBehaviorJoystick && !layout.values[SCSourceLeftPad][SCSetFloating]);
    CHECK(layout.values[SCSourceLeftPad][SCSetOutputStick] == 1);
    CHECK(layout.behavior[SCSourceRightPad] == SCBehaviorSingleButton);
    CHECK_TEXT(commandsOf(&layout, SCInputRPadClick), "none");
    layout = layoutOf("mapRPadClick = a\n" "rightPad = off\n");     // a pad that was off could still click
    CHECK_TEXT(commandsOf(&layout, SCInputRPadClick), "a");

    layout = layoutOf("qamButton = home\n");
    CHECK_TEXT(commandsOf(&layout, SCInputQAM), "qam");
    layout = layoutOf("mapQAM = a\n" "qamButton = home\n");         // today's key has the last word
    CHECK_TEXT(commandsOf(&layout, SCInputQAM), "a");
    layout = layoutOf("qamButton = none\n");
    CHECK_TEXT(commandsOf(&layout, SCInputQAM), "overlay");
    layout = layoutOf("triggerFloor = 0.1\n");
    CHECK(layout.values[SCSourceLeftTrigger][SCSetRangeStart] == 3277 && layout.values[SCSourceRightTrigger][SCSetRangeStart] == 3277);
    CHECK(strstr(problemOf("padSwipeRadius", "9"), "0.05 to 2"));

    // Choosing the pad again in the editor leaves the old meaning of its click behind.
    layout = layoutOf("rightPad = rightSwipe\n");
    SCLayoutSetBehavior(&layout, SCSourceRightPad, SCBehaviorAsJoystick);
    CHECK_TEXT(commandsOf(&layout, SCInputRPadClick), "r3");

    // "layout = new": what comes with it is the whole layout. "full" said the same in 0.2.0,
    // when the gyro was no part of it.
    layout = layoutOf("mapA = b\n" "rightPad = dpad\n" "gyro = tilt\n" "mapGyroUp = a\n");
    SCLayout before = layout;
    apply(&layout, "mapB = x\n" "layout = new\n");
    CHECK_TEXT(written(&layout), "mapB = x\n");
    layout = before;
    apply(&layout, "mapB = x\n" "layout = full\n");
    CHECK_TEXT(written(&layout), "gyro = tilt\n" "mapB = x\n" "mapGyroUp = a\n");
}

static void testOldGyroKeys(void) {
    // Up to version 0.2.0 the gyro had settings of its own.
    SCLayout layout = layoutOf("gyroStick = off\n");
    CHECK_TEXT(written(&layout), "");
    layout = layoutOf("gyroStick = hold\n");
    CHECK_TEXT(written(&layout), "gyro = camera\n");       // the right trackpad's touch, 200 degrees/s, ...
    const int32_t *v = layout.values[SCSourceGyro];
    CHECK(v[SCSetGyroEnable] == SCGyroWhileHeld && v[SCSetGyroButtons] == SCHoldMask(SCInputRPadTouch) && v[SCSetGyroFullSpeed] == 200);
    CHECK(v[SCSetGyroDeadZone] == 15 && v[SCSetMinOutput] == 0 && v[SCSetGyroSmoothing] == 30 && v[SCSetCameraStick] == 1);
    layout = layoutOf("gyroStick = Always\n");
    CHECK_TEXT(written(&layout), "gyro = camera\n" "gyroEnable = always\n");
    layout = layoutOf("gyroStick = release\n" "gyroStickButton = lt\n");
    CHECK_TEXT(written(&layout), "gyro = camera\n" "gyroEnable = release\n" "gyroButtons = LTSoft\n");
    layout = layoutOf("gyroStickSmoothing = 0.5\n" "gyroStickFullScale = 350\n" "gyroStick = hold\n" "gyroStickDeadZone = 0.36\n" "gyroStickMinOutput = 0.2\n"
                      "gyroStickCurve = 1.5\n" "gyroStickInvertX = on\n" "gyroStickInvertY = yes\n" "gyroStickSteer = world\n" "gyroStickButton = l4\n");
    CHECK_TEXT(gProblems.text, "");
    CHECK_TEXT(written(&layout), "gyro = camera\n" "gyroCurve = custom\n" "gyroCurveExponent = 150\n" "gyroInvertX = 1\n" "gyroInvertY = 1\n" "gyroMinOutput = 6553\n"
                                 "gyroButtons = L4\n" "gyroFullSpeed = 350\n" "gyroSpeedDeadZone = 0.4\n" "gyroSmoothing = 50\n" "gyroSteer = world\n");
    // What the old keys allowed and the new ones do not is brought to the nearest that is.
    layout = layoutOf("gyroStick = hold\n" "gyroStickFullScale = 10000\n" "gyroStickSmoothing = 1\n" "gyroStickCurve = 1.0\n" "gyroStickMinOutput = 1\n");
    CHECK_TEXT(gProblems.text, "");
    v = layout.values[SCSourceGyro];
    CHECK(v[SCSetGyroFullSpeed] == 1000 && v[SCSetGyroSmoothing] == 95 && v[SCSetCurve] == SCCurveLinear && v[SCSetMinOutput] == 25000);
    // Every name version 0.2.0 knew for the button.
    const char *names[] = { "a", "b", "x", "y", "lb", "rb", "l3", "r3", "l4", "r4", "l5", "r5", "lt", "rt", "view", "menu", "steam", "qam",
                            "lpadTouch", "rpadTouch", "lpadClick", "rpadClick", "lgrip", "rgrip", "lstickTouch", "rstickTouch" };
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) CHECK_TEXT(problemOf("gyroStickButton", names[i]), "");
    CHECK(strstr(problemOf("gyroStick", "maybe"), "off, always, hold, release"));
    CHECK(strstr(problemOf("gyroStickButton", "zz"), "is not a control that can be held"));
    CHECK(strstr(problemOf("gyroStickFullScale", "0"), "from 1 to 10000") && strstr(problemOf("gyroStickCurve", "x"), "from 0.1 to 10"));
    CHECK(strstr(problemOf("gyroStickSteer", "sideways"), "yaw, world, roll"));
    // Today's keys have the last word.
    layout = layoutOf("gyro = none\n" "gyroStick = hold\n");
    CHECK(layout.behavior[SCSourceGyro] == SCBehaviorNone);
}

static uint32_t gSeed = 1;
static int randomTo(int n) {        // 0..n-1
    gSeed = gSeed * 1103515245u + 12345u;
    uint32_t value = gSeed >> 16;
    if (n > 0x10000) {
        gSeed = gSeed * 1103515245u + 12345u;
        value = value << 16 | gSeed >> 16;
    }
    return (int)(value % (uint32_t)n);
}

static SCCommandList randomCommands(SCInput input) {
    SCCommandList list;
    memset(&list, 0, sizeof(list));
    list.count = (uint8_t)randomTo(SC_MAX_COMMANDS + 1);
    for (int i = 0; i < list.count; i++) {
        SCCommand c = SCCommandMake(input, SCPressRegular);
        SCCommandSetType(&c, input, (SCPressType)randomTo(SCPressTypeCount));
        c.targetCount = 0;
        c.cycle = randomTo(4) == 0;
        for (int t = randomTo(SC_MAX_TARGETS + 1); t > 0; t--) {
            uint8_t target = (uint8_t)(c.cycle && randomTo(3) == 0 ? SCTargetNone : 1 + randomTo(SCTargetCount - 1));
            bool there = false;
            for (int k = 0; k < c.targetCount; k++) there = there || c.targets[k] == target;
            if (!there || c.cycle) c.targets[c.targetCount++] = target;
        }
        SCCommandTidy(&c);
        c.haptics = (uint8_t)randomTo(SCHapticLevelCount);
        c.toggle = randomTo(4) == 0;
        c.invert = randomTo(4) == 0;
        if (c.type == SCPressRegular || c.type == SCPressRelease) c.interruptable = randomTo(2);
        if (c.type <= SCPressDouble || c.type == SCPressChord) c.repeat = randomTo(3) == 0;
        if (c.type == SCPressChord) do c.partner = (uint8_t)randomTo(SCInputCount); while (c.partner == input || c.partner == SCInputAlways);
        if (randomTo(3) == 0) c.repeatInterval = (uint16_t)(40 + randomTo(1900));
        if (randomTo(3) == 0) c.startDelay = (uint16_t)randomTo(2001);
        if (randomTo(3) == 0) c.endDelay = (uint16_t)randomTo(2001);
        if (c.pressTime && randomTo(2)) c.pressTime = (uint16_t)(50 + randomTo(4951));
        if (randomTo(4) == 0) snprintf(c.name, SC_NAME_BYTES, "%c 名 %d", 33 + randomTo(90), randomTo(1000));
        list.commands[i] = c;
    }
    // One plain press that presses nothing is the same as no command.
    SCCommand empty = SCCommandMake(input, SCPressRegular);
    if (list.count == 1) list.commands[0].targetCount = list.commands[0].targetCount ? list.commands[0].targetCount : (list.commands[0].targets[0] = SCTargetB, 1);
    (void)empty;
    return list;
}

static SCLayout randomLayout(int changes) {
    SCLayout layout;
    SCLayoutSetDefaults(&layout);
    for (int i = 0; i < changes; i++) {
        SCSource source = (SCSource)(1 + randomTo(SCSourceCount - 1));
        switch (randomTo(3)) {
            case 0: {
                SCBehavior list[SCBehaviorCount];
                int count = SCSourceBehaviors(source, list, SCBehaviorCount);
                SCLayoutSetBehavior(&layout, source, list[randomTo(count)]);
                break;
            }
            case 1: {
                SCSettingID setting = (SCSettingID)randomTo(SCSettingCount);
                if (!SCSourceHasSetting(source, setting)) break;
                const SCSettingInfo *info = SCSettingInfoFor(setting);
                int span = info->type == SCSettingIsChoice ? SCSettingChoiceCount(source, setting) : info->maximum - info->minimum + 1;
                SCLayoutSetValue(&layout, source, setting, info->minimum + randomTo(span));
                break;
            }
            default: {
                SCInput input = (SCInput)randomTo(SCInputCount);
                SCCommandList list = randomCommands(input);
                SCLayoutSetCommands(&layout, input, &list);
            }
        }
    }
    return layout;
}

static void testRoundTrip(void) {
    // Whatever is written is read back as the same layout, in whatever order its lines come.
    for (int i = 0; i < 400; i++) {
        SCLayout layout = randomLayout(1 + randomTo(30));
        static char text[20000], turned[20000];
        snprintf(text, sizeof(text), "%s", written(&layout));
        SCLayout back = layoutOf(text);
        CHECK_TEXT(gProblems.text, "");
        CHECK(SCLayoutEqual(&back, &layout));
        CHECK_TEXT(written(&back), text);
        // The same lines backwards.
        turned[0] = 0;
        char copy[20000];
        snprintf(copy, sizeof(copy), "%s", text);
        for (char *line; (line = strrchr(copy, '\n')) != NULL; ) {
            *line = 0;
            char *start = strrchr(copy, '\n');
            start = start ? start + 1 : copy;
            strncat(turned, start, sizeof(turned) - strlen(turned) - 2);
            strcat(turned, "\n");
        }
        back = layoutOf(turned);
        CHECK(SCLayoutEqual(&back, &layout));
    }
}

static void testSettingApplies(void) {
    SCLayout layout;
    SCLayoutSetDefaults(&layout);
    CHECK(SCSettingApplies(&layout, SCSourceRightPad, SCSetSensitivity));
    CHECK(!SCSettingApplies(&layout, SCSourceRightPad, SCSetEdgeRadius));
    SCLayoutSetValue(&layout, SCSourceRightPad, SCSetEdgeSpin, 20);
    CHECK(SCSettingApplies(&layout, SCSourceRightPad, SCSetEdgeRadius));
    CHECK(!SCSettingApplies(&layout, SCSourceLeftStick, SCSetInnerDeadZone));
    SCLayoutSetValue(&layout, SCSourceLeftStick, SCSetDeadZoneSource, SCDeadZoneCustom);
    CHECK(SCSettingApplies(&layout, SCSourceLeftStick, SCSetInnerDeadZone));
    // The two ends of a dead zone cannot pass each other.
    SCLayoutSetValue(&layout, SCSourceLeftStick, SCSetInnerDeadZone, 95);
    CHECK(layout.values[SCSourceLeftStick][SCSetOuterDeadZone] == 100);
    SCLayoutSetValue(&layout, SCSourceLeftStick, SCSetOuterDeadZone, 30);
    CHECK(layout.values[SCSourceLeftStick][SCSetInnerDeadZone] == 25);
    CHECK(!SCSettingApplies(&layout, SCSourceDpad, SCSetDeadZone));
}

static void testPresses(void) {
    SCLayout layout;
    SCLayoutSetDefaults(&layout);
    CHECK(SCLayoutPresses(&layout, SCTargetOverlay) && SCLayoutPresses(&layout, SCTargetA) && !SCLayoutPresses(&layout, SCTargetRStickUp));
    layout = layoutOf("mapQAM = steam");
    CHECK(!SCLayoutPresses(&layout, SCTargetOverlay) && SCLayoutPresses(&layout, SCTargetSteam));
    layout = layoutOf("mapQAM = steam\nmapL4 = a | long: x+overlay");
    CHECK(SCLayoutPresses(&layout, SCTargetOverlay));
    // A direction of the pad presses it only while the pad has directions.
    layout = layoutOf("mapQAM = none\nmapLPadUp = overlay");
    CHECK(SCLayoutPresses(&layout, SCTargetOverlay));
    SCLayoutSetBehavior(&layout, SCSourceLeftPad, SCBehaviorAsJoystick);
    CHECK(!SCLayoutPresses(&layout, SCTargetOverlay));
}

#pragma mark - Sets and layers

static const char *writtenProfile(const SCProfile *profile) {
    static Buffer b;
    b.text[0] = 0;
    SCProfileWrite(profile, collect, &b);
    return b.text;
}

static void applyToProfile(SCProfile *profile, const char *text) {
    int count = linesOf(text);
    gProblems.text[0] = 0;
    SCProfileApplyAll(profile, gKeys, gValues, count, collectProblem, &gProblems);
}

// Good until the next call.
static SCProfile *profileOf(const char *text) {
    static SCProfile *last;
    SCProfileFree(last);
    last = SCProfileCreate();
    applyToProfile(last, text);
    return last;
}

static const char *problemsOf(const SCProfile *profile) {
    gProblems.text[0] = 0;
    SCProfileCheck(profile, collectProblem, &gProblems);
    return gProblems.text;
}

static void testProfileText(void) {
    SCProfile *p = profileOf("");
    CHECK(p->setCount == 1 && p->sets[0]->layerCount == 0 && !p->sets[0]->name[0]);
    CHECK_TEXT(writtenProfile(p), "");

    // What was written before there were sets is the first one, line by line.
    const char *before = "rightPad = joystick\n" "rightPadFloating = 1\n" "mapB = b | long: x\n" "mapL4 = a\n";
    p = profileOf(before);
    SCLayout layout = layoutOf(before);
    CHECK(p->setCount == 1 && SCLayoutEqual(&p->sets[0]->layout, &layout));
    CHECK_TEXT(writtenProfile(p), before);
    p = profileOf("rightPad = rightSwipe\n" "qamButton = home\n" "padSwipeRadius = 0.5\n");       // version 0.1.0
    layout = layoutOf("rightPad = rightSwipe\n" "qamButton = home\n" "padSwipeRadius = 0.5\n");
    CHECK(SCLayoutEqual(&p->sets[0]->layout, &layout));

    const char *text =
        "set1 = On foot\n"
        "rightPad = joystick\n"
        "mapL4 = holdLayer1\n"
        "mapMenu = menu | long: set2\n"
        "layer1 = Aiming\n"
        "layer1.rightPad = asJoystick\n"
        "layer1.rightPadSensitivity = 40\n"
        "layer1.mapA = none\n"
        "layer2 = -\n"
        "set2 = Driving\n"
        "set2.mapA = rt\n"
        "set2.mapMenu = menu | long: set1\n"
        "set2.layer1 = Reverse\n"
        "set2.layer1.mapA = lt\n"
        "set3 = -\n";
    p = profileOf(text);
    CHECK_TEXT(gProblems.text, "");
    CHECK_TEXT(writtenProfile(p), text);
    CHECK_TEXT(problemsOf(p), "");
    CHECK(p->setCount == 3 && p->sets[0]->layerCount == 2 && p->sets[1]->layerCount == 1 && p->sets[2]->layerCount == 0);
    CHECK_TEXT(p->sets[1]->name, "Driving");
    CHECK_TEXT(p->sets[1]->layers[0]->name, "Reverse");
    CHECK(SCLayerIsEmpty(p->sets[0]->layers[1]) && !SCLayerIsEmpty(p->sets[0]->layers[0]));
    CHECK_TEXT(commandsOf(&p->sets[1]->layout, SCInputA), "rt");
    CHECK_TEXT(commandsOf(&p->sets[0]->layout, SCInputA), "a");
    SCProfile *copy = SCProfileCopy(p);
    CHECK(SCProfileEqual(copy, p));
    CHECK_TEXT(writtenProfile(copy), text);

    // Names of environment variables, in any order; `set1` in front of the first set's.
    p = profileOf("SET2_LAYER1_MAPA = lt\n" "SET2_LAYER1 = Reverse\n" "SET3 = -\n" "SET2_MAPMENU = menu | long: set1\n" "SET2_MAPA = rt\n" "set2 = Driving\n"
                  "set1.mapMenu = menu | long: set2\n" "set1_layer1_rightPadSensitivity = 40\n" "LAYER1_MAPA = none\n" "set1.layer1.rightPad = asJoystick\n"
                  "layer2 = \n" "layer1 = Aiming\n" "set1.mapL4 = holdLayer1\n" "RIGHTPAD = joystick\n" "SET1 = On foot\n");
    CHECK_TEXT(gProblems.text, "");
    CHECK(SCProfileEqual(p, copy));

    // One that is mentioned is there, with those before it.
    p = profileOf("set3.mapA = b\n" "set2.layer2.mapB = a\n");
    CHECK(p->setCount == 3 && p->sets[1]->layerCount == 2);
    CHECK_TEXT(writtenProfile(p), "set2 = -\n" "set2.layer1 = -\n" "set2.layer2 = -\n" "set2.layer2.mapB = a\n" "set3 = -\n" "set3.mapA = b\n");
    p = profileOf("set9.mapA = b\n" "layer9 = x\n" "set1.layer12345678901234567890.mapA = b\n" "mapB = a\n");
    CHECK(p->setCount == 1 && p->sets[0]->layerCount == 0);
    CHECK(strstr(gProblems.text, "set9.mapA = b: there can be no more than 8 sets, and 8 layers in each\n"));
    CHECK(strstr(gProblems.text, "layer9 = x: there can be") && strstr(gProblems.text, "set1.layer12345678901234567890.mapA = b: there can be"));
    CHECK_TEXT(commandsOf(&p->sets[0]->layout, SCInputB), "a");

    // Problems name the key as it was given.
    p = profileOf("set2.mapA = zz\n" "set2.layer1.rightPad = mouse\n" "layer1.mapB = zz\n" "layer1.rightPadSensitivity = 9999\n");
    CHECK(strstr(gProblems.text, "set2.mapA = zz: \"zz\" is not a button"));
    CHECK(strstr(gProblems.text, "set2.layer1.rightPad = mouse: ") && strstr(gProblems.text, "layer1.mapB = zz: "));
    CHECK(strstr(gProblems.text, "layer1.rightPadSensitivity = 9999: "));
    CHECK(SCLayerIsEmpty(p->sets[0]->layers[0]) && SCLayerIsEmpty(p->sets[1]->layers[0]));

    // In a layer "default" is what the set says, and nothing at all is no value.
    p = profileOf("layer1.rightPad = default\n" "layer1.mapA = default\n" "layer1.rightPadSensitivity = default\n" "layer1.mapB = \n");
    CHECK_TEXT(gProblems.text, "");
    CHECK_TEXT(writtenProfile(p), "layer1 = -\n");
    // A behavior that comes with a setting.
    p = profileOf("layer1.rightPad = floating\n");
    CHECK_TEXT(writtenProfile(p), "layer1 = -\n" "layer1.rightPad = joystick\n" "layer1.rightPadFloating = 1\n");
    p = profileOf("layer1.rightPadFloating = 0\n" "layer1.rightPad = floating\n");
    CHECK_TEXT(writtenProfile(p), "layer1 = -\n" "layer1.rightPad = joystick\n" "layer1.rightPadFloating = 0\n");
    CHECK_TEXT(gProblems.text, "");

    // "full" does away with all there is; what comes with it stays.
    p = profileOf(text);
    applyToProfile(p, "set2.mapB = a\n" "layout = full\n");
    CHECK_TEXT(writtenProfile(p), "set2 = -\n" "set2.mapB = a\n");
    p = profileOf("mapA = b\n");
    applyToProfile(p, "layout = add\n" "set2.mapB = a\n");
    CHECK_TEXT(writtenProfile(p), "mapA = b\n" "set2 = -\n" "set2.mapB = a\n");
    applyToProfile(p, "gyro = tilt\n" "layer1.gyro = camera\n" "set2.gyro = camera\n");
    applyToProfile(p, "layout = full\n");          // sets were unknown when that was written, and so was a gyro in a layout
    CHECK_TEXT(writtenProfile(p), "gyro = tilt\n");
    applyToProfile(p, "layout = new\n" "set2.gyroStick = hold\n");
    CHECK_TEXT(writtenProfile(p), "");              // (an old key has no place in a set)
    p = profileOf("mapA = b\n" "set2.mapB = a\n");
    applyToProfile(p, "layout = some\n");
    CHECK(strstr(gProblems.text, "layout = some: "));
    CHECK(p->setCount == 2);

    const char *own[] = { "layout", "mapA", "set2", "SET8", "set2.mapA", "set1.rightPad", "layer1", "layer1.mapA", "set2.layer3", "set2.layer3.rightPadCurve",
                          "qamButton", "padSwipeRadius", "set99.mapA", "set2_mapA", "set2.layer1_mapl3" };
    for (size_t i = 0; i < sizeof(own) / sizeof(own[0]); i++) if (!SCProfileOwnsKey(own[i])) { CHECK_TEXT(own[i], "a key of a profile"); }
    const char *foreign[] = { "set", "set0", "set01", "set0.mapA", "setup", "set2mapA", "set2.", "set2.identity", "set2.layout", "layer1.layout", "layer1.qamButton",
                              "set2.triggerFloor", "layer1.layer2.mapA", "layer1.set2.mapA", "set2.set3.mapA", "layer", "identity", "" };
    // ("set2." is a set's name with a dot too many: it does no harm.)
    for (size_t i = 0; i < sizeof(foreign) / sizeof(foreign[0]); i++) {
        if (strcmp(foreign[i], "set2.") && SCProfileOwnsKey(foreign[i])) { CHECK_TEXT(foreign[i], "a key of something else"); }
    }

    // Whatever the player calls them.
    // (The settings are read with what the system takes for blanks, and that is more than " ".)
    const char *names[] = { "跳跃 · 潜行", "a; b # c = d", " blanks ", "-", "100%", "%41", "--", "零一二三四五六七八九十零一二三", "\u3000潜行\u3000", "\u00a0a b\u2003\u2003", "\xc2\x85", "\u3000",
                            "\u200b?\ufeff", "x\t", "Zurück", "\xff\xfe" };
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
        SCProfileSetDefaults(copy);
        CHECK(SCProfileAddSet(copy, -1) == 1 && SCProfileAddLayer(copy, 1, -1) == 0);
        snprintf(copy->sets[0]->name, SC_NAME_BYTES, "%s", names[i]);
        snprintf(copy->sets[1]->name, SC_NAME_BYTES, "%s", names[i]);
        snprintf(copy->sets[1]->layers[0]->name, SC_NAME_BYTES, "%s", names[i]);
        const char *lines = writtenProfile(copy);
        CHECK(!strpbrk(lines, ";#\t"));
        CHECK(!strstr(lines, " \u3000") && !strstr(lines, "\u3000\n") && !strstr(lines, " \u00a0") && !strstr(lines, "\u2003\n") && !strstr(lines, "\xc2\x85"));
        CHECK(SCProfileEqual(profileOf(lines), copy));
    }
    p = profileOf("set2 = 零一二三四五六七八九十零一二三四五六七八九十\n");
    CHECK_TEXT(p->sets[1]->name, "零一二三四五六七八九十零一二三");
    SCProfileFree(copy);
}

static SCLayout resolved(const SCProfile *profile, int set, int layer) {
    SCLayout layout;
    uint8_t one = (uint8_t)layer;
    SCProfileResolve(profile, set, &one, layer < 0 ? 0 : 1, &layout);
    return layout;
}

static SCProfile *randomProfile(int sets, int layers, int changes) {
    SCProfile *p = SCProfileCreate();
    while (p->setCount < sets) SCProfileAddSet(p, randomTo(3) - 1 < p->setCount ? randomTo(p->setCount + 1) - 1 : -1);
    for (int s = 0; s < p->setCount; s++) {
        if (randomTo(2)) p->sets[s]->layout = randomLayout(changes);
        if (randomTo(2)) snprintf(p->sets[s]->name, SC_NAME_BYTES, "%c 集 %d", 33 + randomTo(90), randomTo(1000));
        for (int l = randomTo(layers + 1); l > 0; l--) {
            int layer = SCProfileAddLayer(p, s, randomTo(p->sets[s]->layerCount + 1) - 1);
            if (layer < 0 || randomTo(5) == 0) continue;
            SCLayout wanted = randomLayout(changes);
            SCLayerTake(p->sets[s]->layers[layer], &p->sets[s]->layout, &wanted);
        }
    }
    return p;
}

static void testLayersOnTop(void) {
    SCProfile *p = profileOf("rightPad = dpad\n" "mapRPadUp = x\n" "mapRPadClick = lb\n" "mapB = a\n" "rightPadSensitivity = 70\n"
                             "layer1.rightPad = buttonPad\n" "layer1.mapA = rt\n"
                             "layer2.rightPad = dpad\n" "layer2.mapRPadDown = none\n"
                             "layer3.mapRPadLeft = lt\n" "layer3.rightPadSensitivity = 40\n");
    CHECK_TEXT(gProblems.text, "");
    // Another behavior starts afresh; the same one goes on.
    SCLayout with = resolved(p, 0, 0);
    CHECK(with.behavior[SCSourceRightPad] == SCBehaviorButtonPad);
    CHECK_TEXT(commandsOf(&with, SCInputRPadUp), "y");
    CHECK_TEXT(commandsOf(&with, SCInputRPadClick), "none");
    CHECK_TEXT(commandsOf(&with, SCInputA), "rt");
    CHECK_TEXT(commandsOf(&with, SCInputB), "a");
    CHECK(with.values[SCSourceRightPad][SCSetSensitivity] == 70);
    with = resolved(p, 0, 1);
    CHECK_TEXT(commandsOf(&with, SCInputRPadUp), "x");
    CHECK_TEXT(commandsOf(&with, SCInputRPadClick), "lb");
    CHECK_TEXT(commandsOf(&with, SCInputRPadDown), "none");
    // What a layer says about an input that only another layer brings holds together with it.
    uint8_t both[] = { 0, 2 };
    SCProfileResolve(p, 0, both, 2, &with);
    CHECK_TEXT(commandsOf(&with, SCInputRPadLeft), "lt");
    CHECK_TEXT(commandsOf(&with, SCInputRPadRight), "b");
    CHECK(with.values[SCSourceRightPad][SCSetSensitivity] == 40);
    uint8_t turned[] = { 2, 0 };            // the one on top starts the pad afresh
    SCProfileResolve(p, 0, turned, 2, &with);
    CHECK_TEXT(commandsOf(&with, SCInputRPadLeft), "x");
    uint8_t missing[] = { 7, 0 };
    SCProfileResolve(p, 5, missing, 2, &with);      // neither that set nor that layer is there
    CHECK_TEXT(commandsOf(&with, SCInputA), "rt");

    // A change of the set shows through a layer that says nothing about it.
    applyToProfile(p, "mapB = y\n" "mapA = b\n");
    with = resolved(p, 0, 0);
    CHECK_TEXT(commandsOf(&with, SCInputB), "y");
    CHECK_TEXT(commandsOf(&with, SCInputA), "rt");

    // One end of a range is the layer's, the other the set's: they cannot pass each other.
    p = profileOf("leftStickInnerDeadZone = 10\n" "leftStickOuterDeadZone = 50\n" "layer1.leftStickInnerDeadZone = 80\n");
    with = resolved(p, 0, 0);
    CHECK(with.values[SCSourceLeftStick][SCSetInnerDeadZone] == 80 && with.values[SCSourceLeftStick][SCSetOuterDeadZone] == 85);

    // Editing: the layer becomes whatever makes the set into what is wanted.
    p = profileOf("mapB = a\n" "layer1.mapA = rt\n" "layer1.mapY = y\n" "layer1.rightPadSensitivity = 40\n");
    SCLayer *layer = p->sets[0]->layers[0];
    with = resolved(p, 0, 0);
    SCLayerTake(layer, &p->sets[0]->layout, &with);
    CHECK_TEXT(writtenProfile(p), "mapB = a\n" "layer1 = -\n" "layer1.rightPadSensitivity = 40\n" "layer1.mapA = rt\n" "layer1.mapY = y\n");    // Y stays its own
    SCLayoutSetValue(&with, SCSourceRightPad, SCSetSensitivity, SCSettingDefault(SCSourceRightPad, SCSetSensitivity));
    SCLayoutResetCommands(&with, SCInputB);
    SCLayoutStartBehavior(&with, SCSourceLeftPad, SCBehaviorButtonPad);
    SCLayerTake(layer, &p->sets[0]->layout, &with);
    CHECK_TEXT(writtenProfile(p), "mapB = a\n" "layer1 = -\n" "layer1.leftPad = buttonPad\n" "layer1.mapA = rt\n" "layer1.mapB = b\n" "layer1.mapY = y\n");
    for (int i = 0; i < 300; i++) {
        SCLayout below = randomLayout(randomTo(20)), wanted = randomTo(3) ? randomLayout(randomTo(20)) : below;
        SCProfile *q = randomProfile(1, 1, 10);
        if (q->sets[0]->layerCount == 0) SCProfileAddLayer(q, 0, -1);
        SCLayerTake(q->sets[0]->layers[0], &below, &wanted);
        SCLayout got = below;
        SCLayerPutOn(q->sets[0]->layers[0], &got);
        if (!SCLayoutEqual(&got, &wanted)) CHECK_TEXT(written(&got), written(&wanted));
        CHECK(SCLayoutEqual(&got, &wanted));
        SCProfileFree(q);
    }
}

static void testProfileRoundTrip(void) {
    for (int i = 0; i < 60; i++) {
        SCProfile *p = randomProfile(1 + randomTo(4), 3, 1 + randomTo(12));
        static char text[sizeof(Buffer)];
        snprintf(text, sizeof(text), "%s", writtenProfile(p));
        SCProfile *back = profileOf(text);
        CHECK_TEXT(gProblems.text, "");
        CHECK(SCProfileEqual(back, p));
        CHECK_TEXT(writtenProfile(back), text);
        // The same lines backwards.
        int count = linesOf(text);
        for (int a = 0, b = count - 1; a < b; a++, b--) {
            const char *key = gKeys[a], *value = gValues[a];
            gKeys[a] = gKeys[b]; gValues[a] = gValues[b];
            gKeys[b] = key; gValues[b] = value;
        }
        SCProfile *turned = SCProfileCreate();
        gProblems.text[0] = 0;
        SCProfileApplyAll(turned, gKeys, gValues, count, collectProblem, &gProblems);
        CHECK_TEXT(gProblems.text, "");
        CHECK(SCProfileEqual(turned, p));
        for (int k = 0; k < count; k++) CHECK(SCProfileOwnsKey(gKeys[k]));
        SCProfileFree(turned);
        SCProfileFree(p);
    }
}

// Whether the menu can be opened whatever has been put on to stay.
static void testAlwaysPresses(void) {
    static const struct { const char *text; bool always; } kCases[] = {
        { "", true },
        { "mapQAM = a\n", false },
        { "mapQAM = a\n" "mapSteam = overlay\n", true },
        // A layer that stays, one that is let go of, and those that do not end by themselves.
        { "mapL4 = addLayer1\n" "layer1.mapQAM = a\n", false },
        { "mapL4 = holdLayer1\n" "layer1.mapQAM = a\n", true },
        { "mapL4 = press(toggle): holdLayer1\n" "layer1.mapQAM = a\n", false },
        { "mapL4 = press(invert): holdLayer1\n" "layer1.mapQAM = a\n", false },
        { "mapAlways = holdLayer1\n" "layer1.mapQAM = a\n", false },
        { "layer1.mapQAM = a\n", true },
        { "mapL4 = addLayer1\n" "layer1.mapQAM = a\n" "layer1.mapSteam = overlay\n", true },
        // Put on in another layer; each of two leaves a way, but not the one on top of the other.
        { "mapL4 = addLayer1\n" "layer1.mapL5 = addLayer2\n" "layer2.mapQAM = a\n", false },
        { "mapL4 = addLayer1\n" "mapR4 = addLayer2\n" "layer1.mapQAM = a\n" "layer1.mapSteam = overlay\n" "layer2.mapSteam = b\n", false },
        // A control that is there only with one behavior.
        { "mapQAM = a\n" "leftPad = dpad\n" "mapLPadUp = overlay\n" "mapL4 = addLayer1\n" "layer1.mapLPadDown = b\n", true },
        { "mapQAM = a\n" "leftPad = dpad\n" "mapLPadUp = overlay\n" "mapL4 = addLayer1\n" "layer1.leftPad = none\n", false },
    };
    for (size_t i = 0; i < sizeof(kCases) / sizeof(kCases[0]); i++) {
        SCProfile *p = profileOf(kCases[i].text);
        CHECK_TEXT(gProblems.text, "");
        CHECK(SCActionSetAlwaysPresses(p->sets[0], SCTargetOverlay) == kCases[i].always);
        if (SCActionSetAlwaysPresses(p->sets[0], SCTargetOverlay) != kCases[i].always) printf("... with\n%s", kCases[i].text);
    }
}

static void testSetsComeAndGo(void) {
    SCProfile *p = profileOf("mapA = set2\n" "mapB = set3+b | long: set2\n" "mapX = set1 | long: addLayer1\n" "mapY = holdLayer2+holdLayer3\n" "mapL4 = removeLayer3\n"
                             "mapLB = press(cycle): set2+set3+set2+set1\n"
                             "layer1.mapA = set2\n" "layer1.mapB = set3 | double: holdLayer3\n" "layer2.mapA = x\n" "layer3.mapA = holdLayer1\n"
                             "set2 = Two\n" "set2.mapA = set1\n" "set3 = Three\n" "set3.mapA = set3\n" "set3.layer1.mapA = set2\n");
    CHECK_TEXT(gProblems.text, "");
    CHECK_TEXT(problemsOf(p), "");
    CHECK(SCActionSetPresses(p->sets[0], SCTargetX) && !SCActionSetPresses(p->sets[2], SCTargetSet));
    CHECK(SCActionSetPresses(p->sets[2], SCTargetSet + 1));     // in its layer
    SCProfileRemoveSet(p, 1);
    CHECK_TEXT(problemsOf(p), "");
    CHECK_TEXT(writtenProfile(p),
        // A did nothing else: it is as if it had never been changed.
        "mapB = set2+b\n" "mapX = set1 | long: addLayer1\n" "mapY = holdLayer2+holdLayer3\n" "mapLB = press(cycle): set2+set1\n" "mapL4 = removeLayer3\n"
        "layer1 = -\n" "layer1.mapB = set2 | double: holdLayer3\n" "layer2 = -\n" "layer2.mapA = x\n" "layer3 = -\n" "layer3.mapA = holdLayer1\n"
        "set2 = Three\n" "set2.mapA = set2\n" "set2.layer1 = -\n");
    SCProfileRemoveLayer(p, 0, 1);
    CHECK_TEXT(problemsOf(p), "");
    CHECK_TEXT(writtenProfile(p),
        "mapB = set2+b\n" "mapX = set1 | long: addLayer1\n" "mapY = holdLayer2\n" "mapLB = press(cycle): set2+set1\n" "mapL4 = removeLayer2\n"
        "layer1 = -\n" "layer1.mapB = set2 | double: holdLayer2\n" "layer2 = -\n" "layer2.mapA = holdLayer1\n"
        "set2 = Three\n" "set2.mapA = set2\n" "set2.layer1 = -\n");
    SCProfileRemoveLayer(p, 0, 0);
    CHECK_TEXT(problemsOf(p), "");
    CHECK_TEXT(writtenProfile(p),
        "mapB = set2+b\n" "mapX = set1\n" "mapY = holdLayer1\n" "mapLB = press(cycle): set2+set1\n" "mapL4 = removeLayer1\n"
        "layer1 = -\n" "set2 = Three\n" "set2.mapA = set2\n" "set2.layer1 = -\n");
    SCProfileRemoveSet(p, 0);
    CHECK_TEXT(writtenProfile(p), "set1 = Three\n" "mapA = set1\n" "layer1 = -\n");
    SCProfileRemoveSet(p, 0);           // the last one stays
    SCProfileRemoveLayer(p, 0, 4);      // not there
    CHECK(p->setCount == 1 && p->sets[0]->layerCount == 1);

    // Copies, and as many as there can be.
    CHECK(SCProfileAddSet(p, 0) == 1 && p->sets[1]->layerCount == 1);
    CHECK_TEXT(p->sets[1]->name, "Three");
    CHECK(SCProfileAddLayer(p, 1, 0) == 1 && SCProfileAddLayer(p, 1, -1) == 2);
    while (p->setCount < SC_MAX_SETS) CHECK(SCProfileAddSet(p, -1) == p->setCount - 1);
    CHECK(SCProfileAddSet(p, 0) == -1 && p->setCount == SC_MAX_SETS);
    while (p->sets[0]->layerCount < SC_MAX_LAYERS) CHECK(SCProfileAddLayer(p, 0, -1) == p->sets[0]->layerCount - 1);
    CHECK(SCProfileAddLayer(p, 0, 0) == -1);
    SCProfileSetDefaults(p);
    CHECK_TEXT(writtenProfile(p), "");

    // Commands that lead nowhere.
    p = profileOf("mapA = set2\n" "mapB = holdLayer1\n" "set1.layer2.mapA = removeLayer8\n");
    CHECK_TEXT(problemsOf(p), "mapA = set2: there is no set2\n" "layer2.mapA = removeLayer8: there is no layer8 in set1\n");
    p = profileOf("set2.mapB = holdLayer1+set3\n");
    CHECK_TEXT(problemsOf(p), "set2.mapB = holdLayer1+set3: there is no layer1 in set2\n" "set2.mapB = holdLayer1+set3: there is no set3\n");
}

// Left and right change places.
static void testSwapSides(void) {
    // Every control has one counterpart, of the same kind.
    for (int i = 0; i < SCInputCount; i++) {
        SCInput input = (SCInput)i, other = SCInputOpposite(input);
        CHECK(SCInputOpposite(other) == input);
        CHECK(SCInputSource(other) == SCSourceOpposite(SCInputSource(input)));
        CHECK(other == input || SCInputIsLeft(other) != SCInputIsLeft(input));
        for (int b = 0; b < SCBehaviorCount; b++) CHECK(SCInputExists(input, (SCBehavior)b) == SCInputExists(other, (SCBehavior)b));
        // L4 and R4, LPadClick and RPadClick, mapLB and mapRB.
        char name[64], theirs[64];
        snprintf(name, sizeof(name), "%s", SCInputKey(input));
        snprintf(theirs, sizeof(theirs), "%s", SCInputKey(other));
        if (other != input) {
            CHECK((name[3] == 'L' && theirs[3] == 'R') || (name[3] == 'R' && theirs[3] == 'L'));
            theirs[3] = name[3];
        }
        CHECK_TEXT(theirs, name);
    }
    CHECK(SCInputOpposite(SCInputA) == SCInputA && SCInputOpposite(SCInputAlways) == SCInputAlways && SCInputOpposite(SCInputDpadLeft) == SCInputDpadLeft);

    // The defaults belong to a side, and go along.
    SCLayout l = layoutOf("");
    SCLayoutSwapSides(&l, SCSourceLeftStick);
    CHECK_TEXT(written(&l), "leftStickOutput = right\n" "rightStickOutput = left\n" "mapLStickClick = r3\n" "mapRStickClick = l3\n");
    SCLayoutSwapSides(&l, SCSourceRightStick);
    CHECK_TEXT(written(&l), "");
    SCLayoutSwapSides(&l, SCSourceRightPad);
    CHECK_TEXT(written(&l), "leftPad = asJoystick\n" "leftPadOutput = right\n" "rightPad = dpad\n" "rightPadOutput = left\n" "gyroButtons = LPadTouch\n"
                            "mapLPadClick = r3\n");
    l = layoutOf("");
    SCLayoutSwapSides(&l, SCSourceLeftTrigger);
    CHECK_TEXT(written(&l), "leftTriggerOutput = right\n" "rightTriggerOutput = left\n");
    l = layoutOf("mapL4 = a | chord(with=RB): b\n" "mapA = a | chord(with=R5): y\n" "mapRGrip = x\n" "gyroButtons = R4+LB+A\n");
    SCLayoutSwapSides(&l, SCSourceButtons);
    CHECK_TEXT(written(&l), "gyroButtons = A+RB+L4\n" "mapA = a | chord(with=L5): y\n" "mapLB = rb\n" "mapRB = lb\n"
                            "mapL4 = paddleR4\n" "mapR4 = a | chord(with=LB): b\n" "mapL5 = paddleR5\n" "mapR5 = paddleL5\n" "mapLGrip = x\n");
    // What has no other side stays as it is.
    SCLayout same = l;
    SCLayoutSwapSides(&same, SCSourceDpad);
    SCLayoutSwapSides(&same, SCSourceGyro);
    CHECK(SCLayoutEqual(&same, &l));

    // Twice is not at all.
    static const SCSource sides[] = { SCSourceButtons, SCSourceLeftTrigger, SCSourceRightStick, SCSourceLeftPad };
    for (int round = 0; round < 400; round++) {
        l = randomLayout(30);
        SCLayout there = l;
        SCSource source = sides[round % 4];
        SCLayoutSwapSides(&there, source);
        SCLayout read = layoutOf(written(&there));
        CHECK(SCLayoutEqual(&read, &there));        // nothing in it that the text does not say
        SCLayout back = there;
        SCLayoutSwapSides(&back, SCSourceOpposite(source));
        CHECK(SCLayoutEqual(&back, &l));
    }

    // With layers, the set with any of them on is the other way round.
    for (int round = 0; round < 200; round++) {
        SCProfile *p = randomProfile(2, 3, 12);
        SCSource source = sides[round % 4];
        int set = p->setCount - 1;
        SCLayout before[1 + SC_MAX_LAYERS], first = resolved(p, 0, -1);
        int layers = p->sets[set]->layerCount;
        for (int k = -1; k < layers; k++) before[k + 1] = resolved(p, set, k);
        SCProfileSwapSides(p, set, source);
        CHECK(p->sets[set]->layerCount == layers);
        for (int k = -1; k < layers; k++) {
            SCLayout now = resolved(p, set, k);
            SCLayoutSwapSides(&before[k + 1], source);
            CHECK(SCLayoutEqual(&now, &before[k + 1]));
        }
        if (set > 0) { SCLayout untouched = resolved(p, 0, -1); CHECK(SCLayoutEqual(&untouched, &first)); }
        SCProfileFree(p);
    }
    // A layer that says the same as its set still does afterwards.
    SCProfile *p = profileOf("mapL4 = a\n" "layer1.mapL4 = a\n" "layer1.leftPadSensitivity = 100\n" "layer1.leftPad = joystick\n");
    SCProfileSwapSides(p, 0, SCSourceButtons);
    SCProfileSwapSides(p, 0, SCSourceLeftPad);
    CHECK(p->sets[0]->layers[0]->ownCommands[SCInputR4] && !p->sets[0]->layers[0]->ownCommands[SCInputL4]);
    CHECK(p->sets[0]->layers[0]->ownValue[SCSourceRightPad][SCSetSensitivity] && !p->sets[0]->layers[0]->ownValue[SCSourceLeftPad][SCSetSensitivity]);
    CHECK(p->sets[0]->layers[0]->ownBehavior[SCSourceRightPad] && !p->sets[0]->layers[0]->ownBehavior[SCSourceLeftPad]);
    SCCommandList click;
    SCLayout with = resolved(p, 0, 0);
    SCLayoutGetCommands(&with, SCInputRPadClick, &click);
    CHECK(click.count == 1 && click.commands[0].targets[0] == SCTargetL3);
}

#pragma mark - A controller in the hand

typedef struct {
    SCEngine *engine;
    SCRawState state;
    SCEngineMotion motion;
    double now;
    SCEngineOutput out;
    uint32_t seen;              // buttons shown since the last look
    int pulses[2];              // how many haptic pulses since then
    uint16_t longest[2];
} Rig;

static const double kReport = 1.0 / 150.0;

static void step(Rig *r);
static void look(Rig *r);
static void change(Rig *r, const char *text);

static Rig rigWith(const SCLayout *layout) {
    Rig r;
    memset(&r, 0, sizeof(r));
    r.engine = SCEngineCreate(layout, (SCEngineOptions){ .stickDeadZone = 0.08, .tickDistance = 0.1 });
    r.now = 100;
    r.state.kind = SCReportStateA;
    // At rest, long enough for the engine to learn how fast the reports come.
    for (int i = 0; i < 60; i++) step(&r);
    look(&r);
    return r;
}

static Rig rigOf(const char *text) {
    SCLayout layout = layoutOf(text);
    CHECK_TEXT(gProblems.text, "");
    return rigWith(&layout);
}

static Rig rigOfProfile(const char *text) {
    SCProfile *profile = profileOf(text);
    CHECK_TEXT(gProblems.text, "");
    CHECK_TEXT(problemsOf(profile), "");
    SCLayout plain;
    SCLayoutSetDefaults(&plain);
    Rig r = rigWith(&plain);
    SCEngineFree(r.engine);
    r.engine = SCEngineCreateWithProfile(profile, (SCEngineOptions){ .stickDeadZone = 0.08, .tickDistance = 0.1 });
    for (int i = 0; i < 60; i++) step(&r);
    look(&r);
    return r;
}

// How often it begins to show the button within the time.
static int pressesOf(Rig *r, uint32_t button, double seconds) {
    int presses = 0;
    look(r);
    for (double end = r->now + seconds - kReport / 2; r->now < end; ) {
        uint32_t was = r->out.buttons;
        step(r);
        presses += (r->out.buttons & ~was & button) != 0;
    }
    return presses;
}

static void step(Rig *r) {
    r->now += kReport;
    r->state.seq++;
    SCEngineSetMotion(r->engine, &r->motion);
    SCEngineUpdate(r->engine, &r->state, r->now, &r->out);
    r->seen |= r->out.buttons;
    for (int i = 0; i < 2; i++) {
        if (!r->out.pulse[i]) continue;
        r->pulses[i]++;
        if (r->out.pulse[i] > r->longest[i]) r->longest[i] = r->out.pulse[i];
    }
}

static void look(Rig *r) {
    r->seen = 0;
    r->pulses[0] = r->pulses[1] = 0;
    r->longest[0] = r->longest[1] = 0;
}

static void stepFor(Rig *r, double seconds) {
    look(r);
    for (double end = r->now + seconds - kReport / 2; r->now < end; ) step(r);
}

static void hold(Rig *r, uint32_t buttons, double seconds) {
    r->state.buttons |= buttons;
    stepFor(r, seconds);
}

static void letGo(Rig *r, uint32_t buttons, double seconds) {
    r->state.buttons &= ~buttons;
    stepFor(r, seconds);
}

static void done(Rig *r) { SCEngineFree(r->engine); }

static int16_t raw(double v) { return (int16_t)lround(fmax(-1, fmin(1, v)) * 32767); }

static void thumb(Rig *r, bool right, double x, double y) {
    r->state.buttons |= right ? SC_BTN_RPAD_TOUCH : SC_BTN_LPAD_TOUCH;
    if (right) { r->state.rpadX = raw(x); r->state.rpadY = raw(y); }
    else { r->state.lpadX = raw(x); r->state.lpadY = raw(y); }
}

static void lift(Rig *r, bool right) {
    r->state.buttons &= ~(right ? SC_BTN_RPAD_TOUCH | SC_BTN_RPAD_CLICK : SC_BTN_LPAD_TOUCH | SC_BTN_LPAD_CLICK);
    if (right) r->state.rpadX = r->state.rpadY = 0;
    else r->state.lpadX = r->state.lpadY = 0;
}

#define NOTHING(r) ((r).out.buttons == 0)

#pragma mark - Commands

static void testPlainButtons(void) {
    Rig r = rigOf("");
    static const uint32_t same[] = {
        SC_BTN_A, SC_BTN_B, SC_BTN_X, SC_BTN_Y, SC_BTN_LB, SC_BTN_RB, SC_BTN_L3, SC_BTN_R3, SC_BTN_L4, SC_BTN_L5, SC_BTN_R4, SC_BTN_R5,
        SC_BTN_VIEW, SC_BTN_MENU, SC_BTN_STEAM, SC_BTN_DPAD_UP, SC_BTN_DPAD_DOWN, SC_BTN_DPAD_LEFT, SC_BTN_DPAD_RIGHT,
        SC_BTN_LT_FULL, SC_BTN_RT_FULL,
    };
    for (size_t i = 0; i < sizeof(same) / sizeof(same[0]); i++) {
        hold(&r, same[i], kReport);
        CHECK(r.out.buttons == same[i]);                // at once
        letGo(&r, same[i], kReport);
        CHECK(NOTHING(r));
    }
    // Touches and grips press nothing by themselves, and nothing of it is felt.
    hold(&r, SC_BTN_LGRIP_TOUCH | SC_BTN_RGRIP_TOUCH | SC_BTN_LSTICK_TOUCH | SC_BTN_RSTICK_TOUCH, 0.1);
    CHECK(r.seen == 0 && r.pulses[0] == 0 && r.pulses[1] == 0);
    letGo(&r, ~0u, 0.1);
    // The Quick Access button asks for the floating menu, once per press.
    CHECK(r.out.overlayPresses == 0);
    hold(&r, SC_BTN_QAM, 0.5);
    CHECK(r.out.overlayPresses == 1 && r.seen == 0);
    letGo(&r, SC_BTN_QAM, 0.1);
    hold(&r, SC_BTN_QAM, 0.1);
    CHECK(r.out.overlayPresses == 2);
    done(&r);

    r = rigOf("mapL4 = a+up+rt\n" "mapA = none\n" "mapR4 = leftStickLeft+leftStickUp\n" "mapLGrip = b\n" "mapSteam = qam\n" "mapR5 = rightStickDown\n");
    hold(&r, SC_BTN_L4 | SC_BTN_A | SC_BTN_LGRIP_TOUCH | SC_BTN_STEAM, 0.05);
    CHECK(r.out.buttons == (SC_BTN_A | SC_BTN_DPAD_UP | SC_BTN_RT_FULL | SC_BTN_B | SC_BTN_QAM));
    letGo(&r, ~0u, 0.05);
    hold(&r, SC_BTN_R4 | SC_BTN_R5, 0.05);
    CHECK(NOTHING(r));
    CHECK_NEAR(r.out.lx, -M_SQRT1_2, 1e-6); CHECK_NEAR(r.out.ly, M_SQRT1_2, 1e-6);
    CHECK_NEAR(r.out.rx, 0, 1e-6); CHECK_NEAR(r.out.ry, -1, 1e-6);
    // The real stick and the pressed one: whichever is further out.
    r.state.lx = raw(0.9);
    step(&r);
    CHECK(r.out.lx > 0.8);
    done(&r);
}

static void testLongAndDouble(void) {
    // Regular + long.
    Rig r = rigOf("mapB = b | long: x\n");
    hold(&r, SC_BTN_B, 0.3);
    CHECK(r.seen == 0);                                 // could still become long
    letGo(&r, SC_BTN_B, kReport);
    CHECK(r.out.buttons == SC_BTN_B);                   // short: a tap, now that it is known
    stepFor(&r, 0.2);
    CHECK(NOTHING(r));
    hold(&r, SC_BTN_B, 0.38);
    CHECK(r.seen == 0);
    hold(&r, SC_BTN_B, 0.4);
    CHECK(r.out.buttons == SC_BTN_X && r.seen == SC_BTN_X);
    letGo(&r, SC_BTN_B, 0.2);
    CHECK(NOTHING(r) && r.seen == 0);
    done(&r);

    // A regular press that does not wait acts as if the long one did not exist.
    r = rigOf("mapB = press(interruptable=off): b | long: x\n");
    hold(&r, SC_BTN_B, 0.1);
    CHECK(r.out.buttons == SC_BTN_B);
    hold(&r, SC_BTN_B, 0.4);
    CHECK(r.out.buttons == (SC_BTN_B | SC_BTN_X));
    done(&r);

    // Regular + double.
    r = rigOf("mapB = b | double: x\n");
    hold(&r, SC_BTN_B, 0.05);
    letGo(&r, SC_BTN_B, 0.2);
    CHECK(r.seen == 0);
    stepFor(&r, 0.1);                                   // 0.35 s after the press: no second one came
    CHECK(r.seen == SC_BTN_B);
    stepFor(&r, 0.1);
    CHECK(NOTHING(r));
    hold(&r, SC_BTN_B, 0.05); letGo(&r, SC_BTN_B, 0.05); hold(&r, SC_BTN_B, 0.5);
    CHECK(r.seen == SC_BTN_X && r.out.buttons == SC_BTN_X);         // the second press, for as long as it lasts
    letGo(&r, SC_BTN_B, 0.02);
    CHECK(NOTHING(r));
    // The third press of a row begins anew.
    hold(&r, SC_BTN_B, 0.05); letGo(&r, SC_BTN_B, 0.4);
    CHECK(r.seen == SC_BTN_B);
    stepFor(&r, 0.5);
    // Held: once the time for a second press is over it is a regular one, until let go.
    hold(&r, SC_BTN_B, 0.25);
    CHECK(r.seen == 0);
    hold(&r, SC_BTN_B, 1.0);
    CHECK(r.out.buttons == SC_BTN_B);
    letGo(&r, SC_BTN_B, 0.02);
    CHECK(NOTHING(r));
    done(&r);

    // All three. A short press waits for the second one, a held one for the long time.
    r = rigOf("mapB = b | long(time=600): x | double: y\n");
    hold(&r, SC_BTN_B, 0.05); letGo(&r, SC_BTN_B, 0.2);
    CHECK(r.seen == 0);
    stepFor(&r, 0.2);
    CHECK(r.seen == SC_BTN_B);
    stepFor(&r, 0.3);
    hold(&r, SC_BTN_B, 0.4);
    CHECK(r.seen == 0);
    letGo(&r, SC_BTN_B, 0.03);
    CHECK(r.seen == SC_BTN_B);
    stepFor(&r, 0.3);
    hold(&r, SC_BTN_B, 0.7);
    CHECK(r.seen == SC_BTN_X);
    letGo(&r, SC_BTN_B, 0.1);
    hold(&r, SC_BTN_B, 0.05); letGo(&r, SC_BTN_B, 0.05); hold(&r, SC_BTN_B, 1.0);
    CHECK(r.seen == SC_BTN_Y);                          // the second press does not become a long one
    done(&r);

    // Two long ones: the second comes on top of the first.
    r = rigOf("mapB = long(time=200): x | long(time=500): y\n");
    hold(&r, SC_BTN_B, 0.3);
    CHECK(r.out.buttons == SC_BTN_X);
    hold(&r, SC_BTN_B, 0.3);
    CHECK(r.out.buttons == (SC_BTN_X | SC_BTN_Y));
    done(&r);

    // Start and release.
    r = rigOf("mapB = start: a | release: x\n");
    hold(&r, SC_BTN_B, 0.03);
    CHECK(r.out.buttons == SC_BTN_A);
    hold(&r, SC_BTN_B, 0.3);
    CHECK(NOTHING(r));                                  // a tap, not a hold
    letGo(&r, SC_BTN_B, 0.03);
    CHECK(r.out.buttons == SC_BTN_X);
    stepFor(&r, 0.1);
    CHECK(NOTHING(r));
    done(&r);
    // A release press does not follow a long one, unless it is told not to care.
    r = rigOf("mapB = long: a | release: x\n" "mapY = long: a | release(interruptable=off): x\n");
    hold(&r, SC_BTN_B, 0.6); letGo(&r, SC_BTN_B, 0.3);
    CHECK(!(r.seen & SC_BTN_X));
    hold(&r, SC_BTN_B, 0.1); letGo(&r, SC_BTN_B, 0.3);
    CHECK(r.seen == SC_BTN_X);
    hold(&r, SC_BTN_Y, 0.6); letGo(&r, SC_BTN_Y, 0.3);
    CHECK(r.seen == SC_BTN_X);
    done(&r);
    r = rigOf("mapB = double: a | release: x\n");
    hold(&r, SC_BTN_B, 0.05); letGo(&r, SC_BTN_B, 0.05); hold(&r, SC_BTN_B, 0.05); letGo(&r, SC_BTN_B, 0.5);
    CHECK(!(r.seen & SC_BTN_X));
    hold(&r, SC_BTN_B, 0.05); letGo(&r, SC_BTN_B, 0.5);
    CHECK(r.seen == SC_BTN_X);
    done(&r);

    // Reports that stop for a moment do not turn a short press into a long one.
    r = rigOf("mapB = b | long: x\n");
    hold(&r, SC_BTN_B, 0.1);
    r.now += 0.5;
    letGo(&r, SC_BTN_B, kReport);
    CHECK(r.out.buttons == SC_BTN_B);
    done(&r);
}

static void testCommandSettings(void) {
    // Toggle.
    Rig r = rigOf("mapB = press(toggle): b\n");
    hold(&r, SC_BTN_B, 0.05); letGo(&r, SC_BTN_B, 0.5);
    CHECK(r.out.buttons == SC_BTN_B);
    hold(&r, SC_BTN_B, 0.05);
    CHECK(NOTHING(r));
    letGo(&r, SC_BTN_B, 0.5);
    CHECK(NOTHING(r));
    done(&r);

    // Cycle.
    r = rigOf("mapB = press(cycle): a+x+a\n");
    uint32_t want[] = { SC_BTN_A, SC_BTN_X, SC_BTN_A, SC_BTN_A, SC_BTN_X };
    for (int i = 0; i < 5; i++) {
        hold(&r, SC_BTN_B, 0.05);
        CHECK(r.out.buttons == want[i]);
        letGo(&r, SC_BTN_B, 0.05);
        CHECK(NOTHING(r));
    }
    done(&r);

    // Repeat: half on, half off, and nobody may lengthen it.
    r = rigOf("mapB = press(repeat interval=100): b\n" "mapX = press(repeat interval=200 cycle): a+y\n");
    int changes = 0;
    bool was = false, always = true;
    r.state.buttons = SC_BTN_B;
    for (int i = 0; i < 150; i++) {
        step(&r);
        bool on = (r.out.buttons & SC_BTN_B) != 0;
        changes += on != was;
        was = on;
        always = always && r.out.repeated == SC_BTN_B;
    }
    CHECK(changes >= 19 && changes <= 21);              // ten times a second
    CHECK(always);
    letGo(&r, SC_BTN_B, 0.05);
    CHECK(r.out.repeated == 0 && NOTHING(r));
    hold(&r, SC_BTN_X, 0.05);
    CHECK(r.out.buttons == SC_BTN_A);
    hold(&r, SC_BTN_X, 0.2);
    CHECK(r.out.buttons == SC_BTN_Y);
    hold(&r, SC_BTN_X, 0.2);
    CHECK(r.out.buttons == SC_BTN_A);
    done(&r);

    // Delays: the start shifts the press, the end lengthens it.
    r = rigOf("mapB = press(delay=200 end=100): b\n");
    hold(&r, SC_BTN_B, 0.05);
    letGo(&r, SC_BTN_B, 0.13);
    CHECK(r.seen == 0);
    stepFor(&r, 0.1);
    CHECK(r.out.buttons == SC_BTN_B);                   // from 0.2 to 0.05 + 0.2 + 0.1
    stepFor(&r, 0.04);
    CHECK(r.out.buttons == SC_BTN_B);
    stepFor(&r, 0.05);
    CHECK(NOTHING(r));
    // More presses than fit into the delay are left out, and it always ends released.
    for (int i = 0; i < 60; i++) { hold(&r, SC_BTN_B, 0.01); letGo(&r, SC_BTN_B, 0.01); }
    stepFor(&r, 1.0);
    CHECK(NOTHING(r));
    done(&r);

    // Inverted: pressed while the input is not, from the beginning.
    r = rigOf("mapLGrip = press(invert): b\n");
    stepFor(&r, 0.05);
    CHECK(r.out.buttons == SC_BTN_B);
    hold(&r, SC_BTN_LGRIP_TOUCH, 0.05);
    CHECK(NOTHING(r));
    letGo(&r, SC_BTN_LGRIP_TOUCH, 0.05);
    CHECK(r.out.buttons == SC_BTN_B);
    done(&r);

    // A combination: long press toggles, with haptics on the side the button is on.
    r = rigOf("mapL4 = paddle | long(toggle haptics=medium): lb\n");
    hold(&r, SC_BTN_L4, 0.6);
    CHECK(r.out.buttons == SC_BTN_LB && r.pulses[0] == 1 && r.longest[0] == 300 && r.pulses[1] == 0);
    letGo(&r, SC_BTN_L4, 0.3);
    CHECK(r.out.buttons == SC_BTN_LB && r.pulses[0] == 0);
    hold(&r, SC_BTN_L4, 0.6);
    CHECK(NOTHING(r) && r.pulses[0] == 1);
    done(&r);
}

#pragma mark - D-pad, triggers

static void testDpad(void) {
    Rig r = rigOf("dpadLayout = noOverlap\n");
    hold(&r, SC_BTN_DPAD_UP, 0.02);
    CHECK(r.out.buttons == SC_BTN_DPAD_UP);
    hold(&r, SC_BTN_DPAD_RIGHT, 0.02);
    CHECK(r.out.buttons == SC_BTN_DPAD_RIGHT);          // the newest
    letGo(&r, SC_BTN_DPAD_RIGHT, 0.02);
    CHECK(r.out.buttons == SC_BTN_DPAD_UP);
    letGo(&r, SC_BTN_DPAD_UP, 0.02);
    CHECK(NOTHING(r));
    done(&r);

    r = rigOf("dpad = buttonPad\n");
    hold(&r, SC_BTN_DPAD_UP | SC_BTN_DPAD_RIGHT, 0.02);
    CHECK(r.out.buttons == (SC_BTN_Y | SC_BTN_B));
    done(&r);

    r = rigOf("dpad = joystick\n" "dpadOutput = right\n");
    hold(&r, SC_BTN_DPAD_LEFT, 0.02);
    CHECK(NOTHING(r) && r.out.rx == -1 && r.out.ry == 0 && r.out.lx == 0);
    done(&r);

    r = rigOf("dpad = none\n" "mapDpadUp = a\n");
    hold(&r, SC_BTN_DPAD_UP, 0.1);
    CHECK(r.seen == 0);
    done(&r);
}

static void testTriggerOutput(void) {
    Rig r = rigOf("");
    struct { int raw; double value; } points[] = { { 0, 0 }, { 1000, 0 }, { 16500, 0.5 }, { 32000, 1 }, { 32767, 1 }, { -5, 0 } };
    for (int i = 0; i < 6; i++) {
        r.state.trigL = (int16_t)points[i].raw;
        step(&r);
        CHECK_NEAR(r.out.lt, points[i].value, 1e-4);
        CHECK(r.out.rt == 0 && NOTHING(r));
    }
    r.state.trigL = 20000;
    hold(&r, SC_BTN_LT_FULL, 0.02);
    CHECK(r.out.lt == 1 && r.out.buttons == SC_BTN_LT_FULL);        // the switch at the end wins
    done(&r);

    r = rigOf("leftTriggerOutput = right\n" "rightTriggerOutput = off\n" "leftTriggerCurve = custom\n" "leftTriggerCurveExponent = 200\n");
    r.state.trigL = 16500;
    r.state.trigR = 32767;
    hold(&r, SC_BTN_RT_FULL, 0.02);
    CHECK_NEAR(r.out.rt, 0.25, 1e-3);
    CHECK(r.out.lt == 0 && NOTHING(r));
    done(&r);
}

static void pull(Rig *r, double value, double seconds) {
    r->state.trigR = raw(value);
    if (value >= 0.99) r->state.buttons |= SC_BTN_RT_FULL; else r->state.buttons &= ~SC_BTN_RT_FULL;
    stepFor(r, seconds);
}

static void testTriggerStyles(void) {
    Rig r = rigOf("rightTriggerOutput = off\n" "mapRTSoft = a\n" "mapRTFull = b\n" "rightTriggerStyle = simple\n");
    pull(&r, 0.28, 0.02); CHECK(NOTHING(r));
    pull(&r, 0.32, 0.02); CHECK(r.out.buttons == SC_BTN_A);
    pull(&r, 0.29, 0.02); CHECK(r.out.buttons == SC_BTN_A);         // a little slack
    pull(&r, 1.00, 0.02); CHECK(r.out.buttons == (SC_BTN_A | SC_BTN_B));
    pull(&r, 0.50, 0.02); CHECK(r.out.buttons == SC_BTN_A);
    pull(&r, 0.00, 0.02); CHECK(NOTHING(r));
    done(&r);

    // A hair trigger lets go as soon as it is let up, and fires again when pulled again.
    r = rigOf("rightTriggerOutput = off\n" "mapRTSoft = a\n" "mapRTFull = b\n");
    pull(&r, 0.20, 0.02); CHECK(NOTHING(r));
    pull(&r, 0.70, 0.02); CHECK(r.out.buttons == SC_BTN_A);
    pull(&r, 0.68, 0.02); CHECK(r.out.buttons == SC_BTN_A);
    pull(&r, 0.64, 0.02); CHECK(NOTHING(r));
    pull(&r, 0.50, 0.02); CHECK(NOTHING(r));
    pull(&r, 0.56, 0.02); CHECK(r.out.buttons == SC_BTN_A);
    pull(&r, 1.00, 0.02); CHECK(r.out.buttons == (SC_BTN_A | SC_BTN_B));
    pull(&r, 0.10, 0.02); CHECK(NOTHING(r));
    done(&r);

    // Hip fire: all the way at once is the full pull alone.
    r = rigOf("rightTriggerOutput = off\n" "mapRTSoft = a\n" "mapRTFull = b\n" "rightTriggerStyle = hipNormal\n");
    pull(&r, 0.50, 0.10); CHECK(r.seen == 0);
    pull(&r, 1.00, 0.50); CHECK(r.seen == SC_BTN_B);
    pull(&r, 0.50, 0.50); CHECK(!(r.seen & SC_BTN_A));
    pull(&r, 0.00, 0.10); CHECK(NOTHING(r));
    // Slower: the soft pull, then both.
    pull(&r, 0.50, 0.30); CHECK(r.out.buttons == SC_BTN_A);
    pull(&r, 1.00, 0.05); CHECK(r.out.buttons == (SC_BTN_A | SC_BTN_B));
    pull(&r, 0.00, 0.05); CHECK(NOTHING(r));
    // A short pull was a soft one.
    pull(&r, 0.50, 0.05); CHECK(r.seen == 0);
    pull(&r, 0.00, 0.03); CHECK(r.seen == SC_BTN_A);
    pull(&r, 0.00, 0.10); CHECK(NOTHING(r));
    done(&r);

    // Exclusive: one of the two, until it is released.
    r = rigOf("rightTriggerOutput = off\n" "mapRTSoft = a\n" "mapRTFull = b\n" "rightTriggerStyle = hipExclusive\n");
    pull(&r, 0.50, 0.30); CHECK(r.out.buttons == SC_BTN_A);
    pull(&r, 1.00, 0.10); CHECK(r.out.buttons == SC_BTN_A && r.seen == SC_BTN_A);
    pull(&r, 0.00, 0.10);
    pull(&r, 1.00, 0.10); CHECK(r.out.buttons == SC_BTN_B);
    done(&r);

    // The trigger's own repeat goes for whatever it presses.
    r = rigOf("rightTriggerOutput = off\n" "mapRTSoft = a\n" "rightTriggerRepeat = on\n" "rightTriggerRepeatInterval = 100\n");
    r.state.trigR = raw(0.6);
    int changes = 0;
    bool was = false;
    for (int i = 0; i < 150; i++) {
        step(&r);
        bool on = (r.out.buttons & SC_BTN_A) != 0;
        changes += on != was;
        was = on;
    }
    CHECK(changes >= 19 && changes <= 21 && r.out.repeated == SC_BTN_A);
    done(&r);

    // A threshold of zero does not mean pressed at rest.
    r = rigOf("mapRTSoft = a\n" "rightTriggerThreshold = 0\n");
    stepFor(&r, 0.1);
    CHECK(r.seen == 0);
    pull(&r, 0.05, 0.02);
    CHECK(r.out.buttons == SC_BTN_A);
    done(&r);
}

#pragma mark - Sticks

static void stickAt(Rig *r, double x, double y) {
    r->state.lx = raw(x);
    r->state.ly = raw(y);
    step(r);
}

static void testSticks(void) {
    // Without a word about it a stick is what it always was.
    Rig r = rigOf("");
    for (int i = 0; i < 500; i++) {
        double x = randomTo(2001) / 1000.0 - 1, y = randomTo(2001) / 1000.0 - 1;
        stickAt(&r, x, y);
        x = raw(x) / 32767.0; y = raw(y) / 32767.0;
        SCNormalizeStick(&x, &y, 0.08);
        CHECK_NEAR(r.out.lx, x, 1e-6); CHECK_NEAR(r.out.ly, y, 1e-6);
        CHECK(r.out.rx == 0 && r.out.ry == 0 && NOTHING(r) && r.out.pulse[0] == 0);
    }
    done(&r);

    r = rigOf("leftStickDeadZoneSource = none\n" "leftStickOutput = right\n" "leftStickInvertY = on\n" "leftStickScaleX = 50\n");
    stickAt(&r, 0.02, 0.6);
    CHECK_NEAR(r.out.rx, 0.01, 1e-4); CHECK_NEAR(r.out.ry, -0.6, 1e-4); CHECK(r.out.lx == 0 && r.out.ly == 0);
    done(&r);

    r = rigOf("leftStickDeadZoneSource = custom\n" "leftStickInnerDeadZone = 20\n" "leftStickOuterDeadZone = 80\n");
    stickAt(&r, 0.19, 0); CHECK(r.out.lx == 0);
    stickAt(&r, 0.5, 0); CHECK_NEAR(r.out.lx, 0.5, 1e-3);
    stickAt(&r, 0.3, 0.4); CHECK_NEAR(r.out.lx, 0.3, 1e-3); CHECK_NEAR(r.out.ly, 0.4, 1e-3);
    stickAt(&r, 0.8, 0); CHECK_NEAR(r.out.lx, 1, 1e-3);
    stickAt(&r, 0.8, 0.8); CHECK_NEAR(r.out.lx, M_SQRT1_2, 1e-3);
    done(&r);
    r = rigOf("leftStickDeadZoneSource = custom\n" "leftStickInnerDeadZone = 20\n" "leftStickOuterDeadZone = 100\n" "leftStickDeadZoneShape = cross\n");
    stickAt(&r, 0.9, 0.1); CHECK(r.out.ly == 0); CHECK_NEAR(r.out.lx, 0.875, 1e-3);
    done(&r);
    r = rigOf("leftStickDeadZoneSource = custom\n" "leftStickInnerDeadZone = 0\n" "leftStickOuterDeadZone = 100\n" "leftStickDeadZoneShape = square\n");
    stickAt(&r, M_SQRT1_2, M_SQRT1_2); CHECK_NEAR(r.out.lx, 1, 1e-3); CHECK_NEAR(r.out.ly, 1, 1e-3);
    stickAt(&r, 1, 0); CHECK_NEAR(r.out.lx, 1, 1e-3); CHECK(r.out.ly == 0);
    done(&r);

    // Curves: circular keeps the direction, per axis does not.
    r = rigOf("leftStickDeadZoneSource = none\n" "leftStickCurve = custom\n" "leftStickCurveExponent = 200\n");
    stickAt(&r, 0.3, 0.4); CHECK_NEAR(r.out.lx, 0.15, 1e-3); CHECK_NEAR(r.out.ly, 0.2, 1e-3);
    done(&r);
    r = rigOf("leftStickDeadZoneSource = none\n" "leftStickCurve = custom\n" "leftStickCurveExponent = 200\n" "leftStickCurveStyle = perAxis\n");
    stickAt(&r, -0.3, 0.4); CHECK_NEAR(r.out.lx, -0.09, 1e-3); CHECK_NEAR(r.out.ly, 0.16, 1e-3);
    done(&r);
    const char *names[] = { "quick", "linear", "gentle", "soft" };
    double before = 2;
    for (int i = 0; i < 4; i++) {
        char text[100];
        snprintf(text, sizeof(text), "leftStickDeadZoneSource = none\nleftStickCurve = %s\n", names[i]);
        r = rigOf(text);
        stickAt(&r, 0.5, 0);
        CHECK(r.out.lx < before && r.out.lx > 0);       // each one gentler than the one before
        before = r.out.lx;
        stickAt(&r, 1, 0);
        CHECK_NEAR(r.out.lx, 1, 1e-4);
        done(&r);
    }

    r = rigOf("leftStickDeadZoneSource = none\n" "leftStickRotation = 90\n");
    stickAt(&r, 0, 0.5); CHECK_NEAR(r.out.lx, 0.5, 1e-3); CHECK_NEAR(r.out.ly, 0, 1e-3);     // clockwise
    done(&r);
    r = rigOf("leftStickDeadZoneSource = none\n" "leftStickAxis = vertical\n");
    stickAt(&r, 0.5, 0.5); CHECK(r.out.lx == 0); CHECK_NEAR(r.out.ly, 0.5, 1e-3);
    done(&r);

    // The game's dead zone is jumped, or approached within the buffer.
    r = rigOf("leftStickDeadZoneSource = none\n" "leftStickAntiDeadZone = 8192\n");
    stickAt(&r, 0, 0); CHECK(r.out.lx == 0);
    stickAt(&r, 0.01, 0); CHECK_NEAR(r.out.lx, 0.2575, 1e-3);
    stickAt(&r, 1, 0); CHECK_NEAR(r.out.lx, 1, 1e-4);
    done(&r);
    r = rigOf("leftStickDeadZoneSource = none\n" "leftStickAntiDeadZone = 8192\n" "leftStickAntiDeadZoneBuffer = 3277\n");
    stickAt(&r, 0.01, 0); CHECK_NEAR(r.out.lx, 0.0325, 1e-3);
    stickAt(&r, 0.0999, 0); CHECK_NEAR(r.out.lx, 0.325, 2e-3);
    stickAt(&r, 0.1001, 0); CHECK_NEAR(r.out.lx, 0.325, 2e-3);
    done(&r);

    // Outer ring, and its opposite.
    r = rigOf("mapLStickRing = l3\n" "mapRStickRing = r3\n" "rightStickRingInvert = on\n");
    stickAt(&r, 0.7, 0); CHECK(NOTHING(r));
    stickAt(&r, 0.8, 0); CHECK(r.out.buttons == SC_BTN_L3);
    stickAt(&r, 0.75, 0); CHECK(r.out.buttons == SC_BTN_L3);
    stickAt(&r, 0.5, 0); CHECK(NOTHING(r));
    stickAt(&r, 0, 0);
    r.state.rx = raw(0.4); step(&r); CHECK(r.out.buttons == SC_BTN_R3);
    r.state.rx = raw(0.9); step(&r); CHECK(NOTHING(r));
    r.state.rx = 0; step(&r); CHECK(NOTHING(r));
    done(&r);

    // As a d-pad.
    r = rigOf("leftStick = dpad\n");
    stickAt(&r, 0.2, 0); CHECK(NOTHING(r));
    stickAt(&r, 0.9, 0.05); CHECK(r.out.buttons == SC_BTN_DPAD_RIGHT && r.out.lx == 0);
    stickAt(&r, -0.6, -0.6); CHECK(r.out.buttons == (SC_BTN_DPAD_LEFT | SC_BTN_DPAD_DOWN));
    done(&r);
    r = rigOf("leftStick = none\n");
    r.state.buttons = SC_BTN_L3;
    stickAt(&r, 0.9, 0.9); CHECK(NOTHING(r) && r.out.lx == 0);
    done(&r);
}

#pragma mark - Trackpads

static uint32_t directionsAt(Rig *r, double degrees, double distance) {
    thumb(r, false, distance * cos(degrees * M_PI / 180), distance * sin(degrees * M_PI / 180));
    step(r);
    return r->out.buttons;
}

static void testPadDpad(void) {
    Rig r = rigOf("");
    // Eight equal sectors, as before the layouts.
    CHECK(directionsAt(&r, 0, 0.24) == 0);
    CHECK(directionsAt(&r, 0, 0.5) == SC_BTN_DPAD_RIGHT);
    CHECK(directionsAt(&r, 20, 0.95) == SC_BTN_DPAD_RIGHT);
    CHECK(directionsAt(&r, 45, 0.42) == (SC_BTN_DPAD_RIGHT | SC_BTN_DPAD_UP));
    CHECK(directionsAt(&r, 90, 0.9) == SC_BTN_DPAD_UP);
    CHECK(directionsAt(&r, 225, 0.3) == (SC_BTN_DPAD_LEFT | SC_BTN_DPAD_DOWN));
    CHECK(directionsAt(&r, 180, 0.9) == SC_BTN_DPAD_LEFT);
    CHECK(directionsAt(&r, 270, 0.9) == SC_BTN_DPAD_DOWN);
    lift(&r, false);
    step(&r);
    CHECK(NOTHING(r));
    // On an edge it does not flicker.
    directionsAt(&r, 0, 0.5);
    look(&r);
    int changes = 0;
    uint32_t last = r.out.buttons;
    for (int i = 0; i < 100; i++) {
        uint32_t now = directionsAt(&r, 22.5 + (i % 2 ? 1 : -1), 0.5);
        changes += now != last;
        last = now;
    }
    CHECK(changes == 1);
    // Each direction that turns on or off is felt, on the pad's own side.
    lift(&r, false); step(&r); look(&r);
    directionsAt(&r, 0, 0.6); directionsAt(&r, 0, 0.7); directionsAt(&r, 45, 0.7); directionsAt(&r, 0, 0.7);
    lift(&r, false); step(&r);
    CHECK(r.pulses[0] == 4 && r.longest[0] == 150 && r.pulses[1] == 0);
    done(&r);

    r = rigOf("leftPadLayout = noOverlap\n");
    CHECK(directionsAt(&r, 40, 0.5) == SC_BTN_DPAD_RIGHT);
    CHECK(directionsAt(&r, 47, 0.5) == SC_BTN_DPAD_RIGHT);          // a little beyond
    CHECK(directionsAt(&r, 52, 0.5) == SC_BTN_DPAD_UP);
    CHECK(directionsAt(&r, 47, 0.5) == SC_BTN_DPAD_UP);
    done(&r);

    r = rigOf("leftPadLayout = crossGate\n");
    CHECK(directionsAt(&r, 30, 0.5) == SC_BTN_DPAD_RIGHT);
    CHECK(directionsAt(&r, 45, 0.5) == (SC_BTN_DPAD_RIGHT | SC_BTN_DPAD_UP));
    CHECK(directionsAt(&r, 62, 0.5) == SC_BTN_DPAD_UP);
    done(&r);

    r = rigOf("leftPadOverlap = 14000\n");                          // Steam's: 76.9 degrees to each side
    CHECK(directionsAt(&r, 11, 0.5) == SC_BTN_DPAD_RIGHT);
    CHECK(directionsAt(&r, 15, 0.5) == (SC_BTN_DPAD_RIGHT | SC_BTN_DPAD_UP));
    CHECK(directionsAt(&r, 75, 0.5) == (SC_BTN_DPAD_RIGHT | SC_BTN_DPAD_UP));
    done(&r);
    r = rigOf("leftPadOverlap = 16000\n");
    for (int angle = 0; angle < 360; angle++) {                     // never both sides at once
        uint32_t b = directionsAt(&r, angle, 0.5);
        CHECK((b & (SC_BTN_DPAD_LEFT | SC_BTN_DPAD_RIGHT)) != (SC_BTN_DPAD_LEFT | SC_BTN_DPAD_RIGHT));
        CHECK((b & (SC_BTN_DPAD_UP | SC_BTN_DPAD_DOWN)) != (SC_BTN_DPAD_UP | SC_BTN_DPAD_DOWN));
        CHECK(b != 0);
    }
    done(&r);

    r = rigOf("leftPadRequiresClick = on\n" "mapLPadClick = l3\n" "mapLPadTouch = lb\n");
    CHECK(directionsAt(&r, 0, 0.5) == SC_BTN_LB);
    r.state.buttons |= SC_BTN_LPAD_CLICK;
    CHECK(directionsAt(&r, 0, 0.5) == (SC_BTN_LB | SC_BTN_L3 | SC_BTN_DPAD_RIGHT));
    CHECK(r.out.pulse[0] == 450);                       // the click is felt more than the direction
    done(&r);

    // Analog emulation: the further out, the longer each pulse.
    r = rigOf("leftPadLayout = analog\n" "leftPadPulseInterval = 200\n" "leftPadPulseShare = 30\n");
    double shares[3], distances[3] = { 0.27, 0.6, 1.0 };
    for (int i = 0; i < 3; i++) {
        int on = 0;
        thumb(&r, false, distances[i], 0);
        for (int k = 0; k < 300; k++) { step(&r); on += (r.out.buttons & SC_BTN_DPAD_RIGHT) != 0; CHECK(r.out.repeated != 0); }
        shares[i] = on / 300.0;
    }
    CHECK_NEAR(shares[0], 0.32, 0.04); CHECK_NEAR(shares[1], 0.65, 0.05); CHECK_NEAR(shares[2], 1, 1e-9);
    done(&r);

    r = rigOf("leftPadHaptics = high\n");
    look(&r);
    directionsAt(&r, 0, 0.6);
    CHECK(r.longest[0] == 600);
    done(&r);
    r = rigOf("leftPadHaptics = off\n");
    look(&r);
    directionsAt(&r, 0, 0.6); directionsAt(&r, 45, 0.6);
    CHECK(r.pulses[0] == 0);
    done(&r);
}

static void testPadButtons(void) {
    Rig r = rigOf("rightPad = buttonPad\n");
    thumb(&r, true, 0, 0.7); step(&r);
    CHECK(NOTHING(r));                                  // touched only
    hold(&r, SC_BTN_RPAD_CLICK, 0.02);
    CHECK(r.out.buttons == SC_BTN_Y);
    letGo(&r, SC_BTN_RPAD_CLICK, 0.02);
    CHECK(NOTHING(r));
    thumb(&r, true, 0.7, 0); hold(&r, SC_BTN_RPAD_CLICK, 0.02);
    CHECK(r.out.buttons == SC_BTN_B);
    thumb(&r, true, 0.4, -0.4); step(&r);
    CHECK(r.out.buttons == (SC_BTN_B | SC_BTN_A));      // where two of them overlap
    done(&r);
    r = rigOf("rightPad = buttonPad\n" "rightPadButtonRequiresClick = off\n" "rightPadButtonRadius = 8000\n" "mapRPadLeft = lb\n");
    thumb(&r, true, 0.4, -0.4); step(&r);
    CHECK(NOTHING(r));                                  // in the gap between
    thumb(&r, true, -0.6, 0); step(&r);
    CHECK(r.out.buttons == SC_BTN_LB);
    done(&r);

    r = rigOf("leftPad = singleButton\n" "mapLPadClick = x\n" "mapLPadTouch = y\n");
    thumb(&r, false, 0.3, 0.3); step(&r);
    CHECK(r.out.buttons == SC_BTN_Y);
    hold(&r, SC_BTN_LPAD_CLICK, 0.02);
    CHECK(r.out.buttons == (SC_BTN_X | SC_BTN_Y) && r.out.lx == 0);
    done(&r);

    r = rigOf("leftPad = none\n" "mapLPadClick = x\n");
    thumb(&r, false, 0.3, 0.3); hold(&r, SC_BTN_LPAD_CLICK, 0.02);
    CHECK(r.seen == 0);
    done(&r);
}

static void testPadStick(void) {
    // By position.
    Rig r = rigOf("leftPad = joystick\n" "leftPadInnerDeadZone = 0\n" "leftPadOuterDeadZone = 100\n");
    thumb(&r, false, 0.5, -0.7); step(&r);
    CHECK_NEAR(r.out.lx, 0.5, 1e-3); CHECK_NEAR(r.out.ly, -0.7, 1e-3);
    // The stick itself still counts if it is further out.
    r.state.lx = raw(-0.9); step(&r);
    CHECK(r.out.lx < -0.8); CHECK_NEAR(r.out.ly, -0.7, 1e-3);
    r.state.lx = 0;
    lift(&r, false); step(&r);
    CHECK(r.out.lx == 0 && r.out.ly == 0);
    done(&r);

    // Floating: exactly SCPadSwipe, which the first version had.
    r = rigOf("rightPad = floating\n");
    SCPadSwipe swipe;
    SCPadSwipeReset(&swipe);
    double x = 0.2, y = 0.1;
    for (int i = 0; i < 400; i++) {
        bool touching = i % 57 < 50;
        x = fmax(-0.95, fmin(0.95, x + (randomTo(101) - 50) / 800.0));
        y = fmax(-0.95, fmin(0.95, y + (randomTo(101) - 50) / 800.0));
        if (touching) thumb(&r, true, x, y); else lift(&r, true);
        step(&r);
        float wantX, wantY;
        SCPadSwipeUpdate(&swipe, touching, raw(x) / 32767.0, raw(y) / 32767.0, 11468 / 32767.0, &wantX, &wantY);
        CHECK_NEAR(r.out.rx, wantX, 1e-5); CHECK_NEAR(r.out.ry, wantY, 1e-5);
    }
    done(&r);
    // Landed outside the area where the centre may float: the pad's own centre counts.
    r = rigOf("rightPad = floating\n" "rightPadFloatingArea = 10000\n");
    thumb(&r, true, 0.8, 0); step(&r); step(&r);
    CHECK_NEAR(r.out.rx, 1, 1e-6);
    lift(&r, true); stepFor(&r, 0.05);
    thumb(&r, true, 0.2, 0); step(&r); step(&r);
    CHECK(r.out.rx == 0);
    done(&r);

    // Ticks while sliding, as strong as asked for, and none from a thumb that trembles.
    r = rigOf("rightPad = floating\n" "rightPadSlideHaptics = medium\n");
    for (int i = 0; i <= 100; i++) { thumb(&r, true, -0.5 + i * 0.01, 0.2); if (i == 1) look(&r); step(&r); }
    CHECK(r.pulses[1] >= 9 && r.pulses[1] <= 10 && r.longest[1] == 300 && r.pulses[0] == 0);
    look(&r);
    for (int i = 0; i < 1500; i++) { thumb(&r, true, 0.5 + (randomTo(7) - 3) / 1000.0, 0.2 + (randomTo(7) - 3) / 1000.0); step(&r); }
    CHECK(r.pulses[1] <= 1);                            // (the slide before had almost earned one)
    done(&r);
    r = rigOf("rightPad = floating\n" "rightPadSlideHaptics = off\n");
    for (int i = 0; i <= 100; i++) { thumb(&r, true, -0.5 + i * 0.01, 0.2); step(&r); }
    CHECK(r.pulses[1] == 0);
    hold(&r, SC_BTN_RPAD_CLICK, 0.05);
    CHECK(r.pulses[1] == 1 && r.longest[1] == 450);     // the click stays
    letGo(&r, SC_BTN_RPAD_CLICK, 0.05);
    CHECK(r.pulses[1] == 1 && r.longest[1] == 250);
    done(&r);

    r = rigOf("rightPad = joystick\n" "mapRPadRing = a\n" "rightPadRingRadius = 20000\n");
    thumb(&r, true, 0.5, 0); step(&r); CHECK(NOTHING(r));
    thumb(&r, true, 0.7, 0); step(&r); CHECK(r.out.buttons == SC_BTN_A);
    lift(&r, true); step(&r); CHECK(NOTHING(r));
    done(&r);
}

// Slides from (x, y) at a steady speed (pad half-widths per second) for a while.
static void slide(Rig *r, double *x, double *y, double vx, double vy, double seconds) {
    for (double t = 0; t < seconds - kReport / 2; t += kReport) {
        *x += vx * kReport;
        *y += vy * kReport;
        thumb(r, true, *x, *y);
        step(r);
    }
}

static double speedOutput(const char *text, double vx, double vy, float *outY) {
    Rig r = rigOf(text);
    double x = vx > 0 ? -0.6 : 0.6, y = vy > 0 ? -0.6 : 0.6;
    if (vx == 0) x = 0;
    if (vy == 0) y = 0;
    thumb(&r, true, x, y);
    step(&r);
    slide(&r, &x, &y, vx, vy, 0.2);
    double result = r.out.rx;
    if (outY) *outY = r.out.ry;
    done(&r);
    return result;
}

static void testPadAsJoystick(void) {
    // The deflection follows the speed of the thumb, from the minimum upwards.
    double slow = speedOutput("", 0.5, 0, NULL), middle = speedOutput("", 2, 0, NULL), fast = speedOutput("", 5.5, 0, NULL);
    double least = 10000 / 32767.0;
    CHECK_NEAR(slow, least + (1 - least) * 0.1, 0.02);
    CHECK_NEAR(middle, least + (1 - least) * 0.4, 0.02);
    CHECK_NEAR(fast, 1, 0.02);
    CHECK_NEAR(speedOutput("", -2, 0, NULL), -middle, 0.02);
    CHECK_NEAR(speedOutput("rightPadMinOutputX = 0\n", 2, 0, NULL), 0.4, 0.02);
    CHECK_NEAR(speedOutput("rightPadMinOutputX = 0\n" "rightPadSensitivity = 200\n", 2, 0, NULL), 0.8, 0.03);
    CHECK_NEAR(speedOutput("rightPadMinOutputX = 0\n" "rightPadInvertX = on\n", 2, 0, NULL), -0.4, 0.02);
    float up;
    speedOutput("rightPadMinOutputY = 0\n" "rightPadVerticalScale = 50\n", 0, 2, &up);
    CHECK_NEAR(up, 0.2, 0.02);
    CHECK_NEAR(speedOutput("rightPadMinOutputX = 0\n" "rightPadMinOutputY = 0\n" "rightPadRotation = 90\n", 0, 2, NULL), 0.4, 0.02);
    // A slow movement never gets lost, but a trembling thumb is no movement.
    CHECK(speedOutput("", 0.3, 0, NULL) > 0.25);
    Rig r = rigOf("");
    thumb(&r, true, 0.3, 0.3); step(&r);
    for (int i = 0; i < 600; i++) {
        thumb(&r, true, 0.3 + (randomTo(5) - 2) / 1000.0, 0.3 + (randomTo(5) - 2) / 1000.0);
        step(&r);
        CHECK(fabsf(r.out.rx) < 0.05 && fabsf(r.out.ry) < 0.05);
    }
    CHECK(r.pulses[1] == 0);
    done(&r);

    // It stops with the thumb.
    r = rigOf("");
    double x = -0.8, y = 0;
    thumb(&r, true, x, y); step(&r);
    slide(&r, &x, &y, 4, 0, 0.2);
    CHECK(r.out.rx > 0.7);
    stepFor(&r, 0.15);
    CHECK(fabsf(r.out.rx) < 0.1);
    stepFor(&r, 0.3);
    CHECK(r.out.rx == 0);
    // Lifted while moving, the ball runs on, slows down and stops by itself.
    slide(&r, &x, &y, 4, 0, 0.1);
    lift(&r, true);
    stepFor(&r, 0.1);
    CHECK(r.out.rx > 0.6 && r.pulses[1] >= 2);          // and can be felt
    double before = r.out.rx;
    stepFor(&r, 0.4);
    CHECK(r.out.rx > 0.3 && r.out.rx < before);
    stepFor(&r, 2.0);
    CHECK(r.out.rx == 0 && r.out.ry == 0);
    // A thumb put down stops it at once.
    x = -0.8;
    thumb(&r, true, x, y); step(&r);
    slide(&r, &x, &y, 4, 0, 0.1);
    lift(&r, true);
    stepFor(&r, 0.05);
    CHECK(r.out.rx > 0.5);
    thumb(&r, true, -0.3, 0.5); step(&r);
    CHECK(r.out.rx == 0);
    done(&r);

    // Friction.
    const char *names[] = { "none", "low", "medium", "high", "off" };
    double after[5];
    for (int i = 0; i < 5; i++) {
        char text[100];
        snprintf(text, sizeof(text), "rightPadMinOutputX = 0\nrightPadFriction = %s\n", names[i]);
        r = rigOf(text);
        x = -0.8; y = 0;
        thumb(&r, true, x, y); step(&r);
        slide(&r, &x, &y, 4, 0, 0.2);
        lift(&r, true);
        stepFor(&r, 0.3);
        after[i] = r.out.rx;
        done(&r);
    }
    CHECK(after[0] > after[1] && after[1] > after[2] && after[2] > after[3] && after[3] > after[4] && after[4] == 0);
    CHECK_NEAR(after[0], 0.8, 0.03);
    // Vertical friction of its own.
    r = rigOf("rightPadMinOutputX = 0\n" "rightPadMinOutputY = 0\n" "rightPadVerticalFriction = 200\n");
    x = -0.6; y = -0.6;
    thumb(&r, true, x, y); step(&r);
    slide(&r, &x, &y, 3, 3, 0.2);
    CHECK_NEAR(r.out.rx, r.out.ry, 0.01);
    lift(&r, true); stepFor(&r, 0.3);
    CHECK(r.out.ry < 0.6 * r.out.rx && r.out.ry > 0);
    done(&r);
    // A slow drag that is let go does not run on.
    r = rigOf("");
    x = 0; y = 0.2;
    thumb(&r, true, x, y); step(&r);
    slide(&r, &x, &y, 0.3, 0, 0.2);
    lift(&r, true); step(&r);
    CHECK(r.out.rx == 0);
    done(&r);

    // A report without the touch in the middle of a movement goes unnoticed.
    r = rigOf("rightPadMinOutputX = 0\n");
    x = -0.8; y = 0.1;
    thumb(&r, true, x, y); step(&r);
    slide(&r, &x, &y, 3, 0, 0.2);
    lift(&r, true); step(&r);
    CHECK(r.out.rx > 0.5);
    x += 3 * kReport;
    slide(&r, &x, &y, 3, 0, kReport);
    CHECK_NEAR(r.out.rx, 0.6, 0.05);
    done(&r);

    // Reports that arrive in bundles make no difference: their numbers count.
    r = rigOf("rightPadMinOutputX = 0\n");
    x = -0.9; y = 0.1;
    double clock = 200, smallest = 1, largest = 0;
    r.state.buttons |= SC_BTN_RPAD_TOUCH;
    for (int i = 0; i < 360; i++) {
        if (i % 4 == 0) clock += 4 * kReport;
        if (i >= 300) x += 2.5 * kReport;
        thumb(&r, true, x, y);
        r.state.seq++;
        SCEngineUpdate(r.engine, &r.state, clock, &r.out);
        if (i >= 330) { smallest = fmin(smallest, r.out.rx); largest = fmax(largest, r.out.rx); }
    }
    CHECK_NEAR(smallest, 0.5, 0.03); CHECK_NEAR(largest, 0.5, 0.03);
    done(&r);

    // Nothing happens before the threshold.
    r = rigOf("rightPadMoveThreshold = 5000\n");
    x = 0; y = 0.1;
    thumb(&r, true, x, y); step(&r);
    slide(&r, &x, &y, 1, 0, 0.14);
    CHECK(r.out.rx == 0);
    slide(&r, &x, &y, 1, 0, 0.1);
    CHECK(r.out.rx > 0.3);
    done(&r);

    // At the edge the turn goes on.
    r = rigOf("rightPadEdgeSpin = 40\n");
    x = 0.5; y = 0;
    thumb(&r, true, x, y); step(&r);
    slide(&r, &x, &y, 1, 0, 0.4);
    stepFor(&r, 0.5);
    CHECK_NEAR(r.out.rx, 0.4, 0.01); CHECK_NEAR(r.out.ry, 0, 0.01);
    lift(&r, true); step(&r);
    CHECK(r.out.rx < 0.4);
    done(&r);

    // Less movement while a trigger is held.
    r = rigOf("rightPadMinOutputX = 0\n" "rightPadDampening = right\n" "rightPadDampeningAmount = 50\n");
    r.state.trigR = raw(0.5);
    x = -0.8; y = 0;
    thumb(&r, true, x, y); step(&r);
    slide(&r, &x, &y, 3, 0, 0.3);
    CHECK_NEAR(r.out.rx, 0.3, 0.03);
    done(&r);

    // The left pad moves the left stick.
    r = rigOf("leftPad = asJoystick\n");
    for (int i = 0; i < 40; i++) { thumb(&r, false, -0.5 + i * 0.02, 0); step(&r); }
    CHECK(r.out.lx > 0.5 && r.out.rx == 0);
    done(&r);
}

#pragma mark - Swipes, wheels and flicks

static void testPadSwipes(void) {
    Rig r = rigOf("rightPad = swipe\n");
    double x = -0.4, y = 0;
    thumb(&r, true, x, y); step(&r);
    slide(&r, &x, &y, 2, 0, 0.1);               // not far enough yet
    CHECK(NOTHING(r));
    slide(&r, &x, &y, 2, 0, 0.06);
    CHECK(r.out.buttons == SC_BTN_DPAD_RIGHT && r.pulses[1] == 1);
    // A tap that ends by itself, and one for each touch, however far that goes.
    CHECK(pressesOf(&r, ~0u, 0.2) == 0 && NOTHING(r));
    slide(&r, &x, &y, 2, 0, 0.3);
    slide(&r, &x, &y, 0, -3, 0.3);
    CHECK(NOTHING(r));
    lift(&r, true); stepFor(&r, 0.1);
    const struct { double vx, vy; uint32_t button; } ways[] = {
        { 0, 3, SC_BTN_DPAD_UP }, { 0, -3, SC_BTN_DPAD_DOWN }, { -3, 1, SC_BTN_DPAD_LEFT }, { 3, 2, SC_BTN_DPAD_RIGHT }, { 1, 3, SC_BTN_DPAD_UP },
    };
    for (int i = 0; i < 5; i++) {
        x = y = 0.01;
        look(&r);
        thumb(&r, true, x, y); step(&r);
        slide(&r, &x, &y, ways[i].vx, ways[i].vy, 0.2);
        lift(&r, true); step(&r);
        for (int k = 0; k < 20; k++) step(&r);
        CHECK(r.seen == ways[i].button && NOTHING(r));
    }
    // Lifted before the tap is over: it is shown all the same.
    x = 0; y = 0.01; look(&r);
    thumb(&r, true, x, y); step(&r);
    slide(&r, &x, &y, 6, 0, 0.05);
    lift(&r, true); step(&r);
    CHECK(r.out.buttons == SC_BTN_DPAD_RIGHT);
    CHECK(pressesOf(&r, ~0u, 0.2) == 0 && NOTHING(r));
    // The click is a button like any other, and starts out without a job.
    hold(&r, SC_BTN_RPAD_CLICK, 0.05);
    CHECK(NOTHING(r));
    done(&r);

    // Each way of that length, without lifting the thumb.
    r = rigOf("leftPad = swipe\n" "leftPadSwipeRepeat = 1\n" "leftPadSwipeDistance = 6554\n" "mapLPadRight = a\n");
    x = -0.9; y = 0;
    thumb(&r, false, x, y); step(&r);
    int presses = 0;
    for (int i = 0; i < 180; i++) {             // 1.2 s, 1.8 half-widths: nine ways of 0.2
        uint32_t was = r.out.buttons;
        x += 1.5 * kReport;
        thumb(&r, false, x, y); step(&r);
        presses += (r.out.buttons & ~was) != 0;
    }
    presses += pressesOf(&r, SC_BTN_A, 0.5);
    CHECK(presses == 8 || presses == 9);
    done(&r);
}

// Goes round on a stick or a pad: `degrees` clockwise from the far side, at `speed` degrees/s.
static void circle(Rig *r, int what, double *angle, double degrees, double speed) {
    double part = copysign(speed * kReport, degrees);
    for (double gone = 0; gone < fabs(degrees) - 1e-9; gone += fabs(part)) {
        *angle += part;
        double x = 0.85 * sin(*angle * M_PI / 180), y = 0.85 * cos(*angle * M_PI / 180);
        if (what == 0) { r->state.rx = raw(x); r->state.ry = raw(y); }
        else thumb(r, what == 2, x, y);
        step(r);
    }
}

static void testWheels(void) {
    for (int what = 0; what < 3; what++) {
        const char *texts[] = { "rightStick = wheel\n" "mapRStickClockwise = a\n" "mapRStickCounterclockwise = b\n",
                                "leftPad = wheel\n" "mapLPadClockwise = a\n" "mapLPadCounterclockwise = b\n",
                                "rightPad = wheel\n" "mapRPadClockwise = a\n" "mapRPadCounterclockwise = b\n" };
        Rig r = rigOf(texts[what]);
        double angle = 20;
        circle(&r, what, &angle, 1, 200);
        look(&r);
        int presses = 0;
        for (int i = 0; i < 12; i++) {          // a full turn, a notch every 30 degrees
            uint32_t was = r.out.buttons;
            for (int k = 0; k < 15; k++) {
                circle(&r, what, &angle, 2, 2 / kReport);
                presses += (r.out.buttons & ~was & SC_BTN_A) != 0;
                was = r.out.buttons;
            }
        }
        CHECK(presses >= 11 && presses <= 12 && !(r.seen & SC_BTN_B));
        CHECK(r.pulses[what != 1] == (what ? 11 : 0) || r.pulses[what != 1] == (what ? 12 : 0));     // the trackpads tick with each
        stepFor(&r, 0.3);
        CHECK(NOTHING(r));
        // Back again: the other one, at once and not only after what is left of the first.
        look(&r);
        circle(&r, what, &angle, -65, 600);
        CHECK((r.seen & SC_BTN_B) != 0);
        stepFor(&r, 0.4);
        CHECK(NOTHING(r));
        // As fast as it goes: no more than a few taps come after it has stopped.
        circle(&r, what, &angle, 1440, 2400);
        presses = pressesOf(&r, SC_BTN_A, 1.0);
        CHECK(presses >= 1 && presses <= 4);
        CHECK(NOTHING(r));
        done(&r);
    }

    // Near the centre there is no going round.
    Rig r = rigOf("rightPad = wheel\n");
    for (int i = 0; i < 400; i++) { thumb(&r, true, 0.15 * sin(i / 10.0), 0.15 * cos(i / 10.0)); step(&r); }
    CHECK(r.seen == 0);
    // By default it is a list one goes down or up.
    double angle = 0;
    look(&r); circle(&r, 2, &angle, 90, 300); CHECK(r.seen == SC_BTN_DPAD_DOWN);
    stepFor(&r, 0.4);
    circle(&r, 2, &angle, -90, 300); CHECK(r.seen == SC_BTN_DPAD_UP);
    done(&r);

    // Along a line.
    r = rigOf("rightPad = wheel\n" "rightPadWheelMotion = vertical\n");
    double x = 0, y = 0.8;
    thumb(&r, true, x, y); step(&r); look(&r);
    slide(&r, &x, &y, 0, -2, 0.7);
    CHECK(r.seen == SC_BTN_DPAD_DOWN && r.pulses[1] == 4);
    lift(&r, true); stepFor(&r, 0.4);
    x = -0.5; y = 0;
    thumb(&r, true, x, y); step(&r); look(&r);
    slide(&r, &x, &y, 2, 0, 0.5);
    CHECK(r.seen == 0);
    done(&r);
    r = rigOf("rightPad = wheel\n" "rightPadWheelMotion = horizontal\n");
    x = 0.5; y = 0;
    thumb(&r, true, x, y); step(&r); look(&r);
    slide(&r, &x, &y, -2, 0, 0.4);
    CHECK(r.seen == SC_BTN_DPAD_UP);
    done(&r);
}

// A game with a dead zone that turns its camera at `speed` degrees/s with the stick at its limit.
typedef struct { double speed, deadZone, angle, most; } Game;

static void play(Rig *r, Game *game, double seconds) {
    for (double end = r->now + seconds - kReport / 2; r->now < end; ) {
        step(r);
        double x = r->out.rx, d = fmax(fabs(x) - game->deadZone, 0) / (1 - game->deadZone);
        game->angle += copysign(d * game->speed * kReport, x);
        game->most = fmax(game->most, fabs(x));
    }
}

static void testFlickStick(void) {
    // The camera ends up where the stick points, however quick the game is.
    const double speeds[] = { 90, 200, 400 };
    for (int s = 0; s < 3; s++) {
        for (int degrees = -170; degrees <= 170; degrees += 34) {
            char text[200];
            snprintf(text, sizeof(text), "rightStick = flickStick\n" "rightStickTurnSpeed = %g\n" "rightStickMinOutput = 6500\n", speeds[s]);
            Rig r = rigOf(text);
            Game game = { .speed = speeds[s], .deadZone = 6500 / 32767.0 };
            r.state.rx = raw(0.95 * sin(degrees * M_PI / 180));
            r.state.ry = raw(0.95 * cos(degrees * M_PI / 180));
            play(&r, &game, abs(degrees) / speeds[s] + 0.25);
            CHECK_NEAR(game.angle, degrees, 0.5);
            CHECK(r.out.rx == 0 && r.out.ry == 0);
            CHECK(game.most <= 1 && (abs(degrees) < 20 || game.most > 0.95));
            // Going round turns it along.
            double angle = degrees, before = game.angle;
            for (int i = 0; i < 100; i++) {
                angle += 0.6;
                r.state.rx = raw(0.95 * sin(angle * M_PI / 180));
                r.state.ry = raw(0.95 * cos(angle * M_PI / 180));
                play(&r, &game, kReport);
            }
            play(&r, &game, 0.4);
            CHECK_NEAR(game.angle - before, 60, 1);
            // Let go: nothing more happens.
            before = game.angle;
            r.state.rx = r.state.ry = 0;
            play(&r, &game, 0.3);
            CHECK_NEAR(game.angle, before, 0.5);
            CHECK(NOTHING(r));
            done(&r);
        }
    }

    // Slowly round, with a stick that trembles: every degree counts, and none too many.
    Rig r = rigOf("leftStick = flickStick\n" "mapLStickClick = a\n" "leftStickFlickSensitivity = 200\n");
    Game game = { .speed = 200, .deadZone = 6500 / 32767.0 };
    r.state.ly = raw(0.9);
    play(&r, &game, 0.2);
    CHECK_NEAR(game.angle, 0, 1e-9);
    CHECK(r.out.lx == 0 && r.out.ly == 0);
    for (int i = 0; i < 900; i++) {             // 10 degrees/s
        double angle = i * 10 * kReport + (randomTo(5) - 2) * 0.1;
        r.state.lx = raw(0.9 * sin(angle * M_PI / 180)); r.state.ly = raw(0.9 * cos(angle * M_PI / 180));
        play(&r, &game, kReport);
    }
    CHECK_NEAR(game.angle, 120, 3);
    hold(&r, SC_BTN_L3, 0.05);
    CHECK(r.out.buttons == SC_BTN_A);
    done(&r);

    // Only certain directions, or none at all.
    const struct { const char *snap; double from, to; } snaps[] = {
        { "eighths", 40, 45 }, { "eighths", -100, -90 }, { "sixths", 80, 60 }, { "quarters", 50, 90 }, { "quarters", 170, 180 }, { "halves", 80, 0 },
        { "halves", -100, -180 }, { "forwardOnly", 120, 0 }, { "none", 33, 33 },
    };
    for (int i = 0; i < 9; i++) {
        char text[200];
        snprintf(text, sizeof(text), "rightPad = flickStick\n" "rightPadFlickSnap = %s\n", snaps[i].snap);
        r = rigOf(text);
        game = (Game){ .speed = 200, .deadZone = 6500 / 32767.0 };
        thumb(&r, true, 0.95 * sin(snaps[i].from * M_PI / 180), 0.95 * cos(snaps[i].from * M_PI / 180));
        play(&r, &game, 1.2);
        CHECK_NEAR(remainder(game.angle - snaps[i].to, 360), 0, 0.6);
        done(&r);
    }

    // A pad that is touched inside and slid outwards flicks at the edge. Lifting the thumb
    // ends nothing that has begun.
    r = rigOf("rightPad = flickStick\n" "rightPadCameraOutput = left\n");
    double x = 0, y = 0.01;
    thumb(&r, true, x, y); step(&r);
    slide(&r, &x, &y, 6, 0, 0.1);
    CHECK(r.out.lx == 0);
    slide(&r, &x, &y, 6, 0, 0.05);
    CHECK(r.out.lx > 0.9 && r.out.rx == 0);
    lift(&r, true); step(&r); step(&r);
    CHECK(r.out.lx > 0.9);
    stepFor(&r, 0.8);
    CHECK(r.out.lx == 0);
    // Reports that stop end it, though.
    x = 0; thumb(&r, true, x, y); step(&r);
    slide(&r, &x, &y, 6, 0, 0.15);
    SCEngineOutput out;
    SCEngineTick(r.engine, r.now + 0.6, true, &out);
    CHECK(out.lx == 0);
    done(&r);

    // Once around on request, to see whether the speed is the game's.
    r = rigOf("rightStick = flickStick\n");
    game = (Game){ .speed = 200, .deadZone = 6500 / 32767.0 };
    CHECK(SCEngineTurnCamera(r.engine, SCSourceRightStick, 360));
    CHECK(!SCEngineTurnCamera(r.engine, SCSourceRightPad, 360));    // is none
    play(&r, &game, 2.2);
    CHECK_NEAR(game.angle, 360, 0.5);
    CHECK(r.out.rx == 0);
    done(&r);
}

#pragma mark - The gyro

static void testGyroButtons(void) {
    // While held; the default is a thumb on the right trackpad, whatever that is there for.
    const char *pads[] = { "", "rightPad = none\n", "rightPad = dpad\n" };
    for (int i = 0; i < 3; i++) {
        char text[100];
        snprintf(text, sizeof(text), "gyro = camera\n%s", pads[i]);
        Rig r = rigOf(text);
        CHECK(!r.out.gyro);
        thumb(&r, true, 0.01, 0); step(&r);
        CHECK(r.out.gyro);
        lift(&r, true); step(&r);
        CHECK(!r.out.gyro);
        CHECK(r.out.rx == 0);
        done(&r);
    }
    Rig r = rigOf("");                          // no gyro, no matter what is held
    hold(&r, SC_BTN_RPAD_TOUCH, 0.05);
    CHECK(!r.out.gyro);
    done(&r);

    r = rigOf("gyro = camera\n" "gyroEnable = release\n" "gyroButtons = L4+R4\n" "mapL4 = none\n" "mapR4 = none\n");
    CHECK(r.out.gyro);
    hold(&r, SC_BTN_L4, 0.02); CHECK(!r.out.gyro);
    hold(&r, SC_BTN_R4, 0.02); CHECK(!r.out.gyro);
    letGo(&r, SC_BTN_L4, 0.02); CHECK(!r.out.gyro);
    letGo(&r, SC_BTN_R4, 0.02); CHECK(r.out.gyro);
    done(&r);

    r = rigOf("gyro = camera\n" "gyroButtons = L4+LT\n" "gyroButtonsNeeded = all\n");
    hold(&r, SC_BTN_L4, 0.02); CHECK(!r.out.gyro);
    r.state.trigL = 12000; step(&r); CHECK(r.out.gyro);
    letGo(&r, SC_BTN_L4, 0.02); CHECK(!r.out.gyro);
    done(&r);

    r = rigOf("gyro = camera\n" "gyroEnable = toggle\n" "gyroButtons = L4+R4\n");
    CHECK(!r.out.gyro);
    hold(&r, SC_BTN_L4, 0.05); CHECK(r.out.gyro);
    letGo(&r, SC_BTN_L4, 0.05); CHECK(r.out.gyro);
    hold(&r, SC_BTN_R4, 0.05); CHECK(!r.out.gyro);
    hold(&r, SC_BTN_L4, 0.05); CHECK(!r.out.gyro);              // one of them is held already
    letGo(&r, ~0u, 0.05); CHECK(!r.out.gyro);
    hold(&r, SC_BTN_L4, 0.05); letGo(&r, ~0u, 0.05); CHECK(r.out.gyro);
    // Something else about the gyro may change meanwhile; how it is switched may not.
    change(&r, "gyro = camera\n" "gyroEnable = toggle\n" "gyroButtons = L4+R4\n" "gyroFullSpeed = 300\n");
    step(&r); CHECK(r.out.gyro);
    change(&r, "gyro = camera\n" "gyroEnable = toggle\n" "gyroButtons = L4\n");
    step(&r); CHECK(!r.out.gyro);
    // The link is lost: off.
    hold(&r, SC_BTN_L4, 0.05); CHECK(r.out.gyro);
    SCEngineReset(r.engine);
    step(&r); CHECK(r.out.gyro);                // (held at the first report: that is a press)
    done(&r);

    const char *always[] = { "gyro = camera\n" "gyroEnable = always\n", "gyro = camera\n" "gyroButtons = none\n", "gyro = camera\n" "gyroButtons = none\n" "gyroEnable = toggle\n" };
    for (int i = 0; i < 3; i++) {
        r = rigOf(always[i]);
        CHECK(r.out.gyro);
        hold(&r, SC_BTN_RPAD_TOUCH, 0.05); CHECK(r.out.gyro);
        done(&r);
    }

    // A layer brings it, and takes it away again.
    r = rigOfProfile("mapL4 = holdLayer1\n" "layer1.gyro = camera\n" "layer1.gyroEnable = always\n");
    CHECK(!r.out.gyro);
    hold(&r, SC_BTN_L4, 0.05); CHECK(r.out.gyro);
    letGo(&r, SC_BTN_L4, 0.05); CHECK(!r.out.gyro);
    done(&r);
}

static void testTilt(void) {
    Rig r = rigOf("gyro = tilt\n" "gyroEnable = always\n");
    r.motion = (SCEngineMotion){ .live = true, .steer = 0, .pitch = 25 };
    step(&r);
    CHECK(r.out.lx == 0 && r.out.ly == 0);
    const double steers[] = { 2, 3, 12.25, 21.5, 40, 70, -21.5, -90 }, wants[] = { 0, 0, 0.25, 0.5, 1, 1, -0.5, -1 };
    for (int i = 0; i < 8; i++) {
        r.motion.steer = steers[i]; step(&r);
        CHECK_NEAR(r.out.lx, wants[i], 1e-3);
        CHECK(r.out.ly == 0 && r.out.rx == 0);          // steering only
    }
    r.motion.steer = 20; r.motion.live = false; step(&r);
    CHECK(r.out.lx == 0);
    done(&r);

    // Both ways, from how it was held when it was switched on, onto the other stick.
    r = rigOf("gyro = tilt\n" "gyroTiltAxis = both\n" "gyroOutput = right\n" "gyroTiltRange = 30\n" "gyroTiltDeadZone = 0\n" "gyroButtons = L4\n" "gyroInvertY = 1\n");
    r.motion = (SCEngineMotion){ .live = true, .steer = 15, .pitch = 170 };
    step(&r);
    CHECK(r.out.rx == 0 && r.out.ry == 0);
    hold(&r, SC_BTN_L4, 0.02);
    CHECK_NEAR(r.out.rx, 0.5, 1e-3); CHECK_NEAR(r.out.ry, 0, 1e-3);
    r.motion.steer = 0; r.motion.pitch = -175; step(&r);        // 15 degrees further, across the seam
    CHECK_NEAR(r.out.rx, 0, 1e-3); CHECK_NEAR(r.out.ry, 0.5, 1e-3);
    r.motion.steer = 90; r.motion.pitch = 80; step(&r);
    CHECK_NEAR(hypot(r.out.rx, r.out.ry), 1, 1e-3);
    letGo(&r, SC_BTN_L4, 0.02);
    CHECK(r.out.rx == 0 && r.out.ry == 0);
    r.motion.steer = 0;
    hold(&r, SC_BTN_L4, 0.02);                  // the next time from here
    CHECK_NEAR(r.out.ry, 0, 1e-3);
    r.motion.pitch = 60; step(&r);
    CHECK(r.out.ry < -0.6);                     // away from the player is up, and inverted
    done(&r);

    // Past the game's dead zone, but not with a jump.
    r = rigOf("gyro = tilt\n" "gyroEnable = always\n" "gyroMinOutput = 9830\n");
    r.motion = (SCEngineMotion){ .live = true };
    double last = 0;
    for (double steer = 0; steer < 45; steer += 0.1) {
        r.motion.steer = steer; step(&r);
        CHECK(r.out.lx >= last - 1e-6 && r.out.lx - last < 0.03);
        if (steer > 5.2 && steer < 5.3) CHECK(r.out.lx > 0.3);
        last = r.out.lx;
    }
    CHECK_NEAR(last, 1, 1e-6);
    done(&r);

    // As a d-pad.
    r = rigOf("gyro = dpad\n" "gyroButtons = none\n" "gyroDeadZone = 10000\n");
    r.motion = (SCEngineMotion){ .live = true, .pitch = 30 };
    step(&r); CHECK(NOTHING(r));
    r.motion.steer = 10; step(&r); CHECK(NOTHING(r));
    r.motion.steer = 15; step(&r); CHECK(r.out.buttons == SC_BTN_DPAD_RIGHT);
    r.motion.steer = -15; step(&r); CHECK(r.out.buttons == SC_BTN_DPAD_LEFT);
    r.motion.steer = 0; r.motion.pitch = 15; step(&r); CHECK(r.out.buttons == SC_BTN_DPAD_UP);
    r.motion.pitch = 50; step(&r); CHECK(r.out.buttons == SC_BTN_DPAD_DOWN);
    r.motion.live = false; step(&r); CHECK(NOTHING(r));
    done(&r);
}

static void testGyroSwipes(void) {
    Rig r = rigOf("gyro = swipe\n" "gyroButtons = none\n");
    r.motion.live = true;
    r.motion.turning[SCGyroSteerYaw] = 200; r.motion.turning[SCGyroSteerRoll] = 400;
    stepFor(&r, 0.1);
    CHECK(r.seen == 0);
    r.motion.turning[SCGyroSteerYaw] = 300; r.motion.lifting = 200;
    stepFor(&r, 0.05);
    CHECK(r.seen == SC_BTN_DPAD_RIGHT);
    // The way back right after it is none, one after a rest is.
    r.motion.lifting = 0;
    r.motion.turning[SCGyroSteerYaw] = 0; stepFor(&r, 0.05);
    r.motion.turning[SCGyroSteerYaw] = -400; stepFor(&r, 0.1);
    CHECK(!(r.seen & SC_BTN_DPAD_LEFT));
    r.motion.turning[SCGyroSteerYaw] = 0; stepFor(&r, 0.2);
    CHECK(NOTHING(r));
    r.motion.turning[SCGyroSteerYaw] = -400; stepFor(&r, 0.03);
    CHECK(r.seen == SC_BTN_DPAD_LEFT);
    r.motion.turning[SCGyroSteerYaw] = 0; stepFor(&r, 0.3);
    r.motion.lifting = 300; stepFor(&r, 0.03);
    CHECK(r.seen == SC_BTN_DPAD_UP);
    r.motion.lifting = 0; stepFor(&r, 0.3);
    r.motion.lifting = -300; stepFor(&r, 0.03);
    CHECK(r.seen == SC_BTN_DPAD_DOWN);
    done(&r);
    r = rigOf("gyro = swipe\n" "gyroButtons = none\n" "gyroSteer = roll\n" "gyroSwipeSpeed = 100\n");
    r.motion.live = true;
    r.motion.turning[SCGyroSteerRoll] = 120; stepFor(&r, 0.03);
    CHECK(r.seen == SC_BTN_DPAD_RIGHT);
    done(&r);
}

static void testTiltAngles(void) {
    double steer = 7, pitch = 7;
    SCTilt(SCVec3Make(0, 0, 0), &steer, &pitch);
    CHECK(steer == 7 && pitch == 7);                        // nothing to go by
    SCTilt(SCVec3Make(0, -1, 0), &steer, &pitch);           // flat on a table
    CHECK_NEAR(steer, 0, 1e-9); CHECK_NEAR(pitch, 0, 1e-9);
    SCTilt(SCVec3Make(0, -M_SQRT1_2, M_SQRT1_2), &steer, &pitch);       // the far edge up
    CHECK_NEAR(steer, 0, 1e-9); CHECK_NEAR(pitch, 45, 1e-9);
    SCTilt(SCVec3Make(0.5, -0.8660254, 0), &steer, &pitch);
    CHECK_NEAR(steer, 30, 1e-5); CHECK_NEAR(pitch, 0, 1e-9);            // the right side down
    SCTilt(SCVec3Make(0, 0, 1), &steer, &pitch);
    CHECK_NEAR(pitch, 90, 1e-9);
    SCTilt(SCVec3Make(-1, 0, 0), &steer, &pitch);
    CHECK_NEAR(steer, -90, 1e-9); CHECK_NEAR(pitch, 90, 1e-9);          // stays: it means nothing now
}

#pragma mark - Chords, and commands without a button

static void testChords(void) {
    Rig r = rigOf("mapA = a | chord(with=L4): y | chord(with=R4): x\n" "mapL4 = none\n" "mapR4 = lb\n");
    hold(&r, SC_BTN_A, 0.1);
    CHECK(r.seen == SC_BTN_A);
    hold(&r, SC_BTN_L4, 0.1);                   // too late: the press has begun
    CHECK(r.seen == SC_BTN_A);
    letGo(&r, SC_BTN_A, 0.05);
    hold(&r, SC_BTN_A, 0.1);
    CHECK(r.seen == SC_BTN_Y);
    letGo(&r, SC_BTN_L4, 0.1);                  // it lasts as long as A
    CHECK(r.seen == SC_BTN_Y);
    letGo(&r, SC_BTN_A, 0.05);
    CHECK(NOTHING(r));
    hold(&r, SC_BTN_R4, 0.05);                  // the partner still does what it does
    hold(&r, SC_BTN_A, 0.1);
    CHECK(r.out.buttons == (SC_BTN_LB | SC_BTN_X));
    letGo(&r, ~0u, 0.05);
    // Both partners: both chords.
    hold(&r, SC_BTN_R4 | SC_BTN_L4, 0.05);
    hold(&r, SC_BTN_A, 0.05);
    CHECK(r.out.buttons == (SC_BTN_LB | SC_BTN_X | SC_BTN_Y));
    letGo(&r, ~0u, 0.05);
    // In the same report counts as held.
    hold(&r, SC_BTN_A | SC_BTN_L4, 0.05);
    CHECK(r.seen == SC_BTN_Y);
    done(&r);

    // A chord is the whole gesture: neither a long press nor the first half of a double one.
    r = rigOf("mapA = a | long: b | double: x | chord(with=L4): y\n" "mapL4 = none\n");
    hold(&r, SC_BTN_L4, 0.05);
    hold(&r, SC_BTN_A, 1.0);
    CHECK(r.seen == SC_BTN_Y);
    letGo(&r, SC_BTN_A, 0.5);
    hold(&r, SC_BTN_A, 0.05); letGo(&r, SC_BTN_A | SC_BTN_L4, 0.05);
    hold(&r, SC_BTN_A, 0.05);                   // well within the time for a double press
    CHECK(r.seen == 0);
    letGo(&r, SC_BTN_A, 0.6);
    CHECK(r.seen == SC_BTN_A);
    // ... and with a chord the second press is not the second half of one either.
    hold(&r, SC_BTN_A, 0.05); letGo(&r, SC_BTN_A, 0.05);
    hold(&r, SC_BTN_L4, 0.02);
    hold(&r, SC_BTN_A, 0.1);
    CHECK(r.seen == SC_BTN_Y);
    done(&r);

    // What is not interruptable goes on beside it, and so do a start and a release.
    r = rigOf("mapA = press(interruptable=off): a | chord(with=L4): y | start: x | release(interruptable=off): b\n" "mapL4 = none\n");
    hold(&r, SC_BTN_L4, 0.05); hold(&r, SC_BTN_A, 0.03);
    CHECK(r.seen == (SC_BTN_A | SC_BTN_Y | SC_BTN_X));
    letGo(&r, SC_BTN_A, 0.03);
    CHECK(r.seen == SC_BTN_B || r.seen == (SC_BTN_B | SC_BTN_X));
    done(&r);
    r = rigOf("mapA = a | chord(with=L4): y | release: b\n" "mapL4 = none\n");
    hold(&r, SC_BTN_L4, 0.05); hold(&r, SC_BTN_A, 0.05);
    letGo(&r, SC_BTN_A, 0.1);
    CHECK(r.seen == 0);
    letGo(&r, SC_BTN_L4, 0.05); hold(&r, SC_BTN_A, 0.05); letGo(&r, SC_BTN_A, 0.1);
    CHECK(r.seen == SC_BTN_B);
    done(&r);

    // A partner that is not a button, and a chord with options of its own.
    r = rigOf("mapA = a | chord(with=RPadTouch repeat interval=100): y\n");
    hold(&r, SC_BTN_A, 0.05);
    CHECK(r.seen == SC_BTN_A);
    letGo(&r, SC_BTN_A, 0.05);
    thumb(&r, true, 0, 0); step(&r);
    hold(&r, SC_BTN_A, kReport);
    int presses = 0;
    for (uint32_t was = 0; presses < 20 && r.now < 200; ) {
        uint32_t is = r.out.buttons & SC_BTN_Y;
        if (is && !was) presses++;
        was = is;
        if (presses == 5) break;
        step(&r);
    }
    CHECK(presses == 5);
    CHECK((r.out.repeated & SC_BTN_Y) != 0);
    done(&r);

    // One whose source does nothing, or whose own pull waits for more.
    r = rigOf("rightPad = none\n" "leftTrigger = none\n" "rightTriggerThreshold = 30000\n" "rightTriggerStyle = simple\n"
              "mapA = a | chord(with=RPadTouch): y | chord(with=LTSoft): x | chord(with=RTSoft): b\n");
    thumb(&r, true, 0, 0.5); hold(&r, SC_BTN_A, 0.05);
    CHECK(r.seen == SC_BTN_Y);
    letGo(&r, ~0u, 0.05);
    r.state.trigL = 15000; hold(&r, SC_BTN_A, 0.05);
    CHECK(r.seen == SC_BTN_X);
    letGo(&r, ~0u, 0.05);
    r.state.trigL = 0; r.state.trigR = 15000; hold(&r, SC_BTN_A, 0.05);
    CHECK(r.seen == SC_BTN_B);
    done(&r);
}

static void testAlways(void) {
    Rig r = rigOf("mapAlways = lb\n");
    CHECK(r.out.buttons == SC_BTN_LB);
    hold(&r, SC_BTN_A, 0.05);
    CHECK(r.out.buttons == (SC_BTN_LB | SC_BTN_A));
    // An edit takes effect at once: there is no button to let go of.
    SCLayout layout = layoutOf("mapAlways = rb\n");
    SCEngineSetLayout(r.engine, &layout);
    step(&r);
    CHECK(r.out.buttons == (SC_BTN_RB | SC_BTN_A));
    SCEngineReset(r.engine);
    CHECK(SCEngineLayout(r.engine)->custom[SCInputAlways]);
    SCEngineTick(r.engine, r.now, false, &r.out);
    CHECK(NOTHING(r));                          // no controller, no commands
    step(&r);
    CHECK((r.out.buttons & SC_BTN_RB) != 0);
    done(&r);

    r = rigOf("mapAlways = start: x | press(repeat interval=200): y | press(delay=300): leftStickUp\n");
    stepFor(&r, 0.5);
    CHECK(r.seen == SC_BTN_Y && r.out.ly > 0.9);    // the start was before
    done(&r);
}

#pragma mark - Sets and layers while playing

static void testSetSwitch(void) {
    Rig r = rigOfProfile("mapL4 = set2\n" "mapR4 = none\n" "mapY = press(toggle): y\n" "mapX = press(toggle): x\n" "mapAlways = lb\n"
                         "set2.mapL4 = set1\n" "set2.mapR4 = set3\n" "set2.mapA = rb\n" "set2.mapY = press(toggle): y\n" "set2.leftPad = buttonPad\n"
                         "set2.leftPadButtonRequiresClick = off\n" "set2.mapAlways = view\n"
                         "set3.mapR4 = set3\n");
    CHECK(r.out.set == 0 && r.out.buttons == SC_BTN_LB);
    hold(&r, SC_BTN_X, 0.03); letGo(&r, SC_BTN_X, 0.03);
    hold(&r, SC_BTN_Y, 0.03); letGo(&r, SC_BTN_Y, 0.03);
    hold(&r, SC_BTN_A | SC_BTN_B, 0.05);
    CHECK(r.out.buttons == (SC_BTN_A | SC_BTN_B | SC_BTN_X | SC_BTN_Y | SC_BTN_LB));
    hold(&r, SC_BTN_L4, 0.05);
    // A finishes its press; what is the same in both goes on, also when it is toggled on; the
    // toggle that this set does not know ends, and so does what the first set always presses.
    CHECK(r.out.set == 1);
    CHECK(r.out.buttons == (SC_BTN_A | SC_BTN_B | SC_BTN_Y | SC_BTN_VIEW));
    stepFor(&r, 0.5);
    CHECK(r.out.set == 1 && r.out.buttons == (SC_BTN_A | SC_BTN_B | SC_BTN_Y | SC_BTN_VIEW));     // L4 is still the first set's
    letGo(&r, SC_BTN_A | SC_BTN_L4, 0.05);
    CHECK(r.out.buttons == (SC_BTN_B | SC_BTN_Y | SC_BTN_VIEW));
    hold(&r, SC_BTN_A, 0.05);
    CHECK(r.out.buttons == (SC_BTN_RB | SC_BTN_B | SC_BTN_Y | SC_BTN_VIEW));
    letGo(&r, SC_BTN_A | SC_BTN_B, 0.05);
    hold(&r, SC_BTN_Y, 0.03); letGo(&r, SC_BTN_Y, 0.03);
    CHECK(r.out.buttons == SC_BTN_VIEW);
    // The pad is another thing here: a thumb that rests on it is on a button at once.
    thumb(&r, false, 0.8, 0); step(&r);
    CHECK(r.out.buttons == (SC_BTN_VIEW | SC_BTN_B));
    hold(&r, SC_BTN_L4, 0.05);
    CHECK(r.out.set == 0 && r.out.buttons == (SC_BTN_LB | SC_BTN_DPAD_RIGHT));
    letGo(&r, SC_BTN_L4, 0.05); lift(&r, false); step(&r);
    // Set after set, and a set that changes to itself.
    hold(&r, SC_BTN_L4, 0.03); letGo(&r, SC_BTN_L4, 0.03);
    hold(&r, SC_BTN_R4, 0.03); letGo(&r, SC_BTN_R4, 0.03);
    CHECK(r.out.set == 2 && r.out.layers == 0);
    hold(&r, SC_BTN_R4, 0.03); letGo(&r, SC_BTN_R4, 0.03);
    CHECK(r.out.set == 2);
    hold(&r, SC_BTN_L4, 0.03);
    CHECK(r.out.set == 2 && r.out.buttons == SC_BTN_L4);
    // Without a controller it begins again with the first one.
    SCEngineReset(r.engine);
    r.state.buttons = 0;
    step(&r);
    CHECK(r.out.set == 0);
    done(&r);

    // The other set for as long as a button is held: it starts there and is released here.
    r = rigOfProfile("mapL4 = start: set2\n" "set2.mapL4 = release: set1\n" "set2.mapA = x\n");
    hold(&r, SC_BTN_L4, 0.5);
    CHECK(r.out.set == 1 && r.seen == 0);
    hold(&r, SC_BTN_A, 0.05);
    CHECK(r.out.buttons == SC_BTN_X);
    letGo(&r, SC_BTN_L4, 0.05);
    CHECK(r.out.set == 0 && r.out.buttons == SC_BTN_X);
    letGo(&r, SC_BTN_A, 0.05); hold(&r, SC_BTN_A, 0.05);
    CHECK(r.out.buttons == SC_BTN_A);
    letGo(&r, ~0u, 0.05);
    // A press as short as they come does the same.
    hold(&r, SC_BTN_L4, kReport); letGo(&r, SC_BTN_L4, 0.3);
    CHECK(r.out.set == 0);
    done(&r);

    // Where both have a release, the one that was begun counts.
    r = rigOfProfile("mapL4 = start: set2 | release: a\n" "set2.mapL4 = release: set1\n");
    hold(&r, SC_BTN_L4, 0.1); letGo(&r, SC_BTN_L4, 0.2);
    CHECK(r.seen == SC_BTN_A && r.out.set == 1);
    hold(&r, SC_BTN_L4, 0.1); letGo(&r, SC_BTN_L4, 0.2);
    CHECK(r.seen == 0 && r.out.set == 0);
    done(&r);

    // A long press that is under way when the set changes comes to its end; so does a delay.
    r = rigOfProfile("mapB = b | long: x\n" "mapA = press(end=300): a\n" "mapL4 = set2\n" "set2.mapB = y\n" "set2.mapA = view\n");
    hold(&r, SC_BTN_B, 0.2);
    hold(&r, SC_BTN_A, 0.02);
    hold(&r, SC_BTN_L4, 0.02);
    CHECK(r.out.set == 1 && r.out.buttons == SC_BTN_A);
    letGo(&r, SC_BTN_A, 0.25);
    CHECK(r.out.buttons == (SC_BTN_A | SC_BTN_X));
    // A new press does not wait for the end of the old one.
    hold(&r, SC_BTN_A, 0.02);
    CHECK(r.out.buttons == (SC_BTN_VIEW | SC_BTN_X));
    letGo(&r, ~0u, 0.05);
    CHECK(NOTHING(r));
    done(&r);

    // One button through all of them.
    r = rigOfProfile("mapL4 = press(cycle): set2+set3+set1\n" "set2.mapL4 = press(cycle): set2+set3+set1\n" "set3.mapL4 = press(cycle): set2+set3+set1\n");
    for (int i = 1; i < 8; i++) {
        hold(&r, SC_BTN_L4, 0.03); letGo(&r, SC_BTN_L4, 0.03);
        CHECK(r.out.set == i % 3);
    }
    done(&r);
}

static void testLayerSwitch(void) {
    // A mode shift: while L4 is held, the right pad is four buttons.
    Rig r = rigOfProfile("mapL4 = holdLayer1\n" "layer1 = Buttons\n" "layer1.rightPad = buttonPad\n" "layer1.rightPadButtonRequiresClick = off\n");
    thumb(&r, true, 0.8, 0); step(&r);
    CHECK(NOTHING(r) && r.out.layers == 0);
    hold(&r, SC_BTN_L4, 0.05);
    CHECK(r.out.buttons == SC_BTN_B && r.out.layers == 1 && r.out.set == 0 && r.out.rx == 0);
    letGo(&r, SC_BTN_L4, 0.05);
    CHECK(NOTHING(r) && r.out.layers == 0);
    // The pad's click is there with both: the one that was begun is finished.
    hold(&r, SC_BTN_RPAD_CLICK, 0.05);
    CHECK(r.out.buttons == SC_BTN_R3);
    hold(&r, SC_BTN_L4, 0.05);
    CHECK(r.out.buttons == (SC_BTN_R3 | SC_BTN_B));
    letGo(&r, SC_BTN_RPAD_CLICK, 0.05); hold(&r, SC_BTN_RPAD_CLICK, 0.05);
    CHECK(r.out.buttons == SC_BTN_B);
    done(&r);

    // Layers over each other: the one put on last is on top, and what a layer says about the
    // very button that holds it does no harm.
    r = rigOfProfile("mapL4 = holdLayer1\n" "mapR4 = addLayer2\n" "mapL5 = removeLayer2\n" "mapR5 = press(toggle): holdLayer3\n"
                     "layer1.mapA = x\n" "layer1.mapB = rb\n" "layer1.mapL4 = none\n" "layer2.mapA = y\n" "layer3.mapA = view\n");
    hold(&r, SC_BTN_L4, 0.3);
    CHECK(r.out.layers == 1 && NOTHING(r));
    hold(&r, SC_BTN_R4, 0.03); letGo(&r, SC_BTN_R4, 0.03);
    CHECK(r.out.layers == 3);
    hold(&r, SC_BTN_A | SC_BTN_B, 0.03);
    CHECK(r.out.buttons == (SC_BTN_Y | SC_BTN_RB));
    letGo(&r, ~0u, 0.03);
    CHECK(r.out.layers == 2);
    hold(&r, SC_BTN_A | SC_BTN_B, 0.03);
    CHECK(r.out.buttons == (SC_BTN_Y | SC_BTN_B));
    letGo(&r, ~0u, 0.03);
    hold(&r, SC_BTN_L4, 0.03); hold(&r, SC_BTN_A, 0.03);        // now the first came last
    CHECK(r.out.layers == 3 && r.out.buttons == SC_BTN_X);
    letGo(&r, ~0u, 0.03);
    hold(&r, SC_BTN_L5, 0.03); letGo(&r, SC_BTN_L5, 0.03);
    CHECK(r.out.layers == 0);
    hold(&r, SC_BTN_R5, 0.03); letGo(&r, SC_BTN_R5, 0.03);
    CHECK(r.out.layers == 4);
    hold(&r, SC_BTN_A, 0.03);
    CHECK(r.out.buttons == SC_BTN_VIEW);
    letGo(&r, SC_BTN_A, 0.03);
    hold(&r, SC_BTN_R5, 0.03); letGo(&r, SC_BTN_R5, 0.03);
    CHECK(r.out.layers == 0);
    done(&r);

    // A layer that takes itself off with the button that put it on.
    r = rigOfProfile("mapL4 = addLayer1\n" "layer1.mapL4 = removeLayer1\n" "layer1.mapA = b\n");
    for (int i = 0; i < 6; i++) {
        hold(&r, SC_BTN_L4, 0.2);
        CHECK(r.out.layers == (i % 2 ? 0 : 1));
        letGo(&r, SC_BTN_L4, 0.05);
        CHECK(r.out.layers == (i % 2 ? 0 : 1));
    }
    done(&r);

    // Another set: all layers are off, and a button held since before holds none of its.
    r = rigOfProfile("mapL4 = holdLayer1\n" "mapR4 = addLayer2\n" "mapL5 = set2\n" "mapR5 = holdLayer1\n" "layer1.mapA = x\n" "layer2.mapB = y\n"
                     "set2.mapR5 = holdLayer1\n" "set2.layer1.mapA = lb\n" "set2.layer2.mapA = rb\n" "set2.mapL5 = set1\n");
    hold(&r, SC_BTN_R4, 0.03); letGo(&r, SC_BTN_R4, 0.03);
    hold(&r, SC_BTN_L4, 0.03);
    CHECK(r.out.layers == 3);
    hold(&r, SC_BTN_L5, 0.03);
    CHECK(r.out.set == 1 && r.out.layers == 0);
    hold(&r, SC_BTN_A, 0.03);
    CHECK(r.out.buttons == SC_BTN_A);
    letGo(&r, ~0u, 0.03);
    hold(&r, SC_BTN_L5, 0.03); letGo(&r, SC_BTN_L5, 0.03);
    CHECK(r.out.set == 0 && r.out.layers == 0);                 // the one that was added is gone
    // The same command in both sets means the layer of the one in use.
    hold(&r, SC_BTN_R5, 0.03);
    CHECK(r.out.layers == 1);
    hold(&r, SC_BTN_L5, 0.05);
    CHECK(r.out.set == 1 && r.out.layers == 1);
    hold(&r, SC_BTN_A, 0.03);
    CHECK(r.out.buttons == SC_BTN_LB);
    letGo(&r, ~0u, 0.03);
    CHECK(r.out.layers == 0);
    done(&r);

    // Always on: a layer that is there from the start, and one that repeats.
    r = rigOfProfile("mapAlways = holdLayer1\n" "layer1.mapA = b\n" "mapB = press(repeat): addLayer2\n" "layer2.mapX = y\n");
    CHECK(r.out.layers == 1);
    hold(&r, SC_BTN_A | SC_BTN_B, 0.3);
    CHECK(r.out.layers == 3 && r.out.buttons == SC_BTN_B);
    done(&r);
}

#pragma mark - A layer that changes the very control that holds it on

// Works a control the way it is worked for `input`, or lets go of it.
static void work(Rig *r, SCInput input, bool down) {
    static const double way[4][2] = { { 0, 1 }, { 0, -1 }, { -1, 0 }, { 1, 0 } };      // up, down, left, right
    SCSource source = SCInputSource(input);
    bool right = !SCInputIsLeft(input);
    if (source == SCSourceDpad) {
        static const uint32_t bits[4] = { SC_BTN_DPAD_UP, SC_BTN_DPAD_DOWN, SC_BTN_DPAD_LEFT, SC_BTN_DPAD_RIGHT };
        r->state.buttons = (r->state.buttons & ~bits[input - SCInputDpadUp]) | (down ? bits[input - SCInputDpadUp] : 0);
    } else if (source == SCSourceLeftTrigger || source == SCSourceRightTrigger) {
        bool full = input == SCInputLTFull || input == SCInputRTFull;
        uint32_t bit = source == SCSourceRightTrigger ? SC_BTN_RT_FULL : SC_BTN_LT_FULL;
        *(source == SCSourceRightTrigger ? &r->state.trigR : &r->state.trigL) = raw(!down ? 0 : full ? 1 : 0.6);
        r->state.buttons = (r->state.buttons & ~bit) | (down && full ? bit : 0);
    } else if (source == SCSourceLeftStick || source == SCSourceRightStick) {
        int part = input - (right ? SCInputRStickClick : SCInputLStickClick);           // click, touch, ring, directions
        uint32_t click = right ? SC_BTN_R3 : SC_BTN_L3, touch = right ? SC_BTN_RSTICK_TOUCH : SC_BTN_LSTICK_TOUCH;
        r->state.buttons = (r->state.buttons & ~(click | touch)) | (down ? touch | (part == 0 ? click : 0) : 0);
        double x = !down || part < 2 ? 0 : part == 2 ? 0.7 : way[part - 3][0], y = !down || part < 2 ? 0 : part == 2 ? 0.7 : way[part - 3][1];
        if (right) { r->state.rx = raw(x); r->state.ry = raw(y); } else { r->state.lx = raw(x); r->state.ly = raw(y); }
    } else if (source == SCSourceLeftPad || source == SCSourceRightPad) {
        int part = input - (right ? SCInputRPadClick : SCInputLPadClick);
        if (!down) { lift(r, right); return; }
        thumb(r, right, part < 2 ? 0.3 : part == 2 ? 0.7 : way[part - 3][0] * 0.8, part < 2 ? 0.2 : part == 2 ? 0.7 : way[part - 3][1] * 0.8);
        if (part != 1 && part != 2) r->state.buttons |= right ? SC_BTN_RPAD_CLICK : SC_BTN_LPAD_CLICK;
    } else if (source == SCSourceGyro) {
        static const double tilt[4][2] = { { 0, -40 }, { 0, 40 }, { -40, 0 }, { 40, 0 } };
        r->motion.live = true;
        r->motion.steer = down ? tilt[input - SCInputGyroUp][0] : 0;
        r->motion.pitch = down ? tilt[input - SCInputGyroUp][1] : 0;
    }
}

// How often the set or the layers change within the time.
static int changesIn(Rig *r, double seconds) {
    int changes = 0;
    look(r);
    for (double end = r->now + seconds - kReport / 2; r->now < end; ) {
        int before = r->out.set * 256 + r->out.layers;
        step(r);
        changes += r->out.set * 256 + r->out.layers != before;
    }
    return changes;
}

// Presses the control and lets go of it. Whether the set and the layers became `set` and
// `layers` with the press and `after` it, each with one change at most.
static bool switches(Rig *r, SCInput input, int set, int layers, int setAfter, int layersAfter) {
    work(r, input, true);
    int changes = changesIn(r, 0.4);
    bool fine = changes <= 1 && r->out.set == set && r->out.layers == layers;
    work(r, input, false);
    changes = changesIn(r, 0.4);
    return fine && changes <= 1 && r->out.set == setAfter && r->out.layers == layersAfter;
}

static bool isTap(SCInput input, SCBehavior behavior) {
    return behavior == SCBehaviorSwipe && !SCInputExists(input, SCBehaviorSingleButton);
}

static void testSelfHeld(void) {
    char text[600];
    int tried = 0, wrong = 0;
#define EXPECT(what, condition) do { gChecks++; if (!(condition)) { gFailures++; if (++wrong <= 12) printf("FAIL %s:%d: %s with\n%s", __FILE__, __LINE__, what, text); } } while (0)
    for (int s = SCSourceDpad; s < SCSourceCount; s++) {
        SCSource source = (SCSource)s;
        SCBehavior offered[SCBehaviorCount];
        int count = SCSourceBehaviors(source, offered, SCBehaviorCount);
        const char *key = SCSourceKey(source);
        for (int b = 0; b < count; b++) for (int i = 0; i < SCInputCount; i++) {
            SCInput input = (SCInput)i;
            const char *map = SCInputKey(input);
            if (SCInputSource(input) != source || !SCInputExists(input, offered[b]) || isTap(input, offered[b])) continue;
            if (offered[b] == SCBehaviorWheel && !SCInputExists(input, SCBehaviorSingleButton)) continue;
            bool gyro = source == SCSourceGyro;
            for (int w = 0; w < count; w++) {
                const char *is = SCBehaviorName(offered[b]), *becomes = SCBehaviorName(offered[w]);
                tried++;
                // The layer is on as long as the control is held, whatever it makes of it.
                snprintf(text, sizeof(text), "%s = %s\n%s = holdLayer1\nlayer1.%s = %s\n", key, is, map, key, becomes);
                Rig r = rigOfProfile(text);
                if (gyro) {
                    // Nobody knows about a tilt that the layer does not look at: that ends it. But it has to end there.
                    work(&r, input, true);
                    EXPECT("the layer comes and goes while the controller is tilted", changesIn(&r, 0.4) <= 2);
                    work(&r, input, false); stepFor(&r, 0.4);
                    EXPECT("the layer stays", r.out.layers == 0);
                } else {
                    EXPECT("the layer is not on for as long as its control is held", switches(&r, input, 0, 1, 0, 0) && switches(&r, input, 0, 1, 0, 0));
                }
                done(&r);
                if (gyro) continue;
                // The same with a command that stays on until the next press.
                snprintf(text, sizeof(text), "%s = %s\n%s = press(toggle): holdLayer1\nlayer1.%s = %s\n", key, is, map, key, becomes);
                r = rigOfProfile(text);
                EXPECT("the layer is not on from press to press", switches(&r, input, 0, 1, 0, 1) && switches(&r, input, 0, 0, 0, 0) && switches(&r, input, 0, 1, 0, 1));
                done(&r);
                // And with one that has it on while the control is not used.
                snprintf(text, sizeof(text), "%s = %s\n%s = press(invert): holdLayer1\nlayer1.%s = %s\n", key, is, map, key, becomes);
                r = rigOfProfile(text);
                EXPECT("the layer is not on while the control is not used", r.out.layers == 1 && changesIn(&r, 0.3) == 0 && switches(&r, input, 0, 0, 0, 1));
                done(&r);
                if (!SCInputExists(input, offered[w]) || isTap(input, offered[w]) || (offered[w] == SCBehaviorWheel && !SCInputExists(input, SCBehaviorSingleButton))) continue;
                // Put on with one press and taken off with the next.
                snprintf(text, sizeof(text), "%s = %s\n%s = addLayer1\nlayer1.%s = %s\nlayer1.%s = removeLayer1\n", key, is, map, key, becomes, map);
                r = rigOfProfile(text);
                EXPECT("the layer does not come and go with each press", switches(&r, input, 0, 1, 0, 1) && switches(&r, input, 0, 0, 0, 0) && switches(&r, input, 0, 1, 0, 1));
                done(&r);
                // Another set for as long as the control is held, and one with each press.
                snprintf(text, sizeof(text), "%s = %s\n%s = start: set2\nset2.%s = %s\nset2.%s = release: set1\n", key, is, map, key, becomes, map);
                r = rigOfProfile(text);
                EXPECT("the set is not in use for as long as its control is held", switches(&r, input, 1, 0, 0, 0) && switches(&r, input, 1, 0, 0, 0));
                done(&r);
                snprintf(text, sizeof(text), "%s = %s\n%s = set2\nset2.%s = %s\nset2.%s = set1\n", key, is, map, key, becomes, map);
                r = rigOfProfile(text);
                EXPECT("the set does not change with each press", switches(&r, input, 1, 0, 1, 0) && switches(&r, input, 0, 0, 0, 0) && switches(&r, input, 1, 0, 1, 0));
                done(&r);
            }
        }
    }
    CHECK(tried > 300);
    if (wrong) printf("%d of these are wrong\n", wrong);
#undef EXPECT

    // It is enough that the layer moves the point from which on the control counts.
    static const struct { SCInput input; const char *base, *layer; } moved[] = {
        { SCInputLTSoft, "leftTriggerThreshold = 3000\n", "leftTriggerThreshold = 30000\n" },
        { SCInputRTSoft, "rightTriggerThreshold = 3000\nrightTriggerStyle = simple\n", "rightTriggerThreshold = 30000\n" },
        { SCInputLPadRight, "leftPadRequiresClick = off\n", "leftPadDeadZone = 31000\n" },
        { SCInputRPadUp, "rightPad = buttonPad\n", "rightPadButtonDistance = 5000\nrightPadButtonRadius = 4000\n" },
        { SCInputRPadRing, "rightPad = joystick\n", "rightPadRingRadius = 32767\n" },
        { SCInputLStickRing, "", "leftStickRingRadius = 32767\n" },
        { SCInputLStickRing, "", "leftStickRingInvert = on\n" },
        { SCInputRStickLeft, "rightStick = dpad\n", "rightStickDeadZone = 32767\n" },
    };
    for (size_t i = 0; i < sizeof(moved) / sizeof(moved[0]); i++) {
        const char *map = SCInputKey(moved[i].input);
        int length = snprintf(text, sizeof(text), "%s%s = holdLayer1\n", moved[i].base, map);
        char lines[200], *line = lines;
        snprintf(lines, sizeof(lines), "%s", moved[i].layer);
        for (char *end; (end = strchr(line, '\n')); line = end + 1) length += snprintf(text + length, sizeof(text) - (size_t)length, "layer1.%.*s\n", (int)(end - line), line);
        Rig r = rigOfProfile(text);
        bool fine = switches(&r, moved[i].input, 0, 1, 0, 0) && switches(&r, moved[i].input, 0, 1, 0, 0);
        CHECK(fine);
        if (!fine) printf("... with\n%s", text);
        done(&r);
    }

    // A trigger is held as far as it was pulled for the layer, not as far as this wants it.
    Rig r = rigOfProfile("leftTriggerStyle = simple\n" "leftTriggerThreshold = 10000\n" "mapLTSoft = holdLayer1\n" "layer1.leftTriggerThreshold = 30000\n");
    r.state.trigL = 15000; stepFor(&r, 0.1);
    CHECK(r.out.layers == 1);
    r.state.trigL = 9500; stepFor(&r, 0.1);
    CHECK(r.out.layers == 1);                   // the usual slack
    r.state.trigL = 8000;
    CHECK(changesIn(&r, 0.2) == 1 && r.out.layers == 0);
    r.state.trigL = 15000; stepFor(&r, 0.1);
    CHECK(r.out.layers == 1);
    done(&r);

    // The click goes on as one press: neither the game nor the hand feels it come and go.
    r = rigOfProfile("mapRPadClick = holdLayer1+r3\n" "layer1.rightPad = none\n");
    thumb(&r, true, 0.3, 0.2); stepFor(&r, 0.05);
    r.state.buttons |= SC_BTN_RPAD_CLICK;
    look(&r);
    CHECK(pressesOf(&r, SC_BTN_R3, 1.0) == 1 && r.out.buttons == SC_BTN_R3 && r.pulses[1] <= 1);
    lift(&r, true); stepFor(&r, 0.05);
    CHECK(NOTHING(r) && r.out.layers == 0);
    done(&r);

    // What is always on holds a layer that has an always-on command of its own.
    r = rigOfProfile("mapAlways = holdLayer1\n" "layer1.mapAlways = a\n" "layer1.mapB = y\n" "mapL4 = set2\n" "set2.mapL4 = set1\n");
    CHECK(changesIn(&r, 0.5) == 0 && r.out.layers == 1);
    hold(&r, SC_BTN_B, 0.05);
    CHECK((r.out.buttons & ~SC_BTN_A) == SC_BTN_Y);
    letGo(&r, SC_BTN_B, 0.05);
    hold(&r, SC_BTN_L4, 0.05); letGo(&r, SC_BTN_L4, 0.2);
    CHECK(r.out.set == 1 && r.out.layers == 0 && NOTHING(r));
    hold(&r, SC_BTN_L4, 0.05); letGo(&r, SC_BTN_L4, 0.2);
    CHECK(r.out.set == 0 && r.out.layers == 1 && changesIn(&r, 0.5) == 0);
    done(&r);

    // A layer that has nothing to say about the button does take the command away with it.
    r = rigOfProfile("mapL4 = holdLayer1\n" "layer1.mapA = press(toggle): holdLayer2\n" "layer2.mapB = x\n");
    hold(&r, SC_BTN_L4, 0.05); hold(&r, SC_BTN_A, 0.05); letGo(&r, SC_BTN_A, 0.05);
    CHECK(r.out.layers == 3);
    letGo(&r, SC_BTN_L4, 0.05);
    CHECK(r.out.layers == 0);
    hold(&r, SC_BTN_A, 0.05);
    CHECK(r.out.buttons == SC_BTN_A);
    done(&r);

    // "While it is not pressed" begins with the layer; "as soon as it is let go" is something else.
    r = rigOfProfile("mapL4 = holdLayer1\n" "layer1.mapA = press(invert): x\n" "layer1.mapB = start(invert): y\n");
    CHECK(NOTHING(r));
    hold(&r, SC_BTN_L4, 0.05);
    CHECK(r.seen == SC_BTN_X);
    hold(&r, SC_BTN_A | SC_BTN_B, 0.05);
    CHECK(NOTHING(r));
    letGo(&r, SC_BTN_A | SC_BTN_B, 0.03);
    CHECK(r.out.buttons == (SC_BTN_X | SC_BTN_Y));
    letGo(&r, SC_BTN_L4, 0.1);
    CHECK(NOTHING(r));
    done(&r);

    // The command ends with a delay, and the pad is touched again in the meantime: somewhere
    // else, which is not the layer's upper button, and there.
    for (int i = 0; i < 2; i++) {
        r = rigOfProfile("leftPad = dpad\n" "mapLPadUp = press(end=400): addLayer1\n" "layer1.leftPad = buttonPad\n"
                         "layer1.leftPadButtonRequiresClick = off\n" "layer1.mapLPadUp = b\n");
        thumb(&r, false, 0, 0.8);
        stepFor(&r, 0.05);
        lift(&r, false);
        stepFor(&r, 0.1);
        CHECK(r.out.layers == 1 && r.seen == 0);
        thumb(&r, false, 0, i ? 0.8 : -0.8);
        stepFor(&r, 0.1);
        CHECK(r.out.layers == 1 && (r.seen & SC_BTN_B) == (i ? SC_BTN_B : 0));
        lift(&r, false);
        stepFor(&r, 0.1);
        CHECK(NOTHING(r));
        done(&r);
    }

    // The thumb is already where the layer has its button: that presses it, but it is no
    // press that changes to yet another set or layer.
    r = rigOfProfile("mapL4 = holdLayer1\n" "layer1.rightPad = buttonPad\n" "layer1.rightPadButtonRequiresClick = off\n"
                     "layer1.mapRPadRight = b\n" "layer1.mapRPadUp = addLayer2\n" "layer2.mapA = x\n");
    thumb(&r, true, 0.8, 0); stepFor(&r, 0.05);
    hold(&r, SC_BTN_L4, 0.05);
    CHECK(r.out.buttons == SC_BTN_B && r.out.layers == 1);
    letGo(&r, SC_BTN_L4, 0.05);
    thumb(&r, true, 0, 0.8); stepFor(&r, 0.05);
    hold(&r, SC_BTN_L4, 0.05);
    CHECK(r.out.layers == 1);
    lift(&r, true); stepFor(&r, 0.05);
    thumb(&r, true, 0, 0.8); stepFor(&r, 0.05);
    CHECK(r.out.layers == 3);
    done(&r);
}

static void testProfileEdit(void) {
    // The floating menu changes a profile while it is played.
    const char *text = "mapL4 = set2\n" "set2.mapL4 = holdLayer1\n" "set2.mapA = x\n" "set2.layer1.mapB = y\n" "set2.layer1.rightPadSensitivity = 50\n";
    Rig r = rigOfProfile(text);
    hold(&r, SC_BTN_L4, 0.03); letGo(&r, SC_BTN_L4, 0.03);
    hold(&r, SC_BTN_L4, 0.03);
    CHECK(r.out.set == 1 && r.out.layers == 1);
    SCProfile *p = profileOf(text);
    CHECK(SCProfileEqual(SCEngineProfile(r.engine), p));
    // A setting of the layer that is on: nothing else notices.
    applyToProfile(p, "set2.layer1.rightPadSensitivity = 90\n" "set2.mapView = a\n");
    SCEngineSetProfile(r.engine, p);
    stepFor(&r, 0.05);
    CHECK(r.out.set == 1 && r.out.layers == 1);
    CHECK(SCEngineLayout(r.engine)->values[SCSourceRightPad][SCSetSensitivity] == 90);
    hold(&r, SC_BTN_B | SC_BTN_VIEW, 0.05);
    CHECK(r.out.buttons == (SC_BTN_Y | SC_BTN_A));
    // The layer goes: B was pressing its command and does not get another one yet.
    SCProfileRemoveLayer(p, 1, 0);
    SCEngineSetProfile(r.engine, p);
    stepFor(&r, 0.05);
    CHECK(r.out.set == 1 && r.out.layers == 0 && r.out.buttons == SC_BTN_A);
    letGo(&r, ~0u, 0.05);
    hold(&r, SC_BTN_B, 0.05);
    CHECK(r.out.buttons == SC_BTN_B);
    // The set goes: back to the first.
    SCProfileRemoveSet(p, 1);
    SCEngineSetProfile(r.engine, p);
    stepFor(&r, 0.05);
    CHECK(r.out.set == 0);
    letGo(&r, ~0u, 0.05);
    hold(&r, SC_BTN_A, 0.05);
    CHECK(r.out.buttons == SC_BTN_A);
    done(&r);

    // A slider is moved while a button is held that has something left to do in the set or
    // layer it has changed to: it still does it.
    static const char *const whileHeld[] = {
        "mapL4 = start: set2\n" "set2.mapL4 = release: set1\n",
        "mapL4 = start: addLayer1\n" "layer1.mapL4 = release: removeLayer1\n",
        "mapRPadClick = holdLayer1\n" "layer1.rightPad = buttonPad\n",
        "mapRPadClick = holdLayer1\n" "layer1.rightPad = none\n",
        "mapRPadTouch = holdLayer1\n" "layer1.rightPad = dpad\n",
        "mapLTSoft = holdLayer1\n" "layer1.leftTrigger = none\n",
        "mapLTSoft = holdLayer1\n" "layer1.leftTriggerThreshold = 32000\n",
    };
    for (size_t i = 0; i < sizeof(whileHeld) / sizeof(whileHeld[0]); i++) {
        r = rigOfProfile(whileHeld[i]);
        r.state.buttons |= SC_BTN_L4;
        thumb(&r, true, 0.3, 0.2);
        step(&r);
        r.state.buttons |= SC_BTN_RPAD_CLICK;
        r.state.trigL = raw(0.6);
        stepFor(&r, 0.05);
        CHECK(r.out.set + r.out.layers == 1);
        p = SCProfileCopy(SCEngineProfile(r.engine));
        int changes = 0;
        for (int at = 0; at < 20; at++) {
            char line[200];
            snprintf(line, sizeof(line), "leftStickScaleX = %d\n" "%srightPadButtonRadius = %d\n" "%sleftTriggerRangeStart = %d\n", 50 + at,
                     p->setCount > 1 ? "set2." : "layer1.", 15000 + 100 * at, p->setCount > 1 ? "set2." : "layer1.", 100 * at);
            applyToProfile(p, line);
            SCEngineSetProfile(r.engine, p);
            changes += changesIn(&r, 0.05);
        }
        CHECK(changes == 0 && r.out.set + r.out.layers == 1);
        letGo(&r, SC_BTN_L4, 0.02);
        lift(&r, true);
        r.state.trigL = 0;
        CHECK(changesIn(&r, 0.3) <= 1 && r.out.set == 0 && r.out.layers == 0);
        done(&r);
        SCProfileFree(p);
    }

    // The very command that holds the layer is taken away, or is no toggle any more.
    static const char *const holding[] = { "mapRPadClick = holdLayer1\n", "mapRPadClick = press(toggle): holdLayer1\n" };
    for (int i = 0; i < 2; i++) for (int j = 0; j < 2; j++) {
        char both[200];
        snprintf(both, sizeof(both), "%slayer1.rightPad = none\n", holding[i]);
        r = rigOfProfile(both);
        CHECK(switches(&r, SCInputRPadClick, 0, 1, 0, i));
        if (!i) { work(&r, SCInputRPadClick, true); stepFor(&r, 0.05); }
        CHECK(r.out.layers == 1);
        p = profileOf(both);
        applyToProfile(p, j ? "mapRPadClick = a\n" : holding[!i]);
        SCEngineSetProfile(r.engine, p);
        stepFor(&r, 0.1);
        CHECK(r.out.layers == 0 && r.seen == 0);
        work(&r, SCInputRPadClick, false); stepFor(&r, 0.05);
        CHECK(j ? switches(&r, SCInputRPadClick, 0, 0, 0, 0) : switches(&r, SCInputRPadClick, 0, 1, 0, !i));
        done(&r);
    }
}

static void testProfileStart(void) {
    // A layer is deleted, and the numbers of those behind it change: none of them stays on.
    const char *text = "mapA = addLayer1\n" "mapB = addLayer2\n" "mapX = removeLayer2\n" "mapY = addLayer3\n"
                       "layer1.mapL4 = a\n" "layer2.mapL4 = b\n" "layer3.mapL4 = x\n";
    Rig r = rigOfProfile(text);
    hold(&r, SC_BTN_A, 0.05); letGo(&r, SC_BTN_A, 0.05);
    hold(&r, SC_BTN_B, 0.05); letGo(&r, SC_BTN_B, 0.05);
    CHECK(r.out.layers == 3);
    SCProfile *p = profileOf(text);
    SCProfileRemoveLayer(p, 0, 0);
    SCEngineSetProfile(r.engine, p);
    stepFor(&r, 0.05);
    CHECK(r.out.set == 0 && r.out.layers == 0);
    hold(&r, SC_BTN_B, 0.05); letGo(&r, SC_BTN_B, 0.05);
    hold(&r, SC_BTN_L4, 0.05);
    CHECK(r.out.layers == 1 && r.out.buttons == SC_BTN_B);
    letGo(&r, SC_BTN_L4, 0.05);
    hold(&r, SC_BTN_X, 0.05); letGo(&r, SC_BTN_X, 0.05);
    CHECK(r.out.layers == 0);
    // One more changes nothing about the others.
    hold(&r, SC_BTN_Y, 0.05); letGo(&r, SC_BTN_Y, 0.05);
    CHECK(SCProfileAddLayer(p, 0, -1) == 2 && SCProfileAddSet(p, -1) == 1);
    SCEngineSetProfile(r.engine, p);
    CHECK(changesIn(&r, 0.1) == 0 && r.out.layers == 2);
    done(&r);

    // The same with sets.
    text = "mapA = set2\n" "set2.mapB = set3\n" "set2.mapL4 = a\n" "set3.mapL4 = b\n";
    r = rigOfProfile(text);
    hold(&r, SC_BTN_A, 0.05); letGo(&r, SC_BTN_A, 0.05);
    CHECK(r.out.set == 1);
    p = profileOf(text);
    SCProfileRemoveSet(p, 0);
    SCEngineSetProfile(r.engine, p);
    stepFor(&r, 0.05);
    CHECK(r.out.set == 0);
    hold(&r, SC_BTN_L4, 0.05);
    CHECK(r.out.buttons == SC_BTN_A);
    done(&r);

    // Another profile altogether begins at its beginning, also where the numbers would fit.
    r = rigOfProfile("mapA = set2\n" "set2.mapA = addLayer1\n" "set2.layer1.mapL4 = a\n");
    hold(&r, SC_BTN_A, 0.05); letGo(&r, SC_BTN_A, 0.05); hold(&r, SC_BTN_A, 0.05); letGo(&r, SC_BTN_A, 0.05);
    CHECK(r.out.set == 1 && r.out.layers == 1);
    p = profileOf("mapY = set2\n" "mapR4 = x\n" "set2.layer1.mapL4 = b\n" "set2.layer1.mapR4 = lb\n");
    hold(&r, SC_BTN_B | SC_BTN_R4, 0.05);
    SCEngineStartProfile(r.engine, p);
    stepFor(&r, 0.05);
    CHECK(r.out.set == 0 && r.out.layers == 0 && r.out.buttons == SC_BTN_B);        // B is what it was, R4 is not
    letGo(&r, ~0u, 0.05); hold(&r, SC_BTN_R4, 0.05);
    CHECK(r.out.buttons == SC_BTN_X);
    done(&r);
}

#pragma mark - Changes while playing

// Once everything has been let go, nothing is pressed any more, whatever happened before.
static void letAllGo(Rig *r) {
    memset(&r->state, 0, sizeof(r->state));
    memset(&r->motion, 0, sizeof(r->motion));
    r->state.kind = SCReportStateA;
    stepFor(r, 6.0);
    step(r);
    CHECK(NOTHING(*r) && r->out.lx == 0 && r->out.ly == 0 && r->out.rx == 0 && r->out.ry == 0 && r->out.lt == 0 && r->out.rt == 0);
}

// ... apart from commands that stay on by themselves: they are taken away, and so is
// everything that keeps a ball rolling.
static void calmDown(SCLayout *layout) {
    for (int input = 0; input < SCInputCount; input++) {
        SCCommandList list;
        SCLayoutGetCommands(layout, (SCInput)input, &list);
        for (int i = 0; i < list.count; i++) list.commands[i].toggle = list.commands[i].invert = false;
        if (input == SCInputAlways) list.count = 0;
        SCLayoutSetCommands(layout, (SCInput)input, &list);
    }
    for (int side = 0; side < 2; side++) {
        SCLayoutSetValue(layout, side ? SCSourceRightPad : SCSourceLeftPad, SCSetFriction, randomTo(2) ? SCFrictionHigh : SCFrictionOff);
        SCLayoutSetValue(layout, side ? SCSourceRightPad : SCSourceLeftPad, SCSetVerticalFriction, 100);
        // A flick may take its time in a game that turns slowly.
        SCLayoutSetValue(layout, side ? SCSourceRightPad : SCSourceLeftPad, SCSetTurnSpeed, 500);
        SCLayoutSetValue(layout, side ? SCSourceRightStick : SCSourceLeftStick, SCSetTurnSpeed, 500);
    }
}

static void doSomething(Rig *r) {
    if (randomTo(6) == 0) r->state.buttons ^= 1u << randomTo(30);
    if (randomTo(4) == 0) thumb(r, randomTo(2), (randomTo(201) - 100) / 100.0, (randomTo(201) - 100) / 100.0);
    if (randomTo(6) == 0) { r->state.trigL = (int16_t)randomTo(32768); r->state.trigR = (int16_t)randomTo(32768); }
    if (randomTo(6) == 0) { r->state.lx = (int16_t)(randomTo(65536) - 32768); r->state.ry = (int16_t)(randomTo(65536) - 32768); }
    if (randomTo(30) == 0) r->now += randomTo(500) / 1000.0;
    if (randomTo(20) == 0) r->motion.live = randomTo(4) != 0;
    if (randomTo(8) == 0) { r->motion.steer = randomTo(181) - 90; r->motion.pitch = randomTo(361) - 180; r->motion.lifting = randomTo(2001) - 1000; }
    if (randomTo(8) == 0) for (int i = 0; i < 3; i++) r->motion.turning[i] = randomTo(2001) - 1000;
    if (randomTo(200) == 0) SCEngineTurnCamera(r->engine, (SCSource)randomTo(SCSourceCount), randomTo(721) - 360);
    step(r);
    const float values[] = { r->out.lx, r->out.ly, r->out.rx, r->out.ry, r->out.lt, r->out.rt };
    for (int k = 0; k < 6; k++) CHECK(values[k] >= -1 && values[k] <= 1);
    CHECK(r->out.lt >= 0 && r->out.rt >= 0);
}

static void testRandomProfiles(void) {
    int switches = 0, layered = 0;
    for (int round = 0; round < 60 && !gFailures; round++) {
        SCProfile *p = randomProfile(3, 3, 12);
        // Without some buttons for it the random commands would hardly ever change anything.
        for (int s = 0; s < p->setCount; s++) {
            SCCommandList one = { .count = 1 };
            one.commands[0] = SCCommandMake(SCInputA, SCPressRegular);
            one.commands[0].targetCount = 1;
            one.commands[0].targets[0] = (uint8_t)(SCTargetSet + (s + 1) % p->setCount);
            SCLayoutSetCommands(&p->sets[s]->layout, SCInputA, &one);
            if (p->sets[s]->layerCount == 0) continue;
            one.commands[0].targets[0] = (uint8_t)(SCTargetHoldLayer + randomTo(p->sets[s]->layerCount));
            SCLayoutSetCommands(&p->sets[s]->layout, SCInputL4, &one);
            one.commands[0].targets[0] = (uint8_t)(SCTargetAddLayer + randomTo(p->sets[s]->layerCount));
            SCLayoutSetCommands(&p->sets[s]->layout, SCInputR4, &one);
        }
        SCLayout plain;
        SCLayoutSetDefaults(&plain);
        Rig r = rigWith(&plain);
        SCEngineSetProfile(r.engine, p);
        for (int i = 0; i < 400 && !gFailures; i++) {
            int set = r.out.set;
            if (randomTo(20) == 0) r.state.buttons ^= SC_BTN_A;
            if (randomTo(20) == 0) r.state.buttons ^= SC_BTN_L4;
            if (randomTo(20) == 0) r.state.buttons ^= SC_BTN_R4;
            doSomething(&r);
            switches += r.out.set != set;
            layered += r.out.layers != 0;
            CHECK(r.out.set < p->setCount && (r.out.layers >> p->sets[r.out.set]->layerCount) == 0);
        }
        for (int s = 0; s < p->setCount; s++) {
            calmDown(&p->sets[s]->layout);
            for (int l = 0; l < p->sets[s]->layerCount; l++) {
                SCLayout with = resolved(p, s, l);
                calmDown(&with);
                SCLayerTake(p->sets[s]->layers[l], &p->sets[s]->layout, &with);
            }
        }
        SCEngineSetProfile(r.engine, p);
        letAllGo(&r);
        // What holds is what the set and its layers come to.
        CHECK(r.out.set < p->setCount);
        done(&r);
        SCProfileFree(p);
    }
    CHECK(switches > 100 && layered > 1000);
}

// Takes away what is meant to go on by itself: turbo, pulses, and an unused control that
// changes to something in which it does so again. Shortens what takes its time.
static void steady(SCLayout *layout) {
    for (int source = 0; source < SCSourceCount; source++) {
        SCLayoutSetValue(layout, (SCSource)source, SCSetTriggerRepeat, 0);
        if (layout->values[source][SCSetDpadLayout] == SCDpadAnalog) SCLayoutSetValue(layout, (SCSource)source, SCSetDpadLayout, SCDpadOverlap);
    }
    for (int input = 0; input < SCInputCount; input++) {
        SCCommandList list;
        SCLayoutGetCommands(layout, (SCInput)input, &list);
        if (input == SCInputAlways) list.count = 0;
        for (int i = 0; i < list.count; i++) {
            SCCommand *c = &list.commands[i];
            c->repeat = false;
            c->startDelay %= 150;
            c->endDelay %= 150;
            if (c->type == SCPressLong || c->type == SCPressDouble) c->pressTime = 100 + c->pressTime % 200;
            for (int t = 0; t < c->targetCount; t++) if (c->targets[t] >= SCTargetSet && c->targets[t] < SCTargetHoldLayer) c->invert = false;
        }
        SCLayoutSetCommands(layout, (SCInput)input, &list);
    }
}

// Has some of the controls change the set and the layers.
static void addSwitches(SCLayout *layout, int sets, int layers) {
    for (int i = 0; i < 6; i++) {
        SCInput input = (SCInput)randomTo(SCInputAlways);
        SCCommandList list;
        SCLayoutGetCommands(layout, input, &list);
        if (list.count == SC_MAX_COMMANDS) list.count--;
        SCCommand c = SCCommandMake(input, (SCPressType)randomTo(SCPressTypeCount));
        int kind = layers ? randomTo(5) : 0;
        c.targets[0] = (uint8_t)(kind == 0 ? SCTargetSet + randomTo(sets) : kind == 1 ? SCTargetAddLayer + randomTo(layers) :
                                 kind == 2 ? SCTargetRemoveLayer + randomTo(layers) : SCTargetHoldLayer + randomTo(layers));
        c.targetCount = 1;
        c.toggle = randomTo(4) == 0;
        c.invert = kind > 2 && randomTo(4) == 0;
        list.commands[list.count++] = c;
        SCLayoutSetCommands(layout, input, &list);
    }
}

// As long as nobody touches anything, sets and layers stay as they are.
static void testNothingByItself(void) {
    int moved = 0, restless = 0;
    for (int round = 0; round < 250; round++) {
        SCProfile *p = randomProfile(1 + randomTo(3), 3, 8);
        for (int s = 0; s < p->setCount; s++) {
            addSwitches(&p->sets[s]->layout, p->setCount, p->sets[s]->layerCount);
            steady(&p->sets[s]->layout);
            for (int l = 0; l < p->sets[s]->layerCount; l++) {
                SCLayout with = resolved(p, s, l);
                addSwitches(&with, p->setCount, p->sets[s]->layerCount);
                steady(&with);
                SCLayerTake(p->sets[s]->layers[l], &p->sets[s]->layout, &with);
            }
        }
        SCLayout plain;
        SCLayoutSetDefaults(&plain);
        Rig r = rigWith(&plain);
        SCEngineStartProfile(r.engine, p);
        for (int state = 0; state < 5; state++) {
            r.state.buttons = 0;
            for (int i = randomTo(6); i > 0; i--) r.state.buttons |= 1u << randomTo(30);
            for (int side = 0; side < 2; side++) {
                lift(&r, side);
                if (randomTo(3)) thumb(&r, side, (randomTo(201) - 100) / 100.0, (randomTo(201) - 100) / 100.0);
                if (randomTo(3) == 0) r.state.buttons |= side ? SC_BTN_RPAD_CLICK : SC_BTN_LPAD_CLICK;
            }
            r.state.trigL = (int16_t)(randomTo(2) * randomTo(32768)); r.state.trigR = (int16_t)(randomTo(2) * randomTo(32768));
            r.state.lx = (int16_t)(randomTo(65536) - 32768); r.state.ly = (int16_t)(randomTo(65536) - 32768);
            r.state.rx = (int16_t)(randomTo(8000) - 4000); r.state.ry = (int16_t)(randomTo(8000) - 4000);
            r.motion.live = randomTo(3) != 0;
            r.motion.steer = randomTo(121) - 60; r.motion.pitch = randomTo(121) - 60; r.motion.lifting = randomTo(1001) - 500;
            for (int i = 0; i < 3; i++) r.motion.turning[i] = randomTo(1001) - 500;
            moved += changesIn(&r, 1.2) > 0;
            int changes = changesIn(&r, 0.3);
            CHECK(changes == 0);
            if (changes && ++restless <= 3) printf("... %d changes, buttons %08x, in set %d with layers %x of\n%s", changes, r.state.buttons, r.out.set, r.out.layers, writtenProfile(p));
        }
        done(&r);
        SCProfileFree(p);
    }
    CHECK(moved > 150);
}

static void change(Rig *r, const char *text) {
    SCLayout layout = layoutOf(text);
    CHECK_TEXT(gProblems.text, "");
    SCEngineSetLayout(r->engine, &layout);
    CHECK(SCLayoutEqual(SCEngineLayout(r->engine), &layout));
}

static void testLayoutChange(void) {
    Rig r = rigOf("mapY = press(toggle): y\n");
    hold(&r, SC_BTN_Y, 0.05); letGo(&r, SC_BTN_Y, 0.05);
    hold(&r, SC_BTN_A | SC_BTN_B, 0.1);
    CHECK(r.out.buttons == (SC_BTN_A | SC_BTN_B | SC_BTN_Y));
    // A is held while its command changes: it lets go of the old button and does not press
    // the new one. B and the toggled Y have nothing to do with it.
    change(&r, "mapY = press(toggle): y\n" "mapA = x\n");
    stepFor(&r, 0.1);
    CHECK(r.out.buttons == (SC_BTN_B | SC_BTN_Y) && r.seen == (SC_BTN_B | SC_BTN_Y));
    letGo(&r, SC_BTN_A, 0.05);
    CHECK(r.out.buttons == (SC_BTN_B | SC_BTN_Y));
    hold(&r, SC_BTN_A, 0.05);
    CHECK(r.out.buttons == (SC_BTN_B | SC_BTN_Y | SC_BTN_X));
    // The toggle goes with its command.
    change(&r, "");
    stepFor(&r, 0.05);
    CHECK(r.out.buttons == SC_BTN_B);
    done(&r);

    // An input that was up is ready at once.
    r = rigOf("");
    stepFor(&r, 0.05);
    change(&r, "mapL4 = lb\n");
    stepFor(&r, kReport);
    hold(&r, SC_BTN_L4, 0.02);
    CHECK(r.out.buttons == SC_BTN_LB);
    done(&r);

    // A pad with a thumb on it that becomes something else.
    r = rigOf("");
    thumb(&r, false, 0.8, 0); step(&r);
    CHECK(r.out.buttons == SC_BTN_DPAD_RIGHT);
    change(&r, "leftPad = buttonPad\n" "leftPadButtonRequiresClick = off\n");
    stepFor(&r, 0.05);
    CHECK(r.seen == 0);
    lift(&r, false); step(&r);
    thumb(&r, false, 0.8, 0); step(&r);
    CHECK(r.out.buttons == SC_BTN_B);
    done(&r);

    // A slider moved while the ball is rolling changes the speed, not the ball.
    r = rigOf("rightPadMinOutputX = 0\n" "rightPadFriction = none\n");
    double x = -0.8, y = 0;
    thumb(&r, true, x, y); step(&r);
    slide(&r, &x, &y, 3, 0, 0.2);
    lift(&r, true); stepFor(&r, 0.1);
    double before = r.out.rx;
    change(&r, "rightPadMinOutputX = 0\n" "rightPadFriction = none\n" "rightPadSensitivity = 50\n");
    step(&r);
    CHECK_NEAR(r.out.rx, before / 2, 1e-3);
    done(&r);

    // Its friction, too, is what is chosen now: "off" stops a ball that is rolling already.
    const char *frictions[] = { "none", "low", "medium", "high" };
    for (int i = 0; i < 4; i++) {
        char text[100];
        snprintf(text, sizeof(text), "rightPadFriction = %s\n", frictions[i]);
        r = rigOf(text);
        x = -0.8; y = 0;
        thumb(&r, true, x, y); step(&r);
        slide(&r, &x, &y, 4, 0, 0.2);
        lift(&r, true); stepFor(&r, 0.05);
        CHECK(r.out.rx > 0.5);
        change(&r, "rightPadFriction = off\n");
        step(&r);
        CHECK(r.out.rx == 0 && r.out.ry == 0);
        change(&r, text);
        stepFor(&r, 0.1);
        CHECK(r.out.rx == 0);           // and it does not start again by itself
        done(&r);
    }

    // Whatever is changed to whatever, at any moment: once everything is let go, nothing is
    // pressed (apart from what is meant to stay), and no value is out of range.
    for (int round = 0; round < 60; round++) {
        SCLayout layout = randomLayout(12);
        r = rigWith(&layout);
        for (int i = 0; i < 300; i++) {
            if (randomTo(40) == 0) { layout = randomLayout(12); SCEngineSetLayout(r.engine, &layout); }
            doSomething(&r);
            if (gFailures) break;
        }
        calmDown(&layout);
        SCEngineSetLayout(r.engine, &layout);
        letAllGo(&r);
        done(&r);
    }
}

static void testWithoutReports(void) {
    SCEngineOutput out;
    SCLayout layout = layoutOf("mapLGrip = press(invert): a\n");
    SCEngine *fresh = SCEngineCreate(&layout, (SCEngineOptions){ .stickDeadZone = 0.08, .tickDistance = 0.1 });
    SCEngineTick(fresh, 1, false, &out);
    CHECK(out.buttons == 0 && out.lx == 0);             // nothing is known yet
    SCEngineFree(fresh);
    Rig r = rigOf("mapB = b | long: x\n" "mapY = release: y\n");
    // A controller that only reports changes: the time still passes.
    hold(&r, SC_BTN_B, kReport);
    SCEngineTick(r.engine, r.now + 0.2, false, &out);
    CHECK(out.buttons == 0);
    SCEngineTick(r.engine, r.now + 0.45, false, &out);
    CHECK(out.buttons == SC_BTN_X);
    r.now += 0.5;
    letGo(&r, SC_BTN_B, kReport);
    hold(&r, SC_BTN_Y, kReport); letGo(&r, SC_BTN_Y, kReport);
    CHECK(r.out.buttons == SC_BTN_Y);
    SCEngineTick(r.engine, r.now + 0.2, false, &out);
    CHECK(out.buttons == 0);
    done(&r);

    // Reports that stop although they should not: a thumb on a trackpad is not believed any
    // more, buttons and sticks are left alone.
    r = rigOf("rightPad = floating\n");
    thumb(&r, true, -0.3, 0); thumb(&r, false, 0.9, 0); r.state.lx = raw(0.9);
    hold(&r, SC_BTN_A, 0.05);
    thumb(&r, true, 0.3, 0); step(&r);
    CHECK(r.out.rx > 0.9 && r.out.buttons == (SC_BTN_A | SC_BTN_DPAD_RIGHT));
    SCEngineTick(r.engine, r.now + 0.3, false, &out);
    CHECK(out.rx > 0.9);
    SCEngineTick(r.engine, r.now + 0.6, true, &out);
    CHECK(out.rx == 0 && out.buttons == SC_BTN_A && out.lx > 0.8);
    done(&r);

    // The ball neither rolls for ever without reports nor keeps the speed of a thumb.
    r = rigOf("");
    double x = -0.8, y = 0;
    thumb(&r, true, x, y); step(&r);
    slide(&r, &x, &y, 4, 0, 0.2);
    SCEngineTick(r.engine, r.now + 0.2, false, &out);
    CHECK(out.rx == 0);
    done(&r);

    // The link is lost: everything is forgotten, toggles too.
    r = rigOf("mapB = press(toggle): b\n");
    hold(&r, SC_BTN_B, 0.05);
    CHECK(r.out.buttons == SC_BTN_B);
    SCEngineReset(r.engine);
    SCEngineTick(r.engine, r.now, false, &out);
    CHECK(out.buttons == 0);
    r.state.buttons = 0;
    stepFor(&r, 0.05);
    CHECK(NOTHING(r));
    done(&r);
}

// What has to do with text, which must be the same whatever language a game has chosen.
static void testTexts(void) {
    testDefaults();
    testCommandText();
    testOldKeys();
    testOldGyroKeys();
    testRoundTrip();
    testSettingApplies();
    testPresses();
    testProfileText();
    testLayersOnTop();
    testProfileRoundTrip();
}

int main(void) {
    testTexts();
    // There "2,5" is a number and "2.5" is none.
    if (setlocale(LC_ALL, "de_DE.UTF-8")) {
        CHECK(strtod("2,5", NULL) == 2.5);
        testTexts();
        setlocale(LC_ALL, "C");
    } else printf("(no German here: the texts were read in one language only)\n");
    testAlwaysPresses();
    testSetsComeAndGo();
    testSwapSides();
    testPlainButtons();
    testLongAndDouble();
    testCommandSettings();
    testDpad();
    testTriggerOutput();
    testTriggerStyles();
    testSticks();
    testPadDpad();
    testPadButtons();
    testPadStick();
    testPadAsJoystick();
    testPadSwipes();
    testWheels();
    testFlickStick();
    testGyroButtons();
    testTilt();
    testGyroSwipes();
    testTiltAngles();
    testChords();
    testAlways();
    testSetSwitch();
    testLayerSwitch();
    testSelfHeld();
    testProfileEdit();
    testProfileStart();
    testLayoutChange();
    testRandomProfiles();
    testNothingByItself();
    testWithoutReports();
    printf("%d checks, %d failed\n", gChecks, gFailures);
    return gFailures ? 1 : 0;
}
