// SCProfile — see SCProfile.h.

#include "SCProfile.h"
#include "SCPlainText.h"

#include <limits.h>

#pragma mark - Making and copying

static SCActionSet *newSet(const SCActionSet *like);

static void freeSet(SCActionSet *set) {
    if (!set) return;
    for (int i = 0; i < set->layerCount; i++) free(set->layers[i]);
    free(set);
}

static SCLayer *newLayer(const SCLayer *like) {
    SCLayer *layer = calloc(1, sizeof(*layer));
    if (!layer) return NULL;
    if (like) *layer = *like;
    else SCLayoutSetDefaults(&layer->layout);
    return layer;
}

static SCActionSet *newSet(const SCActionSet *like) {
    SCActionSet *set = calloc(1, sizeof(*set));
    if (!set) return NULL;
    if (!like) { SCLayoutSetDefaults(&set->layout); return set; }
    memcpy(set->name, like->name, sizeof(set->name));
    set->layout = like->layout;
    for (int i = 0; i < like->layerCount; i++) {
        if (!(set->layers[i] = newLayer(like->layers[i]))) { freeSet(set); return NULL; }
        set->layerCount++;
    }
    return set;
}

SCProfile *SCProfileCreate(void) {
    SCProfile *profile = calloc(1, sizeof(*profile));
    if (!profile) return NULL;
    if (!(profile->sets[0] = newSet(NULL))) { free(profile); return NULL; }
    profile->setCount = 1;
    return profile;
}

SCProfile *SCProfileCopy(const SCProfile *profile) {
    SCProfile *copy = calloc(1, sizeof(*copy));
    if (!copy) return NULL;
    for (int i = 0; i < profile->setCount; i++) {
        if (!(copy->sets[i] = newSet(profile->sets[i]))) { SCProfileFree(copy); return NULL; }
        copy->setCount++;
    }
    return copy;
}

void SCProfileFree(SCProfile *profile) {
    if (!profile) return;
    for (int i = 0; i < profile->setCount; i++) freeSet(profile->sets[i]);
    free(profile);
}

// One set without a name or layers. What it does stays.
static void keepOneSet(SCProfile *profile) {
    while (profile->setCount > 1) freeSet(profile->sets[--profile->setCount]);
    SCActionSet *set = profile->sets[0];
    while (set->layerCount > 0) free(set->layers[--set->layerCount]);
    memset(set->name, 0, sizeof(set->name));
}

void SCProfileSetDefaults(SCProfile *profile) {
    keepOneSet(profile);
    SCLayoutSetDefaults(&profile->sets[0]->layout);
}

bool SCLayerEqual(const SCLayer *a, const SCLayer *b) {
    if (strncmp(a->name, b->name, SC_NAME_BYTES) != 0) return false;
    if (memcmp(a->ownBehavior, b->ownBehavior, sizeof(a->ownBehavior)) || memcmp(a->ownValue, b->ownValue, sizeof(a->ownValue)) ||
        memcmp(a->ownCommands, b->ownCommands, sizeof(a->ownCommands))) return false;
    for (int source = 0; source < SCSourceCount; source++) {
        if (a->ownBehavior[source] && a->layout.behavior[source] != b->layout.behavior[source]) return false;
        for (int setting = 0; setting < SCSettingCount; setting++) {
            if (a->ownValue[source][setting] && a->layout.values[source][setting] != b->layout.values[source][setting]) return false;
        }
    }
    for (int input = 0; input < SCInputCount; input++) {
        if (a->ownCommands[input] && !SCCommandListEqual(&a->layout.commands[input], &b->layout.commands[input])) return false;
    }
    return true;
}

