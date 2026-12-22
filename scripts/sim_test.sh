#!/bin/bash
# End-to-end test in the iOS Simulator, no controller needed.
#
# Loads the tweak into the test app with DYLD_INSERT_LIBRARIES, lets the synthetic source
# play a known pattern of raw reports, and checks what the test app (which only uses public
# GameController / CoreMotion API, like a game) reports seeing.
#
#   scripts/sim_test.sh                 all patterns
#   scripts/sim_test.sh yaw pitch       just these
#   scripts/sim_test.sh editor          every page of the settings editor (3 to 4 minutes)
#   scripts/sim_test.sh editor-game     the same for the editor inside the floating menu
#   SCWALK_LANGUAGE=en scripts/sim_test.sh editor overlay       the walks in English (or zh)
#   SIM_DEVICE=<udid> scripts/sim_test.sh
#
# Settings can be overridden per run through the environment, e.g.
#   SCTWEAK_IDENTITY=steam scripts/sim_test.sh buttons
#
# Every run has a folder of its own, build/sim/runs/<pattern>/, with a copy of the dylib, the
# settings files it was given, and its log.

set -uo pipefail
cd "$(dirname "$0")/.."

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
DEVICE="${SIM_DEVICE:-booted}"
BUNDLE=dev.sctweak.testapp
BUILT="$PWD/build/sim"
SETTLE_SECONDS="${SETTLE_SECONDS:-6}"

[ -f "$BUILT/SCTweak.dylib" ] && [ -f "$BUILT/EditorWalk.dylib" ] || { echo "build/sim/SCTweak.dylib is missing: run 'make sim' first"; exit 2; }
xcrun simctl install "$DEVICE" build/sim/SCTestApp.app || exit 2
CONTAINER="$(xcrun simctl get_app_container "$DEVICE" "$BUNDLE" data)"
STATUS="$CONTAINER/Documents/sctest_status.json"
WALK="$CONTAINER/Documents/editor_walk"

ok()   { echo "  ok    $1"; }
fail() { echo "  FAIL  $1"; return 1; }

# Pass every SCTWEAK_* variable of the caller on to the app.
forward_settings() {
    while IFS='=' read -r name value; do
        export "SIMCTL_CHILD_$name=$value"
    done < <(env | grep '^SCTWEAK_' || true)
}

# setting NAME=value ...: for the tweak in this run.
setting() { local each; for each in "$@"; do export "SIMCTL_CHILD_SCTWEAK_$each"; done; }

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
        fail "the app did not make a configured tweak: $(cat "$out/result.txt" 2>/dev/null || echo 'no result')"
        return 1
    fi
    # The copy is unsigned on purpose, so that LiveContainer signs it (a stale signature
    # would pass LiveContainer's check and get the game killed). Nothing signs it in the
    # simulator, so do what LiveContainer would.
    local signature
    signature="$(codesign -dv "$out/SCTweak.dylib" 2>&1 || true)"     # exits non-zero for an unsigned file
    if [[ "$signature" != *"not signed at all"* ]]; then
        fail "the configured copy still carries a code signature: $signature"; return 1
    fi
    cp "$out/SCTweak.dylib" "$RUN/SCTweak.dylib" && codesign -f -s - "$RUN/SCTweak.dylib" 2>/dev/null
}

# (No pipe: a grep that stops at the first match would end launchctl early, which pipefail
# takes for a failure.)
still_running() { [[ "$(xcrun simctl spawn "$DEVICE" launchctl list 2>/dev/null)" == *"UIKitApplication:$BUNDLE["* ]]; }

# log_has TEXT WHAT: the tweak's log of this run contains the text.
log_has() {
    if grep -qF -- "$1" "$RUN/SCTweak.log" 2>/dev/null; then ok "$2"; else fail "$2: the log has no \"$1\" ($RUN/SCTweak.log)"; fi
}

# The runs of EditorWalk.dylib, which looks at things from inside the app and reports.
walk() {
    local pattern="$1" libraries="$BUILT/EditorWalk.dylib" began
    began="$(date '+%Y-%m-%d %H:%M:%S')"
    rm -rf "$WALK"
    [ "$pattern" = editor ] || libraries="$libraries:$RUN/SCTweak.dylib"
    if [ "$pattern" = overlay ]; then
        printf '# below what is changed in the menu\nlanguage = %s\nrightPad = floating\nmapY = lb | long(time=500): rb\n' "${SCWALK_LANGUAGE:-zh}" > "$RUN/SCTweak.conf"
        printf 'gcMinPress = 0.06           # by hand\noverlayPosition = left 0.50\n' > "$RUN/SCTweak.$BUNDLE.conf"
    fi
    ( forward_settings
      export SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$libraries"
      setting SOURCE=synthetic
      case "$pattern" in
        overlay)     export SIMCTL_CHILD_SCWALK=overlay SIMCTL_CHILD_SCWALK_LANGUAGE="${SCWALK_LANGUAGE:-zh}"; setting SYNTHPATTERN=tap ;;
        editor)      export SIMCTL_CHILD_SCWALK=editor SIMCTL_CHILD_SCWALK_LANGUAGE="${SCWALK_LANGUAGE:-zh}" \
                            SIMCTL_CHILD_SCWALK_WIDTH="${SCWALK_WIDTH:-400}" ;;
        editor-game) export SIMCTL_CHILD_SCWALK=editor SIMCTL_CHILD_SCWALK_GAME=1 SIMCTL_CHILD_SCWALK_DARK=1 \
                            SIMCTL_CHILD_SCWALK_LANGUAGE="${SCWALK_LANGUAGE:-en}" SIMCTL_CHILD_SCWALK_WIDTH="${SCWALK_WIDTH:-375}"
                     setting SYNTHPATTERN=idle ;;
      esac
      [ -n "${SCWALK_TEXT:-}" ] && export SIMCTL_CHILD_SCWALK_TEXT="$SCWALK_TEXT"
      xcrun simctl launch "$DEVICE" "$BUNDLE" >/dev/null )
    for attempt in $(seq 1 1500); do [ -f "$WALK/report.json" ] && break; still_running || break; sleep 1; done
    python3 scripts/check_status.py "$pattern" "$WALK/report.json" || return 1
    local broken
    broken="$(xcrun simctl spawn "$DEVICE" log show --start "$began" --style compact \
        --predicate 'process == "SCTestApp" AND eventMessage CONTAINS "Unable to simultaneously satisfy constraints"' 2>/dev/null | grep -c "Unable to")"
    if [ "$broken" = 0 ]; then ok "no layout constraints that contradict each other"; else fail "$broken reports of layout constraints that contradict each other"; fi
}

