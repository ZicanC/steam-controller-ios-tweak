// SCSteamLayout — see SCSteamLayout.h.

#include "SCSteamLayout.h"
#include "SCPlainText.h"

#include <math.h>

#define COUNT(array) ((int)(sizeof(array) / sizeof((array)[0])))

// More than any layout has, so that a file which is something else does not keep the app busy.
// The largest public one has 170 KB, and 4500 entries to go through.
#define MAX_TEXT  (4 << 20)
#define MAX_WORD  2000          // bytes of a key or a value that are looked at
#define MAX_STEPS 200000        // entries of groups, each as often as its group is in use

static bool same(const char *a, const char *b) { return SCSame(a, b); }

#pragma mark - The file: keys with values, and blocks of them

typedef struct Node Node;
struct Node {
    const char *key, *value;    // `value` is NULL for a block
    Node *child, *next;
};

#define MAX_DEPTH 32
#define NODES_IN_A_CHUNK 512

typedef struct Chunk {
    struct Chunk *next;
    int used;
    Node nodes[NODES_IN_A_CHUNK];
} Chunk;

typedef struct {
    const char *at;             // how far the text has been read
    char *words, *free;         // its words, each with a zero at its end
    Chunk *chunks;
    Node root;
    bool brokenOff;             // it ends within a block
} File;

typedef enum { TokenEnd, TokenWord, TokenOpen, TokenClose } Token;

static Token nextToken(File *file, const char **word) {
    const char *c = file->at;
    for (;;) {
        while (SCIsBlank(*c)) c++;
        if (c[0] == '/' && c[1] == '/') while (*c && *c != '\n') c++;
        else if (*c == '[') {               // a condition, "[$WIN32]"
            while (*c && *c != ']' && *c != '\n') c++;
            if (*c == ']') c++;
        } else break;
    }
    if (!*c) { file->at = c; return TokenEnd; }
    if (*c == '{' || *c == '}') { file->at = c + 1; return *c == '{' ? TokenOpen : TokenClose; }
    *word = file->free;
    if (*c == '"') {
        for (c++; *c && *c != '"'; c++) {
            if (*c == '\\' && c[1] && strchr("\"\\nt", c[1])) {
                c++;
                *file->free++ = *c == 'n' ? '\n' : *c == 't' ? '\t' : *c;
            } else {
                *file->free++ = *c;
            }
        }
        if (*c) c++;
    } else {
        while (*c && !SCIsBlank(*c) && !strchr("{}\"", *c)) *file->free++ = *c++;
    }
    if (file->free - *word > MAX_WORD) {        // cut where a character ends
        file->free -= file->free - *word - MAX_WORD;
        while (file->free > *word && ((unsigned char)*file->free & 0xC0) == 0x80) file->free--;
    }
    *file->free++ = 0;
    file->at = c;
    return TokenWord;
}

static Node *newNode(File *file, const char *key, const char *value) {
    if (!file->chunks || file->chunks->used == NODES_IN_A_CHUNK) {
        Chunk *chunk = calloc(1, sizeof(*chunk));
        if (!chunk) return NULL;
        chunk->next = file->chunks;
        file->chunks = chunk;
    }
    Node *node = &file->chunks->nodes[file->chunks->used++];
    node->key = key;
    node->value = value;
    return node;
}

// A text that ends too early is read as far as it goes: whether that is enough shows later.
static bool readFile(File *file, const char *text) {
    memset(file, 0, sizeof(*file));
    if (strncmp(text, "\xEF\xBB\xBF", 3) == 0) text += 3;
    file->at = text;
    // Every word has at least one sign after it, or is the last one: that is the room for its zero.
    file->words = file->free = malloc(strlen(text) + 2);
    if (!file->words) return false;
    Node **ends[MAX_DEPTH] = { &file->root.child };
    int depth = 0;
    const char *key = NULL, *word = NULL;
    for (;;) {
        Token token = nextToken(file, &word);
        if (token == TokenEnd) { file->brokenOff = depth > 0; return true; }
        if (token == TokenWord && !key) { key = word; continue; }
        if (token == TokenClose) {
            if (depth > 0) depth--;
            key = NULL;
            continue;
        }
        if (token == TokenOpen && depth + 1 == MAX_DEPTH) return false;
        Node *node = newNode(file, key ? key : "", token == TokenWord ? word : NULL);
        if (!node) return false;
        *ends[depth] = node;
        ends[depth] = &node->next;
        if (token == TokenOpen) ends[++depth] = &node->child;
        key = NULL;
    }
}

static void closeFile(File *file) {
    while (file->chunks) {
        Chunk *next = file->chunks->next;
        free(file->chunks);
        file->chunks = next;
    }
    free(file->words);
}

// The first block with this name in `block`, which may be NULL.
static const Node *blockIn(const Node *block, const char *key) {
    for (const Node *n = block ? block->child : NULL; n; n = n->next) if (!n->value && same(n->key, key)) return n;
    return NULL;
}

static const char *valueIn(const Node *block, const char *key) {
    for (const Node *n = block ? block->child : NULL; n; n = n->next) if (n->value && same(n->key, key)) return n->value;
    return NULL;
}

// The mode of a group. Every group has one, in a file that is in order.
static const char *modeOf(const Node *group) {
    const char *mode = valueIn(group, "mode");
    return mode ? mode : "";
}

static bool numberOf(const char *text, long *out) {
    if (!text) return false;
    char *end;
    double value = SCNumber(text, &end);
    while (SCIsBlank(*end)) end++;
    if (end == text || *end || !(fabs(value) < 1e9)) return false;
    *out = lround(value);
    return true;
}

static long numberIn(const Node *block, const char *key, long usual) {
    long value;
    return numberOf(valueIn(block, key), &value) ? value : usual;
}

// The settings of a group. Where a layer changes something about a mode of its set, those of
// the set's group are `below`: they count where the layer's say nothing.
typedef struct { const Node *own, *below; } Settings;

static const char *textIn(Settings settings, const char *key) {
    const char *text = valueIn(settings.own, key);
    return text ? text : valueIn(settings.below, key);
}

static bool valueOf(Settings settings, const char *key, long *out) { return numberOf(textIn(settings, key), out); }

static long valueOr(Settings settings, const char *key, long usual) {
    long value;
    return valueOf(settings, key, &value) ? value : usual;
}

// Whether there are steps left for all that is in a block; takes them.
static bool affordable(const Node *block, int *steps) {
    for (const Node *n = block ? block->child : NULL; n; n = n->next) if (--*steps < 0 || !affordable(n, steps)) return false;
    return true;
}

#pragma mark Looking things up

// Entries in the order of their names. Of several with the same name the first one counts.
typedef struct { const char *name; const Node *node; int place; } Entry;
typedef struct { Entry *entries; int count, room; } Index;

static bool addEntry(Index *index, const char *name, const Node *node) {
    if (index->count == index->room) {
        int room = index->room ? 2 * index->room : 64;
        Entry *entries = realloc(index->entries, (size_t)room * sizeof(*entries));
        if (!entries) return false;
        index->entries = entries;
        index->room = room;
    }
    index->entries[index->count] = (Entry){ name, node, index->count };
    index->count++;
    return true;
}

static int inOrder(const void *a, const void *b) {
    const Entry *x = a, *y = b;
    int order = SCCompare(x->name, y->name);
    return order ? order : x->place - y->place;
}

static void sortIndex(Index *index) { if (index->count) qsort(index->entries, (size_t)index->count, sizeof(Entry), inOrder); }

static const Node *lookUp(const Index *index, const char *name) {
    int low = 0, high = index->count;
    while (low < high) {
        int middle = low + (high - low) / 2;
        if (SCCompare(index->entries[middle].name, name) < 0) low = middle + 1;
        else high = middle;
    }
    return low < index->count && same(index->entries[low].name, name) ? index->entries[low].node : NULL;
}

#pragma mark - What Steam calls things

// The parts of a controller, as the file names them.
typedef enum {
    PartSwitches, PartFaces, PartDpad, PartLeftTrigger, PartRightTrigger, PartLeftStick, PartRightStick,
    PartLeftPad, PartRightPad, PartGyro, PartCenterPad, PartCount
} Part;

static const struct { const char *name; SCSource source; } kParts[PartCount] = {
    [PartSwitches] = { "switch", SCSourceButtons }, [PartFaces] = { "button_diamond", SCSourceButtons }, [PartDpad] = { "dpad", SCSourceDpad },
    [PartLeftTrigger] = { "left_trigger", SCSourceLeftTrigger }, [PartRightTrigger] = { "right_trigger", SCSourceRightTrigger },
    [PartLeftStick] = { "joystick", SCSourceLeftStick }, [PartRightStick] = { "right_joystick", SCSourceRightStick },
    [PartLeftPad] = { "left_trackpad", SCSourceLeftPad }, [PartRightPad] = { "right_trackpad", SCSourceRightPad },
    [PartGyro] = { "gyro", SCSourceGyro }, [PartCenterPad] = { "center_trackpad", SCSourceCount },
};

static Part partNamed(const char *name) {
    for (int part = 0; part < PartCount; part++) if (same(kParts[part].name, name)) return (Part)part;
    return PartCount;
}

static bool isPad(SCSource s) { return s == SCSourceLeftPad || s == SCSourceRightPad; }
static bool isStick(SCSource s) { return s == SCSourceLeftStick || s == SCSourceRightStick; }
static bool isTrigger(SCSource s) { return s == SCSourceLeftTrigger || s == SCSourceRightTrigger; }

// What the controllers have that Steam knows. A layout for one without trackpads says nothing
// about them, which does not mean that they should do nothing.
enum { HasDpad = 1, HasRightStick = 2, HasPads = 4, HasUpperBack = 8, HasLowerBack = 16, HasGrips = 32, HasAll = 63 };
static const struct { const char *type; int has; } kControllers[] = {
    { "controller_triton", HasAll },
    { "controller_neptune", HasDpad | HasRightStick | HasPads | HasUpperBack | HasLowerBack },
    { "controller_steamcontroller_gordon", HasPads | HasLowerBack },
    { "controller_xboxelite", HasDpad | HasRightStick | HasUpperBack | HasLowerBack },
    { "controller_ps5_edge", HasDpad | HasRightStick | HasUpperBack | HasLowerBack },
};

static int needed(SCInput input) {
    switch (input) {
        case SCInputL4: case SCInputR4: return HasUpperBack;
        case SCInputL5: case SCInputR5: return HasLowerBack;
        case SCInputLGrip: case SCInputRGrip: return HasGrips;
        default: return 0;
    }
}

// The single buttons. Of those that belong to a stick, a pad or a trigger only mode shifts
// are here.
static const struct { const char *name; SCInput input; } kSwitches[] = {
    { "left_bumper", SCInputLB }, { "right_bumper", SCInputRB }, { "button_menu", SCInputView }, { "button_escape", SCInputMenu },
    { "button_back_left_upper", SCInputL4 }, { "button_back_right_upper", SCInputR4 },
    { "button_back_left", SCInputL5 }, { "button_back_right", SCInputR5 },
    { "button_leftauxcapsense", SCInputLGrip }, { "button_rightauxcapsense", SCInputRGrip }, { "always_on_action", SCInputAlways },
    { "button_a", SCInputA }, { "button_b", SCInputB }, { "button_x", SCInputX }, { "button_y", SCInputY },
    { "dpad_north", SCInputDpadUp }, { "dpad_south", SCInputDpadDown }, { "dpad_west", SCInputDpadLeft }, { "dpad_east", SCInputDpadRight },
    { "left_trigger", SCInputLTFull }, { "right_trigger", SCInputRTFull },
    { "left_click", SCInputLPadClick }, { "right_click", SCInputRPadClick },
    { "left_stick_click", SCInputLStickClick }, { "right_stick_click", SCInputRStickClick },
};
#define OWN_SWITCHES 11         // the first of them are nobody else's