bool SCProfileEqual(const SCProfile *a, const SCProfile *b) {
    if (a->setCount != b->setCount) return false;
    for (int s = 0; s < a->setCount; s++) {
        const SCActionSet *x = a->sets[s], *y = b->sets[s];
        if (strncmp(x->name, y->name, SC_NAME_BYTES) != 0 || x->layerCount != y->layerCount || !SCLayoutEqual(&x->layout, &y->layout)) return false;
        for (int l = 0; l < x->layerCount; l++) if (!SCLayerEqual(x->layers[l], y->layers[l])) return false;
    }
    return true;
}

#pragma mark - Layers

bool SCLayerIsEmpty(const SCLayer *layer) {
    for (int source = 0; source < SCSourceCount; source++) {
        if (layer->ownBehavior[source]) return false;
        for (int setting = 0; setting < SCSettingCount; setting++) if (layer->ownValue[source][setting]) return false;
    }
    for (int input = 0; input < SCInputCount; input++) if (layer->ownCommands[input]) return false;
    return true;
}

void SCLayoutStartBehavior(SCLayout *layout, SCSource source, SCBehavior behavior) {
    SCLayoutSetBehavior(layout, source, behavior);
    for (int input = 0; input < SCInputCount; input++) {
        if (SCInputSource((SCInput)input) == source) SCLayoutResetCommands(layout, (SCInput)input);
    }
}

void SCLayerPutOn(const SCLayer *layer, SCLayout *layout) {
    for (int source = 0; source < SCSourceCount; source++) {
        SCBehavior behavior = (SCBehavior)layer->layout.behavior[source];
        if (layer->ownBehavior[source] && behavior != layout->behavior[source]) SCLayoutStartBehavior(layout, (SCSource)source, behavior);
        // (Setting a value also keeps the two ends of a range apart, one of which may be the set's.)
        for (int setting = 0; setting < SCSettingCount; setting++) {
            if (layer->ownValue[source][setting]) SCLayoutSetValue(layout, (SCSource)source, (SCSettingID)setting, layer->layout.values[source][setting]);
        }
    }
    for (int input = 0; input < SCInputCount; input++) {
        if (layer->ownCommands[input]) SCLayoutSetCommands(layout, (SCInput)input, &layer->layout.commands[input]);
    }
}

void SCLayerTake(SCLayer *layer, const SCLayout *below, const SCLayout *wanted) {
    SCLayout *base = malloc(sizeof(*base));
    if (!base) return;
    *base = *below;
    for (int source = 0; source < SCSourceCount; source++) {
        uint8_t behavior = wanted->behavior[source];
        bool other = behavior != below->behavior[source];
        layer->ownBehavior[source] = other || (layer->ownBehavior[source] && layer->layout.behavior[source] == behavior);
        layer->layout.behavior[source] = behavior;
        if (other) SCLayoutStartBehavior(base, (SCSource)source, (SCBehavior)behavior);
        for (int setting = 0; setting < SCSettingCount; setting++) {
            int32_t value = wanted->values[source][setting];
            bool *own = &layer->ownValue[source][setting];
            *own = value != base->values[source][setting] || (*own && layer->layout.values[source][setting] == value);
            layer->layout.values[source][setting] = value;
        }
    }
    for (int input = 0; input < SCInputCount; input++) {
        SCCommandList list, usual;
        SCLayoutGetCommands(wanted, (SCInput)input, &list);
        SCLayoutGetCommands(base, (SCInput)input, &usual);
        bool *own = &layer->ownCommands[input];
        *own = !SCCommandListEqual(&list, &usual) || (*own && SCCommandListEqual(&layer->layout.commands[input], &list));
        layer->layout.commands[input] = list;
    }
    free(base);
}

void SCProfileResolve(const SCProfile *profile, int set, const uint8_t *layers, int count, SCLayout *out) {
    const SCActionSet *s = profile->sets[set >= 0 && set < profile->setCount ? set : 0];
    *out = s->layout;
    for (int i = 0; i < count; i++) if (layers[i] < s->layerCount) SCLayerPutOn(s->layers[layers[i]], out);
}

#pragma mark - Sets and layers

