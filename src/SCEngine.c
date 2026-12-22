// SCEngine — see SCEngine.h.
//
// One update goes through these steps:
//   1. the report and each source's behavior say which inputs are down (a trackpad as d-pad
//      turns a thumb's position into directions, a trigger's style decides about its pulls)
//   2. a gesture per input tells a regular press from a long and a double one
//   3. the commands the gestures set off press their targets, with delays, toggling, repeats
//   4. sticks and triggers are shaped and added
//   5. a command that changes the set or the layers does so for the updates after this one
//
// Steam publishes no numbers for most of what follows, so the constants are this file's own.

#include "SCEngine.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "SCMath.h"

#define FULL 32767.0        // full scale of the controller's own units

static const double kTapSeconds = 0.06;             // how long something stays pressed that only taps
static const uint16_t kLevelMicros[SCHapticLevelCount] = { 0, 150, 300, 600 };
static const uint16_t kClickMicros = 450, kUnclickMicros = 250;     // a trackpad pressed down, and let go

// Triggers
static const double kTriggerSlack = 1000;           // released this far below the threshold
static const double kTriggerHeld = 0.3 * FULL;      // pulled this far it is held, as the partner of a chord and for the gyro
static const double kTriggerLowest = 300;           // a threshold of zero still needs a touch
static const double kHairTravel = 1500;             // a hair trigger answers to a change of direction this large
static const double kHipWindow[] = { [SCTriggerHipAggressive] = 0.10, [SCTriggerHipNormal] = 0.20,
                                     [SCTriggerHipRelaxed] = 0.35, [SCTriggerHipExclusive] = 0.20 };

// Directions
static const double kDirectionSlack = 3.0;          // degrees a pressed direction reaches beyond its edge
static const double kQuarterSlack = 5.0;            // the same for the layout without overlap
static const double kCrossGateHalf = 55.0;          // half-angle of a direction: diagonals only 20 degrees wide
static const double kEvenHalf = 67.5;               // eight equal sectors

// A trackpad as joystick
static const double kFullSpeed = 5.0;               // pad half-widths per second for full deflection at 100 %
static const double kSpeedSmoothing = 0.025;        // seconds
static const double kJitter = 0.004;                // a resting thumb trembles this much, in pad half-widths
static const double kRampOfPrecision = 0.06;        // of full speed: how far the minimum output is ramped in at precision 100
static const double kFlickSpeed = 0.5;              // slower than this at release and the ball does not run on
static const double kBallStops = 0.1;
static const double kFriction[] = { [SCFrictionOff] = 0, [SCFrictionLow] = 1.0, [SCFrictionMedium] = 2.2,
                                    [SCFrictionHigh] = 5.0, [SCFrictionNone] = 0 };     // of its speed, lost per second
// Swipes and the wheel
static const double kNotchOn = 0.05, kNotchOff = 0.04;      // seconds: each is a tap a game notices, also at 30 frames a second
static const int kNotchesWaiting = 3;               // more than that and it would still be tapping long after the thumb has stopped
static const double kSwipeRest = 0.15;              // the gyro has to be calm for so long between two swipes: the way back is none

// A flick stick, and the tilted controller
static const double kFlickSettle = 0.025;           // seconds in which the camera gets to where it should be, if the game is quick enough
static const double kFlickTremble = 0.4;            // degrees a stick at rest seems to go round
static const double kFlickTick = 10.0;              // degrees from tick to tick
static const double kTiltRamp = 2.0;                // degrees in which the minimum output comes in

static const int kLostReportsKept = 2;              // a touch gone for this many reports may still be the same one
static const double kStaleSeconds = 0.05;           // without a report for this long the thumb counts as resting
static const double kStickRest = 0.12;              // well past what a stick reads at rest

enum { Up, Down, Left, Right };                     // as the direction inputs follow each other in SCInput
#define BIT(direction) (1u << (direction))

#pragma mark - State

// Changes of a command that are still to come. Eight presses fit; more than that within the
// longest delays are left out.
#define PENDING 16

typedef struct {
    double   at[PENDING];
    uint32_t rising;            // bit i: at[i] turns the command on; otherwise off
    int      pending;
    int      depth;             // presses that have begun and not ended yet
    bool     held;              // the gesture is holding it
    bool     toggled, on;
    double   since;             // when it turned on, or was set off again while on
    long     beat;              // repeat: how many since then
    int      turn;              // cycle: whose turn it is; -1 before the first
} Command;

typedef struct {
    bool   down;
    int    presses;             // of the gesture under way: 0 none yet, 1 the first, 2 the second
    double since;               // when its first press began
    bool   taken;               // it has become a long or a double press
    bool   pressWaits, releaseWaits;    // interruptable commands waiting for that to be ruled out
} Gesture;

typedef struct {
    bool   soft;                // the soft pull, before the style has its say
    bool   fired;               // ... and after
    double turning;             // hair: the furthest point since the last change of direction
    double crossedAt;           // hip fire: when the threshold was passed
    enum { HipIdle, HipWaiting, HipSoft, HipFull } hip;
    double tapUntil;
} Trigger;

// Taps of a direction that are still to come.
typedef struct {
    int    waiting;
    double until, next;         // the end of the one that is shown, and when the next may begin
} Taps;

// A stick, a trackpad or the gyro.
typedef struct {
    unsigned directions;
    double   pulsesSince;       // analog emulation: when the first direction was pressed
    bool     beyondRing;
    bool     engaged;           // wheel: it is being turned; flick stick: it is pushed out
    double   angle;             // ... and stood there last, degrees clockwise from the far side
    double   travelled;         // degrees since the last notch, or the last tick
    double   toTurn;            // flick stick: what the camera still has to turn
    Taps     taps[4];
    bool     swiped;            // with this touch
    double   fromX, fromY;      // where the way of the next swipe begins
    double   calmSince;         // gyro
    SCPadFeel feel;
    // Trackpads only from here on
    bool   touching;            // and x, y are known
    bool   landed;              // with this report
    int    lost;                // reports since the touch went away, while it may still come back
    double x, y;                // the thumb, without the trembling
    double dx, dy;              // its movement in the time of one report
    double landX, landY;
    bool   moving;              // it has left the movement threshold
    double vx, vy;              // the ball, in pad half-widths per second
    bool   rolling;             // it runs on after a flick
    double rolled;              // since the last tick
    SCPadSwipe swipe;
} Surface;

// Who says whether an input is down. A layer can change the very control that holds it on:
// switch it off, or move the point from which on it counts. What is in effect then does not see
// the press that is going on; the layer would end, the press be back, and so on with every
// report. In that case the control itself has the say, until it is let go.
typedef enum { ByLayout, Unsure, ByControl } Judge;     // Unsure: the next update will show

// How long one report lasts. Reports arrive several at a time over Bluetooth, so the time
// between two arrivals says little; their numbers and a second of patience say it all.
typedef struct {
    bool    started;
    uint8_t seq;
    double  last;
    double  windowStart;
    int     windowReports;
    bool    measured;
    double  seconds;
} Pace;

struct SCEngine {
    SCProfile *profile;
    int      set;                               // the one in use
    unsigned added, on;                         // its layers: put on to stay, and all that are on now
    uint8_t  order[SC_MAX_LAYERS];              // the latter, the topmost last
    int      layerCount;
    SCLayout layout;                            // what all that comes to
    SCEngineOptions options;
    SCCommandList next[SCInputCount];           // what `layout` has the inputs do, with what their source says about it
    SCCommandList commands[SCInputCount];       // what they are doing
    uint8_t from[SCInputCount];                 // the set these are from: a layer's number means one of that set
    bool    stale[SCInputCount];                // `next` is something else by now, but the input is not done with these
    bool    owed[SCInputCount];                 // ... and was held when that changed: its release is news to the new ones
    uint8_t judge[SCInputCount];                // Judge
    double  pulledPast[2];                      // ... of a soft pull: the threshold it counts from
    bool    down[SCInputCount];                 // in the last update
    bool    muted[SCInputCount];                // counts as up until it has been up
    Gesture gestures[SCInputCount][2];          // [1]: of the inverted input
    Command run[SCInputCount][SC_MAX_COMMANDS];
    unsigned dpadBefore, dpadWinner;
    Trigger triggers[2];
    Surface sticks[2], pads[2], gyro;
    SCEngineMotion motion;
    bool    gyroOn, gyroPressed, gyroToggled;   // whether it is on, whether its buttons are held, and what those left behind
    bool    hasNeutral;
    double  neutralPitch;                       // how the controller was held when it was switched on
    Pace    pace;
    bool    hasState;
    SCRawState state;
    double  lastReport, lastUpdate;
    bool    overlayWas;
    uint32_t overlayPresses;
};

// What an update adds up.
typedef struct {
    bool     down[SCInputCount];
    bool     held[SCInputCount];        // whatever the behaviors make of them: the partners of chords, the gyro's buttons
    uint32_t buttons, repeated;
    unsigned pushed[2];         // the sticks' directions pressed by commands
    float    stick[2][2];
    float    trigger[2];
    bool     overlay;
    uint16_t pulse[2];
    int      set;               // the set to change to, counted from 1; 0 = none
    unsigned add, remove, hold; // layers
    bool     letGo[SCInputCount];       // was down in the last update, and is no longer
} Frame;

static double clampd(double v, double lo, double hi) { return v < lo ? lo : (v > hi ? hi : v); }

static void wantPulse(Frame *frame, bool right, uint16_t micros) {
    if (micros > frame->pulse[right]) frame->pulse[right] = micros;
}

static void addStick(Frame *frame, int stick, double x, double y) {
    // Per axis whichever is further from the centre, so that a stick at rest never masks a
    // trackpad and the other way round.
    frame->stick[stick][0] = SCStronger(frame->stick[stick][0], (float)clampd(x, -1, 1));
    frame->stick[stick][1] = SCStronger(frame->stick[stick][1], (float)clampd(y, -1, 1));
}