// Whether an input belongs to another part, to which a mode shift only adds something.
static bool isGuest(SCInput input) {
    for (int i = 0; i < OWN_SWITCHES; i++) if (kSwitches[i].input == input) return false;
    return true;
}

// The inputs of a stick or a pad, in the order they have in SCInput.
enum { AtClick, AtTouch, AtRing, AtUp, AtDown, AtLeft, AtRight, AtClockwise, AtCounter, AtCount };
static const struct { const char *name; int at; } kPlaces[] = {
    { "click", AtClick }, { "touch", AtTouch }, { "edge", AtRing },
    { "dpad_north", AtUp }, { "dpad_south", AtDown }, { "dpad_west", AtLeft }, { "dpad_east", AtRight },
    { "button_y", AtUp }, { "button_a", AtDown }, { "button_x", AtLeft }, { "button_b", AtRight },
    { "scroll_clockwise", AtClockwise }, { "scroll_counterclockwise", AtCounter },
};
_Static_assert(SCInputLStickCounter - SCInputLStickClick == AtCounter && SCInputRPadCounter - SCInputRPadClick == AtCounter, "the same order");

static SCInput inputAt(Part part, int at) {
    static const SCInput faces[] = { SCInputY, SCInputA, SCInputX, SCInputB };
    bool direction = at >= AtUp && at <= AtRight;
    switch (part) {
        case PartFaces: return direction ? faces[at - AtUp] : SCInputCount;
        case PartDpad: return direction ? (SCInput)(SCInputDpadUp + at - AtUp) : SCInputCount;
        case PartGyro: return direction ? (SCInput)(SCInputGyroUp + at - AtUp) : SCInputCount;
        case PartLeftTrigger: return at == AtClick ? SCInputLTFull : at == AtRing ? SCInputLTSoft : SCInputCount;
        case PartRightTrigger: return at == AtClick ? SCInputRTFull : at == AtRing ? SCInputRTSoft : SCInputCount;
        case PartLeftStick: return (SCInput)(SCInputLStickClick + at);
        case PartRightStick: return (SCInput)(SCInputRStickClick + at);
        case PartLeftPad: return (SCInput)(SCInputLPadClick + at);
        case PartRightPad: return (SCInput)(SCInputRPadClick + at);
        default: return SCInputCount;
    }
}

static SCInput inputNamed(Part part, const char *name) {
    if (part == PartSwitches) {
        for (int i = 0; i < COUNT(kSwitches); i++) if (same(kSwitches[i].name, name)) return kSwitches[i].input;
        return SCInputCount;
    }
    for (int i = 0; i < COUNT(kPlaces); i++) if (same(kPlaces[i].name, name)) return inputAt(part, kPlaces[i].at);
    return SCInputCount;
}

static const struct { const char *name; SCTarget target; } kButtons[] = {
    { "a", SCTargetA }, { "b", SCTargetB }, { "x", SCTargetX }, { "y", SCTargetY },
    { "shoulder_left", SCTargetLB }, { "shoulder_right", SCTargetRB }, { "trigger_left", SCTargetLT }, { "trigger_right", SCTargetRT },
    { "joystick_left", SCTargetL3 }, { "joystick_right", SCTargetR3 },
    { "dpad_up", SCTargetDpadUp }, { "dpad_down", SCTargetDpadDown }, { "dpad_left", SCTargetDpadLeft }, { "dpad_right", SCTargetDpadRight },
    { "start", SCTargetMenu }, { "select", SCTargetView }, { "guide", SCTargetSteam },
    { "lstick_up", SCTargetLStickUp }, { "lstick_down", SCTargetLStickDown }, { "lstick_left", SCTargetLStickLeft }, { "lstick_right", SCTargetLStickRight },
    { "rstick_up", SCTargetRStickUp }, { "rstick_down", SCTargetRStickDown }, { "rstick_left", SCTargetRStickLeft }, { "rstick_right", SCTargetRStickRight },
};

static const struct { const char *name; SCPressType type; } kPresses[] = {
    { "full_press", SCPressRegular }, { "soft_press", SCPressRegular }, { "long_press", SCPressLong }, { "double_press", SCPressDouble },
    { "start_press", SCPressStart }, { "release", SCPressRelease }, { "chord", SCPressChord },
};

// The bits of a mask of buttons ("gyro_ratchet_button_mask"): those of the gyro, and the
// partners of a chord. The numbers in older files ("gyro_button", "chord_button") are others.
static const struct { uint8_t bit; SCInput input; } kMaskBits[] = {
    { 0, SCInputRTFull }, { 1, SCInputLTFull }, { 2, SCInputRB }, { 3, SCInputLB }, { 4, SCInputY }, { 5, SCInputB }, { 6, SCInputX }, { 7, SCInputA },
    { 8, SCInputDpadUp }, { 9, SCInputDpadRight }, { 10, SCInputDpadLeft }, { 11, SCInputDpadDown },
    { 12, SCInputView }, { 13, SCInputSteam }, { 14, SCInputMenu }, { 15, SCInputL5 }, { 16, SCInputR5 },
    { 17, SCInputLPadClick }, { 18, SCInputRPadClick }, { 19, SCInputLPadTouch }, { 20, SCInputRPadTouch },
    { 22, SCInputLStickClick }, { 24, SCInputRTSoft }, { 25, SCInputLTSoft }, { 26, SCInputRStickClick },
    { 30, SCInputLStickTouch }, { 31, SCInputRStickTouch },         // pushed out, for which it has to be touched
    { 41, SCInputL4 }, { 42, SCInputR4 }, { 44, SCInputLGrip }, { 45, SCInputRGrip },
    { 46, SCInputLStickTouch }, { 47, SCInputRStickTouch }, { 50, SCInputQAM },
};

static const struct { uint8_t number; SCInput input; } kGyroButtons[] = {
    { 1, SCInputRPadTouch }, { 2, SCInputLPadTouch }, { 3, SCInputRPadClick }, { 4, SCInputLPadClick }, { 5, SCInputRB }, { 6, SCInputLB },
    { 7, SCInputR5 }, { 8, SCInputL5 }, { 9, SCInputRTFull }, { 10, SCInputLTFull }, { 11, SCInputRTSoft }, { 12, SCInputLTSoft },
    { 13, SCInputA }, { 14, SCInputB }, { 15, SCInputX }, { 16, SCInputY }, { 17, SCInputLStickClick }, { 18, SCInputRStickClick },
    { 21, SCInputLStickTouch }, { 22, SCInputRStickTouch }, { 23, SCInputRPadTouch }, { 23, SCInputRStickTouch },
    { 24, SCInputR4 }, { 25, SCInputL4 }, { 26, SCInputView }, { 27, SCInputMenu }, { 32, SCInputLStickTouch }, { 33, SCInputRStickTouch },
};

#pragma mark - Reading a layout

typedef struct { int set, layer; } Place;       // in the profile; layer -1 is the set itself

typedef struct {
    const char *name;
    int set, layer;                             // -1: a set, or one for which there was no room
    bool isLayer, tooMany;                      // `tooMany`: there was no room for it
    const Node *groups[PartCount];              // what each part does, or NULL
} Preset;
#define MAX_PRESETS 128

typedef struct { Part part; const Node *group; } Shift;
#define MAX_SHIFTS 8

// A layer that mode shifts became.
typedef struct {
    int set, layer, count;
    Shift shifts[MAX_SHIFTS];
} ShiftLayer;

// A mode shift that leads to nothing, in this set.
typedef struct { int set; Shift shift; } IdleShift;

typedef struct {
    File file;
    const Node *body;
    Index groups, texts, englishTexts;
    int has;                                    // what the controller has the file is for
    int steps;                                  // how many more there may be
    int idleCount;
    IdleShift idle[4 * SC_MAX_SETS * SC_MAX_LAYERS];
    SCSteamLayout *out;
    int noteRoom;
    // What startAgain() forgets:
    bool quiet;                                 // something is read for the second time
    int presetCount, shiftCount, shiftsDone;
    Preset presets[MAX_PRESETS];
    ShiftLayer shifts[SC_MAX_SETS * SC_MAX_LAYERS];
    bool taken[SC_MAX_SETS][PartCount];         // whether the set does what the file wants of the part
    uint8_t guests[SC_MAX_SETS][SCInputCount];  // how many of a set's commands, the last ones, are with the single buttons in the file
    int notesHere;                              // where the notes about the present set or layer begin
    bool said[SCSteamNoteKindCount][SCSourceCount + 1];
} Reader;

static const Place kNowhere = { -1, -1 };

// A name in the file may stand for one in a table of texts there: "#title".
static const char *textOf(const Reader *r, const char *text) {
    if (!text) return "";
    while (SCIsBlank(*text)) text++;
    if (*text != '#') return text;
    const Node *local = lookUp(&r->texts, text + 1), *english = lookUp(&r->englishTexts, text + 1);
    return local && *local->value ? local->value : english ? english->value : "";
}

// As much of it as fits, without splitting a character, and without what would break a line.
static void take(char *out, size_t size, const char *text, size_t length) {
    while (length && SCIsBlank(*text)) { text++; length--; }
    while (length && SCIsBlank(text[length - 1])) length--;
    if (length >= size) {
        length = size - 1;
        while (length && ((unsigned char)text[length] & 0xC0) == 0x80) length--;
    }
    memset(out, 0, size);
    for (size_t i = 0; i < length; i++) out[i] = (unsigned char)text[i] < 0x20 ? ' ' : text[i];
}

#pragma mark Notes

// These say something about a part of the controller, or about the whole layout, whichever set
// it is in.
static bool saidOnce(SCSteamNoteKind kind) {
    return !SCSteamNoteIsLoss(kind) || kind == SCSteamGyroMouse || kind == SCSteamCenterPad || kind == SCSteamPointerSet || kind == SCSteamBrokenOff;
}

// Whether the text of a note is a word for what there is too much of, or for what is missing.
// Otherwise it is a name.
static bool isWord(SCSteamNoteKind kind, const char *text) {
    return kind == SCSteamTooMany || (kind == SCSteamMissing && (strcmp(text, "set") == 0 || strcmp(text, "layer") == 0));
}

// Adds one more to the names of an input, "Left Shift, W", or a sign for "and more" when there is
// no room for it.
static void addText(SCSteamNote *n, const char *text) {
    static const char more[] = ", …";
    size_t used = strlen(n->text), length = strlen(text);
    for (const char *found = n->text; (found = strstr(found, text)); found++) {
        bool begins = found == n->text || (found > n->text + 1 && found[-1] == ' ' && found[-2] == ',');
        if (begins && (!found[length] || found[length] == ',')) return;
    }
    if (used + length + sizeof(more) + 1 < sizeof(n->text)) {
        snprintf(n->text + used, sizeof(n->text) - used, "%s%s", used ? ", " : "", text);
        return;
    }
    if (used >= sizeof(more) - 1 && strcmp(n->text + used - (sizeof(more) - 1), more) == 0) return;
    if (used + sizeof(more) > sizeof(n->text)) {
        used = sizeof(n->text) - sizeof(more);
        while (used && ((unsigned char)n->text[used] & 0xC0) == 0x80) used--;
    }
    snprintf(n->text + used, sizeof(n->text) - used, "%s", more);
}