int SCProfileAddSet(SCProfile *profile, int like) {
    if (profile->setCount == SC_MAX_SETS) return -1;
    SCActionSet *set = newSet(like >= 0 && like < profile->setCount ? profile->sets[like] : NULL);
    if (!set) return -1;
    profile->sets[profile->setCount] = set;
    return profile->setCount++;
}

int SCProfileAddLayer(SCProfile *profile, int set, int like) {
    SCActionSet *s = profile->sets[set];
    if (s->layerCount == SC_MAX_LAYERS) return -1;
    SCLayer *layer = newLayer(like >= 0 && like < s->layerCount ? s->layers[like] : NULL);
    if (!layer) return -1;
    s->layers[s->layerCount] = layer;
    return s->layerCount++;
}

// One of `count` things with numbers from `first` on is gone. Returns whether that changed `list`.
static bool forgetTarget(SCCommandList *list, int first, int count, int gone) {
    bool changed = false;
    for (int c = 0; c < list->count; ) {
        SCCommand *command = &list->commands[c];
        int before = command->targetCount, kept = 0;
        for (int t = 0; t < before; t++) {
            int target = command->targets[t], number = target - first;
            if (number == gone) continue;
            if (number > gone && number < count) target--;
            changed = changed || target != command->targets[t];
            command->targets[kept++] = (uint8_t)target;
        }
        command->targetCount = (uint8_t)kept;
        SCCommandTidy(command);
        kept = command->targetCount;
        changed = changed || kept != before;
        if (kept == 0 && before > 0) {
            memmove(command, command + 1, (size_t)(list->count - c - 1) * sizeof(*command));
            memset(&list->commands[--list->count], 0, sizeof(*command));
        } else {
            c++;
        }
    }
    return changed;
}

static void forgetTargets(SCActionSet *set, int first, int count, int gone) {
    for (int input = 0; input < SCInputCount; input++) {
        if (set->layout.custom[input]) {
            SCCommandList list = set->layout.commands[input];
            if (forgetTarget(&list, first, count, gone)) {
                // An input that did nothing else does what it does by default again.
                if (list.count) SCLayoutSetCommands(&set->layout, (SCInput)input, &list);
                else SCLayoutResetCommands(&set->layout, (SCInput)input);
            }
        }
        for (int l = 0; l < set->layerCount; l++) {
            SCLayer *layer = set->layers[l];
            if (!layer->ownCommands[input]) continue;
            SCCommandList *list = &layer->layout.commands[input];
            if (forgetTarget(list, first, count, gone) && list->count == 0) layer->ownCommands[input] = false;
        }
    }
}

void SCProfileRemoveSet(SCProfile *profile, int set) {
    if (profile->setCount < 2 || set < 0 || set >= profile->setCount) return;
    freeSet(profile->sets[set]);
    profile->setCount--;
    for (int i = set; i < profile->setCount; i++) profile->sets[i] = profile->sets[i + 1];
    profile->sets[profile->setCount] = NULL;
    for (int i = 0; i < profile->setCount; i++) forgetTargets(profile->sets[i], SCTargetSet, SC_MAX_SETS, set);
}

void SCProfileRemoveLayer(SCProfile *profile, int set, int layer) {
    if (set < 0 || set >= profile->setCount || layer < 0 || layer >= profile->sets[set]->layerCount) return;
    SCActionSet *s = profile->sets[set];
    free(s->layers[layer]);
    s->layerCount--;
    for (int i = layer; i < s->layerCount; i++) s->layers[i] = s->layers[i + 1];
    s->layers[s->layerCount] = NULL;
    forgetTargets(s, SCTargetAddLayer, SC_MAX_LAYERS, layer);
    forgetTargets(s, SCTargetRemoveLayer, SC_MAX_LAYERS, layer);
    forgetTargets(s, SCTargetHoldLayer, SC_MAX_LAYERS, layer);
}