static void addPushedStick(Frame *frame, int stick, unsigned directions) {
    double x = ((directions & BIT(Right)) != 0) - ((directions & BIT(Left)) != 0);
    double y = ((directions & BIT(Up)) != 0) - ((directions & BIT(Down)) != 0);
    double k = x != 0 && y != 0 ? M_SQRT1_2 : 1.0;      // a stick's own diagonal is no longer than its axes
    addStick(frame, stick, x * k, y * k);
}

#pragma mark - Commands

static void removePending(Command *c, int i) {
    int last = --c->pending;
    c->at[i] = c->at[last];
    uint32_t rising = (c->rising >> last) & 1;
    c->rising = (c->rising & ~(1u << i) & ~(1u << last)) | (i != last ? rising << i : 0);
}

static void addPending(Command *c, double at, bool rising) {
    if (c->pending == PENDING) return;
    c->at[c->pending] = at;
    if (rising) c->rising |= 1u << c->pending; else c->rising &= ~(1u << c->pending);
    c->pending++;
}

// A press always finds room for its end: `held` keeps one place.
static bool hasRoom(const Command *c) { return c->pending + 2 + c->held <= PENDING; }

static void press(Command *c, const SCCommand *command, double now) {
    if (c->held || !hasRoom(c)) return;
    addPending(c, now + command->startDelay / 1000.0, true);
    c->held = true;
}

static void release(Command *c, const SCCommand *command, double now) {
    if (!c->held) return;
    c->held = false;
    addPending(c, now + (command->startDelay + command->endDelay) / 1000.0, false);
}

static void tap(Command *c, const SCCommand *command, double now) {
    if (!hasRoom(c)) return;
    addPending(c, now + command->startDelay / 1000.0, true);
    addPending(c, now + (command->startDelay + command->endDelay) / 1000.0 + kTapSeconds, false);
}

static uint32_t targetBit(SCTarget target) {
    switch (target) {
        case SCTargetA: return SC_BTN_A;
        case SCTargetB: return SC_BTN_B;
        case SCTargetX: return SC_BTN_X;
        case SCTargetY: return SC_BTN_Y;
        case SCTargetLB: return SC_BTN_LB;
        case SCTargetRB: return SC_BTN_RB;
        case SCTargetLT: return SC_BTN_LT_FULL;
        case SCTargetRT: return SC_BTN_RT_FULL;
        case SCTargetL3: return SC_BTN_L3;
        case SCTargetR3: return SC_BTN_R3;
        case SCTargetDpadUp: return SC_BTN_DPAD_UP;
        case SCTargetDpadDown: return SC_BTN_DPAD_DOWN;
        case SCTargetDpadLeft: return SC_BTN_DPAD_LEFT;
        case SCTargetDpadRight: return SC_BTN_DPAD_RIGHT;
        case SCTargetMenu: return SC_BTN_MENU;
        case SCTargetView: return SC_BTN_VIEW;
        case SCTargetSteam: return SC_BTN_STEAM;
        case SCTargetPaddleL4: return SC_BTN_L4;
        case SCTargetPaddleR4: return SC_BTN_R4;
        case SCTargetPaddleL5: return SC_BTN_L5;
        case SCTargetPaddleR5: return SC_BTN_R5;
        case SCTargetQAM: return SC_BTN_QAM;
        default: return 0;
    }
}

// Sets change and layers go on or off with the beginning of a press, and are held on for all
// of it. `own` is whether the command is one of the set in use, whose layers it means.
static void askForLayout(Frame *frame, SCTarget target, bool struck, bool own) {
    if (target < SCTargetAddLayer) {
        if (struck) frame->set = target - SCTargetSet + 1;
    } else if (own) {
        unsigned layer = BIT((target - SCTargetAddLayer) % SC_MAX_LAYERS);
        if (target >= SCTargetHoldLayer) frame->hold |= layer;
        else if (struck && target >= SCTargetRemoveLayer) frame->remove |= layer;
        else if (struck) frame->add |= layer;
    }
}

static void pressTarget(Frame *frame, SCTarget target, bool pressed, bool struck, bool own, bool repeats) {
    uint32_t bit = targetBit(target);
    if (repeats) frame->repeated |= bit;
    if (!pressed) return;
    frame->buttons |= bit;
    if (target >= SCTargetSet && target < SCTargetCount) askForLayout(frame, target, struck, own);
    if (target >= SCTargetLStickUp && target <= SCTargetLStickRight) frame->pushed[0] |= BIT(target - SCTargetLStickUp);
    if (target >= SCTargetRStickUp && target <= SCTargetRStickRight) frame->pushed[1] |= BIT(target - SCTargetRStickUp);
    if (target == SCTargetOverlay) frame->overlay = true;
}

static void runCommand(Command *c, const SCCommand *command, bool rightSide, bool own, double now, Frame *frame) {
    int risen = 0, turn = c->turn;
    for (int i = 0; i < c->pending; ) {
        if (((c->rising >> i) & 1) && c->at[i] <= now) { removePending(c, i); c->depth++; risen++; }
        else i++;
    }
    // A press shows for one update at least, also when its end is due already.
    for (int i = 0; !risen && i < c->pending; ) {
        if (!((c->rising >> i) & 1) && c->at[i] <= now) { removePending(c, i); c->depth--; }
        else i++;
    }
    bool was = c->on;
    if (command->toggle) {
        if (risen & 1) c->toggled = !c->toggled;
        c->on = c->toggled;
    } else {
        c->on = c->depth > 0;
    }
    if (c->on != was) wantPulse(frame, rightSide, kLevelMicros[command->haptics < SCHapticLevelCount ? command->haptics : 0]);
    if (c->on && (!was || (risen && !command->toggle))) {
        c->since = now;
        c->beat = 0;
        c->turn++;
    }
    if (!c->on || command->targetCount == 0) return;

    bool pressed = true;
    if (command->repeat && command->repeatInterval > 0) {
        double interval = command->repeatInterval / 1000.0;
        long beat = (long)((now - c->since) / interval);
        if (beat != c->beat) { c->beat = beat; c->turn++; }
        pressed = (now - c->since) - beat * interval < interval / 2;
    }
    bool struck = c->turn != turn;          // the press begins with this update
    if (command->cycle) {
        pressTarget(frame, (SCTarget)command->targets[c->turn % command->targetCount], pressed, struck, own, command->repeat);
    } else {
        for (int i = 0; i < command->targetCount; i++) pressTarget(frame, (SCTarget)command->targets[i], pressed, struck, own, command->repeat);
    }
}

static bool isAbout(const SCCommand *command, int first, int count) {
    for (int t = 0; t < command->targetCount; t++) if (command->targets[t] >= first && command->targets[t] < first + count) return true;
    return false;
}

static bool changesLayout(const SCCommandList *list) {
    for (int i = 0; i < list->count; i++) if (isAbout(&list->commands[i], SCTargetSet, SCTargetCount - SCTargetSet)) return true;
    return false;
}

// Whether the input holds a layer on, or is about to, that has something else to say about
// the input itself. What holds a layer on is not that layer's to change: the input keeps its
// commands as long as it does.
static bool holdsItself(const SCEngine *e, SCInput input) {
    if (e->from[input] != e->set) return false;
    const SCActionSet *set = e->profile->sets[e->set];
    SCSource source = SCInputSource(input);
    for (int i = 0; i < e->commands[input].count; i++) {
        const Command *c = &e->run[input][i];
        if (!c->on && !c->held && !c->pending && !c->depth) continue;
        for (int l = 0; l < set->layerCount; l++) {
            const SCLayer *layer = set->layers[l];
            if (!isAbout(&e->commands[input].commands[i], SCTargetHoldLayer + l, 1)) continue;
            if (layer->ownCommands[input] || layer->ownBehavior[source] || memchr(layer->ownValue[source], true, sizeof(layer->ownValue[source]))) return true;
        }
    }
    return false;
}

#pragma mark - Gestures

static bool isHeldType(uint8_t type) { return type != SCPressStart && type != SCPressRelease; }

// The commands of one input that share a gesture: those for the input itself, or those
// (`invert`) for its opposite.
typedef struct {
    Gesture *gesture;
    bool still;                 // the control has not moved: if the gesture begins now, then because the commands are new
    int count;
    const SCCommand *commands[SC_MAX_COMMANDS];
    Command *run[SC_MAX_COMMANDS];
    unsigned chords;            // bit i: that command is a chord, and its partner is held
    double longFrom;            // the shortest long press; infinite without one
    double doubleWithin;        // the longest time for a double press; negative without one
} Group;

// Interruptable commands go ahead once neither a long nor a double press can come any more.
static void settle(const Group *group, double now) {
    Gesture *g = group->gesture;
    if (!g->pressWaits && !g->releaseWaits) return;
    if (g->down && isfinite(group->longFrom)) return;
    if (now - g->since <= group->doubleWithin) return;
    for (int i = 0; i < group->count; i++) {
        const SCCommand *c = group->commands[i];
        if (!c->interruptable) continue;
        if (c->type == SCPressRegular && g->pressWaits) {
            if (g->down) press(group->run[i], c, now);
            else tap(group->run[i], c, now);
        }
        if (c->type == SCPressRelease && g->releaseWaits) tap(group->run[i], c, now);
    }
    g->pressWaits = g->releaseWaits = false;
}