run() {
    local pattern="$1" system=en-US         # and the language of the system
    RUN="$BUILT/runs/$pattern"
    xcrun simctl terminate "$DEVICE" "$BUNDLE" >/dev/null 2>&1
    rm -rf "$RUN" && mkdir -p "$RUN" && cp "$BUILT/SCTweak.dylib" "$RUN/" || return 1
    case "$pattern" in overlay|editor|editor-game) walk "$pattern"; return ;; esac
    if [ "$pattern" = made ]; then make_configured_tweak || return 1; fi
    rm -f "$STATUS"
    if [ "$pattern" = baseline ]; then
        # No tweak at all: what the app sees on its own.
        ( unset SIMCTL_CHILD_DYLD_INSERT_LIBRARIES; xcrun simctl launch "$DEVICE" "$BUNDLE" >/dev/null )
    else
        ( forward_settings
          export SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$RUN/SCTweak.dylib"
          setting SOURCE=synthetic
          case "$pattern" in
            # The opt-in gyro-to-stick mapping, played with the same movement.
            gyrostick-*) setting GYROSTICK=always SYNTHPATTERN="${pattern#gyrostick-}" ;;
            # The floating stick, as version 0.1.0 spelled it.
            pads)        setting RIGHTPAD=rightSwipe SYNTHPATTERN=pads ;;
            # The back buttons pressing other buttons instead.
            backmap)     setting MAPL4=a MAPL5=none MAPR4=rb MAPR5=up SYNTHPATTERN=back ;;
            # The same mapping, built into a copy of the tweak by the test app.
            made)        setting SYNTHPATTERN=back ;;
            # B held down, with something else on a long press.
            hold)        setting MAPB="b | long(time=600): x" SYNTHPATTERN=hold ;;
            # The app rumbles the fake controller like a game does.
            rumble)      export SIMCTL_CHILD_SCTEST_RUMBLE=1; setting SYNTHPATTERN=idle ;;
            battery-low) system=zh-Hans-CN; setting SYNTHBATTERY=12 SYNTHPATTERN=idle ;;
            # The controller says 100 for as long as it is charging, whatever is in it.
            charging)    setting SYNTHBATTERY=100 SYNTHCHARGING=1 SYNTHPATTERN=idle ;;
            *)           setting SYNTHPATTERN="$pattern" ;;
          esac
          xcrun simctl launch "$DEVICE" "$BUNDLE" -AppleLanguages "($system)" >/dev/null )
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
    still_running || { fail "the app is gone"; return 1; }
    case "$pattern" in
        pads)
            log_has "core: haptic pulse: left pad" "the left pad ticks for its d-pad direction" &&
            log_has "core: haptic pulse: right pad" "and the right pad for the slide" ;;
        rumble)
            # Dull (sharpness 0) at 0.8: left 0.80, right 0.40; then sharp (1): left 0.40, right 0.80.
            log_has "haptics: rumble left 0.80 right 0.40" "a dull rumble reached the motors" &&
            log_has "haptics: rumble left 0.40 right 0.80" "then a sharp one" &&
            log_has "haptics: rumble left 0.00 right 0.00" "then none" ;;
        made)
            log_has "built into this dylib" "the settings came from the dylib itself" &&
            log_has "mapL4 = a" "and are the chosen ones" ;;
        menu)
            log_has "overlay: menu opened (1)" "the \"…\" button opened the floating menu" || return 1
            for attempt in $(seq 1 24); do grep -qF "overlay: menu closed" "$RUN/SCTweak.log" && break; sleep 0.5; done
            log_has "overlay: menu closed" "and closed it when it was pressed again" ;;
        battery-low)
            log_has 'overlay: says "手柄已连接  12%"' "the player is told on connecting, in the language of the system" ;;
        charging)
            log_has 'overlay: says "Controller connected  Charging"' "the player is told that it charges, not that it is full" ;;
    esac
}

PATTERNS=("$@")
[ ${#PATTERNS[@]} -eq 0 ] && PATTERNS=(baseline idle buttons yaw pitch tap noimu stall gyrostick-yaw gyrostick-pitch
                                       pads flick back backmap hold made rumble battery-low charging menu overlay)

failed=()
for pattern in "${PATTERNS[@]}"; do
    run "$pattern" || failed+=("$pattern")
done
xcrun simctl terminate "$DEVICE" "$BUNDLE" >/dev/null 2>&1

echo
if [ ${#failed[@]} -eq 0 ]; then echo "ALL PASSED"; exit 0; fi
echo "FAILED: ${failed[*]} (logs: build/sim/runs/<pattern>/SCTweak.log)"
exit 1