static void note(Reader *r, SCSteamNoteKind kind, Place at, SCSource source, SCInput input, const char *text, const char *label) {
    SCSteamLayout *out = r->out;
    if (r->quiet || (saidOnce(kind) && r->said[kind][source])) return;
    r->said[kind][source] = true;
    // One line for all of a kind that an input or a source does. (The rest is about sets and
    // layers that are not there: each of them has a line.)
    for (int i = saidOnce(kind) || source == SCSourceCount ? out->noteCount : r->notesHere; i < out->noteCount; i++) {
        SCSteamNote *n = &out->notes[i];
        if (n->kind != kind || n->source != source || n->input != input) continue;
        if (isWord(kind, text) || isWord(kind, n->text)) { if (strcmp(n->text, text) != 0) continue; }
        else if (*text) addText(n, text);
        if (!n->label[0] && label) take(n->label, sizeof(n->label), label, strlen(label));
        return;
    }
    if (out->noteCount == r->noteRoom) {
        int room = r->noteRoom ? 2 * r->noteRoom : 32;
        SCSteamNote *notes = realloc(out->notes, (size_t)room * sizeof(*notes));
        if (!notes) return;
        out->notes = notes;
        r->noteRoom = room;
    }
    SCSteamNote *n = &out->notes[out->noteCount++];
    memset(n, 0, sizeof(*n));
    n->kind = kind;
    n->set = at.set;
    n->layer = at.layer;
    n->source = source;
    n->input = input;
    take(n->text, sizeof(n->text), text, strlen(text));
    if (label) take(n->label, sizeof(n->label), label, strlen(label));
}

// The next word of a line, or NULL.
static char *nextWord(char **rest) {
    char *word;
    do word = strsep(rest, " \t"); while (word && !*word);
    return word;
}

// "LEFT_SHIFT" as "Left Shift"; what has small letters already stays as it is.
static void readable(char *out, size_t size, const char *name) {
    bool capitals = true, first = true;
    for (const char *c = name; *c; c++) capitals = capitals && !SCIsSmall(*c);
    size_t used = 0;
    for (; name[used] && used + 1 < size; used++) {
        bool gap = name[used] == '_' || SCIsBlank(name[used]);
        out[used] = gap ? ' ' : first ? SCToCapital(name[used]) : capitals ? SCToSmall(name[used]) : name[used];
        first = gap;
    }
    while (used && ((unsigned char)name[used] & 0xC0) == 0x80) used--;      // no half of a character
    out[used] = 0;
}

#pragma mark Commands

static bool sameShifts(const Shift *a, const Shift *b, int count) {
    for (int i = 0; i < count; i++) if (a[i].part != b[i].part || a[i].group != b[i].group) return false;
    return true;
}

static bool isIdle(const Reader *r, int set, const Shift *shift) {
    for (int i = 0; i < r->idleCount; i++) if (r->idle[i].set == set && sameShifts(&r->idle[i].shift, shift, 1)) return true;
    return false;
}

// A command on its way: its mode shifts still have to become a layer.
typedef struct {
    SCCommand command;
    int shiftCount;
    Shift shifts[MAX_SHIFTS];
    bool lost;                  // something of it was left out
} Draft;
#define MAX_DRAFTS 32

static bool addTarget(Reader *r, Place at, SCInput input, Draft *draft, SCTarget target) {
    SCCommand *command = &draft->command;
    for (int i = 0; i < command->targetCount && !command->cycle; i++) if (command->targets[i] == target) return true;
    if (command->targetCount == SC_MAX_TARGETS) {
        note(r, SCSteamTooMany, at, SCInputSource(input), input, "button", NULL);
        return false;
    }
    command->targets[command->targetCount++] = (uint8_t)target;
    return true;
}

// One binding, "xinput_button A, Jump, , ": what to do, what the author calls it, a picture and
// its colours. false if it is left out.
static bool readBinding(Reader *r, Place at, SCInput input, const char *text, Draft *draft) {
    SCSource source = SCInputSource(input);
    char words[256], label[SC_NAME_BYTES] = "";
    const char *comma = strchr(text, ',');
    take(words, sizeof(words), text, comma ? (size_t)(comma - text) : strlen(text));
    if (comma) {
        const char *end = strchr(comma + 1, ',');
        char raw[256];
        take(raw, sizeof(raw), comma + 1, end ? (size_t)(end - comma - 1) : strlen(comma + 1));
        const char *name = textOf(r, raw);
        take(label, sizeof(label), name, strlen(name));
    }
    char *rest = words, *verb = nextWord(&rest), *first = nextWord(&rest), *second = nextWord(&rest);
    if (!verb) verb = "";
    if (!first) first = "";
    char what[96];
    readable(what, sizeof(what), first);
    if (!draft->command.name[0]) memcpy(draft->command.name, label, sizeof(label));

    if (same(verb, "xinput_button")) {
        for (int i = 0; i < COUNT(kButtons); i++) if (same(kButtons[i].name, first)) return addTarget(r, at, input, draft, kButtons[i].target);
        note(r, SCSteamUnknown, at, source, input, first, label);
        return false;
    }
    if (same(verb, "mode_shift")) {
        Part part = partNamed(first);
        const Node *group = second ? lookUp(&r->groups, second) : NULL;
        if (part >= PartCenterPad || !group || draft->shiftCount == MAX_SHIFTS) {
            note(r, part >= PartCenterPad && group ? SCSteamUnknown : SCSteamMissing, at, source, input, first, label);
            return false;
        }
        Shift shift = { part, group };
        if (isIdle(r, at.set, &shift)) {
            note(r, SCSteamModeShift, at, source, input, first, label);
            return false;
        }
        draft->shifts[draft->shiftCount++] = shift;
        return true;
    }
    if (same(verb, "controller_action")) {
        if (same(first, "empty_binding") || same(first, "empty_sub_command")) {
            // Where the commands take turns, nothing has its turn as well.
            return !draft->command.cycle || addTarget(r, at, input, draft, SCTargetNone);
        }
        bool toSet = same(first, "change_preset");
        SCTarget layers = same(first, "add_layer") ? SCTargetAddLayer : same(first, "remove_layer") ? SCTargetRemoveLayer
                        : same(first, "hold_layer") ? SCTargetHoldLayer : SCTargetNone;
        if (!toSet && layers == SCTargetNone) {
            note(r, SCSteamFunction, at, source, input, what, label);
            return false;
        }
        // Sets and layers are counted together, from 1 and in the order of the file, whatever
        // their ids are; the last few numbers mean the one before, the one after, and none.
        long number;
        if (!numberOf(second, &number)) number = 0;
        if (toSet && number == 32767) return true;
        if (toSet && (number == 32765 || number == 32766)) {
            int count = r->out->profile->setCount;
            return count < 2 || addTarget(r, at, input, draft, (SCTarget)(SCTargetSet + (at.set + (number == 32766 ? 1 : count - 1)) % count));
        }
        const Preset *preset = number >= 1 && number <= r->presetCount ? &r->presets[number - 1] : NULL;
        if (!preset || preset->isLayer == toSet || preset->set < 0 || (!toSet && (preset->layer < 0 || preset->set != at.set))) {
            bool full = preset && preset->tooMany && preset->isLayer != toSet && (toSet || preset->set == at.set);
            note(r, full ? SCSteamTooMany : SCSteamMissing, at, source, input, toSet ? "set" : "layer", label);
            return false;
        }
        return addTarget(r, at, input, draft, (SCTarget)(toSet ? SCTargetSet + preset->set : layers + preset->layer));
    }
    if (same(verb, "key_press")) note(r, SCSteamKey, at, source, input, what, label);
    else if (same(verb, "mouse_button") || same(verb, "mouse_wheel")) note(r, SCSteamMouseButton, at, source, input, what, label);
    else if (same(verb, "game_action")) note(r, SCSteamGameAction, at, source, input, second ? second : first, label);
    else note(r, SCSteamUnknown, at, source, input, verb, label);
    return false;
}

// A mask has more bits than a double holds exactly: it is read as an integer.
static unsigned long long maskOf(const char *text) { return text ? strtoull_l(text, NULL, 10, NULL) : 0; }

static uint16_t limited(long value, long low, long high) { return (uint16_t)(value < low ? low : value > high ? high : value); }

// One activator, which is a command; for a chord with any of several partners, as many commands.
// None at all if there is nothing in it that can be taken over.
static int readActivator(Reader *r, Place at, SCInput input, const Node *activator, long groupRepeat, Draft *drafts, int room) {
    SCSource source = SCInputSource(input);
    const SCPressType none = SCPressTypeCount;
    SCPressType type = none;
    for (int i = 0; i < COUNT(kPresses); i++) if (same(kPresses[i].name, activator->key)) type = kPresses[i].type;
    if (room == 0 || type == none) {
        char what[96];
        readable(what, sizeof(what), activator->key);
        note(r, room ? SCSteamUnknown : SCSteamTooMany, at, source, input, room ? what : "command", NULL);
        return 0;
    }
    const Node *settings = blockIn(activator, "settings");
    Draft draft;
    memset(&draft, 0, sizeof(draft));
    SCCommand *command = &draft.command;
    *command = SCCommandMake(input, type);
    long value;
    if (numberOf(valueIn(settings, "haptic_intensity"), &value)) command->haptics = (uint8_t)limited(value, SCHapticOff, SCHapticHigh);
    if (type == SCPressRegular || type == SCPressRelease) command->interruptable = numberIn(settings, "interruptable", type == SCPressRegular) != 0;
    command->toggle = numberIn(settings, "toggle", 0) != 0;
    command->cycle = numberIn(settings, "cycle", 0) != 0;
    command->invert = numberIn(settings, "edge_binding_invert", 0) != 0;
    bool held = type != SCPressStart && type != SCPressRelease;
    command->repeat = held && (numberIn(settings, "hold_repeats", 0) != 0 || (groupRepeat && type == SCPressRegular));
    if (command->repeat) command->repeatInterval = limited(numberIn(settings, "repeat_rate", groupRepeat ? groupRepeat : command->repeatInterval), 40, 2000);
    command->startDelay = limited(numberIn(settings, "delay_start", 0), 0, 2000);
    command->endDelay = limited(numberIn(settings, "delay_end", 0), 0, 2000);
    if (type == SCPressLong) command->pressTime = limited(numberIn(settings, "long_press_time", command->pressTime), 50, 5000);
    if (type == SCPressDouble) {
        long time = numberIn(settings, "doubletap_max_duration", command->pressTime);
        command->pressTime = limited(numberIn(settings, "double_tap_time", time), 50, 5000);
    }

    // Whom a chord needs.
    SCInput partners[COUNT(kMaskBits)];
    int partnerCount = 0;
    if (type == SCPressChord) {
        const char *mask = valueIn(settings, "gyro_ratchet_button_mask");
        unsigned long long bits = maskOf(mask);
        long old = numberIn(settings, "chord_button", 0);
        if (!mask && old == 15) bits = 1ull << 12;      // View and Menu; which the other numbers are is not known
        if (!mask && old == 14) bits = 1ull << 14;
        for (int i = 0; i < COUNT(kMaskBits); i++) {
            if (bits >> kMaskBits[i].bit & 1 && kMaskBits[i].input != input) partners[partnerCount++] = kMaskBits[i].input;
        }
        bool all = numberIn(settings, "gyro_ratchet_button_requireany_or_all", 0) == 1;
        if (partnerCount == 0 || (all && partnerCount > 1)) {
            note(r, SCSteamChordOfSeveral, at, source, input, "", NULL);
            return 0;
        }
    }

    const Node *bindings = blockIn(activator, "bindings");
    int count = 0;
    for (const Node *n = bindings ? bindings->child : NULL; n; n = n->next) {
        if (!n->value || !*n->value) continue;
        count++;
        if (!readBinding(r, at, input, n->value, &draft)) draft.lost = true;
    }
    if (count == 0 || (command->targetCount == 0 && draft.shiftCount == 0 && draft.lost)) return 0;
    if (same(activator->key, "soft_press") && (command->targetCount || draft.shiftCount)) note(r, SCSteamSoftPress, at, SCSourceCount, SCInputCount, "", NULL);

    int made = 0;
    do {
        if (made == room) {
            note(r, SCSteamTooMany, at, source, input, "command", NULL);
            break;
        }
        drafts[made] = draft;
        if (type == SCPressChord) drafts[made].command.partner = (uint8_t)partners[made];
    } while (++made < partnerCount);
    return made;
}