// Follows an input and sets off its commands: see SCPressType and `interruptable`.
static void follow(const Group *group, bool down, double now) {
    Gesture *g = group->gesture;
    // Without a long or a double press on the input there is nothing to wait for.
    bool rivals = isfinite(group->longFrom) || group->doubleWithin >= 0;
    // What became due while the input was up goes first: a press that comes after the time
    // for a second one starts anew.
    if (!g->down) settle(group, now);

    if (down && !g->down) {
        // A chord is settled at once: its partner is held or it is not. It is the whole
        // gesture then, neither the first press of a double one nor the start of a long one.
        bool chord = group->chords != 0;
        bool second = !chord && g->presses == 1 && !g->taken && now - g->since <= group->doubleWithin;
        g->presses = chord || second ? 2 : 1;
        if (!second) g->since = now;
        g->taken = chord || second;
        g->pressWaits = g->releaseWaits = false;
        for (int i = 0; i < group->count; i++) {
            const SCCommand *c = group->commands[i];
            if (c->type == SCPressStart && !group->still) tap(group->run[i], c, now);
            if (group->chords & (1u << i)) press(group->run[i], c, now);
            if (c->type == SCPressDouble && second && now - g->since <= c->pressTime / 1000.0) press(group->run[i], c, now);
            if (c->type != SCPressRegular || (c->interruptable && chord)) continue;
            if (!c->interruptable || !rivals) press(group->run[i], c, now);
            else if (!second) g->pressWaits = true;
        }
    } else if (!down && g->down) {
        for (int i = 0; i < group->count; i++) {
            const SCCommand *c = group->commands[i];
            if (isHeldType(c->type)) release(group->run[i], c, now);
            if (c->type != SCPressRelease || (c->interruptable && g->taken)) continue;
            if (!c->interruptable || !rivals) tap(group->run[i], c, now);
            else g->releaseWaits = true;
        }
    }
    g->down = down;
    for (int i = 0; down && g->presses == 1 && i < group->count; i++) {
        const SCCommand *c = group->commands[i];
        if (c->type != SCPressLong || group->run[i]->held || now - g->since < c->pressTime / 1000.0) continue;
        press(group->run[i], c, now);
        g->taken = true;
        g->pressWaits = false;
    }
    settle(group, now);
}

static void followInput(SCEngine *e, SCInput input, bool down, double now, const Frame *frame) {
    const SCCommandList *list = &e->commands[input];
    for (int inverted = 0; inverted < 2; inverted++) {
        // What an input does while it is up belongs to the new layout once it is up.
        if (inverted && e->stale[input] && !holdsItself(e, input)) continue;
        Group group = { .gesture = &e->gestures[input][inverted], .still = inverted && !e->down[input], .longFrom = INFINITY, .doubleWithin = -1 };
        for (int i = 0; i < list->count; i++) {
            const SCCommand *c = &list->commands[i];
            if (c->invert != (inverted == 1)) continue;
            group.commands[group.count] = c;
            group.run[group.count++] = &e->run[input][i];
            if (c->type == SCPressChord && c->partner < SCInputCount && frame->held[c->partner]) group.chords |= 1u << (group.count - 1);
            if (c->type == SCPressLong) group.longFrom = fmin(group.longFrom, c->pressTime / 1000.0);
            if (c->type == SCPressDouble) group.doubleWithin = fmax(group.doubleWithin, c->pressTime / 1000.0);
        }
        if (group.count) follow(&group, inverted ? !down : down, now);
    }
}

#pragma mark - Shapes

static double curved(const int32_t *v, double n) {
    if (n <= 0 || n >= 1) return n;         // (a stick can read a little more than 1 in the corners)
    double exponent = SCCurveExponentOf(v);
    return exponent == 1.0 ? n : pow(n, exponent);
}

static void turned(const int32_t *v, double *x, double *y) {
    if (v[SCSetInvertX]) *x = -*x;
    if (v[SCSetInvertY]) *y = -*y;
    if (v[SCSetRotation] == 0) return;
    double angle = v[SCSetRotation] * M_PI / 180.0, c = cos(angle), s = sin(angle), was = *x;
    *x = was * c + *y * s;                  // clockwise: up turns to the right
    *y = -was * s + *y * c;
}

static double ranged(double value, double inner, double outer) {
    return copysign(clampd((fabs(value) - inner) / fmax(outer - inner, 0.01), 0, 1), value);
}

// A stick's position (or a thumb's, on a trackpad) as the deflection the game gets.
static void shapeStick(const SCEngine *e, const int32_t *v, double x, double y, bool hasDeadZone, double *outX, double *outY) {
    x = clampd(x, -1, 1);
    y = clampd(y, -1, 1);
    double m = hypot(x, y);
    if (!hasDeadZone && v[SCSetDeadZoneSource] == SCDeadZoneController) {
        SCNormalizeStick(&x, &y, e->options.stickDeadZone);
    } else if (!hasDeadZone && v[SCSetDeadZoneSource] == SCDeadZoneCustom) {
        double inner = v[SCSetInnerDeadZone] / 100.0, outer = v[SCSetOuterDeadZone] / 100.0;
        if (v[SCSetDeadZoneShape] == SCDeadZoneCircle) {
            double k = m > 0 ? ranged(m, inner, outer) / m : 0;
            x *= k;
            y *= k;
        } else {
            // The square also stretches the stick's circle to its corners, so that a
            // diagonal reaches the maximum on both axes.
            if (v[SCSetDeadZoneShape] == SCDeadZoneSquare && m > 0) {
                double k = m / fmax(fabs(x), fabs(y));
                x = clampd(x * k, -1, 1);
                y = clampd(y * k, -1, 1);
            }
            x = ranged(x, inner, outer);
            y = ranged(y, inner, outer);
        }
    }
    if (v[SCSetCurve] != SCCurveLinear) {
        if (v[SCSetCurveStyle] == SCCurvePerAxis) {
            x = copysign(curved(v, fabs(x)), x);
            y = copysign(curved(v, fabs(y)), y);
        } else if ((m = hypot(x, y)) > 0) {
            double k = curved(v, m) / m;
            x *= k;
            y *= k;
        }
    }
    x *= v[SCSetScaleX] / 100.0;
    y *= v[SCSetScaleY] / 100.0;
    turned(v, &x, &y);
    if (v[SCSetOutputAxis] == SCAxisHorizontal) y = 0;
    if (v[SCSetOutputAxis] == SCAxisVertical) x = 0;
    double anti = v[SCSetAntiDeadZone] / FULL;
    if (anti > 0 && (m = hypot(x, y)) > 0) {
        // Skips the game's own dead zone. Within the buffer it is approached gradually,
        // so that a stick near its centre does not jump.
        double buffer = v[SCSetAntiDeadZoneBuffer] / FULL, limited = fmin(m, 1);
        double k = limited >= buffer ? anti + (1 - anti) * limited : limited / buffer * (anti + (1 - anti) * buffer);
        x *= k / m;
        y *= k / m;
    }
    *outX = clampd(x, -1, 1);
    *outY = clampd(y, -1, 1);
}

static double angleBetween(double a, double b) { return fabs(remainder(a - b, 360.0)); }

// The directions a stick or a thumb at (x, y) presses. `before` are those pressed so far:
// they reach a little further, so that a thumb on an edge does not flicker.
static unsigned directionsAt(const int32_t *v, double x, double y, unsigned before) {
    static const double axis[4] = { [Up] = 90, [Down] = -90, [Left] = 180, [Right] = 0 };
    double r = hypot(x, y), dead = v[SCSetDeadZone] / FULL;
    if (r <= (before ? dead * 0.9 : dead) || r == 0) return 0;
    double angle = atan2(y, x) * 180.0 / M_PI;
    unsigned pressed = 0;
    if (v[SCSetDpadLayout] == SCDpadNoOverlap) {
        double nearest = 1000;
        for (int d = 0; d < 4; d++) {
            double off = angleBetween(angle, axis[d]) - (before & BIT(d) ? kQuarterSlack : 0);
            if (off < nearest) { nearest = off; pressed = BIT(d); }
        }
        return pressed;
    }
    double half = v[SCSetDpadLayout] == SCDpadCrossGate ? kCrossGateHalf
                : v[SCSetDpadLayout] == SCDpadAnalog ? kEvenHalf : v[SCSetOverlap] * 90.0 / 16384.0;
    for (int d = 0; d < 4; d++) {
        double reach = fmin(half + (before & BIT(d) ? kDirectionSlack : 0), 89.0);
        if (angleBetween(angle, axis[d]) <= reach) pressed |= BIT(d);
    }
    return pressed;
}

// Analog emulation: the directions of `pressed` that are in the pressed part of their beat.
// How long that part is follows the deflection in that direction.
static unsigned pulsed(const int32_t *v, unsigned pressed, double x, double y, double elapsed) {
    double r = hypot(x, y), dead = v[SCSetDeadZone] / FULL;
    if (!pressed || r == 0) return 0;
    double depth = clampd((r - dead) / fmax(0.95 - dead, 0.05), 0, 1), least = v[SCSetPulseShare] / 100.0;
    double interval = fmax(v[SCSetPulseInterval], 10) / 1000.0, beat = fmod(elapsed, interval) / interval;
    double shareX = fabs(x) / r * (least + (1 - least) * depth), shareY = fabs(y) / r * (least + (1 - least) * depth);
    if (beat >= shareX && shareX < 0.97) pressed &= ~(BIT(Left) | BIT(Right));
    if (beat >= shareY && shareY < 0.97) pressed &= ~(BIT(Up) | BIT(Down));
    return pressed;
}

static void pressDirections(SCInput firstDirection, unsigned directions, Frame *frame) {
    for (int d = 0; d < 4; d++) frame->down[firstDirection + d] = (directions & BIT(d)) != 0;
}

// What the direction inputs of a source press is "repeated" while analog emulation pulses
// them: nobody may lengthen the pulses.
static void markRepeated(const SCEngine *e, SCInput firstDirection, Frame *frame) {
    for (int d = 0; d < 4; d++) {
        const SCCommandList *list = &e->commands[firstDirection + d];
        for (int i = 0; i < list->count; i++) {
            for (int t = 0; t < list->commands[i].targetCount; t++) frame->repeated |= targetBit((SCTarget)list->commands[i].targets[t]);
        }
    }
}