// What the layer says about one side it says about the other.
static void swapLayer(SCLayer *layer, SCSource source) {
    SCSource other = SCSourceOpposite(source);
    SCLayout *layout = &layer->layout;
    bool own[SCInputCount];
    memcpy(own, layer->ownCommands, sizeof(own));
    memcpy(layout->custom, own, sizeof(own));       // to be taken as they are
    SCLayoutSwapSides(layout, source);
    for (int i = 0; i < SCInputCount; i++) {
        SCSource its = SCInputSource((SCInput)i);
        layer->ownCommands[i] = own[its == source || its == other ? SCInputOpposite((SCInput)i) : (SCInput)i];
        // (A layout does not keep a list that is its default.)
        SCCommandList list;
        SCLayoutGetCommands(layout, (SCInput)i, &list);
        layout->commands[i] = list;
    }
    bool behavior = layer->ownBehavior[source], values[SCSettingCount];
    layer->ownBehavior[source] = layer->ownBehavior[other];
    layer->ownBehavior[other] = behavior;
    memcpy(values, layer->ownValue[source], sizeof(values));
    memcpy(layer->ownValue[source], layer->ownValue[other], sizeof(values));
    memcpy(layer->ownValue[other], values, sizeof(values));
}

void SCProfileSwapSides(SCProfile *profile, int set, SCSource source) {
    if (set < 0 || set >= profile->setCount) return;
    SCActionSet *s = profile->sets[set];
    SCLayout *wanted = malloc(sizeof(*wanted) * (size_t)(s->layerCount + 1));
    if (!wanted) return;
    for (int l = 0; l < s->layerCount; l++) {
        wanted[l] = s->layout;
        SCLayerPutOn(s->layers[l], &wanted[l]);
        SCLayoutSwapSides(&wanted[l], source);
    }
    SCLayoutSwapSides(&s->layout, source);
    for (int l = 0; l < s->layerCount; l++) {
        swapLayer(s->layers[l], source);
        // Where a layer gives a source another behavior, its inputs do what they do by default,
        // and that was the other side's default.
        SCLayerTake(s->layers[l], &s->layout, &wanted[l]);
    }
    free(wanted);
}

bool SCActionSetPresses(const SCActionSet *set, SCTarget target) {
    if (SCLayoutPresses(&set->layout, target)) return true;
    SCLayout *layout = malloc(sizeof(*layout));
    bool presses = false;
    for (int l = 0; layout && !presses && l < set->layerCount; l++) {
        *layout = set->layout;
        SCLayerPutOn(set->layers[l], layout);
        presses = SCLayoutPresses(layout, target);
    }
    free(layout);
    return presses;
}

// Whether something in the set or its layers holds `layer` on without being held itself.
static bool holdsForGood(const SCActionSet *set, int layer) {
    SCLayout *layout = malloc(sizeof(*layout));
    bool holds = false;
    for (int l = -1; layout && !holds && l < set->layerCount; l++) {
        *layout = set->layout;
        if (l >= 0) SCLayerPutOn(set->layers[l], layout);
        for (int input = 0; !holds && input < SCInputCount; input++) {
            if (!SCInputExists((SCInput)input, (SCBehavior)layout->behavior[SCInputSource((SCInput)input)])) continue;
            SCCommandList list;
            SCLayoutGetCommands(layout, (SCInput)input, &list);
            for (int c = 0; c < list.count; c++) {
                const SCCommand *command = &list.commands[c];
                if (!command->toggle && !command->invert && input != SCInputAlways) continue;
                for (int t = 0; t < command->targetCount; t++) holds = holds || command->targets[t] == SCTargetHoldLayer + layer;
            }
        }
    }
    free(layout);
    return holds;
}