// Whether an activator has anything to do.
static bool hasBindings(const Node *activator) {
    const Node *bindings = blockIn(activator, "bindings");
    for (const Node *n = bindings ? bindings->child : NULL; n; n = n->next) if (n->value && *n->value) return true;
    return false;
}

// The same of an input, or of the one binding that is all there is of it in old files.
static bool hasCommands(const Node *input) {
    if (input->value) return *input->value != 0;
    const Node *activators = blockIn(input, "activators");
    for (const Node *n = activators ? activators->child : NULL; n; n = n->next) if (hasBindings(n)) return true;
    return false;
}

// Whether two commands do nothing but shift modes, and at the same time.
static bool shiftTogether(const Draft *a, const Draft *b) {
    if (!a->shiftCount || !b->shiftCount || a->command.targetCount || b->command.targetCount || a->shiftCount + b->shiftCount > MAX_SHIFTS) return false;
    SCCommand x = a->command, y = b->command;
    memset(x.name, 0, sizeof(x.name));
    memset(y.name, 0, sizeof(y.name));
    SCCommandList one = { 1, { x } }, other = { 1, { y } };
    return SCCommandListEqual(&one, &other);
}

// The number of the layer for these mode shifts, or -1. What is in it is read later, when it
// is known what the set does without it.
static int layerForShifts(Reader *r, int set, const Shift *shifts, int count) {
    for (int i = 0; i < r->shiftCount; i++) {
        const ShiftLayer *known = &r->shifts[i];
        if (known->set == set && known->count == count && sameShifts(known->shifts, shifts, count)) return known->layer;
    }
    int layer = r->shiftCount < COUNT(r->shifts) ? SCProfileAddLayer(r->out->profile, set, -1) : -1;
    if (layer < 0) return -1;
    ShiftLayer *added = &r->shifts[r->shiftCount++];
    *added = (ShiftLayer){ .set = set, .layer = layer, .count = count };
    memcpy(added->shifts, shifts, (size_t)count * sizeof(*shifts));
    const char *name = count == 1 ? textOf(r, valueIn(shifts[0].group, "name")) : "";
    take(r->out->profile->sets[set]->layers[layer]->name, SC_NAME_BYTES, name, strlen(name));
    return layer;
}

static bool holdsLayer(const SCCommand *command) {
    for (int i = 0; i < command->targetCount; i++) if (command->targets[i] >= SCTargetHoldLayer) return true;
    return false;
}

typedef enum {
    SaysNothing,        // the file does not say what the input does
    SaysNone,           // it says: nothing
    SaysCommands,
    SaysLost,           // it says something, and nothing of that can be taken over
} Saying;

// What an input does. `node` holds its activators or, in old files, is the one binding it has.
static Saying readInput(Reader *r, Place at, SCInput input, const Node *node, long groupRepeat, SCCommandList *out) {
    Draft *drafts = calloc(MAX_DRAFTS, sizeof(*drafts));
    if (!drafts) return SaysNothing;
    int count = 0;
    bool lost = false, said = false;
    if (node->value) {
        said = *node->value != 0;
        drafts[0].command = SCCommandMake(input, SCPressRegular);
        if (groupRepeat) { drafts[0].command.repeat = true; drafts[0].command.repeatInterval = limited(groupRepeat, 40, 2000); }
        if (said) drafts[count++].lost = !readBinding(r, at, input, node->value, &drafts[0]);
    } else {
        const Node *activators = blockIn(node, "activators");
        for (const Node *n = activators ? activators->child : NULL; n; n = n->next) {
            if (!hasBindings(n)) continue;
            said = true;
            int made = readActivator(r, at, input, n, groupRepeat, drafts + count, MAX_DRAFTS - count);
            lost = lost || made == 0;
            count += made;
        }
    }
    for (int i = 0; i < count; i++) {
        for (int j = i + 1; j < count; ) {
            if (!shiftTogether(&drafts[i], &drafts[j])) { j++; continue; }
            memcpy(drafts[i].shifts + drafts[i].shiftCount, drafts[j].shifts, (size_t)drafts[j].shiftCount * sizeof(Shift));
            drafts[i].shiftCount += drafts[j].shiftCount;
            memmove(drafts + j, drafts + j + 1, (size_t)(--count - j) * sizeof(*drafts));
        }
    }
    memset(out, 0, sizeof(*out));
    for (int i = 0; i < count; i++) {
        Draft *draft = &drafts[i];
        if (draft->shiftCount) {
            int layer = layerForShifts(r, at.set, draft->shifts, draft->shiftCount);
            if (layer < 0) note(r, SCSteamTooMany, at, SCInputSource(input), input, "layer", draft->command.name);
            if (layer < 0 || !addTarget(r, at, input, draft, (SCTarget)(SCTargetHoldLayer + layer))) draft->lost = true;
        }
        lost = lost || draft->lost;
        SCCommandTidy(&draft->command);
        if (draft->command.targetCount == 0) continue;
        if (draft->command.targetCount == 1) draft->command.cycle = false;
        if (out->count == SC_MAX_COMMANDS) {
            note(r, SCSteamTooMany, at, SCInputSource(input), input, "command", draft->command.name);
            continue;
        }
        if (draft->command.type == SCPressStart && holdsLayer(&draft->command)) {
            // Here that would be over in a moment; those who write it mean for as long as the button is held.
            SCCommandSetType(&draft->command, input, SCPressRegular);
            draft->command.interruptable = false;
        }
        out->commands[out->count++] = draft->command;
        if (!r->quiet) r->out->commands++;
    }
    free(drafts);
    return out->count ? SaysCommands : lost ? SaysLost : said ? SaysNone : SaysNothing;
}

#pragma mark Behaviors

typedef struct {
    SCBehavior behavior;
    SCSteamNoteKind note;       // SCSteamNoteKindCount: it is the same in Steam
    bool cannot;                // there is nothing like it
} Meaning;

static Meaning meaningOf(SCSource source, const char *mode) {
    enum { Pads = 1, Sticks = 2, Dpads = 4, Triggers = 8, Gyros = 16, SticksAndPads = Pads | Sticks };
    const SCSteamNoteKind alike = SCSteamNoteKindCount;
    static const struct { const char *mode; int on; SCBehavior behavior; int note; } known[] = {
        { "trigger", Triggers, SCBehaviorTrigger, SCSteamNoteKindCount },
        { "single_button", Triggers, SCBehaviorTrigger, SCSteamNoteKindCount },
        { "dpad", SticksAndPads | Dpads | Gyros, SCBehaviorDirectionalPad, SCSteamNoteKindCount },
        { "four_buttons", Pads | Dpads, SCBehaviorButtonPad, SCSteamNoteKindCount },
        { "four_buttons", Sticks, SCBehaviorDirectionalPad, SCSteamNoteKindCount },
        { "single_button", Pads, SCBehaviorSingleButton, SCSteamNoteKindCount },
        { "single_button", Sticks, SCBehaviorDirectionalPad, SCSteamNoteKindCount },        // nothing but its click
        { "joystick_move", SticksAndPads | Dpads, SCBehaviorJoystick, SCSteamNoteKindCount },
        { "joystick_camera", SticksAndPads | Dpads, SCBehaviorJoystick, SCSteamNoteKindCount },
        { "joystick_mouse", SticksAndPads, SCBehaviorJoystick, SCSteamStickMouse },
        { "joystick_to_camera_angles", SticksAndPads, SCBehaviorJoystick, SCSteamStickMouse },
        { "absolute_mouse", Sticks, SCBehaviorJoystick, SCSteamStickMouse },
        { "mouse_joystick", Sticks, SCBehaviorJoystick, SCSteamNoteKindCount },
        { "mouse_joystick", Pads, SCBehaviorAsJoystick, SCSteamNoteKindCount },
        { "absolute_mouse", Pads, SCBehaviorAsJoystick, SCSteamPadMouse },
        { "touchpad_to_camera_angles", Pads, SCBehaviorAsJoystick, SCSteamPadMouse },
        { "scrollwheel", SticksAndPads, SCBehaviorWheel, SCSteamNoteKindCount },
        { "2dscroll", Pads | Gyros, SCBehaviorSwipe, SCSteamNoteKindCount },
        { "flickstick", SticksAndPads, SCBehaviorFlickStick, SCSteamFlickStick },
        { "flickstick_to_camera_angles", SticksAndPads, SCBehaviorFlickStick, SCSteamFlickStick },
        { "gyro_to_joystick", Gyros, SCBehaviorGyroCamera, SCSteamGyroStick },
        { "mouse_joystick", Gyros, SCBehaviorGyroCamera, SCSteamGyroStick },
        { "joystick_camera", Gyros, SCBehaviorGyroCamera, SCSteamGyroStick },
        { "gyro_to_joystick_deflection", Gyros, SCBehaviorGyroTilt, SCSteamGyroStick },
        { "joystick_move", Gyros, SCBehaviorGyroTilt, SCSteamGyroStick },
    };
    static const char *const mice[] = { "gyro_to_mouse", "gyro_to_camera_angles", "absolute_mouse", "joystick_mouse" };
    static const char *const menus[] = { "touch_menu", "radial_menu", "hotbar_menu", "hotbar", "reference" };
    int kind = isPad(source) ? Pads : isStick(source) ? Sticks : source == SCSourceDpad ? Dpads : isTrigger(source) ? Triggers : Gyros;
    if (!*mode || same(mode, "disabled") || same(mode, "none")) return (Meaning){ SCBehaviorNone, alike, false };
    for (int i = 0; i < COUNT(known); i++) {
        if (!(known[i].on & kind) || !same(known[i].mode, mode)) continue;
        SCSteamNoteKind note = (SCSteamNoteKind)known[i].note;
        return (Meaning){ known[i].behavior, note == SCSteamStickMouse && kind == Pads ? SCSteamPadMouse : note, false };
    }
    if (kind == Gyros) for (int i = 0; i < COUNT(mice); i++) if (same(mice[i], mode)) return (Meaning){ SCBehaviorNone, SCSteamGyroMouse, true };
    for (int i = 0; i < COUNT(menus); i++) if (same(menus[i], mode)) return (Meaning){ SCBehaviorNone, SCSteamMenu, true };
    return (Meaning){ SCBehaviorNone, same(mode, "mouse_region") ? SCSteamMouseRegion : SCSteamUnknown, true };
}

// The same for a part. Buttons are buttons in any mode there is for them.
static Meaning meaningFor(Part part, const char *mode) {
    static const char *const fine[] = { "", "four_buttons", "dpad", "disabled", "none" };
    if (kParts[part].source != SCSourceButtons) return meaningOf(kParts[part].source, mode);
    Meaning meaning = { SCBehaviorButtons, SCSteamNoteKindCount, false };
    if (part == PartSwitches) return meaning;
    for (int i = 0; i < COUNT(fine); i++) if (same(fine[i], mode)) return meaning;
    Meaning other = meaningOf(SCSourceDpad, mode);
    return (Meaning){ SCBehaviorButtons, other.cannot ? other.note : SCSteamUnknown, true };
}