// The directional part of a stick or a trackpad. `active` is whether it may press anything.
static void useAsDpad(const SCEngine *e, const int32_t *v, Surface *s, SCInput firstDirection, bool active, double x, double y, double now, Frame *frame) {
    unsigned before = s->directions;
    s->directions = active ? directionsAt(v, x, y, before) : 0;
    unsigned shown = s->directions;
    if (shown && v[SCSetDpadLayout] == SCDpadAnalog) {
        if (!before) s->pulsesSince = now;
        shown = pulsed(v, shown, x, y, now - s->pulsesSince);
        markRepeated(e, firstDirection, frame);
    }
    pressDirections(firstDirection, shown, frame);
}

static double degreesOf(double x, double y) { return atan2(x, y) * 180.0 / M_PI; }      // clockwise from the far side

static void addTap(Taps *taps) { if (taps->waiting < kNotchesWaiting) taps->waiting++; }

static bool isTapping(Taps *taps, double now) {
    if (now < taps->until) return true;
    if (taps->waiting == 0 || now < taps->next) return false;
    taps->waiting--;
    taps->until = now + kNotchOn;
    taps->next = taps->until + kNotchOff;
    return true;
}

static void showTaps(Surface *s, int count, SCInput first, double now, Frame *frame) {
    for (int i = 0; i < count; i++) frame->down[first + i] = isTapping(&s->taps[i], now);
}

static int mainDirection(double x, double y) {
    return fabs(x) >= fabs(y) ? (x > 0 ? Right : Left) : (y > 0 ? Up : Down);
}

// Each way of the set length in one direction is a tap of it, or only the first of a touch.
static void followSwipe(const int32_t *v, Surface *s) {
    if (s->landed) {
        s->fromX = s->x;
        s->fromY = s->y;
        s->swiped = false;
    }
    double dx = s->x - s->fromX, dy = s->y - s->fromY;
    if (!s->touching || (s->swiped && !v[SCSetSwipeRepeat]) || fmax(fabs(dx), fabs(dy)) < v[SCSetSwipeDistance] / FULL) return;
    addTap(&s->taps[mainDirection(dx, dy)]);
    s->swiped = true;
    s->fromX = s->x;
    s->fromY = s->y;
}

// taps[0] is clockwise, to the right or down; taps[1] the other way.
static void followWheel(const int32_t *v, Surface *s, bool active, int motion, double x, double y, bool right, Frame *frame) {
    if (!active) { s->engaged = false; s->travelled = 0; return; }
    double at = motion == SCWheelCircular ? degreesOf(x, y) : (motion == SCWheelHorizontal ? x : -y) * SC_WHEEL_TRAVEL;
    if (s->engaged) s->travelled += motion == SCWheelCircular ? remainder(at - s->angle, 360.0) : at - s->angle;
    s->engaged = true;
    s->angle = at;
    double step = fmax(v[SCSetWheelStep], 1);
    while (fabs(s->travelled) >= step) {
        int way = s->travelled < 0;
        s->travelled -= copysign(step, s->travelled);
        s->taps[!way].waiting = 0;
        addTap(&s->taps[way]);
        wantPulse(frame, right, kLevelMicros[v[SCSetSlideHaptics]]);
    }
}

static double snapped(double angle, int snap) {
    static const double steps[] = { [SCFlickSnapEighths] = 45, [SCFlickSnapSixths] = 60, [SCFlickSnapQuarters] = 90, [SCFlickSnapHalves] = 180 };
    if (snap == SCFlickForwardOnly) return 0;
    return snap == SCFlickSnapNone ? angle : round(angle / steps[snap]) * steps[snap];
}

// Pushed out, the camera turns to where the stick points, and with it as it goes round. A
// stick can only say how fast to turn, though: the angle still missing is worked off at the
// speed the game is known to turn with.
static void useAsFlickStick(const int32_t *v, Surface *s, bool active, double x, double y, double elapsed, bool right, Frame *frame) {
    double radius = v[SCSetFlickRadius] / FULL * (s->engaged ? 0.85 : 1.0), angle = degreesOf(x, y);
    bool out = active && hypot(x, y) >= radius;
    if (out && !s->engaged) {
        s->toTurn = snapped(angle, v[SCSetFlickSnap]);
        s->angle = angle;
        s->travelled = 0;
    } else if (out) {
        // The angle is dragged along once the stick is further round than it trembles.
        double moved = remainder(angle - s->angle, 360.0);
        moved = copysign(fmax(fabs(moved) - kFlickTremble, 0), moved);
        s->angle += moved;
        s->toTurn += moved * v[SCSetFlickSensitivity] / 100.0;
        s->travelled += fabs(moved);
        if (s->travelled >= kFlickTick) {
            s->travelled = fmod(s->travelled, kFlickTick);
            wantPulse(frame, right, kLevelMicros[v[SCSetSlideHaptics]]);
        }
    }
    s->engaged = out;
    if (fabs(s->toTurn) < 0.05) return;     // too little to see; with more of it, it will count
    double speed = v[SCSetTurnSpeed], least = v[SCSetMinOutput] / FULL;
    double share = clampd(s->toTurn / (speed * fmax(kFlickSettle, elapsed)), -1, 1);
    s->toTurn -= share * speed * elapsed;
    addStick(frame, v[SCSetCameraStick] != 0, copysign(least + (1 - least) * fabs(share), share), 0);
}

static bool inRing(const int32_t *v, Surface *s, bool deflected, double r) {
    s->beyondRing = deflected && r >= v[SCSetRingRadius] / FULL * (s->beyondRing ? 0.95 : 1.0);
    return deflected && s->beyondRing != (v[SCSetRingInvert] != 0);
}

#pragma mark - Sources

static void useDpad(SCEngine *e, uint32_t buttons, Frame *frame) {
    const int32_t *v = e->layout.values[SCSourceDpad];
    SCBehavior behavior = (SCBehavior)e->layout.behavior[SCSourceDpad];
    unsigned directions = (buttons & SC_BTN_DPAD_UP ? BIT(Up) : 0) | (buttons & SC_BTN_DPAD_DOWN ? BIT(Down) : 0) |
                          (buttons & SC_BTN_DPAD_LEFT ? BIT(Left) : 0) | (buttons & SC_BTN_DPAD_RIGHT ? BIT(Right) : 0);
    if (behavior == SCBehaviorDirectionalPad && v[SCSetDpadLayout] == SCDpadNoOverlap) {
        // One at a time: the one pressed last.
        unsigned fresh = directions & ~e->dpadBefore, choice = fresh ? fresh : directions;
        if (fresh || !(e->dpadWinner & directions)) e->dpadWinner = choice & (~choice + 1u);
        e->dpadBefore = directions;
        directions &= e->dpadWinner;
    } else {
        e->dpadBefore = directions;
        e->dpadWinner = 0;
    }
    if (behavior == SCBehaviorDirectionalPad || behavior == SCBehaviorButtonPad) pressDirections(SCInputDpadUp, directions, frame);
    if (behavior == SCBehaviorJoystick) addPushedStick(frame, v[SCSetOutputStick] != 0, directions);
}

static void useTrigger(SCEngine *e, int side, double now, Frame *frame) {
    const SCRawState *state = &e->state;
    SCSource source = side ? SCSourceRightTrigger : SCSourceLeftTrigger;
    const int32_t *v = e->layout.values[source];
    Trigger *t = &e->triggers[side];
    if (e->layout.behavior[source] != SCBehaviorTrigger) { memset(t, 0, sizeof(*t)); return; }

    double raw = fmax(side ? state->trigR : state->trigL, 0);
    bool full = (state->buttons & (side ? SC_BTN_RT_FULL : SC_BTN_LT_FULL)) != 0;
    double threshold = fmax(v[SCSetTriggerThreshold], kTriggerLowest);
    bool was = t->soft;
    t->soft = raw >= (was ? fmax(threshold - kTriggerSlack, kTriggerLowest / 2) : threshold);
    bool soft = t->soft, pulledFully = full;
    int style = v[SCSetTriggerStyle];
    if (style == SCTriggerHair) {
        if (!t->soft) {
            t->fired = false;
        } else if (!was) {
            t->fired = true;
            t->turning = raw;
        } else if (t->fired) {
            t->turning = fmax(t->turning, raw);
            if (raw <= t->turning - kHairTravel && !full) { t->fired = false; t->turning = raw; }
        } else {
            t->turning = fmin(t->turning, raw);
            if (raw >= t->turning + kHairTravel || full) { t->fired = true; t->turning = raw; }
        }
        soft = t->fired;
    } else if (style != SCTriggerSimple) {
        // Hip fire: a pull that goes all the way at once is meant to be the full pull and
        // nothing else, so the soft pull waits to see.
        if (t->hip == HipIdle && t->soft) { t->hip = HipWaiting; t->crossedAt = now; }
        if (t->hip == HipWaiting) {
            if (full) t->hip = HipFull;
            else if (!t->soft) { t->hip = HipIdle; t->tapUntil = now + kTapSeconds; }       // a short pull was a soft one
            else if (now - t->crossedAt >= kHipWindow[style]) t->hip = HipSoft;
        } else if (!t->soft && !full) {
            t->hip = HipIdle;
        }
        soft = t->hip == HipSoft || now < t->tapUntil;
        pulledFully = full && (style != SCTriggerHipExclusive || t->hip == HipFull);
    }
    frame->down[side ? SCInputRTSoft : SCInputLTSoft] = soft;
    frame->down[side ? SCInputRTFull : SCInputLTFull] = pulledFully;

    if (v[SCSetTriggerOutput] == SCTriggerOutputOff) return;
    int output = v[SCSetTriggerOutput] == SCTriggerOutputRight;
    double start = v[SCSetRangeStart], end = v[SCSetRangeEnd];
    double value = full ? 1 : curved(v, clampd((raw - start) / fmax(end - start, 1), 0, 1));
    if (full) frame->buttons |= output ? SC_BTN_RT_FULL : SC_BTN_LT_FULL;
    frame->trigger[output] = fmaxf(frame->trigger[output], (float)value);
}