bool SCActionSetAlwaysPresses(const SCActionSet *set, SCTarget target) {
    int stays[SC_MAX_LAYERS], count = 0;
    for (int l = 0; l < set->layerCount; l++) {
        if (SCActionSetPresses(set, (SCTarget)(SCTargetAddLayer + l)) || holdsForGood(set, l)) stays[count++] = l;
    }
    SCLayout *layout = malloc(sizeof(*layout));
    bool always = layout != NULL;
    for (int below = -1; always && below < count; below++) {
        for (int above = -1; always && above < count; above++) {
            *layout = set->layout;
            if (below >= 0) SCLayerPutOn(set->layers[stays[below]], layout);
            if (above >= 0) SCLayerPutOn(set->layers[stays[above]], layout);
            always = SCLayoutPresses(layout, target);
        }
    }
    free(layout);
    return always;
}

#pragma mark - Text: the names of sets and layers

// How long the blank is that `text` begins with, in bytes; 0 if it begins with something else.
// These are the blanks of all languages, as the Chinese one: whoever reads the lines of a
// settings file takes them away from the ends of a value.
static size_t blankAt(const char *text) {
    static const char *const blanks[] = { " ", "\xC2\x85", "\xC2\xA0", "\xE1\x9A\x80", "\xE2\x80\xA8", "\xE2\x80\xA9", "\xE2\x80\xAF", "\xE2\x81\x9F", "\xE3\x80\x80" };
    for (size_t i = 0; i < sizeof(blanks) / sizeof(*blanks); i++) if (strncmp(text, blanks[i], strlen(blanks[i])) == 0) return strlen(blanks[i]);
    return strncmp(text, "\xE2\x80", 2) == 0 && (unsigned char)text[2] >= 0x80 && (unsigned char)text[2] <= 0x8B ? 3 : 0;     // U+2000 to U+200B
}

// A name is a value like any other: ";" would end it and "#" begin a comment, so these and
// "%" are written as %XX, and so are blanks at its ends.
static void encodeName(const char *name, char *out, size_t size) {
    size_t length = strlen(name), used = 0, begin = blankAt(name), end = length;
    while (end > 0 && ((unsigned char)name[end - 1] & 0xC0) == 0x80) end--;
    if (end > 0) end--;                                 // where its last character begins
    if (!blankAt(name + end)) end = length;
    for (size_t i = 0; i < length && used + 4 <= size; i++) {
        unsigned char c = (unsigned char)name[i];
        bool plain = c >= 0x20 && c != 0x7F && !strchr("%;#", c) && i >= begin && i < end;
        // The sign for "no name" is no name.
        if (length == 1 && c == '-') plain = false;
        if (plain) out[used++] = (char)c;
        else used += (size_t)snprintf(out + used, size - used, "%%%02X", c);
    }
    out[used] = 0;
}

static void decodeName(const char *text, char *out) {
    char whole[3 * SC_NAME_BYTES];
    size_t used = 0;
    if (strcmp(text, "-") == 0) text = "";
    while (*text && used + 1 < sizeof(whole)) {
        if (text[0] == '%' && SCIsHexDigit(text[1]) && SCIsHexDigit(text[2])) {
            char hex[3] = { text[1], text[2], 0 };
            int value = (int)strtol(hex, NULL, 16);
            if (value) whole[used++] = (char)value;
            text += 3;
        } else {
            whole[used++] = *text++;
        }
    }
    if (used >= SC_NAME_BYTES) {
        used = SC_NAME_BYTES - 1;
        while (used && ((unsigned char)whole[used] & 0xC0) == 0x80) used--;     // not within a character
    }
    memset(out, 0, SC_NAME_BYTES);
    memcpy(out, whole, used);
}

#pragma mark - Text: keys

// "set2.", "set2_" or a "set2" that ends the key: the number from 0, and `key` moves on.
// -1 if there is none.
static int numbered(const char **key, const char *word) {
    size_t length = strlen(word);
    if (!SCBegins(*key, word)) return -1;
    const char *c = *key + length;
    int number = 0;
    if (*c < '1' || *c > '9') return -1;
    for (; SCIsDigit(*c); c++) number = number < 1000 ? number * 10 + (*c - '0') : number;
    if (*c && *c != '.' && *c != '_') return -1;
    *key = *c ? c + 1 : c;
    return number - 1;
}