static void setValue(SCLayer *layer, SCSource source, SCSettingID setting, long value) {
    if (!SCSourceHasSetting(source, setting)) return;
    int32_t *values = layer->layout.values[source], inner = values[SCSetInnerDeadZone], outer = values[SCSetOuterDeadZone];
    SCLayoutSetValue(&layer->layout, source, setting, (int)value);
    layer->ownValue[source][setting] = true;
    // The two ends of the dead zone keep their distance, and may push each other.
    if (values[SCSetInnerDeadZone] != inner) layer->ownValue[source][SCSetInnerDeadZone] = true;
    if (values[SCSetOuterDeadZone] != outer) layer->ownValue[source][SCSetOuterDeadZone] = true;
}

#define ON(BEHAVIOR) (1 << SCBehavior##BEHAVIOR)

// The settings that are a number, a percentage, a switch or a choice in the same order as here.
// Of two for the same thing the later one counts: it is what newer files have.
static const struct { const char *name; int on; SCSettingID setting; int multiply, divide; } kNumbers[] = {
    { "requires_click", ON(DirectionalPad), SCSetRequiresClick, 1, 1 },
    { "requires_click", ON(ButtonPad), SCSetButtonRequiresClick, 1, 1 },
    { "overlap_region", ON(DirectionalPad), SCSetOverlap, 1, 1 },
    { "deadzone", ON(DirectionalPad), SCSetDeadZone, 1, 1 },
    { "analog_emulation_period", ON(DirectionalPad), SCSetPulseInterval, 1, 1 },
    { "analog_emulation_duty_cycle_pct", ON(DirectionalPad), SCSetPulseShare, 1, 1 },
    { "button_size", ON(ButtonPad), SCSetButtonRadius, 1, 1 },
    { "button_dist", ON(ButtonPad), SCSetButtonDistance, 1, 1 },
    { "edge_binding_radius", ON(DirectionalPad) | ON(Joystick), SCSetRingRadius, 1, 1 },
    { "edge_binding_invert", ON(DirectionalPad) | ON(Joystick), SCSetRingInvert, 1, 1 },
    { "edge_binding_radius", ON(Trigger), SCSetTriggerThreshold, 1, 1 },
    { "adaptive_threshold", ON(Trigger), SCSetTriggerStyle, 1, 1 },
    { "output_trigger", ON(Trigger), SCSetTriggerOutput, 1, 1 },
    { "deadzone_inner_radius", ON(Trigger), SCSetRangeStart, 1, 1 },
    { "deadzone_outer_radius", ON(Trigger), SCSetRangeEnd, 1, 1 },
    { "hold_repeats", ON(Trigger), SCSetTriggerRepeat, 1, 1 },
    { "hold_repeat_inverval", ON(Trigger), SCSetTriggerRepeatInterval, 1, 1 },      // (that is how it is spelled)
    { "deadzone", ON(Joystick), SCSetInnerDeadZone, 100, 32767 },
    { "deadzone_inner_radius", ON(Joystick), SCSetInnerDeadZone, 100, 32767 },
    { "deadzone_outer_radius", ON(Joystick), SCSetOuterDeadZone, 100, 32767 },
    { "anti_deadzone", ON(Joystick), SCSetAntiDeadZone, 1, 1 },
    { "anti_deadzone_buffer", ON(Joystick), SCSetAntiDeadZoneBuffer, 1, 1 },
    { "adaptive_centering", ON(Joystick), SCSetFloating, 1, 1 },
    { "sensitivity_horiz_scale", ON(Joystick), SCSetScaleX, 1, 1 },
    { "sensitivity_vert_scale", ON(Joystick), SCSetScaleY, 1, 1 },
    { "sensitivity_vert_scale", ON(AsJoystick), SCSetVerticalScale, 1, 1 },
    { "invert_x", ON(Joystick) | ON(AsJoystick) | ON(GyroCamera) | ON(GyroTilt), SCSetInvertX, 1, 1 },
    { "invert_y", ON(Joystick) | ON(AsJoystick) | ON(GyroCamera) | ON(GyroTilt), SCSetInvertY, 1, 1 },
    { "rotation", ON(Joystick) | ON(AsJoystick), SCSetRotation, 1, 1 },
    { "rotation_2", ON(Joystick) | ON(AsJoystick), SCSetRotation, 1, 1 },
    { "haptic_intensity", ON(Joystick) | ON(AsJoystick) | ON(Wheel) | ON(FlickStick), SCSetSlideHaptics, 1, 1 },
    { "mousejoystick_precision", ON(AsJoystick), SCSetPrecision, 1, 1 },
    { "mousejoystick_deadzone_x", ON(AsJoystick), SCSetMinOutputX, 1, 1 },
    { "mousejoystick_deadzone_y", ON(AsJoystick), SCSetMinOutputY, 1, 1 },
    { "mouse_move_threshold", ON(AsJoystick), SCSetMoveThreshold, 1, 1 },
    { "friction", ON(AsJoystick), SCSetFriction, 1, 1 },
    { "friction_vert_scale", ON(AsJoystick), SCSetVerticalFriction, 1, 1 },
    { "edge_spin_radius", ON(AsJoystick), SCSetEdgeRadius, 1, 1 },
    { "edge_spin_velocity", ON(AsJoystick), SCSetEdgeSpin, 1, 10 },
    { "mouse_trigger_clamp_amount", ON(AsJoystick), SCSetDampeningAmount, 1, 1 },
    { "scroll_type", ON(Wheel), SCSetWheelMotion, 1, 1 },
    { "flickstick_sweep_sensitivity", ON(FlickStick), SCSetFlickSensitivity, 1, 1 },
};

// The choices whose order is another one: what each of Steam's numbers is here.
static const struct { const char *name; int on; SCSettingID setting; int count; uint8_t choices[8]; } kChoices[] = {
    { "layout", ON(DirectionalPad), SCSetDpadLayout, 4, { SCDpadNoOverlap, SCDpadOverlap, SCDpadAnalog, SCDpadCrossGate } },
    { "haptic_intensity_override", ON(DirectionalPad) | ON(ButtonPad) | ON(Swipe), SCSetHaptics, 6,
      { SCOverrideOff, SCOverrideLow, SCOverrideMedium, SCOverrideHigh, SCOverrideCommand, SCOverrideCommand } },
    { "output_axis", ON(Joystick) | ON(GyroCamera), SCSetOutputAxis, 3, { SCAxisVertical, SCAxisHorizontal, SCAxisBoth } },
    { "output_axis", ON(GyroTilt), SCSetTiltAxis, 3, { SCAxisVertical, SCAxisHorizontal, SCAxisBoth } },
    { "acceleration_axis_style", ON(Joystick), SCSetCurveStyle, 2, { SCCurvePerAxis, SCCurveCircular } },
    { "deadzone_enable_type", ON(Joystick), SCSetDeadZoneSource, 3, { SCDeadZoneNone, SCDeadZoneController, SCDeadZoneCustom } },
    { "deadzone_shape", ON(Joystick), SCSetDeadZoneShape, 3, { SCDeadZoneCross, SCDeadZoneCircle, SCDeadZoneSquare } },
    { "mouse_dampening_trigger", ON(AsJoystick), SCSetDampening, 7,
      { SCDampeningOff, SCDampeningRight, SCDampeningLeft, SCDampeningBoth, SCDampeningRight, SCDampeningLeft, SCDampeningBoth } },
    { "gyro_axis", ON(GyroCamera) | ON(Swipe), SCSetGyroSteer, 2, { SCGyroSteerYaw, SCGyroSteerRoll } },
    { "gyro_to_2d_conversion_style", ON(GyroCamera) | ON(Swipe), SCSetGyroSteer, 7,
      { SCGyroSteerYaw, SCGyroSteerRoll, SCGyroSteerYaw, SCGyroSteerYaw, SCGyroSteerWorld, SCGyroSteerWorld, SCGyroSteerWorld } },
    { "gyro_button_invert", ON(DirectionalPad) | ON(Swipe) | ON(GyroCamera) | ON(GyroTilt), SCSetGyroEnable, 3,
      { SCGyroUnlessHeld, SCGyroWhileHeld, SCGyroToggled } },
    { "gyro_ratchet_button_requireany_or_all", ON(DirectionalPad) | ON(Swipe) | ON(GyroCamera) | ON(GyroTilt), SCSetGyroButtonsNeeded, 2, { 0, 1 } },
};

// Which stick a joystick moves: 0, 1, or the mouse.
static void readOutput(Reader *r, Place at, SCSource source, SCBehavior behavior, const char *text, SCLayer *layer) {
    long stick = !text ? -1 : same(text, "left") ? 0 : same(text, "right") ? 1 : -1;
    if (text && stick < 0) numberOf(text, &stick);
    if (behavior == SCBehaviorGyroCamera) {
        if (stick == 0 || stick == 1) setValue(layer, source, SCSetCameraStick, stick);
        return;
    }
    if (behavior != SCBehaviorJoystick && behavior != SCBehaviorAsJoystick && behavior != SCBehaviorGyroTilt) return;
    if (stick == 2) note(r, isPad(source) ? SCSteamPadMouse : SCSteamStickMouse, at, source, SCInputCount, "", NULL);
    if (stick >= 0) setValue(layer, source, SCSetOutputStick, stick != 0);
}

