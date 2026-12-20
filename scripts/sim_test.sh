#!/bin/bash
# End-to-end test in the iOS Simulator, no controller needed.
#
# Loads the tweak into the test app with DYLD_INSERT_LIBRARIES, lets the synthetic source
# play a known pattern of raw reports, and checks what the test app (which only uses public
# GameController / CoreMotion API, like a game) reports seeing.
#
#   scripts/sim_test.sh                 all patterns
#   scripts/sim_test.sh yaw pitch       just these
#   SIM_DEVICE=<udid> scripts/sim_test.sh
#
# Settings can be overridden per run through the environment, e.g.
#   SCTWEAK_IDENTITY=steam scripts/sim_test.sh buttons

set -uo pipefail
cd "$(dirname "$0")/.."

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
DEVICE="${SIM_DEVICE:-booted}"
BUNDLE=dev.sctweak.testapp
DYLIB="$PWD/build/sim/SCTweak.dylib"
SETTLE_SECONDS="${SETTLE_SECONDS:-6}"

[ -f "$DYLIB" ] || { echo "build/sim/SCTweak.dylib is missing: run 'make sim' first"; exit 2; }
xcrun simctl install "$DEVICE" build/sim/SCTestApp.app || exit 2
CONTAINER="$(xcrun simctl get_app_container "$DEVICE" "$BUNDLE" data)"
STATUS="$CONTAINER/Documents/sctest_status.json"

# Pass every SCTWEAK_* variable of the caller on to the app.
forward_settings() {
    while IFS='=' read -r name value; do
        export "SIMCTL_CHILD_$name=$value"
    done < <(env | grep '^SCTWEAK_' || true)
}

# The test app's "make a configured tweak" feature, end to end: the app writes a copy of the
# tweak with the backmap settings built in; that copy, loaded with no SCTWEAK_* variable and
# no SCTweak.conf, must behave like the backmap pattern.
make_configured_tweak() {
    local out="$CONTAINER/tmp/made"
    rm -rf "$out"
    ( unset SIMCTL_CHILD_DYLD_INSERT_LIBRARIES
      export SIMCTL_CHILD_SCTEST_MAKE_DYLIB="$out"
      export SIMCTL_CHILD_SCTEST_SETTINGS="mapL4=a;mapL5=none;mapR4=rb;mapR5=up"
      xcrun simctl launch "$DEVICE" "$BUNDLE" >/dev/null )
    for attempt in $(seq 1 20); do [ -f "$out/result.txt" ] && break; sleep 0.5; done
    xcrun simctl terminate "$DEVICE" "$BUNDLE" >/dev/null 2>&1
    if ! head -1 "$out/result.txt" 2>/dev/null | grep -q '^ok'; then
        echo "  FAIL  the app did not make a configured tweak: $(cat "$out/result.txt" 2>/dev/null || echo 'no result')"
        return 1
    fi
    # The copy is unsigned on purpose, so that LiveContainer signs it (a stale signature
    # would pass LiveContainer's check and get the game killed). Nothing signs it in the
    # simulator, so do what LiveContainer would.
    local signature
    signature="$(codesign -dv "$out/SCTweak.dylib" 2>&1 || true)"     # exits non-zero for an unsigned file
    if [[ "$signature" != *"not signed at all"* ]]; then
        echo "  FAIL  the configured copy still carries a code signature: $signature"; return 1
    fi
    codesign -f -s - "$out/SCTweak.dylib" 2>/dev/null
    echo "$out/SCTweak.dylib"
}

