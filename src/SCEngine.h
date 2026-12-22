// SCEngine — turns a profile (SCProfile: the layouts of a game) and the controller's reports
// into the controller the game sees: which buttons are pressed, where the sticks and triggers
// are, and which haptic pulses go with it.
//
// It also follows the commands that change the set or put layers on. An input that is held
// at such a change finishes what it has begun: it goes on pressing the same thing until the
// player lets go of it. Only its next press is the new set's.
//
// Plain C without globals or clocks of its own: the caller passes the time, so everything is
// unit-tested on the Mac. Not thread-safe; SCCore calls it under its lock.

#ifndef SCENGINE_H
#define SCENGINE_H

#include <stdbool.h>
#include <stdint.h>

#include "SCLayout.h"
#include "SCProfile.h"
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
    uint8_t set;                // the set in use, counted from 0
    uint8_t layers;             // the layers that are on: bit 0 is the first
    bool gyro;                  // the gyro is switched on. As camera (SCBehaviorGyroCamera) its part of the
                                // sticks is the caller's to add: that takes every single sample.
} SCEngineOutput;

// What the motion sensors say. All in degrees and degrees per second.
typedef struct {
    bool   live;                // they are delivering
    double steer, pitch;        // how the controller is held: SCTilt
    double turning[3];          // to the right, by each SCGyroSteer
    double lifting;             // the far edge rising
} SCEngineMotion;

typedef struct SCEngine SCEngine;

// The engine keeps a copy of the profile. NULL without memory.
SCEngine *SCEngineCreateWithProfile(const SCProfile *profile, SCEngineOptions options);
// With one set and no layers.
SCEngine *SCEngineCreate(const SCLayout *layout, SCEngineOptions options);
void SCEngineFree(SCEngine *engine);

// Exchanges the profile while the controller is in use, for one that was edited. What the
// change does not concern goes on undisturbed, and the set in use stays in use. An input
// whose commands or behavior are different now lets go of what it was pressing, and counts as
// not pressed until the player has let go of it: a button held while its command is being
// changed must not press the new one. (A set or a layer that is gone changes what the numbers
// of the others mean: then it goes on with the first set, or without layers.)
void SCEngineSetProfile(SCEngine *engine, const SCProfile *profile);
// The same for another profile altogether, which begins with its first set.
void SCEngineStartProfile(SCEngine *engine, const SCProfile *profile);
void SCEngineSetLayout(SCEngine *engine, const SCLayout *layout);
const SCProfile *SCEngineProfile(const SCEngine *engine);
// What holds now: the set in use with the layers that are on.
const SCLayout *SCEngineLayout(const SCEngine *engine);
void SCEngineSetOptions(SCEngine *engine, SCEngineOptions options);

// The motion that goes with the next updates, until the next call.
void SCEngineSetMotion(SCEngine *engine, const SCEngineMotion *motion);

// Has a flick stick turn the camera by so many degrees to the right, as its settings say: to
// see whether its turning speed is the game's. false, and nothing happens, while `source` is
// none in the set in use.
bool SCEngineTurnCamera(SCEngine *engine, SCSource source, double degrees);

// Forgets everything that is going on: the link was lost. It begins with the first set again.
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