// `whole`: these are all the settings there are for the source, so what they do not mention is as
// Steam has it by default. Otherwise only what they mention is set.
static void readSettings(Reader *r, Place at, SCSource source, SCBehavior behavior, const char *mode, Settings settings, bool whole, SCLayer *layer) {
    int on = 1 << behavior;
    if (whole) {
        if (behavior == SCBehaviorDirectionalPad && source != SCSourceDpad) {
            if (isPad(source)) setValue(layer, source, SCSetRequiresClick, 1);
            setValue(layer, source, SCSetOverlap, 14000);
            setValue(layer, source, SCSetDeadZone, 10000);
            if (same(mode, "four_buttons")) setValue(layer, source, SCSetDpadLayout, SCDpadNoOverlap);
        }
        if (behavior == SCBehaviorTrigger) setValue(layer, source, SCSetTriggerOutput, SCTriggerOutputOff);
        // A mouse, and what is like one, turns the camera.
        if (behavior == SCBehaviorAsJoystick || (behavior == SCBehaviorJoystick && meaningOf(source, mode).note != SCSteamNoteKindCount)) {
            setValue(layer, source, SCSetOutputStick, 1);
        }
    }
    long value;
    for (int i = 0; i < COUNT(kNumbers); i++) {
        if (!(kNumbers[i].on & on) || !valueOf(settings, kNumbers[i].name, &value)) continue;
        setValue(layer, source, kNumbers[i].setting, lround((double)value * kNumbers[i].multiply / kNumbers[i].divide));
    }
    for (int i = 0; i < COUNT(kChoices); i++) {
        if (!(kChoices[i].on & on) || !valueOf(settings, kChoices[i].name, &value) || value < 0 || value >= kChoices[i].count) continue;
        if (kChoices[i].choices[value] < SCSettingChoiceCount(source, kChoices[i].setting)) setValue(layer, source, kChoices[i].setting, kChoices[i].choices[value]);
    }
    const char *output = textIn(settings, "output_joystick");
    if (output) readOutput(r, at, source, behavior, output, layer);

    // Those that are not a matter of one number.
    if (behavior == SCBehaviorJoystick) {
        // Before there was a choice of dead zones, the radii always counted.
        if (!textIn(settings, "deadzone_enable_type") &&
            (textIn(settings, "deadzone_inner_radius") || textIn(settings, "deadzone_outer_radius") || textIn(settings, "deadzone"))) {
            setValue(layer, source, SCSetDeadZoneSource, SCDeadZoneCustom);
        }
        if (valueOf(settings, "sensitivity", &value) && value > 0 && value < 100) {
            setValue(layer, source, SCSetScaleX, layer->layout.values[source][SCSetScaleX] * value / 100);
            setValue(layer, source, SCSetScaleY, layer->layout.values[source][SCSetScaleY] * value / 100);
        }
    }
    // (That of a mouse is about something else, and counts for nothing here.)
    if (behavior == SCBehaviorAsJoystick && same(mode, "mouse_joystick") && valueOf(settings, "sensitivity", &value)) {
        setValue(layer, source, SCSetSensitivity, value);
    }
    if (behavior == SCBehaviorAsJoystick && valueOr(settings, "trackball", 1) == 0) setValue(layer, source, SCSetFriction, SCFrictionOff);
    if (behavior == SCBehaviorSwipe && valueOf(settings, "sensitivity", &value) && value > 0) {
        setValue(layer, source, SCSetSwipeDistance, 100L * SCSettingDefault(source, SCSetSwipeDistance) / value);
    }
    if (behavior == SCBehaviorFlickStick && valueOf(settings, "deadzone_inner_radius", &value)) {
        setValue(layer, source, SCSetFlickRadius, value <= 100 ? value * 32767 / 100 : value);
    }
    if (SCSourceHasSetting(source, SCSetCurve) && behavior != SCBehaviorFlickStick) {
        long curve = valueOr(settings, "curve_exponent", -1), custom = valueOr(settings, "custom_curve_exponent", -1);
        static const uint8_t curves[] = { SCCurveLinear, SCCurveQuick, SCCurveGentle, SCCurveSoft };
        if (curve >= 0 && curve < COUNT(curves)) setValue(layer, source, SCSetCurve, curves[curve]);
        else if (curve == 4) {              // wider still
            setValue(layer, source, SCSetCurve, SCCurveCustom);
            setValue(layer, source, SCSetCurveExponent, 400);
        } else if (custom >= 0 && (curve == 5 || same(mode, "mouse_joystick"))) {
            // 200 is a straight line. More of it is there to make up for a game that starts slowly.
            setValue(layer, source, SCSetCurve, custom == 200 ? SCCurveLinear : SCCurveCustom);
            setValue(layer, source, SCSetCurveExponent, custom ? 20000 / custom : 400);
        }
    }
    if (source == SCSourceGyro && behavior != SCBehaviorNone) {
        // (Two ways to say the same: what a layer says in one is not for the set to say in the other.)
        const Node *its = valueIn(settings.own, "gyro_ratchet_button_mask") || valueIn(settings.own, "gyro_button") ? settings.own : settings.below;
        const char *mask = valueIn(its, "gyro_ratchet_button_mask");
        long old = numberIn(its, "gyro_button", -1);
        if (!whole && !mask && old < 0) return;
        int buttons = 0;
        bool always = false;
        if (mask) {
            unsigned long long bits = maskOf(mask);
            for (int i = 0; i < COUNT(kMaskBits); i++) if (bits >> kMaskBits[i].bit & 1) buttons |= SCHoldMask(kMaskBits[i].input);
            always = bits == 0;
        } else if (old >= 0) {
            for (int i = 0; i < COUNT(kGyroButtons); i++) if (kGyroButtons[i].number == old) buttons |= SCHoldMask(kGyroButtons[i].input);
            always = old == 0;
        }
        // Steam's own choice; also where it is the d-pad, which cannot be asked for this.
        if (!buttons) buttons = SCHoldMask(SCInputRPadTouch) | SCHoldMask(SCInputRStickTouch);
        if (always) setValue(layer, source, SCSetGyroEnable, SCGyroAlways);
        else setValue(layer, source, SCSetGyroButtons, buttons);
    }
}

// Whether the source moves something by itself, and not only through its commands.
static bool hasOutput(SCBehavior behavior, const SCLayer *layer, SCSource source) {
    switch (behavior) {
        case SCBehaviorJoystick: case SCBehaviorAsJoystick: case SCBehaviorFlickStick: case SCBehaviorGyroCamera: case SCBehaviorGyroTilt: return true;
        case SCBehaviorTrigger: return layer->layout.values[source][SCSetTriggerOutput] != SCTriggerOutputOff;
        default: return false;
    }
}

static void setBehavior(SCLayer *layer, SCSource source, SCBehavior behavior) {
    SCLayoutSetBehavior(&layer->layout, source, behavior);
    layer->ownBehavior[source] = true;
}

static void setCommands(SCLayer *layer, SCInput input, const SCCommandList *list) {
    layer->layout.commands[input] = *list;
    layer->ownCommands[input] = true;
}

// Wakes up a part that has nothing to do, for the sake of one of its buttons.
static void setPlain(SCLayer *layer, SCSource source) {
    SCBehavior plain = isPad(source) ? SCBehaviorSingleButton : isTrigger(source) ? SCBehaviorTrigger : SCBehaviorDirectionalPad;
    setBehavior(layer, source, plain);
    if (isTrigger(source)) setValue(layer, source, SCSetTriggerOutput, SCTriggerOutputOff);
    for (int i = 0; i < SCInputCount; i++) {
        if (SCInputSource((SCInput)i) == source && SCInputExists((SCInput)i, plain)) setCommands(layer, (SCInput)i, &(SCCommandList){ 0 });
    }
}

// Whether an input is one that the group of a part is about.
static bool isOf(Part part, SCInput input) {
    bool face = input >= SCInputA && input <= SCInputY;
    return SCInputSource(input) == kParts[part].source && (part != PartFaces || face) && (part != PartSwitches || !isGuest(input));
}

// What the inputs of a group do.
typedef struct {
    SCCommandList lists[SCInputCount];
    Saying says[SCInputCount];
    bool taken, lost;           // something could be taken over; something could not
} Inputs;

// Two settings of a group are about its commands: turbo, in ms or 0, and the sense of a wheel.
// (A trigger has turbo as a setting here, too.)
static long turboOf(Part part, Settings settings) {
    return isTrigger(kParts[part].source) || valueOr(settings, "hold_repeats", 0) == 0 ? 0 : limited(valueOr(settings, "hold_repeat_inverval", 100), 40, 2000);
}
static bool isBackwards(Settings settings) { return valueOr(settings, "scroll_invert", 0) != 0; }

static void readInputs(Reader *r, Place at, Part part, const Node *group, const char *mode, SCBehavior behavior, Settings settings, Inputs *in) {
    SCSource source = kParts[part].source;
    long turbo = turboOf(part, settings);
    bool backwards = isBackwards(settings);
    for (int old = 0; old < 2 && !same(mode, "disabled"); old++) {
        const Node *inputs = blockIn(group, old ? "bindings" : "inputs");
        for (const Node *n = inputs ? inputs->child : NULL; n; n = n->next) {
            if (old ? !n->value : n->value != NULL) continue;
            SCInput input = inputNamed(part, n->key);
            if (backwards && SCBegins(n->key, "scroll_")) {
                if (same(n->key, "scroll_clockwise")) input = inputAt(part, AtCounter);
                else if (same(n->key, "scroll_counterclockwise")) input = inputAt(part, AtClockwise);
            }
            if (input == SCInputCount || !SCInputExists(input, SCInputSource(input) == source ? behavior : SCBehaviorButtons)) {
                // One this controller does not have is no loss: another button, or a d-pad
                // that can be pressed in the middle.
                bool absent = same(n->key, "button_capture") || (part == PartDpad && (same(n->key, "click") || same(n->key, "touch") || same(n->key, "edge")));
                if (part != PartSwitches || input == SCInputCount) {
                    if (absent || !hasCommands(n)) continue;
                    char what[96];
                    readable(what, sizeof(what), n->key);
                    if (SCBegins(n->key, "scroll_wheel_list")) note(r, SCSteamWheelList, at, source, SCInputCount, "", NULL);
                    else note(r, SCSteamUnknown, at, source, SCInputCount, what, NULL);
                    in->lost = true;
                    continue;
                }
            }
            in->says[input] = readInput(r, at, input, n, turbo, &in->lists[input]);
            in->taken = in->taken || in->says[input] == SaysCommands;
            in->lost = in->lost || in->says[input] == SaysLost;
        }
    }
}

// Where a layer changes one of the settings that are about commands, those of the set become
// others, too: they are read once more.
static void readAgain(Reader *r, Place at, Part part, const Node *below, const char *mode, SCBehavior behavior, Settings settings, Inputs *in) {
    Settings before = { settings.below, NULL };
    if (turboOf(part, settings) == turboOf(part, before) && isBackwards(settings) == isBackwards(before)) return;
    Inputs *then = calloc(1, sizeof(*then)), *now = calloc(1, sizeof(*now));
    r->quiet = true;
    if (then && now) {
        readInputs(r, at, part, below, mode, behavior, before, then);
        readInputs(r, at, part, below, mode, behavior, settings, now);
    }
    r->quiet = false;
    for (int i = 0; then && now && i < SCInputCount; i++) {
        SCInput input = (SCInput)i;
        if (!isOf(part, input) || !SCInputExists(input, behavior) || in->says[i] != SaysNothing || now->says[i] == SaysLost) continue;
        if (SCCommandListEqual(&then->lists[i], &now->lists[i])) continue;
        in->lists[i] = now->lists[i];
        in->says[i] = now->lists[i].count ? SaysCommands : SaysNone;
    }
    free(then);
    free(now);
}

// The settings of a layer that has a mode of its set. What it mentions is its own, and so is
// what has another value because of that. (It is not compared with what the set has got: that
// may not be what the file says there.)
static void readChanges(Reader *r, Place at, SCSource source, SCBehavior behavior, const char *mode, Settings settings, SCLayer *layer) {
    SCLayer *all = calloc(1, sizeof(*all)), *said = calloc(1, sizeof(*said)), *before = calloc(1, sizeof(*before));
    if (all && said && before) {
        SCLayoutSetDefaults(&all->layout);
        setBehavior(all, source, behavior);
        *said = *before = *all;
        readSettings(r, at, source, behavior, mode, settings, true, all);
        r->quiet = true;
        readSettings(r, at, source, behavior, mode, (Settings){ settings.own, NULL }, false, said);
        readSettings(r, at, source, behavior, mode, (Settings){ settings.below, NULL }, true, before);
        r->quiet = false;
        for (int setting = 0; setting < SCSettingCount; setting++) {
            int32_t value = all->layout.values[source][setting];
            bool other = value != before->layout.values[source][setting] && SCSettingApplies(&all->layout, source, (SCSettingID)setting);
            if (!said->ownValue[source][setting] && !other) continue;
            layer->layout.values[source][setting] = value;
            layer->ownValue[source][setting] = true;
        }
    }
    free(all);
    free(said);
    free(before);
}

// Whether one of the commands holds the layer on.
static bool holdsOn(const SCCommandList *list, int layer) {
    for (int c = 0; c < list->count; c++) {
        for (int t = 0; t < list->commands[c].targetCount; t++) if (list->commands[c].targets[t] == SCTargetHoldLayer + layer) return true;
    }
    return false;
}

// Whether the input does, in the set or in one of its layers.
static bool isHolder(const SCActionSet *set, SCInput input, int layer) {
    SCCommandList list;
    SCLayoutGetCommands(&set->layout, input, &list);
    bool holds = holdsOn(&list, layer);
    for (int l = 0; l < set->layerCount && !holds; l++) holds = set->layers[l]->ownCommands[input] && holdsOn(&set->layers[l]->layout.commands[input], layer);
    return holds;
}