static void slideTicks(SCEngine *e, Surface *s, const int32_t *v, bool touching, bool clicked, bool ticks, double x, double y, bool right, Frame *frame) {
    int level = ticks ? v[SCSetSlideHaptics] : 0;
    switch (SCPadFeelUpdate(&s->feel, touching, clicked, x, y, level > 0, e->options.tickDistance)) {
        case SCPadFeelTick:    wantPulse(frame, right, kLevelMicros[level]); break;
        case SCPadFeelPress:   wantPulse(frame, right, kClickMicros); break;
        case SCPadFeelRelease: wantPulse(frame, right, kUnclickMicros); break;
        case SCPadFeelNone:    break;
    }
}

static void useStick(SCEngine *e, int side, double now, double elapsed, Frame *frame) {
    const SCRawState *state = &e->state;
    SCSource source = side ? SCSourceRightStick : SCSourceLeftStick;
    SCBehavior behavior = (SCBehavior)e->layout.behavior[source];
    const int32_t *v = e->layout.values[source];
    Surface *s = &e->sticks[side];
    SCInput click = side ? SCInputRStickClick : SCInputLStickClick;     // then touch, ring and the directions
    double x = clampd((side ? state->rx : state->lx) / FULL, -1, 1), y = clampd((side ? state->ry : state->ly) / FULL, -1, 1), r = hypot(x, y);
    if (behavior == SCBehaviorNone) { memset(s, 0, sizeof(*s)); return; }

    frame->down[click] = (state->buttons & (side ? SC_BTN_R3 : SC_BTN_L3)) != 0;
    frame->down[click + 1] = (state->buttons & (side ? SC_BTN_RSTICK_TOUCH : SC_BTN_LSTICK_TOUCH)) != 0;
    bool deflected = r > kStickRest;
    if (behavior == SCBehaviorDirectionalPad || behavior == SCBehaviorJoystick) frame->down[click + 2] = inRing(v, s, deflected, r);
    if (behavior == SCBehaviorDirectionalPad) {
        useAsDpad(e, v, s, click + 3, true, x, y, now, frame);
    } else if (behavior == SCBehaviorWheel) {
        followWheel(v, s, deflected && r >= v[SCSetDeadZone] / FULL, SCWheelCircular, x, y, side, frame);
        showTaps(s, 2, click + 7, now, frame);
    } else if (behavior == SCBehaviorFlickStick) {
        useAsFlickStick(v, s, deflected, x, y, elapsed, side, frame);
    } else {
        double outX, outY;
        shapeStick(e, v, x, y, false, &outX, &outY);
        addStick(frame, v[SCSetOutputStick] != 0, outX, outY);
        slideTicks(e, s, v, deflected, false, true, x, y, side, frame);
    }
}

// How much of a movement is left while a trigger is being pulled.
static double dampening(const SCEngine *e, const int32_t *v) {
    int which = v[SCSetDampening];
    double pull = 0;
    if (which == SCDampeningLeft || which == SCDampeningBoth) pull = fmax(pull, e->state.trigL / FULL);
    if (which == SCDampeningRight || which == SCDampeningBoth) pull = fmax(pull, e->state.trigR / FULL);
    return 1 - v[SCSetDampeningAmount] / 100.0 * clampd((pull - 0.05) / 0.2, 0, 1);
}

// Keeps track of the thumb: where it is, how far it moved, and whether it has just landed.
static void followThumb(Surface *s, bool touching, double x, double y) {
    s->landed = false;
    s->dx = s->dy = 0;
    if (!touching) {
        if (s->touching) s->lost = 1;
        else if (s->lost > 0 && ++s->lost > kLostReportsKept) s->lost = 0;
        s->touching = false;
        return;
    }
    // The sensor can miss the touch for a report or two; the same thumb is then still near.
    bool back = s->lost > 0 && hypot(x - s->x, y - s->y) < 0.2;
    if (!s->touching && !back) {
        if (x == 0 && y == 0) return;       // a placeholder before the first real position
        s->x = s->landX = x;
        s->y = s->landY = y;
        s->landed = true;
    }
    int reports = s->lost + 1;              // this movement took that many
    s->touching = true;
    s->lost = 0;
    // The thumb drags the position along once it is further away than it trembles.
    double dx = x - s->x, dy = y - s->y, d = hypot(dx, dy);
    if (d <= kJitter) return;
    double k = (d - kJitter) / d;
    s->x += dx * k;
    s->y += dy * k;
    s->dx = dx * k / reports;
    s->dy = dy * k / reports;
}

static void stopBall(Surface *s) { s->vx = s->vy = 0; s->rolling = false; s->rolled = 0; }

// Moves the ball by one report. Its speed is the thumb's while that is on it.
static void moveBall(const SCEngine *e, const int32_t *v, Surface *s, double elapsed, bool right, Frame *frame) {
    if (s->touching) {
        if (s->landed) {
            stopBall(s);
            s->moving = v[SCSetMoveThreshold] == 0;
        }
        s->rolling = false;
        double dx = s->dx, dy = s->dy;
        if (!s->moving) {
            dx = dy = 0;
            s->moving = hypot(s->x - s->landX, s->y - s->landY) > v[SCSetMoveThreshold] / FULL;
        }
        double a = 1 - exp(-elapsed / kSpeedSmoothing);
        s->vx += a * (dx / elapsed - s->vx);
        s->vy += a * (dy / elapsed - s->vy);
        return;
    }
    // Also when that was only chosen after the flick.
    if (v[SCSetFriction] == SCFrictionOff) { stopBall(s); return; }
    if (!s->rolling) {
        s->rolling = s->lost == 1 && hypot(s->vx, s->vy) >= kFlickSpeed;
        if (!s->rolling) { stopBall(s); return; }
    }
    double friction = kFriction[v[SCSetFriction]];
    s->vx *= exp(-friction * elapsed);
    s->vy *= exp(-friction * v[SCSetVerticalFriction] / 100.0 * elapsed);
    double speed = hypot(s->vx, s->vy);
    if (friction > 0 && speed < kBallStops) { stopBall(s); return; }
    s->rolled += speed * elapsed;
    if (e->options.tickDistance > 0 && s->rolled >= e->options.tickDistance) {
        s->rolled = fmod(s->rolled, e->options.tickDistance);
        wantPulse(frame, right, kLevelMicros[v[SCSetSlideHaptics]]);
    }
}

static void useAsJoystick(const SCEngine *e, const int32_t *v, const Surface *s, Frame *frame) {
    double scale = v[SCSetSensitivity] / 100.0 * dampening(e, v) / kFullSpeed;
    double x = s->vx * scale, y = s->vy * scale * v[SCSetVerticalScale] / 100.0, n = hypot(x, y);
    if (n > 1e-4) {
        // The slowest movement already gets past the game's dead zone; the ramp keeps a
        // thumb that has almost stopped from jerking the camera.
        double least = hypot(x / n * v[SCSetMinOutputX], y / n * v[SCSetMinOutputY]) / FULL;
        double ramp = clampd(n / (kRampOfPrecision * v[SCSetPrecision] / 100.0), 0, 1);
        double deflection = least * ramp + (1 - least) * curved(v, fmin(n, 1));
        x *= deflection / n;
        y *= deflection / n;
    } else {
        x = y = 0;
    }
    double r = hypot(s->x, s->y);
    if (s->touching && v[SCSetEdgeSpin] > 0 && r > 0 && r >= v[SCSetEdgeRadius] / FULL) {
        x += s->x / r * v[SCSetEdgeSpin] / 100.0;
        y += s->y / r * v[SCSetEdgeSpin] / 100.0;
    }
    turned(v, &x, &y);
    addStick(frame, v[SCSetOutputStick] != 0, x, y);
}

