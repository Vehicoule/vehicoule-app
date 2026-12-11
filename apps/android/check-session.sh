#!/usr/bin/env bash
# Run only on a disposable Android debug installation. The probe leaves a paused test queue.
set -euo pipefail

package=org.vehicoule
user=$(adb shell am get-current-user)
activity="$package/.playback.PlaybackProbeActivity"
service="$package/.playback.VehicoulePlaybackService"

wait_for_probe() {
    local event=$1
    timeout 70 adb logcat -T "$2" -s VehicouleProbe -v raw -m 1 -e "$event|PROBE_FAILED" |
        tee /dev/stderr | grep -Fx "$event" >/dev/null
}

run_probe() {
    local mode=$1 start
    start=$(adb shell date +%s.%N)
    adb shell am start -W --user "$user" -n "$activity" --es mode "$mode"
    wait_for_probe LOCAL_PAUSED "$start"
    # Android 14 returns 255 even on "Service stopped". The app acknowledges
    # actual transport release and persistence via the next probe event.
    adb shell am stopservice --user "$user" -n "$service" || [[ $? == 255 ]]
    wait_for_probe "${mode^^}_OK" "$start"
}

run_probe checkpoint
pid=$(adb shell pidof "$package")
run_probe restore
[[ $(adb shell pidof "$package") == "$pid" ]]
adb shell am force-stop --user "$user" "$package"
run_probe restore
[[ $(adb shell pidof "$package") != "$pid" ]]
