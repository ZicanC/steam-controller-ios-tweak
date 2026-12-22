// SCEngine — turns a layout (SCLayout) and the controller's reports into the controller the
// game sees: which buttons are pressed, where the sticks and triggers are, and which haptic
// pulses go with it.
//
// Plain C without globals or clocks of its own: the caller passes the time, so everything is
// unit-tested on the Mac. Not thread-safe; SCCore calls it under its lock.

#ifndef SCENGINE_H
#define SCENGINE_H

#include <stdbool.h>
#include <stdint.h>

#include "SCLayout.h"
#include "SCProtocol.h"

#ifdef __cplusplus
extern "C" {
#endif

// What holds for the controller as a whole, whatever the layout.
typedef struct {
    double stickDeadZone;       // 0..0.9: what SCDeadZoneController means
    double tickDistance;        // a tick each time a thumb has slid this far on a trackpad (which is 2 wide)
} SCEngineOptions;

typedef struct {
    // SC_BTN_* bits, as the elements of the game's controller: a back button's bit is its own
    // element, SC_BTN_LT_FULL is the left trigger pressed all the way by whatever control.
    uint32_t buttons;
    // Buttons that are being pressed again and again right now, in both halves of the beat.
    // Nobody may keep them pressed any longer than `buttons` says.
    uint32_t repeated;
    float lx, ly, rx, ry;       // -1..1, +y up
    float lt, rt;               // 0..1
    uint32_t overlayPresses;    // how often the floating menu has been asked for since the engine was created
    uint16_t pulse[2];          // haptic pulse this update asks for on the left and the right trackpad, in
                                // microseconds at normal strength; 0 = none
} SCEngineOutput;

typedef struct SCEngine SCEngine;

SCEngine *SCEngineCreate(const SCLayout *layout, SCEngineOptions options);
void SCEngineFree(SCEngine *engine);

// Exchanges the layout while the controller is in use. What the change does not concern goes
// on undisturbed. An input whose commands or behavior are different now lets go of what it
// was pressing, and counts as not pressed until the player has let go of it: a button held
// while its command is being changed must not press the new one.
void SCEngineSetLayout(SCEngine *engine, const SCLayout *layout);
const SCLayout *SCEngineLayout(const SCEngine *engine);
void SCEngineSetOptions(SCEngine *engine, SCEngineOptions options);

// Forgets everything that is going on: the link was lost.
void SCEngineReset(SCEngine *engine);

// One report. `now` in seconds, on any clock that does not jump.
void SCEngineUpdate(SCEngine *engine, const SCRawState *state, double now, SCEngineOutput *out);

// No report has come for a while but time has passed: a long press can become due, a tap
// can end. With `touchLost` the trackpads count as not touched from here on (reports stopped
// although the controller should be sending them all the time). Before the first report
// this leaves `out` empty.
void SCEngineTick(SCEngine *engine, double now, bool touchLost, SCEngineOutput *out);

#ifdef __cplusplus
}
#endif

#endif