static void usePad(SCEngine *e, int side, double now, double elapsed, bool fresh, Frame *frame) {
    const SCRawState *state = &e->state;
    SCSource source = side ? SCSourceRightPad : SCSourceLeftPad;
    SCBehavior behavior = (SCBehavior)e->layout.behavior[source];
    const int32_t *v = e->layout.values[source];
    Surface *s = &e->pads[side];
    SCInput click = side ? SCInputRPadClick : SCInputLPadClick;         // then touch, ring and the directions
    bool touching = (state->buttons & (side ? SC_BTN_RPAD_TOUCH : SC_BTN_LPAD_TOUCH)) != 0;
    bool clicked = (state->buttons & (side ? SC_BTN_RPAD_CLICK : SC_BTN_LPAD_CLICK)) != 0;
    double x = clampd((side ? state->rpadX : state->lpadX) / FULL, -1, 1), y = clampd((side ? state->rpadY : state->lpadY) / FULL, -1, 1);
    double r = hypot(x, y);
    bool stick = behavior == SCBehaviorJoystick || behavior == SCBehaviorAsJoystick;

    if (behavior != SCBehaviorNone) {
        frame->down[click] = clicked;
        frame->down[click + 1] = touching;
    }
    if (behavior == SCBehaviorDirectionalPad || behavior == SCBehaviorJoystick) frame->down[click + 2] = inRing(v, s, touching, r);
    if (fresh) {
        followThumb(s, touching, x, y);
        // The firmware gives a click its feel only in lizard mode, which is off.
        slideTicks(e, s, v, s->touching, clicked, stick, s->x, s->y, side, frame);
    }

    if (behavior == SCBehaviorDirectionalPad) {
        useAsDpad(e, v, s, click + 3, touching && (clicked || !v[SCSetRequiresClick]), x, y, now, frame);
    } else if (behavior == SCBehaviorButtonPad) {
        static const double place[4][2] = { [Up] = { 0, 1 }, [Down] = { 0, -1 }, [Left] = { -1, 0 }, [Right] = { 1, 0 } };
        double distance = v[SCSetButtonDistance] / FULL, radius = v[SCSetButtonRadius] / FULL;
        unsigned pressed = 0;
        for (int d = 0; d < 4 && touching && (clicked || !v[SCSetButtonRequiresClick]); d++) {
            double reach = radius * (s->directions & BIT(d) ? 1.05 : 1.0);
            if (hypot(x - place[d][0] * distance, y - place[d][1] * distance) <= reach) pressed |= BIT(d);
        }
        s->directions = pressed;
        pressDirections(click + 3, pressed, frame);
    } else if (behavior == SCBehaviorJoystick) {
        double outX = 0, outY = 0;
        if (v[SCSetFloating]) {
            float fx = 0, fy = 0;
            bool followed = s->swipe.active;
            SCPadSwipeUpdate(&s->swipe, touching, x, y, v[SCSetFloatingRange] / FULL, &fx, &fy);
            // Landed too far out to be a centre: the pad's own is used. (The largest area is
            // all of the pad, its corners too.)
            if (!followed && s->swipe.active && v[SCSetFloatingArea] < FULL && r > v[SCSetFloatingArea] / FULL) s->swipe.cx = s->swipe.cy = 0;
            shapeStick(e, v, fx, fy, true, &outX, &outY);
        } else if (touching) {
            shapeStick(e, v, x, y, false, &outX, &outY);
        }
        addStick(frame, v[SCSetOutputStick] != 0, outX, outY);
    } else if (behavior == SCBehaviorAsJoystick) {
        // Without a report the ball runs on by itself, and a thumb on it counts as resting.
        if (fresh || s->rolling) moveBall(e, v, s, elapsed, side, frame);
        else if (now - e->lastReport > kStaleSeconds) stopBall(s);
        useAsJoystick(e, v, s, frame);
    } else if (behavior == SCBehaviorSwipe) {
        if (fresh) followSwipe(v, s);
        showTaps(s, 4, click + 3, now, frame);
    } else if (behavior == SCBehaviorWheel) {
        int motion = v[SCSetWheelMotion];
        bool turning = s->touching && (motion != SCWheelCircular || hypot(s->x, s->y) >= v[SCSetDeadZone] / FULL);
        if (fresh) followWheel(v, s, turning, motion, s->x, s->y, side, frame);
        showTaps(s, 2, click + 7, now, frame);
    } else if (behavior == SCBehaviorFlickStick) {
        useAsFlickStick(v, s, s->touching, s->x, s->y, elapsed, side, frame);
    }
}

// The controls themselves, whatever their sources make of them.
static void findHeld(const SCRawState *state, Frame *frame) {
    static const struct { uint8_t input; uint32_t button; } plain[] = {
        { SCInputLTFull, SC_BTN_LT_FULL }, { SCInputRTFull, SC_BTN_RT_FULL },
        { SCInputLStickClick, SC_BTN_L3 }, { SCInputRStickClick, SC_BTN_R3 },
        { SCInputLStickTouch, SC_BTN_LSTICK_TOUCH }, { SCInputRStickTouch, SC_BTN_RSTICK_TOUCH },
        { SCInputLPadClick, SC_BTN_LPAD_CLICK }, { SCInputRPadClick, SC_BTN_RPAD_CLICK },
        { SCInputLPadTouch, SC_BTN_LPAD_TOUCH }, { SCInputRPadTouch, SC_BTN_RPAD_TOUCH },
        { SCInputDpadUp, SC_BTN_DPAD_UP }, { SCInputDpadDown, SC_BTN_DPAD_DOWN },
        { SCInputDpadLeft, SC_BTN_DPAD_LEFT }, { SCInputDpadRight, SC_BTN_DPAD_RIGHT },
    };
    memcpy(frame->held, frame->down, sizeof(frame->held));
    for (size_t i = 0; i < sizeof(plain) / sizeof(plain[0]); i++) frame->held[plain[i].input] = (state->buttons & plain[i].button) != 0;
    // A pull that means it, whatever threshold and style make of it, or whatever counts there.
    frame->held[SCInputLTSoft] = frame->down[SCInputLTSoft] || state->trigL > kTriggerHeld;
    frame->held[SCInputRTSoft] = frame->down[SCInputRTSoft] || state->trigR > kTriggerHeld;
}

static bool gyroIsOn(SCEngine *e, const int32_t *v, const Frame *frame) {
    int wanted = v[SCSetGyroButtons], enable = v[SCSetGyroEnable], held = 0;
    for (int bit = 0; bit < SC_HOLD_INPUTS; bit++) if ((wanted & (1 << bit)) && frame->held[SCHoldInput(bit)]) held |= 1 << bit;
    bool pressed = v[SCSetGyroButtonsNeeded] ? wanted && held == wanted : held != 0;
    if (pressed && !e->gyroPressed) e->gyroToggled = !e->gyroToggled;
    e->gyroPressed = pressed;
    if (enable == SCGyroAlways || !wanted) return true;
    return enable == SCGyroToggled ? e->gyroToggled : pressed == (enable == SCGyroWhileHeld);
}

static double tilted(const int32_t *v, double degrees) {
    double beyond = fabs(degrees) - v[SCSetTiltDeadZone], least = v[SCSetMinOutput] / FULL;
    if (beyond <= 0) return 0;
    double share = clampd(beyond / fmax(v[SCSetTiltRange] - v[SCSetTiltDeadZone], 1), 0, 1);
    return copysign(least * fmin(beyond / kTiltRamp, 1) + (1 - least) * curved(v, share), degrees);
}

static void useGyro(SCEngine *e, double now, Frame *frame) {
    SCBehavior behavior = (SCBehavior)e->layout.behavior[SCSourceGyro];
    const int32_t *v = e->layout.values[SCSourceGyro];
    const SCEngineMotion *m = &e->motion;
    Surface *s = &e->gyro;
    bool on = behavior != SCBehaviorNone && gyroIsOn(e, v, frame);
    if (!on || !e->gyroOn) e->hasNeutral = false;
    e->gyroOn = on;
    bool live = on && m->live;
    if (live && !e->hasNeutral) { e->neutralPitch = m->pitch; e->hasNeutral = true; }
    // Tilted to the right, and away from the player, as one would tilt a tray with a ball.
    double toRight = live ? m->steer : 0, away = live ? -remainder(m->pitch - e->neutralPitch, 360.0) : 0;

    if (behavior == SCBehaviorDirectionalPad) {
        double range = fmax(v[SCSetTiltRange], 1);
        useAsDpad(e, v, s, SCInputGyroUp, live, toRight / range, away / range, now, frame);
    } else if (behavior == SCBehaviorGyroTilt && live) {
        double x = v[SCSetTiltAxis] == SCAxisVertical ? 0 : tilted(v, toRight), y = v[SCSetTiltAxis] == SCAxisHorizontal ? 0 : tilted(v, away);
        double far = hypot(x, y);
        if (far > 1) { x /= far; y /= far; }
        addStick(frame, v[SCSetOutputStick] != 0, v[SCSetInvertX] ? -x : x, v[SCSetInvertY] ? -y : y);
    } else if (behavior == SCBehaviorSwipe) {
        double x = live ? m->turning[v[SCSetGyroSteer]] : 0, y = live ? m->lifting : 0, speed = fmax(fabs(x), fabs(y));
        if (speed >= v[SCSetGyroSwipeSpeed] / 2.0) {
            if (!s->swiped && speed >= v[SCSetGyroSwipeSpeed]) { s->swiped = true; addTap(&s->taps[mainDirection(x, y)]); }
            s->calmSince = now;
        } else if (now - s->calmSince >= kSwipeRest) {
            s->swiped = false;
        }
        showTaps(s, 4, SCInputGyroUp, now, frame);
    }
}

#pragma mark - Sets and layers

static void forgetInput(SCEngine *e, int input) {
    memset(e->gestures[input], 0, sizeof(e->gestures[input]));
    memset(e->run[input], 0, sizeof(e->run[input]));
    for (int i = 0; i < SC_MAX_COMMANDS; i++) e->run[input][i].turn = -1;
}

// The commands of an input as they take effect: a source can have a say in their haptics,
// and a trigger in their repeating.
static void effectiveCommands(const SCLayout *layout, SCInput input, SCCommandList *out) {
    SCSource source = SCInputSource(input);
    SCBehavior behavior = (SCBehavior)layout->behavior[source];
    memset(out, 0, sizeof(*out));
    if (!SCInputExists(input, behavior)) return;
    SCLayoutGetCommands(layout, input, out);
    const int32_t *v = layout->values[source];
    for (int i = 0; i < out->count; i++) {
        SCCommand *c = &out->commands[i];
        if (SCSettingApplies(layout, source, SCSetHaptics) && v[SCSetHaptics] != SCOverrideCommand) {
            c->haptics = (uint8_t)(v[SCSetHaptics] - SCOverrideOff);
        }
        if (behavior == SCBehaviorTrigger && v[SCSetTriggerRepeat] && isHeldType(c->type)) {
            c->repeat = true;
            c->repeatInterval = (uint16_t)v[SCSetTriggerRepeatInterval];
        }
    }
}

// Whether something of what the input has set off is still going on. Not what stays on
// after the release until it is switched off: that ends with the commands.
static bool isBusy(const SCEngine *e, SCInput input) {
    const Gesture *g = &e->gestures[input][0];
    if (g->down || g->pressWaits || g->releaseWaits) return true;
    for (int i = 0; i < e->commands[input].count; i++) {
        const Command *c = &e->run[input][i];
        if (!e->commands[input].commands[i].invert && (c->pending || c->held || c->depth > 0)) return true;
    }
    return false;
}

