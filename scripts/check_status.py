#!/usr/bin/env python3
"""Checks the test app's status file against what a synthetic pattern must produce.

usage: check_status.py <pattern> <path to sctest_status.json>
       check_status.py overlay|editor|editor-game <path to the report of tests/editor_walk.m>

The expectations are derived from the raw values the pattern sends (see SCSynthetic.m) and
the default settings, not from the tweak's own output.
"""
import json
import math
import sys

FAKE_VENDOR = "Xbox Wireless Controller"    # default identity profile
HUNDRED_DPS = 1638 * 2000 / 32768           # what the pattern's raw gyro value means
RATE_RAD = math.radians(HUNDRED_DPS)
# The gyro-to-stick mapping is off by default. When a run turns it on (the gyrostick-*
# patterns): 1.5 deg/s dead zone, 200 deg/s full scale.
STICK_AT_100 = (HUNDRED_DPS - 1.5) / 200

failures = []


def check(ok, text):
    print(("  ok    " if ok else "  FAIL  ") + text)
    if not ok:
        failures.append(text)


def near(value, expected, tolerance):
    return value is not None and abs(value - expected) <= tolerance


def length(vector):
    return math.sqrt(sum(c * c for c in vector)) if vector else None


def battery(s, percent, state):
    names = {0: "in use", 1: "charging", 2: "full", -1: "unknown"}     # GCDeviceBatteryState
    b = s.get("battery") or {}
    check(near(b.get("level"), percent / 100, 0.001) and b.get("state") == state,
          f"the game can show the battery: {percent}%, {names[state]} (got {b})")


def pressed(s):
    return sorted(k for k, v in s["buttons"].items() if v)


def fake_present(s):
    check(s["controllerCount"] >= 1 and s.get("vendor") == FAKE_VENDOR,
          f"the fake controller is the one the game uses (vendor {s.get('vendor')!r}, {s['controllerCount']} controllers)")
    check(s.get("currentVendor") == FAKE_VENDOR, f"+current is the fake (got {s.get('currentVendor')!r})")
    check(s.get("hasExtendedGamepad"), "it has an extended gamepad profile")
    check(any(FAKE_VENDOR in e and "connect" in e for e in s["events"]),
          f"a connect notification named it (events {s['events']})")


def motion_overridden(s):
    cm = s["cm"]
    check(cm["gyroAvailable"] and cm["deviceMotionAvailable"], "CMMotionManager reports gyro and device motion available")
    check(cm["gyroActive"] and cm["deviceMotionActive"], "and active after the game started updates")
    check(cm["gyroPushCalls"] > 30, f"gyro push handler is being called ({cm['gyroPushCalls']} calls)")
    check(cm["deviceMotionPushCalls"] > 30, f"device-motion push handler is being called ({cm['deviceMotionPushCalls']} calls)")
    check(near(length(cm["gravity"]), 1.0, 0.02), f"gravity is a unit vector ({cm['gravity']})")


def expect_baseline(s):
    check(s.get("vendor") != FAKE_VENDOR, f"no fake controller without the tweak (vendor {s.get('vendor')!r})")
    check(not s["cm"]["gyroAvailable"], "the simulator has no gyro of its own")
    check(s["cm"]["gyroPull"] is None, "and returns no gyro data")


def expect_idle(s):
    fake_present(s)
    check(s["buttons"] and not any(s["buttons"].values()), "no button is pressed")
    check(near(s["leftStick"][0], 0, 0.001) and near(s["rightStick"][0], 0, 0.001), "sticks are centred")
    check(s["triggers"] == [0, 0], "triggers are released")
    motion_overridden(s)
    check(near(length(s["cm"]["gyroPull"]), 0, 0.01), f"gyro reads zero at rest ({s['cm']['gyroPull']})")
    check(s.get("hasGCMotion"), "the fake controller exposes GCMotion")
    battery(s, 76, 0)


def expect_battery_low(s):
    fake_present(s)
    battery(s, 12, 0)


def expect_charging(s):
    fake_present(s)
    battery(s, 100, 1)


def expect_buttons(s):
    fake_present(s)
    check(pressed(s) == ["a", "lb", "menu"], f"exactly A, LB and Menu are pressed (got {pressed(s)})")
    check(s["dpad"] == [0, 1], f"d-pad up (got {s['dpad']})")
    # Raw (16384, -16384): 0.7071 deflection, 8 % radial dead zone, rescaled.
    expected = 0.5 * ((0.70713 - 0.08) / 0.92) / 0.70713
    check(near(s["leftStick"][0], expected, 0.01) and near(s["leftStick"][1], -expected, 0.01),
          f"left stick right and down by {expected:.3f} (got {s['leftStick']})")
    # Pulled to 8192 of 32767. The trigger's range is 1000 to 32000 unless set otherwise.
    expected = (8192 - 1000) / (32000 - 1000)
    check(near(s["triggers"][0], expected, 0.005), f"left trigger pulled to {expected:.3f} (got {s['triggers'][0]:.3f})")
    check(s["triggers"][1] == 1, f"right trigger fully pulled (got {s['triggers'][1]})")
    check(near(s["rightStick"][0], 0, 0.001) and near(s["rightStick"][1], 0, 0.001), "right stick centred (no rotation)")
    check(s["profileHandlerCalls"] > 0, f"the profile valueChangedHandler fired ({s['profileHandlerCalls']} calls)")
    check(s["pressHandlerCalls"] >= 1, f"button A's pressedChangedHandler fired ({s['pressHandlerCalls']} calls)")


