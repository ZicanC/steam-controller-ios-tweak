// Tests for SCSteamLayout: what becomes of a controller layout from Steam. The layouts in here
// were written for these tests. Built and run on the Mac by `make test`.

#include <locale.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "SCSteamLayout.h"

static int gChecks, gFailures;

#define CHECK(cond) do { \
    gChecks++; \
    if (!(cond)) { gFailures++; printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond); } \
} while (0)

#define CHECK_TEXT(a, b) do { \
    gChecks++; \
    const char *_a = (a), *_b = (b); \
    if (strcmp(_a, _b)) { gFailures++; printf("FAIL %s:%d  %.40s\n--- is\n%s--- not\n%s---\n", __FILE__, __LINE__, #a, _a, _b); } \
} while (0)

#pragma mark - Writing layouts

#define BIND(what) "binding \"" what "\" "
#define DO(type, bindings, settings) #type " { bindings { " bindings " } settings { " settings " } } "
#define PRESS(what) DO(Full_Press, BIND(what), "")
#define IN(name, activators) #name " { activators { " activators "} } "
#define GROUP(id, mode, inputs, settings) "group { id " #id " mode " mode " inputs { " inputs "} settings { " settings " } } "

typedef enum { Faces, Dpad, LTrigger, RTrigger, LStick, RStick, LPad, RPad, Gyro, Switches, PartCount } Part;
static const char *const kWhere[PartCount] = {
    "button_diamond", "dpad", "left_trigger", "right_trigger", "joystick", "right_joystick", "left_trackpad", "right_trackpad", "gyro", "switch",
};

// A layout that is no different from the tweak's defaults. (It is for a controller without
// buttons at the back: with such, saying nothing about them would mean that they do nothing.)
#define DIRECTIONS IN(dpad_north, PRESS("xinput_button DPAD_UP")) IN(dpad_south, PRESS("xinput_button DPAD_DOWN")) \
                   IN(dpad_west, PRESS("xinput_button DPAD_LEFT")) IN(dpad_east, PRESS("xinput_button DPAD_RIGHT"))
static const struct { const char *mode, *inputs, *settings; } kStandard[PartCount] = {
    [Faces] = { "four_buttons", IN(button_a, PRESS("xinput_button A, , ")) IN(button_b, PRESS("xinput_button B, , "))
                                IN(button_x, PRESS("xinput_button X, , ")) IN(button_y, PRESS("xinput_button Y, , ")), "" },
    [Dpad] = { "dpad", DIRECTIONS, "" },
    [LTrigger] = { "trigger", "", "output_trigger 1" },
    [RTrigger] = { "trigger", "", "output_trigger 2" },
    [LStick] = { "joystick_move", IN(click, PRESS("xinput_button JOYSTICK_LEFT")), "" },
    [RStick] = { "joystick_move", IN(click, PRESS("xinput_button JOYSTICK_RIGHT")), "" },
    [LPad] = { "dpad", DIRECTIONS, "requires_click 0 overlap_region 12288 deadzone 8192" },
    [RPad] = { "mouse_joystick", IN(click, PRESS("xinput_button JOYSTICK_RIGHT")), "" },
    [Gyro] = { "gyro_to_mouse", "", "" },
    [Switches] = { "switches", IN(left_bumper, PRESS("xinput_button SHOULDER_LEFT")) IN(right_bumper, PRESS("xinput_button SHOULDER_RIGHT"))
                               IN(button_escape, PRESS("xinput_button START")) IN(button_menu, PRESS("xinput_button SELECT")), "" },
};

static char gText[600000];
static const char *gHead, *gTail;       // more at the beginning and at the end of the layout
static const char *gType = "controller_ps5";

static void add(const char *text) { strncat(gText, text, sizeof(gText) - strlen(gText) - 1); }

static void addGroup(int id, const char *mode, const char *inputs, const char *settings) {
    char head[80];
    snprintf(head, sizeof(head), "\t\"group\"\n\t{ \"id\" \"%d\" \"mode\" \"", id);
    add(head); add(mode); add("\" \"inputs\" { "); add(inputs); add("} \"settings\" { "); add(settings); add(" } }\n");
}

// The standard layout with one of its groups exchanged. The groups have the numbers of their
// parts; those of the tests begin at 20.
static const char *with(int part, const char *mode, const char *inputs, const char *settings) {
    gText[0] = 0;
    add("\"controller_mappings\"\n{\n\t\"version\" \"3\"\n\t\"title\" \"A test\"\n");
    if (gType) { add("\t\"controller_type\" \""); add(gType); add("\"\n"); }
    if (gHead) add(gHead);
    for (int p = 0; p < PartCount; p++) {
        if (p == part) addGroup(p, mode, inputs, settings);
        else addGroup(p, kStandard[p].mode, kStandard[p].inputs, kStandard[p].settings);
    }
    add("\t\"preset\" { \"id\" \"0\" \"name\" \"Default\" \"group_source_bindings\" { ");
    for (int p = 0; p < PartCount; p++) {
        char line[80];
        snprintf(line, sizeof(line), "\"%d\" \"%s active\" ", p, kWhere[p]);
        add(line);
    }
    add("} }\n");
    if (gTail) add(gTail);
    add("}\n");
    return gText;
}

static const char *standard(void) { return with(-1, NULL, NULL, NULL); }

// A copy with another group for one part, whose number has two digits.
static char *instead(const char *text, Part part, int group) {
    char was[40], is[40], *copy = strdup(text);
    snprintf(was, sizeof(was), "\"%d\" \"%s active", part, kWhere[part]);
    snprintf(is, sizeof(is), "\"%d\"\"%s active", group, kWhere[part]);
    char *found = strstr(copy, was);
    CHECK(found && strlen(was) == strlen(is));
    if (found) memcpy(found, is, strlen(is));
    return copy;
}

#pragma mark - What becomes of them

typedef struct { char text[60000]; } Buffer;
static Buffer gLines, gNotes;
static SCSteamLayout *gLayout;
static char gProblem[200];

static void collect(void *context, const char *key, const char *value) {
    Buffer *b = context;
    size_t used = strlen(b->text);
    snprintf(b->text + used, sizeof(b->text) - used, "%s = %s\n", key, value);
}

static int gWrong;
static void wrong(void *context, const char *key, const char *value, const char *problem) {
    (void)context;
    gWrong++;
    printf("     %s = %s: %s\n", key, value, problem);
}

static const char *const kNoteNames[] = {
    [SCSteamKey] = "key", [SCSteamMouseButton] = "mouse", [SCSteamGameAction] = "action", [SCSteamFunction] = "function", [SCSteamMenu] = "menu",
    [SCSteamMouseRegion] = "region", [SCSteamGyroMouse] = "gyroMouse", [SCSteamCenterPad] = "centerPad", [SCSteamWheelList] = "list",
    [SCSteamChordOfSeveral] = "chord", [SCSteamTooMany] = "tooMany", [SCSteamMissing] = "missing", [SCSteamModeShift] = "shift",
    [SCSteamUnknown] = "unknown",
    [SCSteamPointerSet] = "pointer", [SCSteamBrokenOff] = "brokenOff",
    [SCSteamPadMouse] = "padMouse", [SCSteamStickMouse] = "stickMouse", [SCSteamGyroStick] = "gyroStick", [SCSteamFlickStick] = "flick",
    [SCSteamSoftPress] = "softPress",
};
_Static_assert(sizeof(kNoteNames) / sizeof(*kNoteNames) == SCSteamNoteKindCount, "one for each");

// Whether it is UTF-8 with nothing but whole characters.
static bool isWhole(const char *text) {
    for (const unsigned char *c = (const unsigned char *)text; *c; ) {
        int more = *c < 0x80 ? 0 : (*c & 0xE0) == 0xC0 ? 1 : (*c & 0xF0) == 0xE0 ? 2 : (*c & 0xF8) == 0xF0 ? 3 : -1;
        if (more < 0) return false;
        for (c++; more > 0; more--, c++) if ((*c & 0xC0) != 0x80) return false;
    }
    return true;
}

// Whatever comes out can be written and read again, and refers to nothing that is not there.
static const char *read(const char *text) {
    static const char *keys[4000], *values[4000];
    static Buffer lines;
    SCSteamLayoutFree(gLayout);
    gLines.text[0] = gNotes.text[0] = 0;
    char *exact = strdup(text);                     // (so that the sanitizer sees where it ends)
    gLayout = SCSteamLayoutRead(exact, "schinese", gProblem, sizeof(gProblem));
    free(exact);
    if (!gLayout) return "refused\n";
    SCProfileWrite(gLayout->profile, collect, &gLines);
    gWrong = 0;
    SCProfileCheck(gLayout->profile, wrong, NULL);
    lines = gLines;
    int count = 0;
    for (char *line = strtok(lines.text, "\n"); line; line = strtok(NULL, "\n")) {
        char *split = strstr(line, " = ");
        *split = 0;
        keys[count] = line;
        values[count++] = split + 3;
    }
    SCProfile *again = SCProfileCreate();
    SCProfileApplyAll(again, keys, values, count, wrong, NULL);
    CHECK(gWrong == 0);
    CHECK(SCProfileEqual(again, gLayout->profile));
    SCProfileFree(again);
    CHECK(isWhole(gLines.text) && isWhole(gLayout->title));
    int lost = 0;
    for (int i = 0; i < gLayout->noteCount; i++) {
        const SCSteamNote *n = &gLayout->notes[i];
        CHECK(isWhole(n->text) && isWhole(n->label));
        lost += SCSteamNoteIsLoss(n->kind);
        size_t used = strlen(gNotes.text);
        char place[40] = "", label[80] = "";
        if (n->layer >= 0) snprintf(place, sizeof(place), "set%d.layer%d ", n->set + 1, n->layer + 1);
        else if (n->set > 0) snprintf(place, sizeof(place), "set%d ", n->set + 1);
        if (n->label[0]) snprintf(label, sizeof(label), " (%s)", n->label);
        snprintf(gNotes.text + used, sizeof(gNotes.text) - used, "%s%s %s: %s%s\n", place, kNoteNames[n->kind],
                 n->input < SCInputCount ? SCInputName(n->input) : n->source < SCSourceCount ? SCSourceKey(n->source) : "-", n->text, label);
    }
    CHECK(gLayout->lost == lost);                   // what is counted is what is listed
    return gLines.text;
}

static bool has(const char *text, const char *line) {
    char wanted[4000];
    snprintf(wanted, sizeof(wanted), "%s\n", line);
    for (const char *at = text; (at = strstr(at, wanted)); at++) if (at == text || at[-1] == '\n') return true;
    return false;
}

#define GIVES(file, lines, notes) do { CHECK_TEXT(read(file), lines); CHECK_TEXT(gNotes.text, notes); } while (0)
// One group and what it comes to.
#define PART(part, mode, inputs, settings, lines, notes) GIVES(with(part, mode, inputs, settings), lines, notes)
#define GYRO_MOUSE "gyroMouse gyro: \n"

#pragma mark - The file

static void testStandard(void) {
    GIVES(standard(), "", GYRO_MOUSE);
    CHECK_TEXT(gLayout->title, "A test");
    CHECK(gLayout->profile->setCount == 1);
    CHECK_TEXT(gLayout->profile->sets[0]->name, "");        // Steam calls it "Default"; so does the tweak, in the player's language
    CHECK(gLayout->commands == 19 && gLayout->lost == 1);     // the gyro, which moved a mouse
}

static void testRecognition(void) {
    CHECK(SCSteamLayoutIsOne(standard()));
    CHECK(SCSteamLayoutIsOne("controller_mappings {"));
    CHECK(SCSteamLayoutIsOne("// controller_mappings of mine\n\"Controller_Mappings\"\r\n\r\n{\n"));
    CHECK(!SCSteamLayoutIsOne(""));
    CHECK(!SCSteamLayoutIsOne("rightPad = joystick\nmapA = b\n"));
    CHECK(!SCSteamLayoutIsOne("name = controller_mappings"));
    CHECK(!SCSteamLayoutIsOne("\"controller_mappings\""));
    CHECK(!SCSteamLayoutIsOne("{ \"group\" { } }"));

    CHECK_TEXT(read(""), "refused\n");
    CHECK(strstr(gProblem, "no controller layout"));
    CHECK_TEXT(read("rightPad = joystick"), "refused\n");
    CHECK_TEXT(read("\"controller_mappings\" { \"version\" \"3\" }"), "refused\n");
    CHECK(strstr(gProblem, "incomplete"));
    CHECK_TEXT(read("\"controller_mappings\" \"no block\""), "refused\n");
}

static void testSyntax(void) {
    // Comments, conditions, words without quotes, any capitals, any white space, a mark at the
    // beginning, escaped signs in a text, a key without a value.
    GIVES("\xEF\xBB\xBF// a comment { \"\n CONTROLLER_mappings{ // another }\r\n"
          "Controller_Type controller_xboxone title \"He said \\\"no\\\" \\\\ yes\\n\" [$WIN32]\n"
          "Group{ID 5 Mode FOUR_BUTTONS Inputs{Button_A{Activators{full_press{Bindings{Binding \"XInput_Button  b\"}}}}}}\n"
          "group { id 6 mode joystick_move } group { id 7 mode joystick_move }"
          "PRESET{ID 0 NAME Default Group_Source_Bindings{5 \"Button_Diamond Active\" 6 \"joystick active\" 7 \"right_joystick active\" } } } }",
          "dpad = none\nleftTrigger = none\nrightTrigger = none\nmapA = b\nmapB = none\nmapX = none\nmapY = none\nmapLB = none\nmapRB = none\nmapView = none\nmapMenu = none\n"
          "mapLStickClick = none\nmapRStickClick = none\n", "");
    CHECK_TEXT(gLayout->title, "He said \"no\" \\ yes");
}

static void testDamage(void) {
    // One that ends too early is taken as far as it goes, if that is far enough.
    const char *text = standard();
    size_t length = strlen(text);
    char *part = malloc(length + 1);
    int whole = 0;
    for (size_t n = 0; n <= length; n++) {
        memcpy(part, text, n);
        part[n] = 0;
        char *exact = strdup(part);
        SCSteamLayout *layout = SCSteamLayoutRead(exact, NULL, NULL, 0);
        SCSteamLayoutIsOne(exact);
        free(exact);
        whole += layout != NULL;
        SCSteamLayoutFree(layout);
        text = gText;
    }
    CHECK(whole > 100 && whole < 600);

    // That something may be missing is said.
    memcpy(part, standard(), length + 1);
    *strrchr(part, '}') = 0;
    CHECK_TEXT(read(part), "");
    CHECK_TEXT(gNotes.text, "brokenOff -: \n" GYRO_MOUSE);
    free(part);

    // Nested deeper than any layout is.
    gText[0] = 0;
    add("\"controller_mappings\" ");
    for (int i = 0; i < 100; i++) add("{ a ");
    CHECK_TEXT(read(gText), "refused\n");
    CHECK(strstr(gProblem, "too deeply"));
    // More ends than beginnings.
    CHECK_TEXT(read("} } } \"controller_mappings\" { } } }"), "refused\n");
}

// A long text, put together piece by piece.
#define LARGEST (4 << 20)
static char gLong[LARGEST + 2];
static size_t gLength;
static void begin(void) { gLong[gLength = 0] = 0; }
static void put(const char *format, ...) __attribute__((format(printf, 1, 2)));
static void put(const char *format, ...) {
    va_list args;
    va_start(args, format);
    int length = vsnprintf(gLong + gLength, sizeof(gLong) - gLength, format, args);
    va_end(args);
    if (gLength + (size_t)length >= LARGEST) CHECK(!"it fits");
    gLength += (size_t)length;
}

static void testSize(void) {
    // No layout has this much. (The largest public one has 170 KB.)
    begin();
    put("%s", standard());
    memset(gLong + gLength, ' ', LARGEST + 1 - gLength);
    gLong[LARGEST + 1] = 0;
    CHECK_TEXT(read(gLong), "refused\n");
    CHECK(strstr(gProblem, "too large"));
    gLong[LARGEST] = 0;
    CHECK_TEXT(read(gLong), "");

    // Many of everything that has to be found: groups, texts, what has been said already.
    clock_t start = clock();
    begin();
    put("controller_mappings { controller_type controller_ps5 localization { english { ");
    for (int i = 0; i < 40000; i++) put("t%d T%d ", i, i);
    put("} } ");
    for (int i = 0; i < 40000; i++) put("group{id %d} ", i);
    put("group { id a mode four_buttons inputs { button_a { activators { ");
    for (int i = 0; i < 20000; i++) put("Full_Press { bindings { b \"key_press K%d, #t%d\" } } ", i, 39999 - i);
    put("} } } } preset { id 0 name Default group_source_bindings { a \"button_diamond active\" ");
    for (int i = 0; i < 40000; i++) put("%d \"dpad active\" ", i);
    put("} } }");
    read(gLong);
    CHECK(gLayout && gLayout->noteCount == 1 && has(gLines.text, "mapB = none") && !strstr(gLines.text, "mapA"));
    // Thousands of inputs in a group that is there for everything: this is refused in time.
    begin();
    put("controller_mappings { group { id a mode dpad inputs { ");
    for (int i = 0; i < 40000; i++) put("dpad_north { activators { x { bindings { b \"key_press A\" } } } } ");
    put("} } preset { id 0 name Default group_source_bindings { a \"dpad active\" a \"left_trackpad active\" a \"joystick active\" a \"gyro active\" } } }");
    CHECK_TEXT(read(gLong), "refused\n");
    CHECK(strstr(gProblem, "too large"));
    // One text of a megabyte that everything is called by.
    begin();
    put("controller_mappings { title #a localization { english { a \"");
    for (int i = 0; i < 330000; i++) put("字");
    put("\" } } group { id a mode four_buttons inputs { button_a { activators { ");
    for (int i = 0; i < 20000; i++) put("Full_Press { bindings { b \"xinput_button A, #a\" } } ");
    put("} } } } preset { id 0 name Default group_source_bindings { a \"button_diamond active\" } } }");
    read(gLong);
    CHECK(gLayout && strlen(gLayout->title) == 93 && gLayout->profile->sets[0]->layout.commands[SCInputA].count == SC_MAX_COMMANDS);
    double seconds = (double)(clock() - start) / CLOCKS_PER_SEC;
    CHECK(seconds < 10);            // (it is about one; with a search through the whole file for every name it would be minutes)
    if (seconds >= 10) printf("     %.1f s\n", seconds);
}

static void testNames(void) {
#define TEXTS "localization { english { title \"The title\" set \"On foot\" both \"English\" cut \"\" } schinese { title \"标题\" both \"中文\" } } "
    gHead = TEXTS "title \"#title\" actions { Default { title \"#set\" } } ";
    // (The first title in the block counts.)
    char *text = strdup(standard());
    char *first = strstr(text, "\"A test\"");
    memcpy(first, "\"#title\"", 8);
    CHECK_TEXT(read(text), "set1 = On foot\n");
    CHECK_TEXT(gLayout->title, "标题");
    memcpy(first, "\"#both\" ", 8);
    read(text);
    CHECK_TEXT(gLayout->title, "中文");
    memcpy(first, "\"#what\" ", 8);         // a name that is not there
    read(text);
    CHECK_TEXT(gLayout->title, "");
    free(text);

    // Those of commands, cut where a character ends.
    gHead = TEXTS;
    PART(Faces, "four_buttons", IN(button_a, PRESS("xinput_button B, #both, , ")) IN(button_b, PRESS("xinput_button A,  Jump up ,icon.png"))
         IN(button_x, PRESS("xinput_button X, 一二三四五六七八九十一二三四五六七八九十")) IN(button_y, PRESS("xinput_button Y, a;b#c|d")), "",
         "mapA = press(name=中文): b\nmapB = press(name=Jump%20up): a\nmapX = press(name=一二三四五六七八九十一二三四五): x\nmapY = press(name=a%3Bb%23c%7Cd): y\n", GYRO_MOUSE);
    gHead = NULL;
    // "Default" is a name like any other further on.
    gHead = "actions { Default { title Default } Preset_2 { title Default } } ";
    gTail = "preset { id 1 name Preset_2 group_source_bindings { 0 \"button_diamond active\" } } ";
    read(standard());
    CHECK(has(gLines.text, "set2 = Default") && !has(gLines.text, "set1 = Default"));
    gHead = gTail = NULL;
}

static void testOldFiles(void) {
    // Version 1 and 2: bindings without activators, the single buttons in the preset.
    const char *old = "controller_mappings { version 2 title Old controller_type controller_steamcontroller_gordon "
        "group { id 0 mode four_buttons bindings { button_a \"xinput_button B\" button_b \"xinput_button A\" button_x \"key_press R\" } } "
        "group { id 1 mode joystick_move bindings { click \"xinput_button joystick_left\" } settings { deadzone_inner_radius 6553 } } "
        "group { id 2 mode dpad bindings { dpad_north \"xinput_button dpad_up\" dpad_south \"xinput_button dpad_down\" dpad_west \"xinput_button dpad_left\" dpad_east \"xinput_button dpad_right\" } settings { requires_click 0 } } "
        "group { id 3 mode trigger settings { output_trigger 1 } } group { id 4 mode trigger settings { output_trigger 2 } } group { id 5 mode absolute_mouse } ";
#define OLD_SOURCES "group_source_bindings { 0 \"button_diamond active\" 1 \"joystick active\" 2 \"left_trackpad active\" 3 \"left_trigger active\" 4 \"right_trigger active\" 5 \"right_trackpad active\" 2 \"dpad inactive\" } " \
        "switch_bindings { bindings { left_bumper \"xinput_button shoulder_left\" right_bumper \"xinput_button shoulder_right\" button_escape \"xinput_button start\" button_menu \"xinput_button select\" button_back_left \"xinput_button a, Jump\" } } "
    const char *lines = "leftStickDeadZoneSource = custom\nleftStickInnerDeadZone = 20\nleftPadOverlap = 14000\nleftPadDeadZone = 10000\n"
        "mapA = b\nmapB = a\nmapY = none\nmapL5 = press(name=Jump): a\nmapR5 = none\nmapRPadClick = none\n";
    char text[4000];
    snprintf(text, sizeof(text), "%s preset { id 0 name default " OLD_SOURCES " } }", old);
    GIVES(text, lines, "key X: R\npadMouse rightPad: \n");
    CHECK(gLayout->commands == 12 && gLayout->lost == 1);
    // The very first ones had no action sets.
    snprintf(text, sizeof(text), "%s " OLD_SOURCES " }", old);
    GIVES(text, lines, "key X: R\npadMouse rightPad: \n");
}

static void testControllers(void) {
    // A layout for a controller that lacks something says nothing about it.
    const char *plain = "group { id 0 mode four_buttons } group { id 1 mode switches } "
                        "preset { id 0 name Default group_source_bindings { 0 \"button_diamond active\" 1 \"switch active\" } } }";
#define FOR(type) "controller_mappings { controller_type " type " "
    char text[1000];
    static const struct { const char *type; bool dpad, rightStick, pads, upper, lower, grips; } known[] = {
        { "controller_triton", 1, 1, 1, 1, 1, 1 }, { "controller_neptune", 1, 1, 1, 1, 1, 0 }, { "controller_steamcontroller_gordon", 0, 0, 1, 0, 1, 0 },
        { "controller_ps5", 1, 1, 0, 0, 0, 0 }, { "controller_xbox360", 1, 1, 0, 0, 0, 0 }, { "controller_ps5_edge", 1, 1, 0, 1, 1, 0 },
        { "controller_of_the_future", 1, 1, 0, 0, 0, 0 },
    };
    for (size_t i = 0; i < sizeof(known) / sizeof(*known); i++) {
        snprintf(text, sizeof(text), "controller_mappings { controller_type %s %s", known[i].type, plain);
        const char *lines = read(text);
        CHECK(has(lines, "dpad = none") == known[i].dpad);
        CHECK(has(lines, "rightStick = none") == known[i].rightStick);
        CHECK(has(lines, "leftPad = none") == known[i].pads && has(lines, "rightPad = none") == known[i].pads);
        CHECK(has(lines, "mapL4 = none") == known[i].upper && has(lines, "mapR4 = none") == known[i].upper);
        CHECK(has(lines, "mapL5 = none") == known[i].lower && has(lines, "mapR5 = none") == known[i].lower);
        CHECK(has(lines, "leftStick = none") && has(lines, "mapA = none") && has(lines, "mapLB = none") && has(lines, "mapView = none"));
        CHECK(!has(lines, "mapSteam = none") && !has(lines, "mapQAM = none"));      // which no layout is ever about
    }
    // One that does not say what it is for has what it mentions.
    read("controller_mappings { group { id 0 mode joystick_move } preset { id 0 group_source_bindings { 0 \"joystick active\" 0 \"right_joystick inactive\" } } }");
    CHECK(has(gLines.text, "rightStick = none") && !has(gLines.text, "dpad = none") && !has(gLines.text, "leftPad = none"));
    gType = "controller_triton";
    GIVES(standard(), "mapL4 = none\nmapR4 = none\nmapL5 = none\nmapR5 = none\n", GYRO_MOUSE);
    gType = "controller_ps5";
    // What this controller has not got is not missed.
    read(with(Switches, "switches", IN(button_capture, PRESS("xinput_button A")) IN(button_escape, PRESS("xinput_button START")), ""));
    CHECK(!strstr(gNotes.text, "unknown") && has(gLines.text, "mapLB = none"));
    PART(Dpad, "dpad", DIRECTIONS IN(click, PRESS("xinput_button A")), "", "", GYRO_MOUSE);
}

#pragma mark - Commands

static void testButtons(void) {
    static const char *const names[][2] = {
        { "A", "a" }, { "B", "b" }, { "X", "x" }, { "Y", "y" }, { "SHOULDER_LEFT", "lb" }, { "SHOULDER_RIGHT", "rb" }, { "TRIGGER_LEFT", "lt" }, { "TRIGGER_RIGHT", "rt" },
        { "JOYSTICK_LEFT", "l3" }, { "JOYSTICK_RIGHT", "r3" }, { "DPAD_UP", "up" }, { "DPAD_DOWN", "down" }, { "DPAD_LEFT", "left" }, { "DPAD_RIGHT", "right" },
        { "START", "menu" }, { "SELECT", "view" }, { "LSTICK_UP", "leftStickUp" }, { "LSTICK_DOWN", "leftStickDown" }, { "LSTICK_LEFT", "leftStickLeft" }, { "LSTICK_RIGHT", "leftStickRight" },
        { "RSTICK_UP", "rightStickUp" }, { "RSTICK_DOWN", "rightStickDown" }, { "RSTICK_LEFT", "rightStickLeft" }, { "RSTICK_RIGHT", "rightStickRight" }, { "shoulder_left", "lb" },
    };
    for (size_t i = 0; i < sizeof(names) / sizeof(*names); i++) {
        char inputs[400], line[80];
        snprintf(inputs, sizeof(inputs), "button_back_left { activators { Full_Press { bindings { binding \"xinput_button %s, , \" } } } } ", names[i][0]);
        read(with(Switches, "switches", inputs, ""));
        snprintf(line, sizeof(line), "mapL5 = %s", names[i][1]);
        CHECK(has(gLines.text, line));
        if (!has(gLines.text, line)) printf("     %s: no '%s' in\n%s", names[i][0], line, gLines.text);
    }
    // Every button there is, each on its own place.
    PART(Switches, "switches",
         IN(left_bumper, PRESS("xinput_button A")) IN(right_bumper, PRESS("xinput_button B")) IN(button_menu, PRESS("xinput_button X")) IN(button_escape, PRESS("xinput_button Y"))
         IN(button_back_left_upper, PRESS("xinput_button DPAD_UP")) IN(button_back_right_upper, PRESS("xinput_button DPAD_DOWN"))
         IN(button_back_left, PRESS("xinput_button DPAD_LEFT")) IN(button_back_right, PRESS("xinput_button DPAD_RIGHT"))
         IN(button_leftauxcapsense, PRESS("xinput_button SELECT")) IN(button_rightauxcapsense, PRESS("xinput_button START")) IN(always_on_action, PRESS("xinput_button TRIGGER_LEFT")), "",
         "mapLB = a\nmapRB = b\nmapL4 = up\nmapR4 = down\nmapL5 = left\nmapR5 = right\nmapLGrip = view\nmapRGrip = menu\nmapView = x\nmapMenu = y\nmapAlways = lt\n", GYRO_MOUSE);
    // Several at once, one of them twice.
    PART(Faces, "four_buttons", IN(button_a, DO(Full_Press, BIND("xinput_button A") BIND("xinput_button B") BIND("xinput_button A"), ""))
         IN(button_b, PRESS("xinput_button B")) IN(button_x, PRESS("xinput_button X")) IN(button_y, PRESS("xinput_button Y")), "", "mapA = a+b\n", GYRO_MOUSE);
}

// The face buttons with A doing something else.
#define ONLY_A(activators) IN(button_a, activators) IN(button_b, PRESS("xinput_button B")) IN(button_x, PRESS("xinput_button X")) IN(button_y, PRESS("xinput_button Y"))
#define A_DOES(activators, line, notes) PART(Faces, "four_buttons", ONLY_A(activators), "", line, notes GYRO_MOUSE)

static void testPresses(void) {
    A_DOES(PRESS("xinput_button A") DO(Long_Press, BIND("xinput_button B"), "") DO(Double_Press, BIND("xinput_button X"), "")
           DO(Start_Press, BIND("xinput_button Y"), "") DO(release, BIND("xinput_button START"), ""),
           "mapA = a | long: b | double: x | start: y | release(interruptable=off): menu\n", "");
    A_DOES(DO(Long_Press, BIND("xinput_button B"), "long_press_time 750") DO(Double_Press, BIND("xinput_button X"), "double_tap_time 250")
           DO(Double_Press, BIND("xinput_button X"), "doubetap_max_duration 1 doubletap_max_duration 200"), "mapA = long(time=750): b | double(time=250): x | double(time=200): x\n", "");
    // Of what gives way to the other presses, letting go does so only where the file says it.
    A_DOES(PRESS("xinput_button A") DO(release, BIND("xinput_button START"), "interruptable 1"), "mapA = a | release: menu\n", "");
    // The rest of what a command can be told.
    A_DOES(DO(Full_Press, BIND("xinput_button A"), "toggle 1 interruptable 0 haptic_intensity 3 delay_start 120 delay_end 80"),
           "mapA = press(haptics=high interruptable=off toggle delay=120 end=80): a\n", "");
    A_DOES(DO(Full_Press, BIND("xinput_button A") BIND("xinput_button B"), "cycle 1 hold_repeats 1 repeat_rate 200"), "mapA = press(cycle repeat interval=200): a+b\n", "");
    A_DOES(DO(Full_Press, BIND("xinput_button A"), "hold_repeats 1"), "mapA = press(repeat): a\n", "");
    A_DOES(DO(Full_Press, BIND("xinput_button A"), "edge_binding_invert 1"), "mapA = press(invert): a\n", "");
    // Numbers beyond what there is, and none at all.
    A_DOES(DO(Full_Press, BIND("xinput_button A"), "hold_repeats 1 repeat_rate 5 delay_start 99999 haptic_intensity 9"), "mapA = press(haptics=high repeat interval=40 delay=2000): a\n", "");
    A_DOES(DO(Full_Press, BIND("xinput_button A"), "hold_repeats yes delay_start \"\" toggle nan haptic_intensity 1e99"), "", "");
    // A tap has no time to repeat in.
    A_DOES(DO(Start_Press, BIND("xinput_button A"), "hold_repeats 1"), "mapA = start: a\n", "");
    // A light press counts as any other, which is said once.
    PART(LTrigger, "trigger", IN(click, DO(Soft_Press, BIND("xinput_button A"), "activation_threshold 9000")) IN(edge, DO(Soft_Press, BIND("xinput_button B"), "")), "output_trigger 1",
         "mapLTSoft = b\nmapLTFull = a\n", "softPress -: \n" GYRO_MOUSE);
    // Nothing, in all the ways there are to say it.
    A_DOES("", "mapA = none\n", "");
    A_DOES(PRESS("controller_action empty_binding"), "mapA = none\n", "");
    A_DOES("Full_Press { bindings { } }", "mapA = none\n", "");
    PART(Faces, "four_buttons", IN(button_b, PRESS("xinput_button B")) IN(button_x, PRESS("xinput_button X")) IN(button_y, PRESS("xinput_button Y")), "", "mapA = none\n", GYRO_MOUSE);
    // One of the clicks and one of nothing.
    A_DOES(DO(Full_Press, BIND("xinput_button B") BIND("controller_action empty_sub_command"), ""), "mapA = b\n", "");
    // Of buttons that take turns nothing is one, too, but nothing with itself is none.
    A_DOES(DO(Full_Press, BIND("xinput_button B") BIND("controller_action empty_sub_command"), "cycle 1"), "mapA = press(cycle): b+none\n", "");
    A_DOES(DO(Full_Press, BIND("controller_action empty_binding") BIND("controller_action empty_sub_command"), "cycle 1"), "mapA = none\n", "");
    A_DOES(DO(Full_Press, BIND("xinput_button B"), "cycle 1"), "mapA = b\n", "");
}

static void testChords(void) {
    static const struct { int bit; const char *name; } bits[] = {
        { 0, "RTFull" }, { 1, "LTFull" }, { 2, "RB" }, { 3, "LB" }, { 4, "Y" }, { 5, "B" }, { 6, "X" }, { 8, "DpadUp" }, { 9, "DpadRight" }, { 10, "DpadLeft" }, { 11, "DpadDown" },
        { 12, "View" }, { 13, "Steam" }, { 14, "Menu" }, { 15, "L5" }, { 16, "R5" }, { 17, "LPadClick" }, { 18, "RPadClick" }, { 19, "LPadTouch" }, { 20, "RPadTouch" },
        { 22, "LStickClick" }, { 24, "RTSoft" }, { 25, "LTSoft" }, { 26, "RStickClick" }, { 41, "L4" }, { 42, "R4" }, { 44, "LGrip" }, { 45, "RGrip" },
        { 46, "LStickTouch" }, { 47, "RStickTouch" }, { 50, "QAM" },
    };
    for (size_t i = 0; i < sizeof(bits) / sizeof(*bits); i++) {
        char inputs[600], line[80];
        snprintf(inputs, sizeof(inputs), "button_a { activators { chord { bindings { binding \"xinput_button B\" } settings { gyro_ratchet_button_mask %llu } } } } ", 1ull << bits[i].bit);
        read(with(Faces, "four_buttons", inputs, ""));
        snprintf(line, sizeof(line), "mapA = chord(with=%s): b", bits[i].name);
        CHECK(has(gLines.text, line) || (strcmp(bits[i].name, "L4") == 0 && has(gLines.text, "mapA = chord: b")));
    }
    // Any of several, all of several, all of one; its own button does not count.
    A_DOES(DO(chord, BIND("xinput_button B"), "gyro_ratchet_button_mask 12"), "mapA = chord(with=RB): b | chord(with=LB): b\n", "");
    CHECK(gLayout->commands == 20);
    A_DOES(PRESS("xinput_button A") DO(chord, BIND("xinput_button B"), "gyro_ratchet_button_mask 12 gyro_ratchet_button_requireany_or_all 1"), "", "chord A: \n");
    CHECK(gLayout->lost == 2);
    A_DOES(DO(chord, BIND("xinput_button B"), "gyro_ratchet_button_mask 4 gyro_ratchet_button_requireany_or_all 1"), "mapA = chord(with=RB): b\n", "");
    A_DOES(DO(chord, BIND("xinput_button B"), "gyro_ratchet_button_mask 132"), "mapA = chord(with=RB): b\n", "");
    // A command that is lost is lost once, whatever goes with it.
    A_DOES(PRESS("xinput_button A") DO(chord, BIND("key_press W"), "gyro_ratchet_button_mask 12"), "", "key A: W\n");
    CHECK(gLayout->lost == 2);
    // Older files have a number.
    A_DOES(DO(chord, BIND("xinput_button B"), "chord_button 15"), "mapA = chord(with=View): b\n", "");
    A_DOES(DO(chord, BIND("xinput_button B"), "chord_button 14"), "mapA = chord(with=Menu): b\n", "");
    A_DOES(PRESS("xinput_button A") DO(chord, BIND("xinput_button B"), "chord_button 1"), "", "chord A: \n");
    A_DOES(PRESS("xinput_button A") DO(chord, BIND("xinput_button B"), ""), "", "chord A: \n");
}

static void testLosses(void) {
    // An input whose commands cannot be taken over does what it does by default.
    A_DOES(PRESS("key_press SPACE, Jump, , "), "", "key A: Space (Jump)\n");
    CHECK(gLayout->commands == 18 && gLayout->lost == 2);
    A_DOES(DO(Full_Press, BIND("key_press LEFT_CONTROL") BIND("key_press C") BIND("key_press LEFT_CONTROL"), ""), "", "key A: Left Control, C\n");
    A_DOES(DO(Full_Press, BIND("key_press LEFT_CONTROL") BIND("key_press CONTROL") BIND("key_press LEFT"), ""), "", "key A: Left Control, Control, Left\n");
    A_DOES(PRESS("mouse_button LEFT"), "", "mouse A: Left\n");
    A_DOES(PRESS("mouse_wheel SCROLL_UP"), "", "mouse A: Scroll Up\n");
    A_DOES(PRESS("game_action InGame Fire, Shoot"), "", "action A: Fire (Shoot)\n");
    A_DOES(PRESS("controller_action SHOW_KEYBOARD"), "", "function A: Show Keyboard\n");
    A_DOES(PRESS("controller_action system_key_1 f"), "", "function A: System Key 1\n");
    A_DOES(PRESS("dance"), "", "unknown A: dance\n");
    A_DOES(PRESS("xinput_button TURBO"), "", "unknown A: TURBO\n");
    A_DOES(DO(Triple_Press, BIND("xinput_button A"), ""), "", "unknown A: Triple Press\n");
    // What can be taken over is, also next to something that cannot.
    A_DOES(DO(Full_Press, BIND("xinput_button B") BIND("key_press E"), "") DO(Long_Press, BIND("key_press F"), ""), "mapA = b\n", "key A: E, F\n");
    CHECK(gLayout->commands == 19 && gLayout->lost == 2);
    // More than fits into one line.
    A_DOES(DO(Full_Press, BIND("key_press NUMPAD_MULTIPLY") BIND("key_press NUMPAD_SUBTRACT") BIND("key_press NUMPAD_DECIMAL") BIND("key_press VOLUME_DOWN") BIND("key_press MEDIA_PLAY_PAUSE")
              BIND("key_press RIGHT_BRACKET") BIND("key_press SEMICOLON"), ""), "", "key A: Numpad Multiply, Numpad Subtract, Numpad Decimal, Volume Down, Media Play Pause, …\n");
    // Names no one would write, cut where a character ends.
#define LONG_NAME "键盘上的一个很长很长的名字一二三四五六七八九十一二三四五六七八九十"
    A_DOES(DO(Full_Press, BIND("key_press " LONG_NAME) BIND("key_press A") BIND("key_press B"), ""), "", "key A: 键盘上的一个很长很长的名字一二三四五六七八九十一二三四五六七, …\n");
    A_DOES(DO(Full_Press, BIND("key_press a" LONG_NAME) BIND("key_press A") BIND("key_press B"), ""), "", "key A: A键盘上的一个很长很长的名字一二三四五六七八九十一二三四五六, …\n");
    // An input nobody knows.
    PART(Faces, "four_buttons", ONLY_A(PRESS("xinput_button A")) IN(button_z, PRESS("xinput_button B")), "", "", "unknown buttons: Button Z\n" GYRO_MOUSE);
}

#pragma mark - Sources

static void testDirections(void) {
    // Steam's own defaults are filled in, where they are others: the left pad has to be pressed.
    PART(LPad, "dpad", DIRECTIONS, "", "leftPadRequiresClick = 1\nleftPadOverlap = 14000\nleftPadDeadZone = 10000\n", GYRO_MOUSE);
    PART(LPad, "dpad", DIRECTIONS IN(edge, PRESS("xinput_button B")) IN(touch, PRESS("xinput_button X")),
         "layout 3 requires_click 0 deadzone 12000 edge_binding_radius 20000 edge_binding_invert 1 haptic_intensity_override 0",
         "leftPadHaptics = off\nleftPadLayout = crossGate\nleftPadOverlap = 14000\nleftPadDeadZone = 12000\nleftPadRingRadius = 20000\nleftPadRingInvert = 1\nmapLPadTouch = x\nmapLPadRing = b\n", GYRO_MOUSE);
    static const char *const layouts[] = { "noOverlap", NULL, "analog", "crossGate" }, *const haptics[] = { "off", "low", "medium", "high", NULL, NULL };
    for (int i = 0; i < 4; i++) {
        char settings[80], line[80];
        snprintf(settings, sizeof(settings), "layout %d", i);
        read(with(LPad, "dpad", DIRECTIONS, settings));
        snprintf(line, sizeof(line), "leftPadLayout = %s", layouts[i] ? layouts[i] : "");
        CHECK(layouts[i] ? has(gLines.text, line) : !strstr(gLines.text, "leftPadLayout"));
    }
    for (int i = 0; i < 6; i++) {
        char settings[80], line[80];
        snprintf(settings, sizeof(settings), "haptic_intensity_override %d", i);
        read(with(LPad, "dpad", DIRECTIONS, settings));
        snprintf(line, sizeof(line), "leftPadHaptics = %s", haptics[i] ? haptics[i] : "");
        CHECK(haptics[i] ? has(gLines.text, line) : !strstr(gLines.text, "leftPadHaptics"));
    }
    // The buttons of the d-pad know no gate and no pulses; a stick has no click to require.
    PART(Dpad, "dpad", DIRECTIONS, "layout 3 requires_click 1 deadzone 5000", "", GYRO_MOUSE);
    PART(LStick, "dpad", DIRECTIONS IN(click, PRESS("xinput_button A")), "analog_emulation_period 60 analog_emulation_duty_cycle_pct 40 layout 2",
         "leftStick = dpad\nleftStickLayout = analog\nleftStickOverlap = 14000\nleftStickPulseInterval = 60\nleftStickPulseShare = 40\nmapLStickClick = a\n", GYRO_MOUSE);
    // The four buttons as directions, and the other way round.
    PART(Faces, "dpad", DIRECTIONS, "", "mapA = down\nmapB = right\nmapX = left\nmapY = up\n", GYRO_MOUSE);
#define FOUR IN(button_a, PRESS("xinput_button A")) IN(button_b, PRESS("xinput_button B")) IN(button_x, PRESS("xinput_button X")) IN(button_y, PRESS("xinput_button Y"))
    PART(Faces, "disabled", IN(button_a, PRESS("xinput_button B")), "", "mapA = none\nmapB = none\nmapX = none\nmapY = none\n", GYRO_MOUSE);
    // They cannot be anything else, and then stay as they are.
    PART(Faces, "radial_menu", IN(touch_menu_button_0, PRESS("key_press 1")), "", "", "menu buttons: \n" GYRO_MOUSE);
    PART(Faces, "joystick_move", "", "", "", "unknown buttons: Joystick Move\n" GYRO_MOUSE);
    PART(Dpad, "four_buttons", FOUR, "", "dpad = buttonPad\n", GYRO_MOUSE);
    PART(RStick, "four_buttons", FOUR, "", "rightStick = dpad\nrightStickLayout = noOverlap\nrightStickOverlap = 14000\n"
         "mapRStickClick = none\nmapRStickUp = y\nmapRStickDown = a\nmapRStickLeft = x\nmapRStickRight = b\n", GYRO_MOUSE);
}

static void testPads(void) {
    PART(RPad, "four_buttons", FOUR, "button_size 15000 button_dist 21000 requires_click 0", "rightPad = buttonPad\nrightPadButtonRequiresClick = 0\nrightPadButtonRadius = 15000\nrightPadButtonDistance = 21000\n", GYRO_MOUSE);
    PART(RPad, "single_button", IN(click, PRESS("xinput_button A")) IN(touch, PRESS("xinput_button B")), "", "rightPad = singleButton\nmapRPadClick = a\nmapRPadTouch = b\n", GYRO_MOUSE);
    // A mouse is the right stick, on the left pad as well. How fast it was is another matter.
    PART(RPad, "absolute_mouse", IN(click, PRESS("xinput_button JOYSTICK_RIGHT")), "sensitivity 250 invert_y 1 rotation -10", "rightPadInvertY = 1\nrightPadRotation = -10\n", "padMouse rightPad: \n" GYRO_MOUSE);
    PART(LPad, "absolute_mouse", "", "trackball 0", "leftPad = asJoystick\nleftPadOutput = right\nleftPadFriction = off\nmapLPadClick = none\n", "padMouse leftPad: \n" GYRO_MOUSE);
    PART(LPad, "mouse_joystick", "", "output_joystick 0 sensitivity 150 mousejoystick_precision 40 mousejoystick_deadzone_x 5000 mousejoystick_deadzone_y 6000 friction 3 friction_vert_scale 50 "
         "edge_spin_radius 20000 edge_spin_velocity 600 mouse_dampening_trigger 1 mouse_trigger_clamp_amount 40 mouse_move_threshold 900 sensitivity_vert_scale 70 haptic_intensity 2 custom_curve_exponent 100",
         "leftPad = asJoystick\nleftPadCurve = custom\nleftPadCurveExponent = 200\nleftPadSlideHaptics = medium\nleftPadSensitivity = 150\nleftPadVerticalScale = 70\nleftPadPrecision = 40\nleftPadMoveThreshold = 900\n"
         "leftPadMinOutputX = 5000\nleftPadMinOutputY = 6000\nleftPadFriction = high\nleftPadVerticalFriction = 50\nleftPadEdgeSpin = 60\nleftPadEdgeRadius = 20000\nleftPadDampening = right\nleftPadDampeningAmount = 40\nmapLPadClick = none\n", GYRO_MOUSE);
    PART(LPad, "joystick_move", "", "adaptive_centering 1 output_joystick 1", "leftPad = joystick\nleftPadOutput = right\nleftPadFloating = 1\nmapLPadClick = none\n", GYRO_MOUSE);
    PART(LPad, "joystick_mouse", "", "", "leftPad = joystick\nleftPadOutput = right\nmapLPadClick = none\n", "padMouse leftPad: \n" GYRO_MOUSE);
    // A wheel, whose senses can be exchanged, and one with a list of commands.
#define WHEEL IN(scroll_clockwise, PRESS("xinput_button A")) IN(scroll_counterclockwise, PRESS("xinput_button B"))
    PART(RPad, "scrollwheel", WHEEL, "scroll_type 2", "rightPad = wheel\nrightPadWheelMotion = vertical\nmapRPadClockwise = a\nmapRPadCounterclockwise = b\n", GYRO_MOUSE);
    PART(RPad, "scrollwheel", WHEEL, "scroll_invert 1", "rightPad = wheel\nmapRPadClockwise = b\nmapRPadCounterclockwise = a\n", GYRO_MOUSE);
    PART(RPad, "scrollwheel", IN(scroll_wheel_list_0, PRESS("xinput_button A")) IN(scroll_wheel_list_1, PRESS("xinput_button B")) IN(click, PRESS("xinput_button Y")), "",
         "rightPad = wheel\nmapRPadClick = y\nmapRPadClockwise = none\nmapRPadCounterclockwise = none\n", "list rightPad: \n" GYRO_MOUSE);
    CHECK(gLayout->lost == 2);                      // the list, and the gyro
    // With nothing but such a list it would be dead.
    PART(RPad, "scrollwheel", IN(scroll_wheel_list_0, PRESS("xinput_button A")) IN(scroll_wheel_list_1, ""), "", "", "list rightPad: \n" GYRO_MOUSE);
    CHECK(gLayout->lost == 2);
    // Swipes, and how far one is.
    PART(RPad, "2dscroll", DIRECTIONS, "sensitivity 200", "rightPad = swipe\nrightPadSwipeDistance = 4500\n", GYRO_MOUSE);
    PART(RPad, "disabled", IN(click, PRESS("xinput_button A")), "", "rightPad = none\n", GYRO_MOUSE);
    PART(LPad, "", "", "", "leftPad = none\n", GYRO_MOUSE);
    // A group that does not say its mode, not even with an empty word.
    gTail = "group { id 20 settings { custom_curve_exponent 100 hold_repeats 1 } } ";
    static const Part parts[] = { Faces, Dpad, LTrigger, LStick, RPad, Gyro, Switches };
    for (size_t i = 0; i < sizeof(parts) / sizeof(*parts); i++) {
        char *text = instead(standard(), parts[i], 20);
        CHECK(strcmp(read(text), "refused\n") != 0 && gLayout->profile->sets[0]->layout.behavior[SCSourceRightPad] == (parts[i] == RPad ? SCBehaviorNone : SCBehaviorAsJoystick));
        free(text);
    }
    gTail = NULL;
}

static void testSticks(void) {
    PART(LStick, "joystick_move", IN(click, PRESS("xinput_button JOYSTICK_LEFT")) IN(edge, PRESS("xinput_button A")),
         "curve_exponent 2 output_joystick 1 output_axis 1 invert_x 1 rotation 5 deadzone_enable_type 2 deadzone_inner_radius 3277 deadzone_outer_radius 29490 deadzone_shape 2 anti_deadzone 3000 "
         "anti_deadzone_buffer 400 sensitivity_horiz_scale 80 sensitivity_vert_scale 60 acceleration_axis_style 0 edge_binding_radius 28000",
         "leftStickRingRadius = 28000\nleftStickOutput = right\nleftStickAxis = horizontal\nleftStickCurve = gentle\nleftStickCurveStyle = perAxis\nleftStickScaleX = 80\nleftStickScaleY = 60\n"
         "leftStickInvertX = 1\nleftStickRotation = 5\nleftStickDeadZoneSource = custom\nleftStickInnerDeadZone = 10\nleftStickOuterDeadZone = 90\nleftStickDeadZoneShape = square\nleftStickAntiDeadZone = 3000\n"
         "leftStickAntiDeadZoneBuffer = 400\nmapLStickRing = a\n", GYRO_MOUSE);
    // Older files give radii without saying that they count.
#define L3 IN(click, PRESS("xinput_button JOYSTICK_LEFT"))
    PART(LStick, "joystick_move", L3, "deadzone_inner_radius 6554", "leftStickDeadZoneSource = custom\nleftStickInnerDeadZone = 20\n", GYRO_MOUSE);
    PART(LStick, "joystick_move", L3, "deadzone 6554", "leftStickDeadZoneSource = custom\nleftStickInnerDeadZone = 20\n", GYRO_MOUSE);
    PART(LStick, "joystick_move", L3, "deadzone_inner_radius 6554 deadzone 9830", "leftStickDeadZoneSource = custom\nleftStickInnerDeadZone = 20\n", GYRO_MOUSE);
    PART(LStick, "joystick_move", L3, "deadzone_enable_type 0 deadzone_inner_radius 6554", "leftStickDeadZoneSource = none\nleftStickInnerDeadZone = 20\n", GYRO_MOUSE);
    static const struct { const char *settings, *lines; } curves[] = {
        { "curve_exponent 0", "" }, { "curve_exponent 1", "leftStickCurve = quick\n" }, { "curve_exponent 3", "leftStickCurve = soft\n" },
        { "curve_exponent 4", "leftStickCurve = custom\nleftStickCurveExponent = 400\n" }, { "curve_exponent 5 custom_curve_exponent 100", "leftStickCurve = custom\nleftStickCurveExponent = 200\n" },
        { "curve_exponent 5 custom_curve_exponent 200", "" }, { "custom_curve_exponent 100", "" }, { "sensitivity 60", "leftStickScaleX = 60\nleftStickScaleY = 60\n" }, { "sensitivity 150", "" },
    };
    for (size_t i = 0; i < sizeof(curves) / sizeof(*curves); i++) PART(LStick, "joystick_move", L3, curves[i].settings, curves[i].lines, GYRO_MOUSE);
    // A mouse on a stick is the right stick, in each of the ways to say so.
    PART(LStick, "joystick_mouse", L3, "output_joystick 2", "leftStickOutput = right\n", "stickMouse leftStick: \n" GYRO_MOUSE);
    PART(LStick, "joystick_move", L3, "output_joystick 2", "leftStickOutput = right\n", "stickMouse leftStick: \n" GYRO_MOUSE);
    PART(RStick, "joystick_to_camera_angles", IN(click, PRESS("xinput_button JOYSTICK_RIGHT")), "", "", "stickMouse rightStick: \n" GYRO_MOUSE);
    PART(RStick, "flickstick", IN(click, PRESS("xinput_button JOYSTICK_RIGHT")), "deadzone_inner_radius 90 flickstick_sweep_sensitivity 80",
         "rightStick = flickStick\nrightStickFlickRadius = 29490\nrightStickFlickSensitivity = 80\n", "flick rightStick: \n" GYRO_MOUSE);
}

static void testTriggers(void) {
    PART(LTrigger, "trigger", IN(click, PRESS("xinput_button TRIGGER_LEFT")) IN(edge, PRESS("xinput_button A")), "", "leftTriggerOutput = off\nmapLTSoft = a\nmapLTFull = lt\n", GYRO_MOUSE);
    PART(RTrigger, "trigger", "", "output_trigger 1 edge_binding_radius 5000 adaptive_threshold 0 deadzone_inner_radius 2000 deadzone_outer_radius 30000 curve_exponent 1",
         "rightTriggerStyle = simple\nrightTriggerThreshold = 5000\nrightTriggerOutput = left\nrightTriggerRangeStart = 2000\nrightTriggerRangeEnd = 30000\nrightTriggerCurve = quick\n", GYRO_MOUSE);
    PART(LTrigger, "trigger", IN(edge, PRESS("xinput_button A")), "output_trigger 1 hold_repeats 1 hold_repeat_inverval 250", "leftTriggerRepeat = 1\nleftTriggerRepeatInterval = 250\nmapLTSoft = a\n", GYRO_MOUSE);
    static const char *const styles[] = { "simple", NULL, "hipAggressive", "hipNormal", "hipRelaxed", "hipExclusive" };
    for (int i = 0; i < 6; i++) {
        char settings[80], line[80];
        snprintf(settings, sizeof(settings), "output_trigger 1 adaptive_threshold %d", i);
        read(with(LTrigger, "trigger", "", settings));
        snprintf(line, sizeof(line), "leftTriggerStyle = %s", styles[i] ? styles[i] : "");
        CHECK(styles[i] ? has(gLines.text, line) : !strstr(gLines.text, "leftTriggerStyle"));
    }
    // A trigger that only pressed keys is the game's again.
    PART(LTrigger, "trigger", IN(edge, PRESS("mouse_button RIGHT")), "", "", "mouse LTSoft: Right\n" GYRO_MOUSE);
}

static void testGyro(void) {
    // It is left alone unless the file wants it to push a stick.
    PART(Gyro, "gyro_to_camera_angles", "", "gyro_ratchet_button_mask 1", "", GYRO_MOUSE);
    PART(Gyro, "disabled", "", "", "", "");
    PART(Gyro, "dpad", "", "requires_click 0", "", "");                     // what Steam writes for none
    PART(Gyro, "dpad", IN(dpad_north, PRESS("key_press W")), "", "", "key GyroUp: W\n");
    PART(Gyro, "gyro_to_joystick", "", "gyro_ratchet_button_mask 65536 output_joystick 0", "gyro = camera\ngyroCameraOutput = left\ngyroButtons = R5\n", "gyroStick gyro: \n");
    PART(Gyro, "gyro_to_joystick", "", "gyro_ratchet_button_mask 0", "gyro = camera\ngyroEnable = always\n", "gyroStick gyro: \n");
    // Without a word about it: Steam's own choice.
#define EITHER "gyroButtons = RStickTouch+RPadTouch\n"
    PART(Gyro, "gyro_to_joystick", "", "", "gyro = camera\n" EITHER, "gyroStick gyro: \n");
    PART(Gyro, "gyro_to_joystick", "", "gyro_ratchet_button_mask 2199023255560 gyro_button_invert 2 gyro_ratchet_button_requireany_or_all 1 gyro_to_2d_conversion_style 5",
         "gyro = camera\ngyroEnable = toggle\ngyroButtons = LB+L4\ngyroButtonsNeeded = all\ngyroSteer = world\n", "gyroStick gyro: \n");
    PART(Gyro, "mouse_joystick", "", "gyro_button 7 gyro_button_invert 0 gyro_axis 1", "gyro = camera\ngyroEnable = release\ngyroButtons = R5\ngyroSteer = roll\n", "gyroStick gyro: \n");
    PART(Gyro, "gyro_to_joystick", "", "gyro_button 23", "gyro = camera\n" EITHER, "gyroStick gyro: \n");
    PART(Gyro, "gyro_to_joystick_deflection", "", "output_axis 1 invert_x 1 gyro_button 0", "gyro = tilt\ngyroInvertX = 1\ngyroEnable = always\n", "gyroStick gyro: \n");
    PART(Gyro, "dpad", DIRECTIONS, "gyro_button 5", "gyro = dpad\ngyroOverlap = 14000\ngyroButtons = RB\n", "");
    PART(Gyro, "2dscroll", DIRECTIONS, "gyro_ratchet_button_mask 4", "gyro = swipe\ngyroButtons = RB\n", "");
}

static void testWhatThereIsNot(void) {
    PART(RPad, "touch_menu", IN(touch_menu_button_0, PRESS("key_press 1")), "", "", "menu rightPad: \n" GYRO_MOUSE);
    PART(LPad, "radial_menu", "", "", "", "menu leftPad: \n" GYRO_MOUSE);
    PART(LPad, "reference", "", "", "", "menu leftPad: \n" GYRO_MOUSE);
    PART(LPad, "mouse_region", "", "", "", "region leftPad: \n" GYRO_MOUSE);
    PART(LPad, "telepathy", "", "", "", "unknown leftPad: Telepathy\n" GYRO_MOUSE);
    // A pad whose commands were all keys goes on being what it is. One of which something
    // is left is that, and the rest of it does what it does by default.
#define KEYS IN(dpad_north, PRESS("key_press W")) IN(dpad_south, PRESS("key_press S"))
    PART(RPad, "dpad", KEYS, "", "", "key RPadUp: W\nkey RPadDown: S\n" GYRO_MOUSE);
    PART(LStick, "dpad", KEYS, "", "", "key LStickUp: W\nkey LStickDown: S\n" GYRO_MOUSE);
    read(with(RPad, "dpad", KEYS IN(dpad_west, PRESS("xinput_button X")), ""));
    CHECK(has(gLines.text, "rightPad = dpad") && has(gLines.text, "mapRPadLeft = x") && has(gLines.text, "mapRPadRight = none") && !strstr(gLines.text, "mapRPadUp"));
    // Names share a line. Different things that are missing, or that there are too many of, do not.
    A_DOES(PRESS("controller_action CHANGE_PRESET 9 0 0") DO(Long_Press, BIND("controller_action add_layer 9 0 0"), "") DO(Double_Press, BIND("controller_action CHANGE_PRESET 8 0 0"), "")
           DO(Start_Press, BIND("mode_shift left_trackpad 77") BIND("mode_shift gyro 77"), ""),
           "", "missing A: set\nmissing A: layer\nmissing A: left_trackpad, gyro\n");
    // An action of the game's own on a whole part. One that moves something anyway goes on doing so.
    static const struct { Part part; const char *mode, *lines, *notes; } played[] = {
        { LTrigger, "trigger", "", "action leftTrigger: Throttle\n" GYRO_MOUSE },
        { LStick, "joystick_move", "mapLStickClick = none\n", GYRO_MOUSE },
        { RPad, "absolute_mouse", "mapRPadClick = none\n", "padMouse rightPad: \n" GYRO_MOUSE },
        { LPad, "single_button", "", "action leftPad: Throttle\n" GYRO_MOUSE },
    };
    for (size_t i = 0; i < sizeof(played) / sizeof(*played); i++) {
        char group[200];
        snprintf(group, sizeof(group), "group { id 20 mode %s gameactions { Driving Throttle } } ", played[i].mode);
        gTail = group;
        char *text = instead(standard(), played[i].part, 20);
        GIVES(text, played[i].lines, played[i].notes);
        free(text);
    }
    gTail = NULL;
}

static void testPointer(void) {
    // Steam can change the set by itself, when the mouse pointer comes and goes.
    gTail = "preset { id 1 name Menu group_source_bindings { 9 \"switch active\" } } settings { action_set_trigger_cursor_show 2 action_set_trigger_cursor_hide 1 } ";
    read(standard());
    CHECK(has(gNotes.text, "pointer -: ") && gLayout->lost == 2);
    static const char *const none[] = { "0", "32767", "3", "-1", "yes" };
    for (size_t i = 0; i < sizeof(none) / sizeof(*none); i++) {
        char tail[200];
        snprintf(tail, sizeof(tail), "preset { id 1 name Menu group_source_bindings { } } settings { action_set_trigger_cursor_show %s action_set_trigger_cursor_hide %s } ", none[i], none[i]);
        gTail = tail;
        read(standard());
        CHECK(!strstr(gNotes.text, "pointer"));
    }
    gTail = NULL;
}

#pragma mark - Sets and layers

// More presets than the first, which can be on `extra` groups.
static const char *more(const char *extra, const char *presets, const char *actions, const char *layers) {
    static char head[20000];
    snprintf(head, sizeof(head), "actions { Default { title Default } %s } action_layers { %s } ", actions, layers);
    static char tail[60000];
    snprintf(tail, sizeof(tail), "%s %s", extra, presets);
    gHead = head;
    gTail = tail;
    return standard();
}

static void testSets(void) {
#define ALL_BUT(more) " 1 \"dpad active\" 2 \"left_trigger active\" 3 \"right_trigger active\" 4 \"joystick active\" 5 \"right_joystick active\" 6 \"left_trackpad active\" 7 \"right_trackpad active\" 8 \"gyro active\" " more
    GIVES(more(GROUP(20, "switches", IN(left_bumper, PRESS("controller_action CHANGE_PRESET 1 0 0, Back, , ")) IN(right_bumper, PRESS("controller_action CHANGE_PRESET 32766 1 1"))
                     IN(button_escape, PRESS("controller_action CHANGE_PRESET 32765 1 1")) IN(button_menu, PRESS("controller_action CHANGE_PRESET 32767 1 1")), ""),
               "preset { id 4 name Car group_source_bindings { 0 \"button_diamond active\"" ALL_BUT("20 \"switch active\"") " } } "
               "preset { id 7 name Boat group_source_bindings { 0 \"button_diamond active\"" ALL_BUT("9 \"switch active\"") " } } ", "Car { title Driving } Boat { title \"\" }", ""),
          "set2 = Driving\nset2.mapLB = press(name=Back): set1\nset2.mapRB = set3\nset2.mapView = none\nset2.mapMenu = set1\nset3 = Boat\n", GYRO_MOUSE);
    CHECK(gLayout->profile->setCount == 3);
    // Without a title it has the name the file goes by, unless that is one of Steam's numbers.
    read(more("", "preset { id 1 name Boat group_source_bindings { } } preset { id 2 name Preset_1000001 group_source_bindings { } } "
              "preset { id 3 name Aim group_source_bindings { } } preset { id 4 name Preset_1000002 group_source_bindings { } } ", "Boat { title \"#nowhere\" } Preset_1000001 { }",
              "Aim { parent_set_name Boat } Preset_1000002 { parent_set_name Boat } "));
    CHECK(has(gLines.text, "set2 = Boat") && has(gLines.text, "set3 = -") && has(gLines.text, "set2.layer1 = Aim") && has(gLines.text, "set2.layer2 = -"));
    // Counted by their place in the file, not by their ids; and what is not there.
    read(more(GROUP(20, "switches", IN(left_bumper, PRESS("controller_action CHANGE_PRESET 3 0 0")) IN(right_bumper, PRESS("controller_action CHANGE_PRESET 9 0 0"))
                    IN(button_escape, PRESS("controller_action hold_layer 1 0 0")) IN(button_menu, PRESS("controller_action CHANGE_PRESET")), ""),
              "preset { id 4 name Car group_source_bindings { 20 \"switch active\" } } preset { id 7 name Boat group_source_bindings { 9 \"switch active\" } } ", "", ""));
    CHECK(has(gLines.text, "set2.mapLB = set3") && !strstr(gLines.text, "set2.mapRB") && !strstr(gLines.text, "set2.mapMenu"));
    CHECK(has(gNotes.text, "set2 missing RB: set") && has(gNotes.text, "set2 missing Menu: layer") && has(gNotes.text, "set2 missing View: set"));
    // In an empty set nothing does anything.
    read(more("", "preset { id 1 name Rest group_source_bindings { } } ", "Rest { title Rest }", ""));
    CHECK_TEXT(gLines.text, "set2 = Rest\nset2.dpad = none\nset2.leftTrigger = none\nset2.rightTrigger = none\nset2.leftStick = none\nset2.rightStick = none\n"
               "set2.mapA = none\nset2.mapB = none\nset2.mapX = none\nset2.mapY = none\nset2.mapLB = none\nset2.mapRB = none\nset2.mapView = none\nset2.mapMenu = none\n");
    // The only set has no next one.
    gHead = gTail = NULL;
    A_DOES(PRESS("controller_action CHANGE_PRESET 32766 0 0"), "mapA = none\n", "");
}

static void testLayers(void) {
#define ON_LAYER "layer 1"
    const char *layers = "Aim { title Aiming set_layer 1 parent_set_name Default } ";
    // Only what it mentions.
    GIVES(more(GROUP(20, "four_buttons", IN(button_a, PRESS("xinput_button Y")) IN(button_b, PRESS("controller_action empty_binding")) IN(button_x, ""), ON_LAYER)
               GROUP(21, "switches", IN(button_back_left, PRESS("controller_action remove_layer 2 0 0")) IN(button_back_right, PRESS("controller_action add_layer 2 0 0"))
                                     IN(button_back_left_upper, PRESS("controller_action hold_layer 2 0 0")), ON_LAYER)
               GROUP(22, "joystick_move", "", ON_LAYER " sensitivity_horiz_scale 40") GROUP(23, "trigger", "", ON_LAYER),
               "preset { id 1 name Aim group_source_bindings { 20 \"button_diamond active\" 21 \"switch active\" 22 \"right_joystick active\" 23 \"left_trigger active\" } } ", "", layers),
          "layer1 = Aiming\nlayer1.rightStickScaleX = 40\nlayer1.mapA = y\nlayer1.mapB = none\nlayer1.mapL4 = holdLayer1\nlayer1.mapL5 = removeLayer1\nlayer1.mapR5 = addLayer1\n", GYRO_MOUSE);
    // Another mode starts afresh, as Steam has it by default; or the source is off.
    GIVES(more(GROUP(20, "dpad", IN(dpad_north, PRESS("xinput_button A")), ON_LAYER) GROUP(21, "disabled", "", ON_LAYER),
               "preset { id 1 name Aim group_source_bindings { 20 \"right_trackpad active\" 21 \"gyro active\" } } ", "", layers),
          "layer1 = Aiming\nlayer1.rightPad = dpad\nlayer1.rightPadRequiresClick = 1\nlayer1.rightPadOverlap = 14000\nlayer1.rightPadDeadZone = 10000\nlayer1.gyro = none\n"
          "layer1.mapRPadUp = a\nlayer1.mapRPadDown = none\nlayer1.mapRPadLeft = none\nlayer1.mapRPadRight = none\n", GYRO_MOUSE);
    // The face buttons as well.
    GIVES(more(GROUP(20, "disabled", "", ON_LAYER), "preset { id 1 name Aim group_source_bindings { 20 \"button_diamond active\" } } ", "", layers),
          "layer1 = Aiming\nlayer1.mapA = none\nlayer1.mapB = none\nlayer1.mapX = none\nlayer1.mapY = none\n", GYRO_MOUSE);
    GIVES(more(GROUP(20, "dpad", IN(dpad_north, PRESS("xinput_button DPAD_UP")) IN(dpad_east, PRESS("key_press E")), ON_LAYER),
               "preset { id 1 name Aim group_source_bindings { 20 \"button_diamond active\" } } ", "", layers),
          "layer1 = Aiming\nlayer1.mapA = none\nlayer1.mapX = none\nlayer1.mapY = up\n", GYRO_MOUSE "set1.layer1 key B: E\n");
    // One that does not say its mode has that of the set.
    GIVES(more("group { id 20 settings { sensitivity_horiz_scale 40 } } group { id 21 inputs { " IN(button_a, PRESS("xinput_button B")) "} } ",
               "preset { id 1 name Aim group_source_bindings { 20 \"joystick active\" 21 \"button_diamond active\" } } ", "", layers),
          "layer1 = Aiming\nlayer1.leftStickScaleX = 40\nlayer1.mapA = b\n", GYRO_MOUSE);
    // What cannot be taken over stays as it is in the set.
    GIVES(more(GROUP(20, "four_buttons", IN(button_a, PRESS("key_press E, Use")), ON_LAYER) GROUP(21, "touch_menu", "", ON_LAYER) GROUP(22, "scrollwheel", IN(scroll_clockwise, PRESS("mouse_wheel SCROLL_UP")), ON_LAYER),
               "preset { id 1 name Aim group_source_bindings { 20 \"button_diamond active\" 21 \"left_trackpad active\" 22 \"right_trackpad active\" } } ", "", layers),
          "layer1 = Aiming\n", GYRO_MOUSE "set1.layer1 key A: E (Use)\nset1.layer1 menu leftPad: \nset1.layer1 mouse RPadClockwise: Scroll Up\n");
    // Layers of another set, and one of a set that is not there.
    GIVES(more("", "preset { id 1 name Car group_source_bindings { 0 \"button_diamond active\"" ALL_BUT("9 \"switch active\"") " } } "
               "preset { id 2 name One group_source_bindings { } } preset { id 3 name Two group_source_bindings { } } ", "Car { title Driving }",
               "One { title First parent_set_name Car } Two { title Second parent_set_name Nowhere } "),
          "set2 = Driving\nset2.layer1 = First\n", "missing -: layer (Second)\n" GYRO_MOUSE);
    // Each of those is named.
    GIVES(more("", "preset { id 2 name One group_source_bindings { } } preset { id 3 name Two group_source_bindings { } } ", "",
               "One { title First parent_set_name Nowhere } Two { title Second parent_set_name Nowhere } "), "", "missing -: layer (First)\nmissing -: layer (Second)\n" GYRO_MOUSE);
    // The touchpad of a PlayStation controller, in the layer only.
    GIVES(more(GROUP(20, "single_button", IN(click, PRESS("xinput_button A")), ON_LAYER), "preset { id 1 name Aim group_source_bindings { 20 \"center_trackpad active\" } } ", "", layers),
          "layer1 = Aiming\n", GYRO_MOUSE "set1.layer1 centerPad -: \n");
    gHead = gTail = NULL;
}

// A part that a layer has in the mode it has in the set, and what that makes of the layer.
static const char *both(Part part, const char *mode, const char *inputs, const char *settings, const char *layerInputs, const char *layerSettings) {
    static char tail[4000];
    snprintf(tail, sizeof(tail), "group { id 20 mode %s inputs { %s } settings { %s %s } } preset { id 1 name Aim group_source_bindings { 20 \"%s active\" } } ",
             mode, layerInputs, ON_LAYER, layerSettings, kWhere[part]);
    gHead = "action_layers { Aim { parent_set_name Default } } ";
    gTail = tail;
    const char *lines = read(with(part, mode, inputs, settings));
    gHead = gTail = NULL;
    const char *layer = strstr(lines, "layer1 = Aim\n");
    return layer ? layer + strlen("layer1 = Aim\n") : lines;
}

static void testChangedSettings(void) {
    // Settings that count only together: those of the layer with those of the set.
    CHECK_TEXT(both(Gyro, "gyro_to_joystick", "", "gyro_ratchet_button_mask 0", "", "gyro_ratchet_button_mask 65536"), "layer1.gyroEnable = hold\nlayer1.gyroButtons = R5\n");
    CHECK_TEXT(both(Gyro, "gyro_to_joystick", "", "gyro_ratchet_button_mask 65536", "", "gyro_ratchet_button_mask 0"), "layer1.gyroEnable = always\n");
    CHECK_TEXT(both(Gyro, "gyro_to_joystick", "", "gyro_ratchet_button_mask 65536", "", "invert_x 1"), "layer1.gyroInvertX = 1\n");
    CHECK_TEXT(both(Gyro, "gyro_to_joystick", "", "gyro_ratchet_button_mask 65536", "", "gyro_button 5"), "layer1.gyroButtons = RB\n");
    CHECK_TEXT(both(LStick, "joystick_move", L3, "sensitivity 50", "", "sensitivity 100"), "layer1.leftStickScaleX = 100\nlayer1.leftStickScaleY = 100\n");
    CHECK_TEXT(both(LStick, "joystick_move", L3, "sensitivity_horiz_scale 50 sensitivity 50", "", "sensitivity 80"), "layer1.leftStickScaleX = 40\nlayer1.leftStickScaleY = 80\n");
    CHECK_TEXT(both(LStick, "joystick_move", L3, "sensitivity 50", "", "sensitivity_horiz_scale 40"), "layer1.leftStickScaleX = 20\n");
    CHECK_TEXT(both(LStick, "joystick_move", L3, "curve_exponent 5 custom_curve_exponent 100", "", "custom_curve_exponent 400"), "layer1.leftStickCurveExponent = 50\n");
    CHECK_TEXT(both(LStick, "joystick_move", L3, "custom_curve_exponent 100", "", "curve_exponent 5"), "layer1.leftStickCurve = custom\nlayer1.leftStickCurveExponent = 200\n");
    CHECK_TEXT(both(LStick, "joystick_move", L3, "deadzone_enable_type 0", "", "deadzone_inner_radius 6554"), "layer1.leftStickDeadZoneSource = none\nlayer1.leftStickInnerDeadZone = 20\n");
    CHECK_TEXT(both(RPad, "mouse_joystick", "", "trackball 0", "", "trackball 1"), "layer1.rightPadFriction = medium\n");
    CHECK_TEXT(both(RPad, "mouse_joystick", "", "trackball 0", "", "friction 3"), "layer1.rightPadFriction = off\n");     // (without the trackball there is nothing to brake)
    // What the set has and the layer does not mention stays; Steam's defaults do not come in again.
    CHECK_TEXT(both(LPad, "dpad", DIRECTIONS, "requires_click 0", "", "deadzone 5000"), "layer1.leftPadDeadZone = 5000\n");
    CHECK_TEXT(both(LTrigger, "trigger", "", "output_trigger 1 edge_binding_radius 5000", "", "adaptive_threshold 0"), "layer1.leftTriggerStyle = simple\n");
    CHECK_TEXT(both(LStick, "joystick_mouse", L3, "", "", "invert_y 1"), "layer1.leftStickInvertY = 1\n");
    CHECK_TEXT(both(LStick, "joystick_mouse", L3, "", "", ""), "");
    // What it does mention is its own, also where the set says the same: another layer may not.
    CHECK_TEXT(both(LStick, "joystick_move", L3, "sensitivity_horiz_scale 40", "", "sensitivity_horiz_scale 40"), "layer1.leftStickScaleX = 40\n");
    CHECK_TEXT(both(Gyro, "gyro_to_joystick", "", "gyro_ratchet_button_mask 65536", "", "gyro_ratchet_button_mask 65536"), "layer1.gyroButtons = R5\n");

    // The settings that are about the commands of a group.
    CHECK_TEXT(both(Faces, "four_buttons", FOUR, "hold_repeats 1 hold_repeat_inverval 200", IN(button_a, PRESS("xinput_button Y")), ""), "layer1.mapA = press(repeat interval=200): y\n");
    CHECK_TEXT(both(Faces, "four_buttons", FOUR, "hold_repeats 1 hold_repeat_inverval 200", IN(button_a, PRESS("xinput_button Y")), "hold_repeat_inverval 300"),
               "layer1.mapA = press(repeat interval=300): y\nlayer1.mapB = press(repeat interval=300): b\nlayer1.mapX = press(repeat interval=300): x\nlayer1.mapY = press(repeat interval=300): y\n");
    CHECK_TEXT(both(Faces, "four_buttons", IN(button_a, PRESS("xinput_button A")) IN(button_b, PRESS("key_press B")), "", "", "hold_repeats 1"), "layer1.mapA = press(repeat): a\n");
    CHECK_TEXT(gNotes.text, "key B: B\n" GYRO_MOUSE);         // which is no news in the layer
    CHECK(gLayout->commands == 16);
    CHECK_TEXT(both(RPad, "scrollwheel", WHEEL, "", "", "scroll_invert 1"), "layer1.mapRPadClockwise = b\nlayer1.mapRPadCounterclockwise = a\n");
    CHECK_TEXT(both(RPad, "scrollwheel", IN(scroll_clockwise, PRESS("xinput_button A")), "", "", "scroll_invert 1"), "layer1.mapRPadClockwise = none\nlayer1.mapRPadCounterclockwise = a\n");
    CHECK_TEXT(both(RPad, "scrollwheel", WHEEL, "scroll_invert 1", IN(scroll_clockwise, PRESS("xinput_button X")), ""), "layer1.mapRPadCounterclockwise = x\n");
    CHECK_TEXT(both(RPad, "scrollwheel", WHEEL, "scroll_invert 1", "", "scroll_type 2"), "layer1.rightPadWheelMotion = vertical\n");
    // The mode of a part that could not be taken over in the set, because it had nothing but keys.
    CHECK_TEXT(both(RPad, "dpad", KEYS, "requires_click 0 deadzone 5000", IN(dpad_west, PRESS("xinput_button X")), "overlap_region 10000"),
               "layer1.rightPad = dpad\nlayer1.rightPadRequiresClick = 0\nlayer1.rightPadOverlap = 10000\nlayer1.rightPadDeadZone = 5000\nlayer1.mapRPadUp = none\nlayer1.mapRPadDown = none\nlayer1.mapRPadLeft = x\nlayer1.mapRPadRight = none\n");
    // It goes on as without the file, also in the layer as long as that has nothing better.
#define PULL_KEY IN(click, PRESS("key_press R"))
    CHECK_TEXT(both(LTrigger, "trigger", PULL_KEY, "", "", ""), "");
    CHECK_TEXT(both(LTrigger, "trigger", PULL_KEY, "", "", "edge_binding_radius 5000 adaptive_threshold 0"), "");
    CHECK_TEXT(both(LTrigger, "trigger", PULL_KEY, "", PULL_KEY, ""), "");
    CHECK_TEXT(both(LTrigger, "trigger", PULL_KEY, "edge_binding_radius 6000", IN(edge, PRESS("xinput_button A")), "adaptive_threshold 0"),
               "layer1.leftTrigger = trigger\nlayer1.leftTriggerStyle = simple\nlayer1.leftTriggerThreshold = 6000\nlayer1.leftTriggerOutput = off\nlayer1.mapLTSoft = a\nlayer1.mapLTFull = none\n");
    CHECK_TEXT(both(LTrigger, "trigger", PULL_KEY, "", "", "output_trigger 1"), "layer1.leftTrigger = trigger\nlayer1.leftTriggerOutput = left\nlayer1.mapLTSoft = none\nlayer1.mapLTFull = none\n");
    CHECK_TEXT(both(RPad, "dpad", KEYS, "", "", "requires_click 0"), "");
    CHECK_TEXT(both(RPad, "dpad", KEYS, "", IN(dpad_west, PRESS("controller_action empty_binding")), ""), "");
}

static void testHeldLayers(void) {
    // A layer that a tap puts on is there for as long as the button is held.
    const char *layers = "Aim { title Aiming set_layer 1 parent_set_name Default } ";
    gTail = NULL;
    static char head[2000];
    snprintf(head, sizeof(head), "action_layers { %s } ", layers);
    gHead = head;
    gTail = GROUP(20, "four_buttons", IN(button_a, DO(release, BIND("controller_action remove_layer 2 0 0"), "")), ON_LAYER) "preset { id 1 name Aim group_source_bindings { 20 \"button_diamond active\" } } ";
    PART(Faces, "four_buttons", ONLY_A(DO(Start_Press, BIND("controller_action hold_layer 2 0 0"), "") DO(Long_Press, BIND("xinput_button Y"), "")), "",
         "mapA = press(interruptable=off): holdLayer1 | long: y\nlayer1 = Aiming\nlayer1.mapA = release(interruptable=off): removeLayer1\n", GYRO_MOUSE);
    PART(Faces, "four_buttons", ONLY_A(DO(Start_Press, BIND("controller_action add_layer 2 0 0"), "")), "", "mapA = start: addLayer1\nlayer1 = Aiming\nlayer1.mapA = release(interruptable=off): removeLayer1\n", GYRO_MOUSE);
    gHead = gTail = NULL;
}

static void testModeShifts(void) {
    // A layer with this one part, held by the button.
    gTail = GROUP(20, "four_buttons", FOUR, "requires_click 0");
#define OTHER_L5(what) kStandardSwitches IN(button_back_left, what)
#define kStandardSwitches IN(left_bumper, PRESS("xinput_button SHOULDER_LEFT")) IN(right_bumper, PRESS("xinput_button SHOULDER_RIGHT")) IN(button_escape, PRESS("xinput_button START")) IN(button_menu, PRESS("xinput_button SELECT"))
    const char *lines = "mapL4 = none\nmapR4 = none\nmapL5 = holdLayer1\nmapR5 = none\nlayer1 = -\nlayer1.rightPad = buttonPad\nlayer1.rightPadButtonRequiresClick = 0\nlayer1.rightPadButtonRadius = 17994\nlayer1.mapRPadClick = none\n";
    (void)lines;
    read(with(Switches, "switches", OTHER_L5(PRESS("mode_shift right_trackpad 20, , ")), ""));
    CHECK(has(gLines.text, "mapL5 = holdLayer1") && has(gLines.text, "layer1 = -") && has(gLines.text, "layer1.rightPad = buttonPad") && has(gLines.text, "layer1.rightPadButtonRequiresClick = 0"));
    CHECK(gLayout->profile->sets[0]->layerCount == 1);
    // Steam's own editor keeps them with the single buttons, whatever button it is: they join
    // what the button does anyway.
    read(with(Switches, "switches", kStandardSwitches IN(left_trigger, PRESS("mode_shift right_trackpad 20")) IN(right_click, PRESS("mode_shift gyro 21")) IN(button_x, PRESS("mode_shift right_trackpad 20")), ""));
    CHECK(has(gLines.text, "mapLTFull = holdLayer1") && has(gLines.text, "mapX = x | holdLayer1"));
    CHECK(has(gNotes.text, "missing RPadClick: gyro") && !strstr(gLines.text, "mapRPadClick"));
    CHECK(gLayout->profile->sets[0]->layerCount == 1);                              // one for both
    // Several parts with one button are one layer, a name comes along, a stick click joins its own.
    gTail = "group { id 20 name \"Menu pad\" mode single_button inputs { " IN(click, PRESS("xinput_button A")) " } } " GROUP(21, "joystick_move", "", "output_joystick 0");
    read(with(Switches, "switches", kStandardSwitches IN(left_stick_click, PRESS("mode_shift right_trackpad 20") PRESS("mode_shift right_joystick 21")) IN(button_back_left, PRESS("mode_shift right_trackpad 20")), ""));
    CHECK(gLayout->profile->sets[0]->layerCount == 2);
    CHECK(has(gLines.text, "mapLStickClick = l3 | holdLayer1") && has(gLines.text, "mapL5 = holdLayer2"));
    CHECK(has(gLines.text, "layer1.rightPad = singleButton") && has(gLines.text, "layer1.rightStickOutput = left") && has(gLines.text, "layer2 = Menu pad"));
    CHECK_TEXT(gNotes.text, GYRO_MOUSE);
    // A mode shift within a mode, which means itself.
    gTail = GROUP(20, "single_button", IN(click, PRESS("mode_shift right_trackpad 21")), "") GROUP(21, "single_button", IN(click, PRESS("mode_shift right_trackpad 20")), "");
    read(with(RPad, "single_button", IN(click, PRESS("mode_shift right_trackpad 20")), ""));
    CHECK(gLayout->profile->sets[0]->layerCount == 2);
    CHECK(has(gLines.text, "mapRPadClick = holdLayer1") && has(gLines.text, "layer1.mapRPadClick = holdLayer2") && has(gLines.text, "layer2.mapRPadClick = holdLayer1"));
    // A part that does nothing else can still have the button.
    static const struct { const char *button; Part part; const char *lines; } sleeping[] = {
        { "left_click", LPad, "leftPad = singleButton\nmapL4 = none\nmapR4 = none\nmapL5 = none\nmapR5 = none\nmapLPadClick = holdLayer1\n" },
        { "left_trigger", LTrigger, "leftTriggerOutput = off\nmapLTFull = holdLayer1\n" },
        { "right_stick_click", RStick, "rightStick = dpad\nmapRStickClick = holdLayer1\nmapRStickUp = none\nmapRStickDown = none\nmapRStickLeft = none\nmapRStickRight = none\n" },
        { "dpad_north", Dpad, "mapDpadUp = holdLayer1\nmapDpadDown = none\nmapDpadLeft = none\nmapDpadRight = none\n" },
    };
    gTail = GROUP(20, "joystick_move", "", "output_joystick 1");
    for (size_t i = 0; i < sizeof(sleeping) / sizeof(*sleeping); i++) {
        char inputs[1000], lines[400];
        gType = sleeping[i].part == LPad ? "controller_triton" : "controller_ps5";     // (which has no pads)
        snprintf(inputs, sizeof(inputs), "%s %s { activators { Full_Press { bindings { binding \"mode_shift joystick 20\" } } } }", kStandardSwitches, sleeping[i].button);
        char *text = instead(with(Switches, "switches", inputs, ""), sleeping[i].part, 99);        // a group that is not there
        // A mode is there with all it is, whatever other layers make of the stick.
        snprintf(lines, sizeof(lines), "%slayer1 = -\nlayer1.leftStick = joystick\nlayer1.leftStickOutput = right\n"
                 "layer1.mapLStickClick = none\nlayer1.mapLStickTouch = none\nlayer1.mapLStickRing = none\n", sleeping[i].lines);
        CHECK_TEXT(read(text), lines);
        free(text);
    }
    gTail = NULL;
}

// The standard layout with mode shifts on the click of the left stick and on A, for which the right
// stick is group 20; and with a layer that has these groups. Gives what is said about the layers.
static const char *under(const char *groups, const char *bindings) {
    static char tail[4000];
    snprintf(tail, sizeof(tail), "%s%s preset { id 1 name Aim group_source_bindings { %s } } ", GROUP(20, "joystick_move", "", "output_joystick 0"), groups, bindings);
    gHead = "action_layers { Aim { title Aiming parent_set_name Default } } ";
    gTail = tail;
    const char *lines = read(with(Switches, "switches", kStandardSwitches IN(left_stick_click, PRESS("mode_shift right_joystick 20")) IN(button_a, PRESS("mode_shift right_joystick 20")), ""));
    gHead = gTail = NULL;
    CHECK(has(lines, "mapA = a | holdLayer2") && has(lines, "mapLStickClick = l3 | holdLayer2"));
    const char *layers = strstr(lines, "layer1 = ");
    CHECK(layers);
    return layers ? layers : "";
}

static void testShiftsUnderLayers(void) {
    // A mode shift belongs to its button, whatever a layer makes of the part the button is on.
    CHECK_TEXT(under(GROUP(21, "joystick_move", IN(click, PRESS("xinput_button B")), ON_LAYER) GROUP(22, "four_buttons", IN(button_a, PRESS("xinput_button Y")) IN(button_b, PRESS("xinput_button X")), ON_LAYER),
                     "21 \"joystick active\" 22 \"button_diamond active\""),
               "layer1 = Aiming\nlayer1.mapA = y | holdLayer2\nlayer1.mapB = x\nlayer1.mapLStickClick = b | holdLayer2\n"
               "layer2 = -\nlayer2.rightStick = joystick\nlayer2.rightStickOutput = left\nlayer2.mapRStickClick = none\nlayer2.mapRStickTouch = none\nlayer2.mapRStickRing = none\n");
    // In another mode; and where the part is switched off, the button is still there.
    const char *lines = under(GROUP(21, "dpad", IN(dpad_north, PRESS("xinput_button B")), ON_LAYER), "21 \"joystick active\"");
    CHECK(has(lines, "layer1.leftStick = dpad") && has(lines, "layer1.mapLStickClick = holdLayer2") && has(lines, "layer1.mapLStickUp = b") && !strstr(lines, "layer1.mapA"));
    lines = under(GROUP(21, "disabled", "", ON_LAYER) GROUP(22, "disabled", "", ON_LAYER), "21 \"joystick active\" 22 \"button_diamond active\"");
    CHECK(has(lines, "layer1.leftStick = dpad") && has(lines, "layer1.mapLStickClick = holdLayer2") && has(lines, "layer1.mapLStickUp = none"));
    CHECK(has(lines, "layer1.mapA = holdLayer2") && has(lines, "layer1.mapB = none"));
    // What the layer has for the button itself counts instead of what the set has, and only that.
    lines = under(GROUP(21, "switches", IN(left_stick_click, PRESS("xinput_button B")) IN(button_a, PRESS("controller_action empty_binding")), ON_LAYER), "21 \"switch active\"");
    CHECK(has(lines, "layer1.mapLStickClick = l3 | b") && has(lines, "layer1.mapA = a"));
    lines = under(GROUP(21, "switches", IN(left_stick_click, PRESS("key_press B")) IN(button_x, PRESS("controller_action empty_binding")), ON_LAYER), "21 \"switch active\"");
    CHECK(!strstr(lines, "layer1.map"));
    // Where the layer's own commands are lost, all is as in the set.
    lines = under(GROUP(21, "joystick_camera", IN(click, PRESS("key_press B")), ON_LAYER), "21 \"joystick active\"");
    CHECK(has(lines, "layer1.mapLStickTouch = none") && !strstr(lines, "layer1.mapLStickClick"));
    // A mode that has the same button.
    gTail = GROUP(20, "joystick_move", "", "output_joystick 0") GROUP(21, "joystick_move", IN(click, PRESS("xinput_button B")), "");
    read(with(Switches, "switches", kStandardSwitches IN(left_stick_click, PRESS("mode_shift right_joystick 20")) IN(button_back_left, PRESS("mode_shift joystick 21")), ""));
    CHECK(has(gLines.text, "mapLStickClick = l3 | holdLayer1") && has(gLines.text, "mapL5 = holdLayer2") && has(gLines.text, "layer2.mapLStickClick = b | holdLayer1"));
    // The directions of a d-pad that moves a stick are no buttons.
    gTail = GROUP(20, "joystick_move", "", "output_joystick 0") GROUP(21, "joystick_move", "", "");
    char *text = instead(with(Switches, "switches", kStandardSwitches IN(dpad_north, PRESS("mode_shift right_joystick 20")), ""), Dpad, 21);
    read(text);
    free(text);
    CHECK(has(gLines.text, "dpad = joystick") && !strstr(gLines.text, "mapDpadUp") && has(gNotes.text, "shift DpadUp: right_joystick"));
    CHECK(gLayout->profile->sets[0]->layerCount == 0);
    gTail = NULL;
}

// Mode shifts to what cannot be taken over.
static void testIdleShifts(void) {
#define KEYS_ONLY(id) GROUP(id, "dpad", KEYS, "")
#define WITH(inputs) read(with(Switches, "switches", kStandardSwitches inputs, ""))
    // There is no layer, the button does what it does without the file, and it is said where: with
    // the button. What was in the mode is not the set's.
    gTail = KEYS_ONLY(20);
    WITH(IN(button_back_left, PRESS("mode_shift right_trackpad 20, Numbers, , ")));
    CHECK(gLayout->profile->sets[0]->layerCount == 0 && !strstr(gLines.text, "mapL5"));
    CHECK_TEXT(gNotes.text, GYRO_MOUSE "shift L5: right_trackpad (Numbers)\n");
    CHECK(gLayout->commands == 19 && gLayout->lost == 2);
    // One that does something else goes on doing so, and one that held it together with another layer, too.
    gTail = KEYS_ONLY(20) GROUP(21, "joystick_move", "", "output_joystick 0") GROUP(22, "touch_menu", IN(touch_menu_button_0, PRESS("key_press 1")), "");
    WITH(IN(button_a, PRESS("mode_shift right_trackpad 20")) IN(button_back_left, PRESS("mode_shift right_trackpad 20") PRESS("xinput_button X"))
         IN(button_back_right, PRESS("mode_shift right_trackpad 22")) IN(button_back_right_upper, DO(Long_Press, BIND("mode_shift right_trackpad 20"), "") PRESS("mode_shift right_joystick 21")));
    CHECK(gLayout->profile->sets[0]->layerCount == 1);
    CHECK(!strstr(gLines.text, "mapA") && has(gLines.text, "mapL5 = x") && !strstr(gLines.text, "mapR5") && has(gLines.text, "mapR4 = holdLayer1") && has(gLines.text, "layer1.rightStick = joystick"));
    CHECK_TEXT(gNotes.text, GYRO_MOUSE "shift A: right_trackpad\nshift L5: right_trackpad\nshift R5: right_trackpad\nshift R4: right_trackpad\n");
    // Several parts at once: the layer is there for those that can be taken over.
    WITH(IN(button_back_left, DO(Full_Press, BIND("mode_shift right_trackpad 20") BIND("mode_shift right_joystick 21"), "")));
    CHECK(gLayout->profile->sets[0]->layerCount == 1 && has(gLines.text, "mapL5 = holdLayer1") && has(gLines.text, "layer1.rightStick = joystick") && !strstr(gLines.text, "layer1.rightPad"));
    CHECK(has(gNotes.text, "set1.layer1 key RPadUp: W") && !strstr(gNotes.text, "shift"));
    WITH(IN(button_back_left, DO(Full_Press, BIND("mode_shift right_trackpad 20") BIND("mode_shift left_trackpad 22"), "")));
    CHECK(gLayout->profile->sets[0]->layerCount == 0);
    CHECK_TEXT(gNotes.text, GYRO_MOUSE "shift L5: right_trackpad, left_trackpad\n");
    // A mode that is only there to change to such a one is itself one.
    gTail = KEYS_ONLY(20) GROUP(21, "single_button", IN(click, PRESS("mode_shift left_trackpad 20")), "");
    WITH(IN(button_back_left, PRESS("mode_shift right_trackpad 21")));
    CHECK(gLayout->profile->sets[0]->layerCount == 0 && !strstr(gLines.text, "mapL5"));
    CHECK_TEXT(gNotes.text, GYRO_MOUSE "shift L5: right_trackpad\n");
    // Nothing is woken up for it.
    gTail = KEYS_ONLY(20);
    gType = "controller_triton";
    char *text = instead(with(Switches, "switches", kStandardSwitches IN(left_click, PRESS("mode_shift right_trackpad 20")), ""), LPad, 99);
    read(text);
    free(text);
    gType = "controller_ps5";
    CHECK(has(gLines.text, "leftPad = none") && !strstr(gLines.text, "LPad") && has(gNotes.text, "shift LPadClick: right_trackpad"));
    // A mode in which a part does nothing is no such one.
    gTail = GROUP(20, "disabled", "", "");
    WITH(IN(button_back_left, PRESS("mode_shift right_trackpad 20")));
    CHECK(has(gLines.text, "mapL5 = holdLayer1") && has(gLines.text, "layer1.rightPad = none"));
    CHECK_TEXT(gNotes.text, GYRO_MOUSE);
    // In a layer it is no news, and one of the layer's own is said there.
    gHead = "action_layers { Aim { title Aiming parent_set_name Default } } ";
    gTail = KEYS_ONLY(20) GROUP(23, "switches", IN(button_back_right, PRESS("mode_shift right_trackpad 20")), ON_LAYER) "preset { id 1 name Aim group_source_bindings { 23 \"switch active\" } } ";
    WITH(IN(button_back_left, PRESS("mode_shift right_trackpad 20")));
    CHECK(has(gLines.text, "layer1 = Aiming") && !strstr(gLines.text, "layer1.") && !strstr(gLines.text, "layer2"));
    CHECK_TEXT(gNotes.text, GYRO_MOUSE "shift L5: right_trackpad\nset1.layer1 shift R5: right_trackpad\n");
    gHead = NULL;
    // A button that changes the part it belongs to goes on with what it does for as long as it is held.
    gTail = GROUP(20, "four_buttons", FOUR, "");
    WITH(IN(right_click, PRESS("mode_shift right_trackpad 20")));
    CHECK(has(gLines.text, "layer1.rightPad = buttonPad") && !strstr(gLines.text, "layer1.mapRPad"));
    // (Another one that does so as well may leave it with that.)
    WITH(IN(right_click, PRESS("mode_shift right_trackpad 20")) IN(button_back_left, PRESS("mode_shift right_trackpad 20")));
    CHECK(has(gLines.text, "layer1.rightPad = buttonPad") && has(gLines.text, "layer1.mapRPadClick = holdLayer1"));
    gTail = NULL;
}

static void testLimits(void) {
    // Nine sets, nine layers.
    char presets[8000] = "", layers[8000] = "", line[400];
    for (int i = 2; i <= 9; i++) {
        snprintf(line, sizeof(line), "preset { id %d name P%d group_source_bindings { 0 \"button_diamond active\" } } ", i, i);
        strcat(presets, line);
    }
    read(more("", presets, "P9 { title Ninth }", ""));
    CHECK(gLayout->profile->setCount == SC_MAX_SETS);
    CHECK(has(gNotes.text, "tooMany -: set (Ninth)"));
    // A tenth is named, too; a change to one of those says why there is none.
    snprintf(line, sizeof(line), "preset { id 10 name P10 group_source_bindings { } } ");
    strcat(presets, line);
    snprintf(line, sizeof(line), "actions { P9 { title Ninth } P10 { title Tenth } } ");
    gHead = line;
    gTail = presets;
    read(with(Faces, "four_buttons", ONLY_A(PRESS("controller_action CHANGE_PRESET 9 0 0")), ""));
    CHECK(has(gNotes.text, "tooMany -: set (Ninth)") && has(gNotes.text, "tooMany -: set (Tenth)") && has(gNotes.text, "tooMany A: set") && !strstr(gNotes.text, "missing"));
    gHead = gTail = NULL;
    presets[0] = 0;
    for (int i = 1; i <= 9; i++) {
        snprintf(line, sizeof(line), "preset { id %d name P%d group_source_bindings { } } ", i, i);
        strcat(presets, line);
        snprintf(line, sizeof(line), "P%d { title L%d parent_set_name Default } ", i, i);
        strcat(layers, line);
    }
    static char extra[2000];
    snprintf(extra, sizeof(extra), "%s", GROUP(20, "single_button", "", ""));
    char *text = strdup(more(extra, presets, "", layers));
    read(text);
    free(text);
    CHECK(gLayout->profile->sets[0]->layerCount == SC_MAX_LAYERS);
    CHECK(has(gNotes.text, "tooMany -: layer (L9)"));
    snprintf(line, sizeof(line), "controller_action hold_layer 10 0 0");
    char inputs9[600];
    snprintf(inputs9, sizeof(inputs9), "button_a { activators { Full_Press { bindings { binding \"%s\" } } } } ", line);
    read(with(Faces, "four_buttons", inputs9, ""));
    CHECK(has(gNotes.text, "tooMany A: layer") && !strstr(gNotes.text, "missing"));
    gHead = gTail = NULL;
    // Commands to an input, and buttons to a command. No room is left for a mode shift either.
#define THREE PRESS("xinput_button A") PRESS("xinput_button B") PRESS("xinput_button X")
    A_DOES(THREE THREE PRESS("xinput_button Y"), "mapA = a | b | x | a | b | x\n", "tooMany A: command\n");
    CHECK(gLayout->lost == 2);
    A_DOES(DO(Full_Press, BIND("xinput_button A") BIND("xinput_button B") BIND("xinput_button X") BIND("xinput_button Y") BIND("xinput_button START") BIND("xinput_button SELECT")
              BIND("xinput_button DPAD_UP") BIND("xinput_button DPAD_DOWN") BIND("xinput_button DPAD_LEFT"), ""), "mapA = a+b+x+y+menu+view+up+down\n", "tooMany A: button\n");
    // Many more than anyone would write.
    static char many[60000];
    many[0] = 0;
    for (int i = 0; i < 200; i++) strcat(many, DO(chord, BIND("xinput_button A"), "gyro_ratchet_button_mask 4294967295"));
    static char inputs[70000];
    snprintf(inputs, sizeof(inputs), "button_a { activators { %s } } ", many);
    read(with(Faces, "four_buttons", inputs, ""));
    CHECK(gLayout->profile->sets[0]->layout.commands[SCInputA].count == SC_MAX_COMMANDS);
}

static void testCenterPad(void) {
    gTail = GROUP(20, "single_button", IN(click, PRESS("xinput_button A")), "") "preset { id 1 name Other group_source_bindings { 20 \"center_trackpad active\" } } ";
    read(standard());
    CHECK(has(gNotes.text, "set2 centerPad -: "));
    gTail = NULL;
}

// Everything once more in a language that writes 1,5 and has blanks and letters among the bytes
// from 0x80: a game may choose such a one. A Chinese name can end in such a byte.
static void testLanguages(void) {
    gHead = "actions { Default { title 增加 } } ";
    PART(Faces, "four_buttons", ONLY_A(PRESS("xinput_button B, 反映")) , "", "set1 = 增加\nmapA = press(name=反映): b\n", GYRO_MOUSE);
    gHead = NULL;
    A_DOES(PRESS("key_press à, voilà"), "", "key A: à (voilà)\n");
    A_DOES(PRESS("key_press Р"), "", "key A: Р\n");
    PART(LStick, "joystick_move", L3, "sensitivity_horiz_scale 40.4 sensitivity_vert_scale 50.000000", "leftStickScaleX = 40\nleftStickScaleY = 50\n", GYRO_MOUSE);
}

static void testAll(void) {
    testStandard();
    testRecognition();
    testSyntax();
    testDamage();
    testSize();
    testLanguages();
    testNames();
    testOldFiles();
    testControllers();
    testButtons();
    testPresses();
    testChords();
    testLosses();
    testDirections();
    testPads();
    testSticks();
    testTriggers();
    testGyro();
    testWhatThereIsNot();
    testPointer();
    testSets();
    testLayers();
    testChangedSettings();
    testHeldLayers();
    testModeShifts();
    testShiftsUnderLayers();
    testIdleShifts();
    testLimits();
    testCenterPad();
}

int main(void) {
    testAll();
    if (setlocale(LC_ALL, "de_DE.UTF-8")) testAll();
    else printf("(no German on this Mac: that part is left out)\n");
    SCSteamLayoutFree(gLayout);
    printf("%d checks, %d failed\n", gChecks, gFailures);
    return gFailures ? 1 : 0;
}