static void takeCommands(SCEngine *e, SCInput input) {
    e->commands[input] = e->next[input];
    e->from[input] = (uint8_t)e->set;
    e->stale[input] = e->owed[input] = false;
    forgetInput(e, input);
}

// An input with stale commands gets the new ones: with its next press, or once it is done
// with the old ones. If it was held at the change, the new ones hear of its release, so that
// "start: set2" here and "release: set1" there make a set for as long as a button is held.
static void renewCommands(SCEngine *e, SCInput input, bool down, double now) {
    bool pressed = down && !e->down[input];
    if (holdsItself(e, input) || (!pressed && (down || isBusy(e, input)))) return;
    bool owed = e->owed[input] && !down;
    for (int i = 0; i < e->commands[input].count; i++) owed = owed && e->commands[input].commands[i].type != SCPressRelease;
    takeCommands(e, input);
    const SCCommandList *list = &e->commands[input];
    for (int i = 0; owed && i < list->count; i++) {
        if (list->commands[i].type == SCPressRelease && !list->commands[i].invert) tap(&e->run[input][i], &list->commands[i], now);
    }
}

// Whether an input is there only with some behaviors of its source. The same input is
// another thing with another of them: "up" on a d-pad, and the upper one of four buttons.
static bool isPartOfBehavior(SCInput input) { return !SCInputExists(input, SCBehaviorSingleButton); }

// Whether the control of an input is held, whatever the layout makes of it. For the ring and
// the directions that means a thumb on the pad, or the stick out of its centre. (Of a tilt
// there is nothing to go by.)
static bool isControlHeld(const SCEngine *e, SCInput input, const Frame *frame) {
    const SCRawState *state = &e->state;
    switch (SCInputSource(input)) {
        case SCSourceLeftTrigger: case SCSourceRightTrigger: {
            if (input != SCInputLTSoft && input != SCInputRTSoft) break;
            bool right = input == SCInputRTSoft;
            return (right ? state->trigR : state->trigL) >= fmax(e->pulledPast[right] - kTriggerSlack, kTriggerLowest / 2);
        }
        case SCSourceLeftStick:
            if (input > SCInputLStickTouch) return hypot(state->lx, state->ly) > kStickRest * FULL;
            break;
        case SCSourceRightStick:
            if (input > SCInputRStickTouch) return hypot(state->rx, state->ry) > kStickRest * FULL;
            break;
        case SCSourceLeftPad:  if (input > SCInputLPadTouch) return frame->held[SCInputLPadTouch]; break;
        case SCSourceRightPad: if (input > SCInputRPadTouch) return frame->held[SCInputRPadTouch]; break;
        case SCSourceGyro: return false;
        default: break;
    }
    return frame->held[input];
}

// Whether an input is down; `seen` says whether the layout thinks so.
static bool isDown(SCEngine *e, SCInput input, bool seen, const Frame *frame) {
    if (e->judge[input] == ByLayout) return seen;
    bool held = isControlHeld(e, input, frame);
    if (e->judge[input] == Unsure) e->judge[input] = held && !seen ? ByControl : ByLayout;
    return e->judge[input] == ByControl ? held : seen;
}

// Whether what the input is at, from a layout that is not in effect any more, is still in the
// profile: in the set it is from, or in one of its layers.
static bool isStillThere(const SCEngine *e, SCInput input) {
    const SCActionSet *set = e->profile->sets[e->from[input]];
    SCLayout *layout = malloc(sizeof(*layout));
    bool found = false;
    for (int l = -1; layout && !found && l < set->layerCount; l++) {
        *layout = set->layout;
        if (l >= 0) SCLayerPutOn(set->layers[l], layout);
        SCCommandList list;
        effectiveCommands(layout, input, &list);
        found = SCCommandListEqual(&list, &e->commands[input]);
    }
    free(layout);
    return found;
}

// What has another layout come into effect.
typedef enum {
    ByCommand,          // the inputs get to it one by one
    ByEdit,             // of the profile: takes effect at once
    ByStart,            // a profile, or a set of it, that has nothing to do with what was in effect
} Change;

// Puts what the set in use and its layers come to into effect. `frame` is that of the command.
static void useLayout(SCEngine *e, Change how, const Frame *frame) {
    static const SCSettingID enabling[] = { SCSetGyroEnable, SCSetGyroButtons, SCSetGyroButtonsNeeded };
    uint8_t before[SCSourceCount];
    int32_t values[SCSourceCount][SCSettingCount];
    memcpy(before, e->layout.behavior, sizeof(before));
    memcpy(values, e->layout.values, sizeof(values));
    SCProfileResolve(e->profile, e->set, e->order, e->layerCount, &e->layout);
    bool sameGyro = before[SCSourceGyro] == e->layout.behavior[SCSourceGyro];
    for (int i = 0; i < 3; i++) sameGyro = sameGyro && values[SCSourceGyro][enabling[i]] == e->layout.values[SCSourceGyro][enabling[i]];
    // Switched on and off by other means, or for something else: it starts off, and a button
    // that is held already is not a press.
    if (!sameGyro) { e->gyroToggled = false; e->gyroPressed = true; }
    for (int source = 0; source < SCSourceCount; source++) {
        if (before[source] == e->layout.behavior[source]) continue;
        switch (source) {
            case SCSourceDpad: e->dpadBefore = e->dpadWinner = 0; break;
            case SCSourceLeftTrigger: case SCSourceRightTrigger: memset(&e->triggers[source - SCSourceLeftTrigger], 0, sizeof(Trigger)); break;
            case SCSourceLeftStick: case SCSourceRightStick: memset(&e->sticks[source - SCSourceLeftStick], 0, sizeof(Surface)); break;
            case SCSourceLeftPad: case SCSourceRightPad: {
                // The click's feel goes on: the pad may be pressed right now.
                Surface *s = &e->pads[source - SCSourceLeftPad];
                SCPadFeel feel = s->feel;
                memset(s, 0, sizeof(*s));
                s->feel = feel;
                break;
            }
            case SCSourceGyro: memset(&e->gyro, 0, sizeof(Surface)); e->hasNeutral = false; break;
            default: break;
        }
    }
    for (int i = 0; i < SCInputCount; i++) {
        SCInput input = (SCInput)i;
        SCSource source = SCInputSource(input);
        bool other = before[source] != e->layout.behavior[source], another = other && isPartOfBehavior(input);
        bool matters = changesLayout(&e->commands[input]), itself = holdsItself(e, input);
        SCCommandList list;
        effectiveCommands(&e->layout, input, &list);
        bool untouched = !other && SCCommandListEqual(&list, &e->next[input]);
        e->next[input] = list;
        if (how == ByEdit && untouched && (!e->stale[input] || isStillThere(e, input))) {
            // The edit is about something else.
        } else if (SCCommandListEqual(&list, &e->commands[input]) && !(how == ByCommand ? another : other)) {
            e->from[input] = (uint8_t)e->set;
            e->stale[input] = e->owed[input] = false;
        } else if (how != ByCommand) {
            takeCommands(e, input);
            e->muted[input] = e->hasState && input != SCInputAlways;    // ends with the next report in which the input is up
        } else if (another && !itself && !(matters && e->down[input])) {
            takeCommands(e, input);
            e->judge[input] = ByLayout;
            e->down[input] = false;
        } else {
            if (!e->stale[input]) e->owed[input] = e->down[input] && !e->muted[input] && input != SCInputAlways;
            e->stale[input] = true;
        }

        // An input that changes sets or layers, and a control that means something else from
        // here on: that must neither end its press nor look like one. See Judge.
        matters = matters || changesLayout(&list);
        if (!matters || (!other && !memcmp(values[source], e->layout.values[source], sizeof(values[source])))) continue;
        if (e->down[input] || itself) {
            if (e->judge[input] != ByLayout) continue;
            // What is not there now cannot be seen, and "up" of four buttons is not "up" of a
            // d-pad. A ring is a ring.
            bool ring = input == SCInputLStickRing || input == SCInputRStickRing || input == SCInputLPadRing || input == SCInputRPadRing;
            e->judge[input] = SCInputExists(input, (SCBehavior)e->layout.behavior[source]) && (!another || ring) ? Unsure : ByControl;
            if (input == SCInputLTSoft || input == SCInputRTSoft) e->pulledPast[input == SCInputRTSoft] = values[source][SCSetTriggerThreshold];
        } else {
            e->judge[input] = ByLayout;
            if (another || (frame && frame->letGo[input])) e->muted[input] = true;
        }
    }
}

// What the commands of this update say about the set and the layers.
static void changeSetAndLayers(SCEngine *e, const Frame *frame) {
    int set = e->set;
    unsigned added = (e->added | frame->add) & ~frame->remove, held = frame->hold, before = e->on;
    bool anew = frame->set > 0 && frame->set <= e->profile->setCount;
    if (anew) {
        set = frame->set - 1;
        added = held = 0;
    }
    unsigned there = BIT(e->profile->sets[set]->layerCount) - 1;
    e->added = added & there;
    unsigned on = (added | held) & there;
    if (set == e->set && on == before) return;
    if (set != e->set) before = 0;
    // The layers that stay on keep their order, new ones come on top.
    int count = 0;
    for (int i = 0; before && i < e->layerCount; i++) if (on & BIT(e->order[i])) e->order[count++] = e->order[i];
    for (int l = 0; l < SC_MAX_LAYERS; l++) if (on & ~before & BIT(l)) e->order[count++] = (uint8_t)l;
    e->layerCount = count;
    e->on = on;
    e->set = set;
    useLayout(e, ByCommand, frame);
}