def expect_yaw(s):
    fake_present(s)
    # The gyro is motion of its own: the right stick stays where the thumb left it.
    rx, ry = s["rightStick"]
    check(near(rx, 0, 0.001) and near(ry, 0, 0.001), f"turning does not move the right stick (got {rx:.3f} {ry:.3f})")
    rate = s.get("gcMotionRotationRate")
    check(rate is not None and near(rate[2], RATE_RAD, 0.05) and near(rate[0], 0, 0.01) and near(rate[1], 0, 0.01),
          f"GCMotion rotationRate: turning left is +{RATE_RAD:.3f} rad/s about z (got {rate})")
    motion_overridden(s)
    cm = s["cm"]
    for name in ("gyroPull", "gyroPush", "deviceMotionPull", "deviceMotionPush"):
        check(near(length(cm[name]), RATE_RAD, 0.05), f"CoreMotion {name} is {RATE_RAD:.3f} rad/s in magnitude (got {cm[name]})")
    check(s["gyroAim"][0] < -0.05, f"a game integrating the gyro aims left (dot at {s['gyroAim']})")


def expect_pitch(s):
    fake_present(s)
    rx, ry = s["rightStick"]
    check(near(rx, 0, 0.001) and near(ry, 0, 0.001), f"tilting does not move the right stick (got {rx:.3f} {ry:.3f})")
    rate = s.get("gcMotionRotationRate")
    check(rate is not None and near(rate[0], RATE_RAD, 0.05) and near(rate[1], 0, 0.01) and near(rate[2], 0, 0.01),
          f"GCMotion rotationRate: raising the far edge is +{RATE_RAD:.3f} rad/s about x (got {rate})")
    motion_overridden(s)
    check(near(length(s["cm"]["gyroPull"]), RATE_RAD, 0.05), f"CoreMotion gyro is {RATE_RAD:.3f} rad/s (got {s['cm']['gyroPull']})")
    check(s["gyroAim"][1] > 0.05, f"a game integrating the gyro aims up (dot at {s['gyroAim']})")


# With gyroStick = always (the opt-in mapping for games without any gyro support).
def expect_gyrostick_yaw(s):
    fake_present(s)
    rx, ry = s["rightStick"]
    check(near(rx, -STICK_AT_100, 0.03), f"turning left pushes the right stick left by {STICK_AT_100:.3f} (got {rx:.3f})")
    check(near(ry, 0, 0.01), f"and not vertically (got {ry:.3f})")
    check(s["elementHandlerCalls"] > 0, f"the right stick's valueChangedHandler fired ({s['elementHandlerCalls']} calls)")
    rate = s.get("gcMotionRotationRate")
    check(near(length(rate), RATE_RAD, 0.05), f"and GCMotion still carries the turn (got {rate})")


def expect_gyrostick_pitch(s):
    fake_present(s)
    rx, ry = s["rightStick"]
    check(near(ry, STICK_AT_100, 0.03), f"raising the far edge pushes the right stick up by {STICK_AT_100:.3f} (got {ry:.3f})")
    check(near(rx, 0, 0.01), f"and not sideways (got {rx:.3f})")


def expect_stall(s):
    # Sampled while the stream is paused in mid-turn with the link still up: the last
    # rotation must not go on acting on the game.
    fake_present(s)
    rx, ry = s["rightStick"]
    check(near(rx, 0, 0.01) and near(ry, 0, 0.01), f"the right stick is centred while reports are missing (got {rx:.3f} {ry:.3f})")
    rate = s.get("gcMotionRotationRate")
    check(rate is not None and length(rate) < 0.01, f"GCMotion reads 'not rotating' (got {rate})")
    check(length(s["cm"]["gyroPush"]) < 0.01, f"the last CoreMotion gyro sample pushed says 'not rotating' (got {s['cm']['gyroPush']})")
    check(not s["cm"]["gyroActive"], "and CoreMotion is back with the device, which has no gyro here")


def expect_pads(s):
    # Left pad: d-pad by position. Right pad (rightPad = rightSwipe, set by sim_test.sh): a
    # floating right stick as in version 0.1.0 (radius 0.35 of the pad's half-width, dead zone
    # a tenth of it, full tilt at eight tenths).
    fake_present(s)
    check(s["dpad"] == [1, 0], f"the left pad held right of centre presses d-pad right (got {s['dpad']})")
    rx, ry = s["rightStick"]
    expected = (0.2 - 0.035) / (0.28 - 0.035)
    check(near(rx, expected, 0.02) and near(ry, 0, 0.01),
          f"the right pad slid right by 0.2 from where it landed deflects the right stick by {expected:.3f} (got {rx:.3f} {ry:.3f})")
    check(near(s["leftStick"][0], 0, 0.001) and near(s["leftStick"][1], 0, 0.001), "the left stick is untouched")