// A mode shift is with the single buttons also when its button belongs to another part: the
// command joins those the button has there. In a layer it is the set's that does, unless the
// layer has something for the button. `in` is what the group of the single buttons says, if there
// is one.
static void joinGuests(Reader *r, Place at, const Inputs *in, SCLayer *layer) {
    const SCLayout *set = &r->out->profile->sets[at.set]->layout;
    SCLayout *now = malloc(sizeof(*now));
    int holders = 0;
    for (int i = 0; at.layer >= 0 && i < SCInputCount; i++) holders += isHolder(r->out->profile->sets[at.set], (SCInput)i, at.layer);
    for (int i = 0; now && i < SCInputCount; i++) {
        SCInput input = (SCInput)i;
        SCSource its = SCInputSource(input);
        Saying says = in ? in->says[i] : SaysNothing;
        int there = r->guests[at.set][i];
        if (!isGuest(input) || (says != SaysCommands && !there)) continue;
        bool replaced = says == SaysCommands || says == SaysNone;
        if (!replaced && !layer->ownCommands[i] && !layer->ownBehavior[its]) continue;     // it is as in the set
        // The button is down for as long as this layer is on, and goes on with what it does.
        if (!replaced && holders == 1 && isHolder(r->out->profile->sets[at.set], input, at.layer)) continue;

        SCCommandList list, theirs, guests = { 0 };
        SCLayoutGetCommands(set, input, &theirs);
        if (says == SaysCommands) guests = in->lists[i];
        else if (says != SaysNone) while (guests.count < there) { guests.commands[guests.count] = theirs.commands[theirs.count - there + guests.count]; guests.count++; }
        *now = *set;
        SCLayerPutOn(layer, now);
        if (now->behavior[its] == SCBehaviorNone) {
            if (!guests.count) continue;
            setPlain(layer, its);
            *now = *set;
            SCLayerPutOn(layer, now);
        }
        if (!SCInputExists(input, (SCBehavior)now->behavior[its])) {
            // The d-pad can move a stick. Then it has no directions to press.
            note(r, SCSteamModeShift, at, its, input, "", guests.count ? guests.commands[0].name : NULL);
            if (says == SaysCommands) r->out->commands -= guests.count;
            continue;
        }
        SCLayoutGetCommands(now, input, &list);
        bool fromSet = !layer->ownCommands[i] && now->behavior[its] == set->behavior[its];
        if (fromSet) list.count = (uint8_t)(list.count - there);
        uint8_t joined = 0;
        for (int c = 0; c < guests.count; c++) {
            if (list.count < SC_MAX_COMMANDS) { list.commands[list.count++] = guests.commands[c]; joined++; continue; }
            note(r, SCSteamTooMany, at, its, input, "command", guests.commands[c].name);
            if (says == SaysCommands) r->out->commands--;
        }
        if (fromSet && SCCommandListEqual(&list, &theirs)) continue;
        setCommands(layer, input, &list);
        if (at.layer < 0) r->guests[at.set][i] = joined;
    }
    free(now);
}

// What a group says, put into `layer`. For a set that is one that will go on the defaults.
// `below` is the set's group where a layer changes something about it. `whole`: nothing of the set
// counts, or it is the set. Without a group nothing is said, which for the single buttons of a set
// means that they do nothing.
static void readGroup(Reader *r, Place at, Part part, const Node *group, const Node *below, bool whole, SCLayer *layer) {
    if (!affordable(group, &r->steps) || !affordable(below, &r->steps)) return;
    SCSource source = kParts[part].source;
    const char *mode = *modeOf(group) ? modeOf(group) : modeOf(below);
    bool buttons = source == SCSourceButtons;
    Meaning meaning = meaningFor(part, mode);
    if (meaning.cannot) {
        char what[96];
        readable(what, sizeof(what), mode);
        note(r, meaning.note, at, source, SCInputCount, meaning.note == SCSteamUnknown ? what : "", NULL);
        return;
    }
    Settings settings = { blockIn(group, "settings"), blockIn(below, "settings") };
    Inputs *in = calloc(1, sizeof(*in));
    SCLayer *own = calloc(1, sizeof(*own));         // of this group alone, until it is clear whether it counts
    if (!in || !own) goto done;
    readInputs(r, at, part, group, mode, meaning.behavior, settings, in);

    // What a layer changes about a mode of its set stands alone where nothing of that could be
    // taken over for the set.
    bool alone = !buttons && !whole && !r->taken[at.set][part];
    if (alone) whole = true;
    if (below && !whole) readAgain(r, at, part, below, mode, meaning.behavior, settings, in);
    *own = *layer;
    if (!buttons && whole) {
        setBehavior(own, source, meaning.behavior);
        readSettings(r, at, source, meaning.behavior, mode, settings, true, own);
        bool output = hasOutput(meaning.behavior, own, source);
        // All of it may be for an action of the game's own.
        const Node *actions = blockIn(group, "gameactions");
        if (!output && !in->taken && actions && actions->child) {
            note(r, SCSteamGameAction, at, source, SCInputCount, actions->child->value ? actions->child->value : "", NULL);
            in->lost = true;
        }
        // Without anything of it that could be taken over, it would be dead. It goes on as before.
        if (!output && !in->taken && (in->lost || alone)) goto done;
        // The file has the gyro down as something that is not in use.
        if (source == SCSourceGyro && !output && !in->taken) { setBehavior(layer, source, SCBehaviorNone); goto done; }
        if (at.layer < 0) r->taken[at.set][part] = true;
        if (meaning.behavior == SCBehaviorNone) { setBehavior(layer, source, SCBehaviorNone); goto done; }
    } else if (!buttons) {
        readChanges(r, at, source, meaning.behavior, mode, settings, own);
    }
    if (meaning.note != SCSteamNoteKindCount) note(r, meaning.note, at, source, SCInputCount, "", NULL);
    *layer = *own;
    for (int i = 0; i < SCInputCount; i++) {
        SCInput input = (SCInput)i;
        if (!isOf(part, input) || !SCInputExists(input, meaning.behavior)) continue;
        // Nothing about a button that no layout knows, or that the controller of this one has not got, means nothing.
        bool absent = buttons && (input == SCInputSteam || input == SCInputQAM || (needed(input) & ~r->has));
        if (in->says[i] == SaysCommands || in->says[i] == SaysNone || (in->says[i] == SaysNothing && whole && !absent)) setCommands(layer, input, &in->lists[i]);
    }
    if (part == PartSwitches) joinGuests(r, at, in, layer);
done:
    free(in);
    free(own);
}

#pragma mark Sets and layers

// A layer in which a source has a mode of its own: what the mode does not mention is as Steam
// has it by default, whatever the set says about it.
static void holdItsOwn(SCLayer *layer, SCSource source, const SCLayout *set) {
    SCBehavior behavior = (SCBehavior)layer->layout.behavior[source];
    if (source == SCSourceButtons || !layer->ownBehavior[source]) return;
    for (int setting = 0; setting < SCSettingCount; setting++) {
        if (layer->layout.values[source][setting] != set->values[source][setting] && SCSettingApplies(&layer->layout, source, (SCSettingID)setting)) {
            layer->ownValue[source][setting] = true;
        }
    }
    SCLayout *fresh = behavior != set->behavior[source] ? malloc(sizeof(*fresh)) : NULL;
    if (!fresh) return;
    // Another behavior comes with commands of its own: those need no mention.
    *fresh = *set;
    SCLayoutStartBehavior(fresh, source, behavior);
    for (int i = 0; i < SCInputCount; i++) {
        SCCommandList usual;
        SCLayoutGetCommands(fresh, (SCInput)i, &usual);
        if (SCInputSource((SCInput)i) == source && SCCommandListEqual(&usual, &layer->layout.commands[i])) layer->ownCommands[i] = false;
    }
    free(fresh);
}

static bool controllerHas(const Reader *r, Part part) {
    switch (part) {
        case PartDpad: return r->has & HasDpad;
        case PartRightStick: return r->has & HasRightStick;
        case PartLeftPad: case PartRightPad: return r->has & HasPads;
        default: return true;
    }
}

static void readSet(Reader *r, const Preset *preset) {
    SCActionSet *set = r->out->profile->sets[preset->set];
    Place at = { preset->set, -1 };
    SCLayer *layer = calloc(1, sizeof(*layer));
    if (!layer) return;
    SCLayoutSetDefaults(&layer->layout);
    r->notesHere = r->out->noteCount;
    // The single buttons last: what they add to other parts has to find them as they will be.
    for (int step = 1; step <= PartCenterPad; step++) {
        Part part = (Part)(step % PartCenterPad);
        const Node *group = preset->groups[part];
        SCSource source = kParts[part].source;
        if (group || source == SCSourceButtons) readGroup(r, at, part, group, NULL, true, layer);
        else if (controllerHas(r, part)) setBehavior(layer, source, SCBehaviorNone);
    }
    if (preset->groups[PartCenterPad]) note(r, SCSteamCenterPad, at, SCSourceCount, SCInputCount, "", NULL);
    SCLayerPutOn(layer, &set->layout);
    free(layer);
}

static void readLayer(Reader *r, const Preset *preset, const Preset *below) {
    Place at = { preset->set, preset->layer };
    SCActionSet *set = r->out->profile->sets[preset->set];
    SCLayer *layer = set->layers[preset->layer];
    r->notesHere = r->out->noteCount;
    for (int step = 1; step <= PartCenterPad; step++) {
        Part part = (Part)(step % PartCenterPad);
        const Node *group = preset->groups[part], *theirs = below->groups[part];
        if (!group) continue;
        // In another mode than in the set a part starts afresh. The single buttons have but one.
        bool afresh = part != PartSwitches && *modeOf(group) && !same(modeOf(group), modeOf(theirs));
        readGroup(r, at, part, group, afresh ? NULL : theirs, afresh, layer);
        holdItsOwn(layer, kParts[part].source, &set->layout);
    }
    if (!preset->groups[PartSwitches]) joinGuests(r, at, NULL, layer);
    if (preset->groups[PartCenterPad]) note(r, SCSteamCenterPad, at, SCSourceCount, SCInputCount, "", NULL);
}

// Reading one may add more: a mode has buttons, and those can shift again.
static void readShifts(Reader *r) {
    for (; r->shiftsDone < r->shiftCount; r->shiftsDone++) {
        ShiftLayer shift = r->shifts[r->shiftsDone];
        SCActionSet *set = r->out->profile->sets[shift.set];
        SCLayer *layer = set->layers[shift.layer];
        Place at = { shift.set, shift.layer };
        r->notesHere = r->out->noteCount;
        for (int i = 0; i < shift.count; i++) {
            Part part = shift.shifts[i].part;
            readGroup(r, at, part, shift.shifts[i].group, NULL, part != PartSwitches, layer);
            holdItsOwn(layer, kParts[part].source, &set->layout);
        }
        joinGuests(r, at, NULL, layer);
    }
}

