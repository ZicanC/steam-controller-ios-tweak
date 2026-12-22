// SCSteamLayout — takes over a controller layout from Steam.
//
// Steam keeps each layout in a text file (.vdf, "controller_mappings"), for this controller
// and for every other one it knows. What such a file says is much the same as what a
// SCProfile can say, because the latter is modelled on it: action sets, layers, mode shifts,
// behaviors, commands. What it cannot say is left out, and listed: a game on an iPad gets a
// controller and nothing else, so there is nobody to press a key of a keyboard for.
//
// The rules:
//   - A control for which the file has nothing does nothing, as in Steam.
//   - A control for which the file has something that cannot be taken over does what it does
//     without the file: what the tweak has for it by default or, in a layer, what the set says.
//   - A mouse becomes the right stick, except that of the gyro. The gyro reaches games as
//     motion; it only pushes a stick where the file itself says so.
//   - A mode shift becomes a layer that is on while its button is held. It belongs to the button:
//     a layer that gives the button something else to do leaves the mode shift with it. One that
//     leads to nothing that could be taken over is left out, so that the button does not make
//     the control go dead.
//   - A layer with a mode that the set has, too, changes what it mentions. The settings of both
//     are read as one, because some of them count only together.
//   - Steam writes only what differs from its defaults. Where these are known and are not the
//     tweak's, they are filled in.
//
// The format is not documented. It was worked out from public files and from what Steam's own
// editor says about its settings.

#ifndef SCSTEAMLAYOUT_H
#define SCSTEAMLAYOUT_H

#include "SCProfile.h"

#ifdef __cplusplus
extern "C" {
#endif

// What is not as it was in Steam.
typedef enum {
    // Left out:
    SCSteamKey,             // `text` is the key: "Left Shift"
    SCSteamMouseButton,     // "Left", "Scroll Up"
    SCSteamGameAction,      // the game's own action, which only its version for Steam knows: "Jump"
    SCSteamFunction,        // one of Steam's own functions: "Screenshot"
    SCSteamMenu,            // a menu on the screen
    SCSteamMouseRegion,
    SCSteamGyroMouse,       // the gyro moved the mouse; it is left alone
    SCSteamCenterPad,       // the touchpad of a PlayStation controller
    SCSteamWheelList,       // a wheel that goes through a list of commands
    SCSteamChordOfSeveral,  // a chord for which several buttons have to be held, or one that is not known
    SCSteamTooMany,         // more sets, layers, commands or buttons than there can be: `text` says which ("set")
    SCSteamMissing,         // changes to a set or a layer, or to a mode, that is not in the file
    SCSteamModeShift,       // a mode shift to something of which nothing could be taken over, or with a button that is not
                            // there in the mode its part is in; `text` is what it is for, as the file calls it: "gyro"
    SCSteamUnknown,         // something this version does not know: `text` is what the file calls it
    SCSteamPointerSet,      // changes to an action set when the mouse pointer appears or disappears
    SCSteamBrokenOff,       // the file ends before its last block does: something may be missing
    // Done in another way:
    SCSteamPadMouse,        // a trackpad moved the mouse, and pushes the right stick now
    SCSteamStickMouse,      // so did a stick
    SCSteamGyroStick,       // the file wants the gyro to push a stick, and it does
    SCSteamFlickStick,      // needs to be told how fast the game turns
    SCSteamSoftPress,       // a light press is taken for any press
    SCSteamNoteKindCount
} SCSteamNoteKind;

#define SCSteamNoteIsLoss(kind) ((kind) < SCSteamPadMouse)

typedef struct {
    SCSteamNoteKind kind;
    int      set, layer;            // where: numbers in the profile, or -1
    SCSource source;                // SCSourceCount if it is about none
    SCInput  input;                 // SCInputCount if it is about none
    char     text[96];              // see the kinds; several of the same input are in one, "W, A"
    char     label[SC_NAME_BYTES];  // what the author of the layout called it, or empty
} SCSteamNote;

typedef struct {
    SCProfile   *profile;
    char         title[96];         // of the layout, or empty
    int          commands;          // how many were taken over
    int          lost;              // how many of the notes are about something that was not
    int          noteCount;
    SCSteamNote *notes;
} SCSteamLayout;

// Whether the text looks like such a file, and not like the tweak's own settings.
bool SCSteamLayoutIsOne(const char *text);

// NULL if it is not one, if it is far larger than any (over 4 MB), or if it is so damaged that no
// action set is left; `problem` then says why (for the log, in English). `language` is what Steam
// calls the language for the names in the file ("schinese"); if they are not there in it, the
// English ones are used. The text is UTF-8.
SCSteamLayout *SCSteamLayoutRead(const char *text, const char *language, char *problem, size_t problemSize);
void SCSteamLayoutFree(SCSteamLayout *layout);

#ifdef __cplusplus
}
#endif

#endif