run() {
    local pattern="$1"
    local dylib="$DYLIB"
    xcrun simctl terminate "$DEVICE" "$BUNDLE" >/dev/null 2>&1
    if [ "$pattern" = made ]; then
        dylib="$(make_configured_tweak)" || { echo "$dylib"; return 1; }
    fi
    rm -f "$STATUS"
    if [ "$pattern" = baseline ]; then
        # No tweak at all: what the app sees on its own.
        ( unset SIMCTL_CHILD_DYLD_INSERT_LIBRARIES; xcrun simctl launch "$DEVICE" "$BUNDLE" >/dev/null )
    else
        ( forward_settings
          export SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$dylib"
          export SIMCTL_CHILD_SCTWEAK_SOURCE=synthetic
          case "$pattern" in
            # The opt-in gyro-to-stick mapping, played with the same movement.
            gyrostick-*) export SIMCTL_CHILD_SCTWEAK_GYROSTICK=always
                         export SIMCTL_CHILD_SCTWEAK_SYNTHPATTERN="${pattern#gyrostick-}" ;;
            # The back buttons pressing other buttons instead.
            backmap)     export SIMCTL_CHILD_SCTWEAK_MAPL4=a SIMCTL_CHILD_SCTWEAK_MAPL5=none \
                                SIMCTL_CHILD_SCTWEAK_MAPR4=rb SIMCTL_CHILD_SCTWEAK_MAPR5=up
                         export SIMCTL_CHILD_SCTWEAK_SYNTHPATTERN=back ;;
            # The same mapping, built into a copy of the tweak by the test app.
            made)        export SIMCTL_CHILD_SCTWEAK_SYNTHPATTERN=back ;;
            # The app rumbles the fake controller like a game does.
            rumble)      export SIMCTL_CHILD_SCTEST_RUMBLE=1 SIMCTL_CHILD_SCTWEAK_SYNTHPATTERN=idle ;;
            *)           export SIMCTL_CHILD_SCTWEAK_SYNTHPATTERN="$pattern" ;;
          esac
          xcrun simctl launch "$DEVICE" "$BUNDLE" >/dev/null )
    fi
    if [ "$pattern" = stall ]; then
        # The stall pattern turns for 3 s and then pauses for 3 s, and must be looked at in
        # the pause. When that is depends on how long the app took to start, so look
        # repeatedly and report the last look.
        sleep 5
        for attempt in 1 2 3 4 5 6 7 8; do
            python3 scripts/check_status.py "$pattern" "$STATUS" >/dev/null 2>&1 && break
            sleep 0.5
        done
    else
        sleep "$SETTLE_SECONDS"
    fi
    python3 scripts/check_status.py "$pattern" "$STATUS" || return 1
    if [ "$pattern" = pads ]; then
        local log="${dylib%/*}/SCTweak.log"
        if grep -q "core: trackpad haptic: left pad, tick" "$log" && grep -q "core: trackpad haptic: right pad, tick" "$log"; then
            echo "  ok    trackpad haptics: a tick for the left d-pad direction and for the right pad's slide"
        else
            echo "  FAIL  the tweak's log shows no trackpad haptic ticks ($log)"; return 1
        fi
    fi
    if [ "$pattern" = rumble ]; then
        local log="${dylib%/*}/SCTweak.log"
        # Dull (sharpness 0) at 0.8: left 0.80, right 0.40; then sharp (1): left 0.40, right 0.80.
        if grep -q "haptics: rumble left 0.80 right 0.40" "$log" && grep -q "haptics: rumble left 0.40 right 0.80" "$log" &&
           grep -q "haptics: rumble left 0.00 right 0.00" "$log"; then
            echo "  ok    the rumble reached the motors: dull, then sharp, then off"
        else
            echo "  FAIL  the tweak's log does not show the expected rumble ($log)"; return 1
        fi
    fi
    if [ "$pattern" = made ]; then
        local log="${dylib%/*}/SCTweak.log"
        if grep -q "built into this dylib" "$log" && grep -q "mapL4 = a" "$log"; then
            echo "  ok    the log says the settings came from the dylib itself"
        else
            echo "  FAIL  the log does not mention the built-in settings ($log)"; return 1
        fi
    fi
}

PATTERNS=("$@")
[ ${#PATTERNS[@]} -eq 0 ] && PATTERNS=(baseline idle buttons yaw pitch tap noimu stall gyrostick-yaw gyrostick-pitch pads back backmap made rumble)

failed=0
for pattern in "${PATTERNS[@]}"; do
    run "$pattern" || failed=1
done
xcrun simctl terminate "$DEVICE" "$BUNDLE" >/dev/null 2>&1

echo
if [ $failed -eq 0 ]; then echo "ALL PASSED"; else echo "SOME CHECKS FAILED (tweak log: build/sim/SCTweak.log)"; fi
exit $failed