SCKeyPlace SCKeyPlaceOf(const char *key) {
    SCKeyPlace place = { 0, -1, key };
    int set = numbered(&place.rest, "set");
    if (set >= 0) place.set = set;
    place.layer = numbered(&place.rest, "layer");
    return place;
}

bool SCProfileOwnsKey(const char *key) {
    SCKeyPlace place = SCKeyPlaceOf(key);
    if (!*place.rest) return place.rest != key;         // a name
    SCKeyKind kind = SCLayoutLookUp(place.rest).kind;
    // `layout` is about everything, and the versions with old keys had no sets.
    if (kind == SCKeyLayout || kind == SCKeyOld) return place.rest == key;
    return kind != SCKeyUnknown;
}

static bool nothing(const char *value) {
    while (SCIsBlank(*value)) value++;
    return !*value;
}

// Whether the value is this word, in any capitals.
static bool says(const char *value, const char *word) {
    while (SCIsBlank(*value)) value++;
    size_t length = strlen(value);
    while (length && SCIsBlank(value[length - 1])) length--;
    return length == strlen(word) && SCBegins(value, word);
}

// One setting of a layer. "default" means what the set says.
static bool applyToLayer(SCLayer *layer, SCLayoutKey key, const char *rest, const char *value, char *problem, size_t size) {
    if (nothing(value)) return true;
    bool own = !says(value, "default");
    if (key.kind == SCKeyBehavior) {
        // Some behaviors are said with a setting in one word ("floating"): whatever the word
        // sets is the layer's own.
        SCLayout before = layer->layout;
        int32_t *values = layer->layout.values[key.source];
        for (int setting = 0; own && setting < SCSettingCount; setting++) values[setting] = INT32_MIN;
        bool fits = SCLayoutApply(&layer->layout, rest, value, problem, size);
        for (int setting = 0; own && setting < SCSettingCount; setting++) {
            if (values[setting] == INT32_MIN) values[setting] = before.values[key.source][setting];
            else if (fits) layer->ownValue[key.source][setting] = true;
        }
        if (fits) layer->ownBehavior[key.source] = own;
        return fits;
    }
    if (!SCLayoutApply(&layer->layout, rest, value, problem, size)) return false;
    if (key.kind == SCKeySetting) layer->ownValue[key.source][key.setting] = own;
    else layer->ownCommands[key.input] = own;
    return true;
}

typedef struct {
    SCLayoutProblem problem;
    void *context;
    const char *const *keys, *const *rests;     // the keys as they were given, and what the layout got of them
    int count, next;                            // `next`: the problems come in the order of the keys, so the next one is after this
} Teller;

static void tell(void *context, const char *key, const char *value, const char *problem) {
    Teller *t = context;
    for (int i = 0; i < t->count; i++) {
        int at = (t->next + i) % t->count;
        if (t->rests[at] != key) continue;
        key = t->keys[at];
        t->next = at + 1;
        break;
    }
    if (t->problem) t->problem(t->context, key, value, problem);
}