// Finds the mode shifts that lead to nothing: what is in them could not be taken over, or their
// button has none of its commands left. Returns whether there are more of them than were known.
static bool findIdleShifts(Reader *r) {
    int known = r->idleCount;
    bool idle[COUNT(r->shifts)];
    for (int i = 0; i < r->shiftCount; i++) {
        const SCActionSet *set = r->out->profile->sets[r->shifts[i].set];
        idle[i] = true;
        for (int input = 0; input < SCInputCount && idle[i]; input++) idle[i] = !isHolder(set, (SCInput)input, r->shifts[i].layer);
        idle[i] = idle[i] || SCLayerIsEmpty(set->layers[r->shifts[i].layer]);
    }
    for (int i = 0; i < r->shiftCount; i++) {
        for (int k = 0; idle[i] && k < r->shifts[i].count; k++) {
            const Shift *shift = &r->shifts[i].shifts[k];
            bool used = isIdle(r, r->shifts[i].set, shift);
            for (int j = 0; j < r->shiftCount && !used; j++) {
                if (idle[j] || r->shifts[j].set != r->shifts[i].set) continue;
                for (int l = 0; l < r->shifts[j].count; l++) used = used || sameShifts(&r->shifts[j].shifts[l], shift, 1);
            }
            if (!used && r->idleCount < COUNT(r->idle)) r->idle[r->idleCount++] = (IdleShift){ r->shifts[i].set, *shift };
        }
    }
    return r->idleCount > known;
}

// `node` says which group is for which part.
static Preset *addPreset(Reader *r, const Node *node) {
    Preset *preset = &r->presets[r->presetCount++];
    preset->set = preset->layer = -1;
    const Node *sources = blockIn(node, "group_source_bindings");
    for (const Node *n = sources ? sources->child : NULL; n; n = n->next) {
        char words[96];
        if (!n->value) continue;
        take(words, sizeof(words), n->value, strlen(n->value));
        char *rest = words, *name = nextWord(&rest);
        Part part = name ? partNamed(name) : PartCount;
        // "inactive" are those the author once had there.
        if (part == PartCount || (rest && (SCFind(rest, "inactive") || SCFind(rest, "modeshift")))) continue;
        preset->groups[part] = lookUp(&r->groups, n->key);
    }
    // In old files the single buttons are not a group.
    if (!preset->groups[PartSwitches]) preset->groups[PartSwitches] = blockIn(node, "switch_bindings");
    return preset;
}

// What the author calls a set or a layer. Some games have the names somewhere else and only a
// sign for them in the file; what they call them in there is better than nothing. (Steam itself
// numbers them.)
static const char *titleOf(const Reader *r, const Preset *preset, const Node *action) {
    const char *title = textOf(r, valueIn(action, "title"));
    if (*title || !preset->name || SCBegins(preset->name, "preset_")) return title;
    return preset->name;
}

// Finds the action sets and the layers, and makes room for them.
static void readPresets(Reader *r) {
    const Node *actions = blockIn(r->body, "actions"), *actionLayers = blockIn(r->body, "action_layers");
    SCProfile *profile = r->out->profile;
    int sets = 0;
    for (const Node *n = r->body->child; n; n = n->next) {
        if (n->value || !same(n->key, "preset")) continue;
        if (r->presetCount == MAX_PRESETS) { note(r, SCSteamTooMany, kNowhere, SCSourceCount, SCInputCount, "set", NULL); break; }
        Preset *preset = addPreset(r, n);
        preset->name = valueIn(n, "name");
        preset->isLayer = preset->name && blockIn(actionLayers, preset->name) != NULL;
        if (preset->isLayer) continue;
        const char *title = titleOf(r, preset, preset->name ? blockIn(actions, preset->name) : NULL);
        preset->set = sets == 0 ? 0 : SCProfileAddSet(profile, -1);
        if (preset->set < 0) { preset->tooMany = true; note(r, SCSteamTooMany, kNowhere, SCSourceCount, SCInputCount, "set", title); continue; }
        sets++;
        if (!(preset->set == 0 && same(title, "default"))) take(profile->sets[preset->set]->name, SC_NAME_BYTES, title, strlen(title));
    }
    // The very first files had no action sets: they are one.
    if (r->presetCount == 0 && blockIn(r->body, "group_source_bindings")) addPreset(r, r->body)->set = 0;
    for (int i = 0; i < r->presetCount; i++) {
        Preset *preset = &r->presets[i];
        if (!preset->isLayer) continue;
        const Node *action = blockIn(actionLayers, preset->name);
        const char *parent = valueIn(action, "parent_set_name"), *title = titleOf(r, preset, action);
        const Preset *below = NULL;
        for (int p = 0; p < r->presetCount; p++) {
            const Preset *other = &r->presets[p];
            if (!other->isLayer && other->name && parent && same(other->name, parent)) below = other;
        }
        if (!below) { note(r, SCSteamMissing, kNowhere, SCSourceCount, SCInputCount, "layer", title); continue; }
        if (below->set < 0) continue;
        preset->set = below->set;
        preset->layer = SCProfileAddLayer(profile, below->set, -1);
        if (preset->layer < 0) { preset->tooMany = true; note(r, SCSteamTooMany, (Place){ below->set, -1 }, SCSourceCount, SCInputCount, "layer", title); continue; }
        take(profile->sets[preset->set]->layers[preset->layer]->name, SC_NAME_BYTES, title, strlen(title));
    }
}

static int whatItHas(const Reader *r) {
    const char *type = valueIn(r->body, "controller_type");
    if (type && *type) {
        for (int i = 0; i < COUNT(kControllers); i++) if (same(kControllers[i].type, type)) return kControllers[i].has;
        return HasDpad | HasRightStick;
    }
    // It does not say. Then a part it never mentions is one it does not have.
    static const struct { const char *part; int has; } parts[] = {
        { "dpad", HasDpad }, { "right_joystick", HasRightStick }, { "left_trackpad", HasPads }, { "right_trackpad", HasPads },
    };
    int has = 0;
    for (const Node *n = r->body->child; n; n = n->next) {
        const Node *sources = n->value ? NULL : same(n->key, "preset") ? blockIn(n, "group_source_bindings") : same(n->key, "group_source_bindings") ? n : NULL;
        for (const Node *b = sources ? sources->child : NULL; b; b = b->next) {
            for (int i = 0; b->value && i < COUNT(parts); i++) {
                size_t length = strlen(parts[i].part);
                if (SCBegins(b->value, parts[i].part) && (!b->value[length] || SCIsBlank(b->value[length]))) has |= parts[i].has;
            }
        }
    }
    return has;
}

#pragma mark - Interface

bool SCSteamLayoutIsOne(const char *text) {
    for (const char *found = text; (found = SCFind(found, "controller_mappings")); ) {
        found += strlen("controller_mappings");
        const char *next = found + (*found == '"');
        while (SCIsBlank(*next)) next++;
        if (*next == '{') return true;
    }
    return false;
}

// Sorts the texts of a language, and the groups, by what they are looked up by.
static bool readNames(Reader *r, const char *language) {
    const Node *languages = blockIn(r->body, "localization");
    const Node *local = language ? blockIn(languages, language) : NULL, *english = blockIn(languages, "english");
    for (const Node *n = local ? local->child : NULL; n; n = n->next) if (n->value && !addEntry(&r->texts, n->key, n)) return false;
    for (const Node *n = english ? english->child : NULL; n; n = n->next) if (n->value && !addEntry(&r->englishTexts, n->key, n)) return false;
    for (const Node *n = r->body->child; n; n = n->next) {
        const char *id = !n->value && same(n->key, "group") ? valueIn(n, "id") : NULL;
        if (id && !addEntry(&r->groups, id, n)) return false;
    }
    sortIndex(&r->texts);
    sortIndex(&r->englishTexts);
    sortIndex(&r->groups);
    return true;
}

// Steam changes the set by itself when the mouse pointer appears or disappears, if the layout
// wants it. Here there is no pointer.
static void readPointerSets(Reader *r) {
    static const char *const keys[] = { "action_set_trigger_cursor_show", "action_set_trigger_cursor_hide" };
    const Node *settings = blockIn(r->body, "settings");
    for (int i = 0; i < COUNT(keys); i++) {
        long number = numberIn(settings, keys[i], 0);
        if (number >= 1 && number <= r->presetCount) note(r, SCSteamPointerSet, kNowhere, SCSourceCount, SCInputCount, "", NULL);
    }
}

static void freeReader(Reader *r) {
    if (!r) return;
    closeFile(&r->file);
    free(r->groups.entries);
    free(r->texts.entries);
    free(r->englishTexts.entries);
    free(r);
}

// Forgets all sets and layers, and what was said about them.
static bool startAgain(Reader *r) {
    SCProfileFree(r->out->profile);
    r->out->profile = SCProfileCreate();
    r->out->commands = r->out->noteCount = r->notesHere = 0;
    r->presetCount = r->shiftCount = r->shiftsDone = 0;
    memset(r->presets, 0, sizeof(r->presets));
    memset(r->taken, 0, sizeof(r->taken));
    memset(r->guests, 0, sizeof(r->guests));
    memset(r->said, 0, sizeof(r->said));
    return r->out->profile != NULL;
}

// The sets first, because the layers go by them; and last what mode shifts became, because
// they can be in either.
static void readSetsAndLayers(Reader *r) {
    for (int i = 0; i < r->presetCount; i++) if (!r->presets[i].isLayer && r->presets[i].set >= 0) readSet(r, &r->presets[i]);
    for (int i = 0; i < r->presetCount; i++) {
        const Preset *preset = &r->presets[i];
        if (!preset->isLayer || preset->layer < 0) continue;
        for (int p = 0; p < r->presetCount; p++) {
            if (!r->presets[p].isLayer && r->presets[p].set == preset->set) { readLayer(r, preset, &r->presets[p]); break; }
        }
    }
    readShifts(r);
}

SCSteamLayout *SCSteamLayoutRead(const char *text, const char *language, char *problem, size_t problemSize) {
    if (problem && problemSize) problem[0] = 0;
#define FAIL(TEXT) do { if (problem) snprintf(problem, problemSize, "%s", TEXT); goto failed; } while (0)
    Reader *r = calloc(1, sizeof(*r));
    if (!r || !(r->out = calloc(1, sizeof(*r->out)))) FAIL("no memory");
    if (strnlen(text, MAX_TEXT + 1) > MAX_TEXT) FAIL("this is too large for a controller layout");
    if (!readFile(&r->file, text)) FAIL("the blocks of the file are nested too deeply");
    r->body = blockIn(&r->file.root, "controller_mappings");
    if (!r->body) FAIL("this is no controller layout of Steam's: there is no block \"controller_mappings\"");
    if (!readNames(r, language)) FAIL("no memory");
    r->has = whatItHas(r);
    r->steps = MAX_STEPS;
    const char *title = textOf(r, valueIn(r->body, "title"));
    take(r->out->title, sizeof(r->out->title), title, strlen(title));

    do {        // once more if there are mode shifts to leave out: their buttons have something else to do then
        if (!startAgain(r)) FAIL("no memory");
        if (r->file.brokenOff) note(r, SCSteamBrokenOff, kNowhere, SCSourceCount, SCInputCount, "", NULL);
        readPresets(r);
        bool any = false;
        for (int i = 0; i < r->presetCount; i++) any = any || !r->presets[i].isLayer;
        if (!any) FAIL("there is no action set in the layout; the file seems to be incomplete");
        readPointerSets(r);
        readSetsAndLayers(r);
        if (r->steps < 0) FAIL("there is too much in this to be a controller layout: it is too large");
    } while (findIdleShifts(r));
#undef FAIL

    SCSteamLayout *out = r->out;
    for (int i = 0; i < out->noteCount; i++) out->lost += SCSteamNoteIsLoss(out->notes[i].kind);
    freeReader(r);
    return out;
failed:
    if (r) SCSteamLayoutFree(r->out);
    freeReader(r);
    return NULL;
}

void SCSteamLayoutFree(SCSteamLayout *layout) {
    if (!layout) return;
    SCProfileFree(layout->profile);
    free(layout->notes);
    free(layout);
}