#pragma mark - An update

static void run(SCEngine *e, double now, double elapsed, bool fresh, SCEngineOutput *out) {
    static const uint32_t plain[] = {
        [SCInputA] = SC_BTN_A, [SCInputB] = SC_BTN_B, [SCInputX] = SC_BTN_X, [SCInputY] = SC_BTN_Y,
        [SCInputLB] = SC_BTN_LB, [SCInputRB] = SC_BTN_RB,
        [SCInputL4] = SC_BTN_L4, [SCInputR4] = SC_BTN_R4, [SCInputL5] = SC_BTN_L5, [SCInputR5] = SC_BTN_R5,
        [SCInputLGrip] = SC_BTN_LGRIP_TOUCH, [SCInputRGrip] = SC_BTN_RGRIP_TOUCH,
        [SCInputView] = SC_BTN_VIEW, [SCInputMenu] = SC_BTN_MENU, [SCInputSteam] = SC_BTN_STEAM, [SCInputQAM] = SC_BTN_QAM,
    };
    Frame frame;
    memset(&frame, 0, sizeof(frame));
    for (int input = SCInputA; input <= SCInputQAM; input++) frame.down[input] = (e->state.buttons & plain[input]) != 0;
    // (What is always on in one set ends before that of another begins.)
    frame.down[SCInputAlways] = !e->stale[SCInputAlways] || holdsItself(e, SCInputAlways);
    useDpad(e, e->state.buttons, &frame);
    for (int side = 0; side < 2; side++) {
        useTrigger(e, side, now, &frame);
        useStick(e, side, now, elapsed, &frame);
        usePad(e, side, now, elapsed, fresh, &frame);
    }
    findHeld(&e->state, &frame);
    useGyro(e, now, &frame);

    for (int i = 0; i < SCInputCount; i++) {
        SCInput input = (SCInput)i;
        bool seen = frame.down[input], down = isDown(e, input, seen, &frame), stale = e->stale[input];
        if (!down) e->muted[input] = false;
        if (stale) renewCommands(e, input, down, now);
        if (e->judge[input] == ByControl && !e->stale[input] && (stale || !down)) {
            // What the control had the say about is over. Whatever the layout makes of its
            // having been let go, it is no new press.
            e->judge[input] = ByLayout;
            if (!down) e->muted[input] = seen;
            down = down && seen;
        }
        frame.down[input] = down;
        frame.letGo[input] = e->down[input] && !down;
        const SCCommandList *list = &e->commands[input];
        if (list->count == 0) continue;
        followInput(e, input, down && !e->muted[input], now, &frame);
        for (int c = 0; c < list->count; c++) {
            runCommand(&e->run[input][c], &list->commands[c], !SCInputIsLeft(input), e->from[input] == e->set, now, &frame);
        }
    }
    memcpy(e->down, frame.down, sizeof(e->down));
    for (int stick = 0; stick < 2; stick++) addPushedStick(&frame, stick, frame.pushed[stick]);
    if (frame.overlay && !e->overlayWas) e->overlayPresses++;
    e->overlayWas = frame.overlay;

    out->buttons = frame.buttons;
    out->repeated = frame.repeated;
    out->lx = frame.stick[0][0];
    out->ly = frame.stick[0][1];
    out->rx = frame.stick[1][0];
    out->ry = frame.stick[1][1];
    out->lt = frame.trigger[0];
    out->rt = frame.trigger[1];
    out->overlayPresses = e->overlayPresses;
    out->pulse[0] = frame.pulse[0];
    out->pulse[1] = frame.pulse[1];
    changeSetAndLayers(e, &frame);
    out->set = (uint8_t)e->set;
    out->layers = (uint8_t)e->on;
    out->gyro = e->gyroOn;
}

// How many seconds of the controller's time this report covers.
static double secondsOf(Pace *pace, uint8_t seq, double now) {
    int reports = pace->started ? (uint8_t)(seq - pace->seq) : 1;
    if (reports == 0 || reports > 32) reports = 1;          // the number does not count, or many were lost
    if (!pace->started || now < pace->last || now - pace->last > 0.1) {
        pace->windowStart = now;
        pace->windowReports = 0;
    } else {
        pace->windowReports += reports;
        double window = now - pace->windowStart;
        if (window >= (pace->measured ? 1.0 : 0.25) && pace->windowReports >= 8) {
            pace->seconds = clampd(window / pace->windowReports, 0.001, 0.05);
            pace->measured = true;
            pace->windowStart = now;
            pace->windowReports = 0;
        }
    }
    pace->started = true;
    pace->seq = seq;
    pace->last = now;
    return reports * pace->seconds;
}

void SCEngineUpdate(SCEngine *e, const SCRawState *state, double now, SCEngineOutput *out) {
    double elapsed = secondsOf(&e->pace, state->seq, now);
    e->state = *state;
    e->hasState = true;
    e->lastReport = e->lastUpdate = now;
    run(e, now, elapsed, true, out);
}

void SCEngineTick(SCEngine *e, double now, bool touchLost, SCEngineOutput *out) {
    memset(out, 0, sizeof(*out));
    out->overlayPresses = e->overlayPresses;
    out->set = (uint8_t)e->set;
    if (!e->hasState) return;
    if (touchLost) {
        e->state.buttons &= ~(SC_BTN_LPAD_TOUCH | SC_BTN_LPAD_CLICK | SC_BTN_RPAD_TOUCH | SC_BTN_RPAD_CLICK);
        for (int side = 0; side < 2; side++) {
            Surface *s = &e->pads[side];
            stopBall(s);
            s->touching = s->engaged = false;
            s->toTurn = 0;
            s->lost = 0;
            SCPadSwipeReset(&s->swipe);
            SCPadFeelReset(&s->feel);
        }
    }
    double elapsed = clampd(now - e->lastUpdate, 0, 0.25);
    e->lastUpdate = now;
    run(e, now, elapsed, false, out);
}

#pragma mark - Profile

// Takes over `profile` itself.
static void adoptProfile(SCEngine *e, SCProfile *profile, bool start) {
    if (!profile) return;
    // With one set less, or one layer less in the set in use, their numbers mean others.
    start = start || profile->setCount < e->profile->setCount;
    if (start) e->set = 0;
    bool others = start || profile->sets[e->set]->layerCount < e->profile->sets[e->set]->layerCount;
    if (others) { e->added = e->on = 0; e->layerCount = 0; }
    SCProfileFree(e->profile);
    e->profile = profile;
    useLayout(e, others ? ByStart : ByEdit, NULL);
}

static SCProfile *profileOf(const SCLayout *layout) {
    SCProfile *profile = SCProfileCreate();
    if (profile) profile->sets[0]->layout = *layout;
    return profile;
}

void SCEngineSetProfile(SCEngine *e, const SCProfile *profile) { adoptProfile(e, SCProfileCopy(profile), false); }
void SCEngineStartProfile(SCEngine *e, const SCProfile *profile) { adoptProfile(e, SCProfileCopy(profile), true); }
void SCEngineSetLayout(SCEngine *e, const SCLayout *layout) { adoptProfile(e, profileOf(layout), false); }
const SCProfile *SCEngineProfile(const SCEngine *e) { return e->profile; }
const SCLayout *SCEngineLayout(const SCEngine *e) { return &e->layout; }

void SCEngineSetOptions(SCEngine *e, SCEngineOptions options) { e->options = options; }
void SCEngineSetMotion(SCEngine *e, const SCEngineMotion *motion) { e->motion = *motion; }

bool SCEngineTurnCamera(SCEngine *e, SCSource source, double degrees) {
    if ((unsigned)source >= SCSourceCount || e->layout.behavior[source] != SCBehaviorFlickStick) return false;
    Surface *s = source == SCSourceLeftStick || source == SCSourceRightStick ? &e->sticks[source - SCSourceLeftStick] : &e->pads[source - SCSourceLeftPad];
    s->toTurn += degrees;
    return true;
}

void SCEngineReset(SCEngine *e) {
    e->set = e->layerCount = 0;
    e->added = e->on = 0;
    SCProfileResolve(e->profile, 0, NULL, 0, &e->layout);
    for (int input = 0; input < SCInputCount; input++) {
        effectiveCommands(&e->layout, (SCInput)input, &e->next[input]);
        takeCommands(e, (SCInput)input);
        e->judge[input] = ByLayout;
        e->muted[input] = e->down[input] = false;
    }
    e->dpadBefore = e->dpadWinner = 0;
    memset(e->triggers, 0, sizeof(e->triggers));
    memset(e->sticks, 0, sizeof(e->sticks));
    memset(e->pads, 0, sizeof(e->pads));
    memset(&e->gyro, 0, sizeof(e->gyro));
    memset(&e->motion, 0, sizeof(e->motion));
    e->gyroOn = e->gyroPressed = e->gyroToggled = e->hasNeutral = false;
    e->pace.started = false;
    e->hasState = false;
    e->overlayWas = false;
}

// Takes over `profile` itself.
static SCEngine *engineWith(SCProfile *profile, SCEngineOptions options) {
    SCEngine *e = profile ? calloc(1, sizeof(*e)) : NULL;
    if (!e) { SCProfileFree(profile); return NULL; }
    e->profile = profile;
    e->options = options;
    e->pace.seconds = 1.0 / 125.0;          // until it has been measured
    SCEngineReset(e);
    return e;
}

SCEngine *SCEngineCreateWithProfile(const SCProfile *profile, SCEngineOptions options) { return engineWith(SCProfileCopy(profile), options); }
SCEngine *SCEngineCreate(const SCLayout *layout, SCEngineOptions options) { return engineWith(profileOf(layout), options); }

void SCEngineFree(SCEngine *e) {
    if (!e) return;
    SCProfileFree(e->profile);
    free(e);
}