void SCProfileApplyAll(SCProfile *profile, const char *const *keys, const char *const *values, int count,
                       SCLayoutProblem problem, void *context) {
    if (count <= 0) return;
    SCKeyPlace *places = calloc((size_t)count, sizeof(*places));
    SCLayoutKey *found = calloc((size_t)count, sizeof(*found));
    const char **rests = calloc((size_t)count, sizeof(*rests)), **some = calloc((size_t)count, sizeof(*some)), **theirs = calloc((size_t)count, sizeof(*theirs));
    char text[900];
    if (!places || !found || !rests || !some || !theirs) goto done;

    // `layout` first: it may do away with all the sets there are.
    for (int i = 0; i < count; i++) {
        places[i] = SCKeyPlaceOf(keys[i]);
        rests[i] = places[i].rest;
        found[i] = SCLayoutLookUp(rests[i]);
        if (!SCProfileOwnsKey(keys[i])) { places[i].set = -1; continue; }
        if (found[i].kind != SCKeyLayout) continue;
        if (says(values[i], "new") || says(values[i], "full")) keepOneSet(profile);
        if (!SCLayoutApply(&profile->sets[0]->layout, keys[i], values[i], text, sizeof(text)) && problem) problem(context, keys[i], values[i], text);
        places[i].set = -1;
    }
    // Then what sets and layers there are, and their names. One that is mentioned is there,
    // and so are those with a lower number.
    for (int i = 0; i < count; i++) {
        SCKeyPlace *place = &places[i];
        if (place->set < 0) continue;
        if (place->set >= SC_MAX_SETS || place->layer >= SC_MAX_LAYERS) {
            snprintf(text, sizeof(text), "there can be no more than %d sets, and %d layers in each", SC_MAX_SETS, SC_MAX_LAYERS);
            if (problem) problem(context, keys[i], values[i], text);
            place->set = -1;
            continue;
        }
        while (profile->setCount <= place->set) if (SCProfileAddSet(profile, -1) < 0) goto done;
        SCActionSet *set = profile->sets[place->set];
        while (set->layerCount <= place->layer) if (SCProfileAddLayer(profile, place->set, -1) < 0) goto done;
        if (!*rests[i] && !nothing(values[i])) decodeName(values[i], place->layer < 0 ? set->name : set->layers[place->layer]->name);
    }
    for (int s = 0; s < profile->setCount; s++) {
        int chosen = 0;
        for (int i = 0; i < count; i++) {
            if (places[i].set != s || places[i].layer >= 0 || !*rests[i]) continue;
            some[chosen] = rests[i];
            theirs[chosen++] = values[i];
        }
        Teller teller = { problem, context, keys, rests, count, 0 };
        if (chosen) SCLayoutApplyAll(&profile->sets[s]->layout, some, theirs, chosen, tell, &teller);
    }
    for (int i = 0; i < count; i++) {
        if (places[i].set < 0 || places[i].layer < 0 || !*rests[i]) continue;
        SCLayer *layer = profile->sets[places[i].set]->layers[places[i].layer];
        // (Behaviors before settings, as in a layout: "floating" sets one.)
        if (found[i].kind == SCKeyBehavior && !applyToLayer(layer, found[i], rests[i], values[i], text, sizeof(text)) && problem) {
            problem(context, keys[i], values[i], text);
        }
    }
    for (int i = 0; i < count; i++) {
        if (places[i].set < 0 || places[i].layer < 0 || !*rests[i] || found[i].kind == SCKeyBehavior) continue;
        SCLayer *layer = profile->sets[places[i].set]->layers[places[i].layer];
        if (!applyToLayer(layer, found[i], rests[i], values[i], text, sizeof(text)) && problem) problem(context, keys[i], values[i], text);
    }
done:
    free(places);
    free(found);
    free(rests);
    free(some);
    free(theirs);
}

#pragma mark - Text: writing

typedef struct {
    SCLayoutLine line;
    void *context;
    char prefix[32];        // "set2.layer1."
} Writer;

static void writeLine(void *context, const char *key, const char *value) {
    const Writer *w = context;
    char whole[128];
    snprintf(whole, sizeof(whole), "%s%s", w->prefix, key);
    w->line(w->context, whole, value);
}

// Also says that the set or layer is there: a default set, or a layer that changes nothing,
// has no other line.
static void writeName(const Writer *w, const char *name) {
    char key[sizeof(w->prefix)], text[3 * SC_NAME_BYTES + 1];
    snprintf(key, sizeof(key), "%s", w->prefix);
    key[strlen(key) - 1] = 0;       // without its dot
    encodeName(name, text, sizeof(text));
    w->line(w->context, key, *text ? text : "-");
}