def expect_flick(s):
    # The right pad as it is by default: sliding pushes the right stick, like a mouse. The
    # thumb slides to the right most of the time and the stick runs on in between.
    fake_present(s)
    rx, ry = s["rightStick"]
    check(rx > 0.1 and near(ry, 0, 0.02), f"sliding right on the right pad pushes the right stick right (got {rx:.3f} {ry:.3f})")
    check(s["elementHandlerCalls"] > 50, f"and it keeps moving ({s['elementHandlerCalls']} handler calls)")
    check(near(s["leftStick"][0], 0, 0.001) and s["dpad"] == [0, 0] and pressed(s) == [], "and nothing else happens")


def expect_hold(s):
    # mapB = b | long(time=600): x (set by sim_test.sh for this run), and B is held.
    fake_present(s)
    check(pressed(s) == ["x"], f"B held down is the long press only (got {pressed(s)})")


def expect_menu(s):
    # The floating menu is open over the game.
    fake_present(s)
    check(pressed(s) == [], f"the \"…\" button presses nothing in the game (got {pressed(s)})")


def expect_back(s):
    # By default each back button is its own paddle element: R4, R5, L4, L5 = paddles 1-4.
    fake_present(s)
    check(s.get("paddles") == [True, True, True, True], f"all four back buttons show as the four paddles (got {s.get('paddles')})")
    check(pressed(s) == [], f"and press nothing else (got {pressed(s)})")


def expect_backmap(s):
    # mapL4 = a, mapL5 = none, mapR4 = rb, mapR5 = up (set by sim_test.sh for this run).
    fake_present(s)
    check(pressed(s) == ["a", "rb"], f"L4 presses A and R4 presses RB (got {pressed(s)})")
    check(s["dpad"] == [0, 1], f"R5 presses d-pad up (got {s['dpad']})")
    check(s.get("paddles") == [False, False, False, False], f"and no paddle is pressed: they were remapped (got {s.get('paddles')})")


def expect_rumble(s):
    # The app rumbled the controller through GCDeviceHaptics and CoreHaptics; sim_test.sh
    # checks in the tweak's log that it reached the motors.
    fake_present(s)
    check(bool(s.get("hasHaptics")), f"the fake controller has haptics (got {s.get('hasHaptics')})")
    check(s.get("rumbleTests", 0) >= 1, f"the app played its rumble test (got {s.get('rumbleTests')})")


def expect_tap(s):
    fake_present(s)
    # A is down for one report (6.7 ms) twice a second; each tap is a press and a release.
    # (An odd count is right when the snapshot was taken while A was down.)
    calls, down = s["pressHandlerCalls"], bool(s["buttons"]["a"])
    check(calls >= 6 and (calls % 2 == 1) == down,
          f"every one-report tap of A was seen as press + release ({calls} handler calls, A {'down' if down else 'up'} at the snapshot)")


def expect_noimu(s):
    fake_present(s)
    check(near(s["rightStick"][0], 0, 0.001) and near(s["rightStick"][1], 0, 0.001), "right stick centred without IMU data")
    check(s["cm"]["gyroPull"] is None, "CoreMotion is left to the device while the controller's IMU is silent")


# What tests/editor_walk.m and tests/overlay_walk.m found, looking from inside the app.
def expect_walk(report):
    for text in report.get("passed", []):
        check(True, text)
    for text in report["problems"]:
        check(False, text)
    check(report["finished"], "it came to the end" if report["finished"] else "it stopped before the end")
    if report["pages"]:
        check(sum(report["pages"].values()) > 200 and not report["problems"],
              f"{sum(report['pages'].values())} pages of the editor looked at, {report['controls']} controls used")
    else:
        check(len(report.get("passed", [])) > 20, "the floating menu was used in every way")


EXPECTATIONS = {
    "overlay": expect_walk, "editor": expect_walk, "editor-game": expect_walk,
    "baseline": expect_baseline, "idle": expect_idle, "buttons": expect_buttons, "yaw": expect_yaw,
    "pitch": expect_pitch, "tap": expect_tap, "noimu": expect_noimu, "stall": expect_stall,
    "gyrostick-yaw": expect_gyrostick_yaw, "gyrostick-pitch": expect_gyrostick_pitch,
    "flick": expect_flick, "hold": expect_hold, "menu": expect_menu, "battery-low": expect_battery_low, "charging": expect_charging,
    "pads": expect_pads, "back": expect_back, "backmap": expect_backmap, "made": expect_backmap, "rumble": expect_rumble,
}


def main():
    pattern, path = sys.argv[1], sys.argv[2]
    print(f"[{pattern}]")
    try:
        with open(path) as handle:
            status = json.load(handle)
    except (OSError, ValueError) as error:
        print(f"  FAIL  the test app wrote no file ({error}); it probably did not start, or crashed")
        return 1
    EXPECTATIONS[pattern](status)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
