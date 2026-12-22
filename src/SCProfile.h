// SCProfile — everything the controls do in one game: one or more action sets, each a whole
// layout (SCLayout), and layers, which change some of a set's controls while they are on.
//
// One set is in use at a time, the first one to begin with. Commands change to another
// (target `set2`) and put layers on and take them off (`addLayer1`, `removeLayer1`,
// `holdLayer1`): SCEngine does that. Layers can be on several at a time; the one put on last
// is on top.
//
// A layer says something about a control or it does not. What it does not mention is as in
// the set below, also when that is changed later. Where it gives a trackpad, a stick, ... another
// behavior, that control starts afresh: what the set says about its inputs belongs to the
// set's behavior. A layer that is held by a button and changes one control is what Steam
// calls a mode shift.
//
// The text form puts the set and the layer in front of a layout's keys:
//   rightPad = joystick            the first set, as in versions without sets
//   set1 = On foot                 a name for it
//   set2 = Driving                 a second set, and its name ("-" for none)
//   set2.mapA = rt                 what A does in it
//   layer1 = Aiming                a layer of the first set
//   layer1.rightPadSensitivity = 40
//   set2.layer1.mapA = none        A does nothing while that layer is on
// (_ may stand for the dot: an environment variable's name cannot contain one.)
// `layout = new` and `layout = full` do away with all sets and layers there are.

#ifndef SCPROFILE_H
#define SCPROFILE_H

#include "SCLayout.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    char     name[SC_NAME_BYTES];                       // the player's (UTF-8), or empty
    SCLayout layout;                                    // means something only where one of these says so
    bool     ownBehavior[SCSourceCount];
    bool     ownValue[SCSourceCount][SCSettingCount];
    bool     ownCommands[SCInputCount];
} SCLayer;

typedef struct {
    char     name[SC_NAME_BYTES];
    SCLayout layout;
    int      layerCount;
    SCLayer *layers[SC_MAX_LAYERS];
} SCActionSet;

typedef struct {
    int          setCount;                              // one at least
    SCActionSet *sets[SC_MAX_SETS];
} SCProfile;

// One set with the default layout. NULL without memory, as from SCProfileCopy.
SCProfile *SCProfileCreate(void);
SCProfile *SCProfileCopy(const SCProfile *profile);
void SCProfileFree(SCProfile *profile);
void SCProfileSetDefaults(SCProfile *profile);
bool SCProfileEqual(const SCProfile *a, const SCProfile *b);

#pragma mark - Sets and layers

// Adds one at the end, as a copy of number `like`, or, with -1, a default set or a layer that
// changes nothing. Returns its number, or -1 when there are as many as there can be.
int SCProfileAddSet(SCProfile *profile, int like);
int SCProfileAddLayer(SCProfile *profile, int set, int like);
// Takes one away (not the last set). Commands that changed to it lose that target, and
// disappear if they had no other; those that mean a later one still do.
void SCProfileRemoveSet(SCProfile *profile, int set);
void SCProfileRemoveLayer(SCProfile *profile, int set, int layer);

// SCLayoutSwapSides for a set and all of its layers.
void SCProfileSwapSides(SCProfile *profile, int set, SCSource source);

// Whether anything in the set or its layers has a command that presses `target`.
bool SCActionSetPresses(const SCActionSet *set, SCTarget target);
// Whether something does whatever the player has put on to stay: each of the layers, and any
// two of them. (A layer that is on only while something is held goes away by itself.)
bool SCActionSetAlwaysPresses(const SCActionSet *set, SCTarget target);

#pragma mark - Layers

// Puts the layer on `layout`.
void SCLayerPutOn(const SCLayer *layer, SCLayout *layout);
// Gives a source another behavior the way a layer does: its inputs start from what they do
// with that behavior by default.
void SCLayoutStartBehavior(SCLayout *layout, SCSource source, SCBehavior behavior);
// Makes the layer such that `below` with it on is `wanted`. What was the layer's own and is
// still as it was remains its own, even where it is no different from `below`.
void SCLayerTake(SCLayer *layer, const SCLayout *below, const SCLayout *wanted);
bool SCLayerIsEmpty(const SCLayer *layer);
bool SCLayerEqual(const SCLayer *a, const SCLayer *b);
// The set's layout with `count` of its layers on, the first of them lowest.
void SCProfileResolve(const SCProfile *profile, int set, const uint8_t *layers, int count, SCLayout *out);

#pragma mark - Text form

// What a key starts with: "set2.layer1.mapA" is set 1, layer 0, and `rest` is "mapA". The
// first set and no layer (-1) without it. `rest` is empty for a name.
typedef struct {
    int set, layer;
    const char *rest;       // within the key
} SCKeyPlace;

SCKeyPlace SCKeyPlaceOf(const char *key);

// As for a layout: SCLayoutOwnsKey, SCLayoutApplyAll and SCLayoutWrite.
bool SCProfileOwnsKey(const char *key);
void SCProfileApplyAll(SCProfile *profile, const char *const *keys, const char *const *values, int count,
                       SCLayoutProblem problem, void *context);
void SCProfileWrite(const SCProfile *profile, SCLayoutLine line, void *context);

// Calls `problem` for the commands that change to a set or put on a layer that is not there.
// To be called once everything has been applied.
void SCProfileCheck(const SCProfile *profile, SCLayoutProblem problem, void *context);

#ifdef __cplusplus
}
#endif

#endif
