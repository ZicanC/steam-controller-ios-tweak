// Tests for SCLayout (what every control does, and its text form) and SCEngine (reports in,
// the game's controller out). Built and run on the Mac by `make test`.

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "SCEngine.h"
#include "SCLayout.h"
#include "SCMath.h"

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

typedef struct { char text[20000]; } Buffer;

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
    char line[1200];
    snprintf(line, sizeof(line), "%s: %s", value, problem);
    collect(context, key, line);
}

static Buffer gProblems;

// Applies "key = value" lines in one go.
static void apply(SCLayout *layout, const char *text) {
    static char copy[20000];
    const char *keys[400], *values[400];
    int count = 0;
    snprintf(copy, sizeof(copy), "%s", text);
    for (char *rest = copy, *line; (line = strsep(&rest, "\n")) != NULL; ) {
        char *equals = strstr(line, " = ");
        if (!equals) continue;
        *equals = 0;
        keys[count] = line;
        values[count++] = equals + 3;
    }
    gProblems.text[0] = 0;
    SCLayoutApplyAll(layout, keys, values, count, collectProblem, &gProblems);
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
    CHECK(strstr(problemOf("rightPad", "mouse"), "asJoystick, joystick, dpad, buttonPad, singleButton, none, floating"));
    CHECK(strstr(problemOf("rightPadCurve", "wide"), "linear, quick, gentle, soft, custom"));
    CHECK(strstr(problemOf("rightPadSensitivity", "9000"), "from 10 to 500"));
    CHECK(strstr(problemOf("rightPadSensitivity", "1.5"), "whole number"));
    CHECK(strstr(problemOf("dpadLayout", "analog"), "overlap, noOverlap"));
    CHECK_TEXT(problemOf("leftPadLayout", "analog"), "");
    CHECK(strstr(problemOf("layout", "some"), "full"));
    CHECK_TEXT(problemOf("rightPadSensitivity", ""), "");       // "key =" sets nothing

    CHECK(SCLayoutOwnsKey("MAPL4") && SCLayoutOwnsKey("rightpadsensitivity") && SCLayoutOwnsKey("padSwipeRadius"));
    CHECK(!SCLayoutOwnsKey("identity") && !SCLayoutOwnsKey("buttons") && !SCLayoutOwnsKey("dpadSensitivity") && !SCLayoutOwnsKey("mapZ"));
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

    // "layout = full": what comes with it is the whole layout.
    layout = layoutOf("mapA = b\n" "rightPad = dpad\n");
    apply(&layout, "mapB = x\n" "layout = full\n");
    CHECK_TEXT(written(&layout), "mapB = x\n");
}

static uint32_t gSeed = 1;
static int randomTo(int n) {        // 0..n-1
    gSeed = gSeed * 1103515245u + 12345u;
    return (int)((gSeed >> 16) % (uint32_t)n);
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
            uint8_t target = (uint8_t)(1 + randomTo(SCTargetCount - 1));
            bool there = false;
            for (int k = 0; k < c.targetCount; k++) there = there || c.targets[k] == target;
            if (!there || c.cycle) c.targets[c.targetCount++] = target;
        }
        c.haptics = (uint8_t)randomTo(SCHapticLevelCount);
        c.toggle = randomTo(4) == 0;
        c.invert = randomTo(4) == 0;
        if (c.type == SCPressRegular || c.type == SCPressRelease) c.interruptable = randomTo(2);
        if (c.type <= SCPressDouble) c.repeat = randomTo(3) == 0;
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

#pragma mark - A controller in the hand

typedef struct {
    SCEngine *engine;
    SCRawState state;
    double now;
    SCEngineOutput out;
    uint32_t seen;              // buttons shown since the last look
    int pulses[2];              // how many haptic pulses since then
    uint16_t longest[2];
} Rig;

static const double kReport = 1.0 / 150.0;

static void step(Rig *r);
static void look(Rig *r);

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

static void step(Rig *r) {
    r->now += kReport;
    r->state.seq++;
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

#pragma mark - Changes while playing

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
            if (randomTo(6) == 0) r.state.buttons ^= 1u << randomTo(30);
            if (randomTo(4) == 0) thumb(&r, randomTo(2), (randomTo(201) - 100) / 100.0, (randomTo(201) - 100) / 100.0);
            if (randomTo(6) == 0) { r.state.trigL = (int16_t)randomTo(32768); r.state.trigR = (int16_t)randomTo(32768); }
            if (randomTo(6) == 0) { r.state.lx = (int16_t)(randomTo(65536) - 32768); r.state.ry = (int16_t)(randomTo(65536) - 32768); }
            if (randomTo(30) == 0) r.now += randomTo(500) / 1000.0;
            step(&r);
            const float values[] = { r.out.lx, r.out.ly, r.out.rx, r.out.ry, r.out.lt, r.out.rt };
            for (int k = 0; k < 6; k++) CHECK(values[k] >= -1 && values[k] <= 1);
            CHECK(r.out.lt >= 0 && r.out.rt >= 0);
            if (gFailures) break;
        }
        // Commands that stay on by themselves are taken away; then everything is let go.
        for (int input = 0; input < SCInputCount; input++) {
            SCCommandList list;
            SCLayoutGetCommands(&layout, (SCInput)input, &list);
            for (int i = 0; i < list.count; i++) list.commands[i].toggle = list.commands[i].invert = false;
            SCLayoutSetCommands(&layout, (SCInput)input, &list);
        }
        for (int side = 0; side < 2; side++) {
            SCLayoutSetValue(&layout, side ? SCSourceRightPad : SCSourceLeftPad, SCSetFriction, randomTo(2) ? SCFrictionHigh : SCFrictionOff);
            SCLayoutSetValue(&layout, side ? SCSourceRightPad : SCSourceLeftPad, SCSetVerticalFriction, 100);
        }
        SCEngineSetLayout(r.engine, &layout);
        memset(&r.state, 0, sizeof(r.state));
        r.state.kind = SCReportStateA;
        stepFor(&r, 6.0);
        step(&r);
        CHECK(NOTHING(r) && r.out.lx == 0 && r.out.ly == 0 && r.out.rx == 0 && r.out.ry == 0 && r.out.lt == 0 && r.out.rt == 0);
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

int main(void) {
    testDefaults();
    testCommandText();
    testOldKeys();
    testRoundTrip();
    testSettingApplies();
    testPresses();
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
    testLayoutChange();
    testWithoutReports();
    printf("%d checks, %d failed\n", gChecks, gFailures);
    return gFailures ? 1 : 0;
}