static void writeLayer(const SCLayer *layer, Writer *w) {
    writeName(w, layer->name);
    char key[64], text[4096];
    for (int source = SCSourceDpad; source < SCSourceCount; source++) {
        if (layer->ownBehavior[source]) writeLine(w, SCSourceKey((SCSource)source), SCBehaviorName((SCBehavior)layer->layout.behavior[source]));
        for (int setting = 0; setting < SCSettingCount; setting++) {
            if (!layer->ownValue[source][setting] || !SCSourceHasSetting((SCSource)source, (SCSettingID)setting)) continue;
            snprintf(key, sizeof(key), "%s%s", SCSourceKey((SCSource)source), SCSettingInfoFor((SCSettingID)setting)->key);
            SCSettingWrite((SCSettingID)setting, layer->layout.values[source][setting], text, sizeof(text));
            writeLine(w, key, text);
        }
    }
    for (int input = 0; input < SCInputCount; input++) {
        if (!layer->ownCommands[input]) continue;
        SCCommandListWrite((SCInput)input, &layer->layout.commands[input], text, sizeof(text));
        writeLine(w, SCInputKey((SCInput)input), text);
    }
}

void SCProfileWrite(const SCProfile *profile, SCLayoutLine line, void *context) {
    for (int s = 0; s < profile->setCount; s++) {
        const SCActionSet *set = profile->sets[s];
        Writer w = { line, context, "" };
        snprintf(w.prefix, sizeof(w.prefix), "set%d.", s + 1);
        if (s > 0 || set->name[0]) writeName(&w, set->name);
        if (s == 0) w.prefix[0] = 0;        // as in versions without sets
        SCLayoutWrite(&set->layout, writeLine, &w);
        size_t used = strlen(w.prefix);
        for (int l = 0; l < set->layerCount; l++) {
            snprintf(w.prefix + used, sizeof(w.prefix) - used, "layer%d.", l + 1);
            writeLayer(set->layers[l], &w);
        }
    }
}

static void checkList(const SCProfile *profile, int s, const char *prefix, SCInput input, const SCCommandList *list, SCLayoutProblem problem, void *context) {
    for (int c = 0; c < list->count; c++) {
        for (int t = 0; t < list->commands[c].targetCount; t++) {
            int target = list->commands[c].targets[t];
            if (target < SCTargetSet) continue;
            bool there = target < SCTargetAddLayer ? target - SCTargetSet < profile->setCount
                                                   : (target - SCTargetAddLayer) % SC_MAX_LAYERS < profile->sets[s]->layerCount;
            if (there) continue;
            char key[96], text[4096], what[120];
            snprintf(key, sizeof(key), "%s%s", prefix, SCInputKey(input));
            SCCommandListWrite(input, list, text, sizeof(text));
            if (target < SCTargetAddLayer) snprintf(what, sizeof(what), "there is no set%d", target - SCTargetSet + 1);
            else snprintf(what, sizeof(what), "there is no layer%d in set%d", (target - SCTargetAddLayer) % SC_MAX_LAYERS + 1, s + 1);
            problem(context, key, text, what);
        }
    }
}

void SCProfileCheck(const SCProfile *profile, SCLayoutProblem problem, void *context) {
    for (int s = 0; s < profile->setCount; s++) {
        const SCActionSet *set = profile->sets[s];
        for (int l = -1; l < set->layerCount; l++) {
            char prefix[32] = "";
            if (s > 0) snprintf(prefix, sizeof(prefix), "set%d.", s + 1);
            if (l >= 0) snprintf(prefix + strlen(prefix), sizeof(prefix) - strlen(prefix), "layer%d.", l + 1);
            for (int input = 0; input < SCInputCount; input++) {
                if (l < 0 ? !set->layout.custom[input] : !set->layers[l]->ownCommands[input]) continue;
                checkList(profile, s, prefix, (SCInput)input, l < 0 ? &set->layout.commands[input] : &set->layers[l]->layout.commands[input], problem, context);
            }
        }
    }
}
