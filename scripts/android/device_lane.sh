#!/usr/bin/env bash
set -euo pipefail
mkdir -p device-results
log_pid=''
rec_pid=''
cleanup() {
    local code=$?
    trap - EXIT
    printf 'exit_code=%s\nlane=%s\nstyle=%s\nfont=%s\ndark=%s\nprobe=deterministic\nllm=BLOCKED-region_unavailable\n' "$code" "$QA_LANE" "$QA_STYLE" "$QA_FONT" "$QA_DARK" > device-results/outcome.txt
    [[ -z "$rec_pid" ]] || kill "$rec_pid" 2>/dev/null || true
    timeout 8s adb shell pkill -INT screenrecord >/dev/null 2>&1 || true
    [[ -z "$log_pid" ]] || kill "$log_pid" 2>/dev/null || true
    timeout 10s adb shell dumpsys gfxinfo me.s0nd3r.rustgram framestats > device-results/gfxinfo-after-finish.txt 2>&1 || true
    timeout 10s adb shell dumpsys meminfo me.s0nd3r.rustgram > device-results/meminfo.txt 2>&1 || true
    timeout 10s adb shell dumpsys activity exit-info me.s0nd3r.rustgram > device-results/exit-info.txt 2>&1 || true
    timeout 10s adb shell dumpsys activity lastanr > device-results/last-anr.txt 2>&1 || true
    timeout 10s adb logcat -b crash -d > device-results/crash.txt 2>&1 || true
    timeout 15s adb pull /data/user/0/me.s0nd3r.rustgram/files/style-device/. device-results/ >/dev/null 2>&1 || true
    timeout 15s adb pull /data/local/tmp/qa-lane.mp4 device-results/ >/dev/null 2>&1 || true
    timeout 10s adb exec-out screencap -p > device-results/final.png 2>/dev/null || true
    cp prepared/*txt device-results/ || true
    exit "$code"
}
trap cleanup EXIT
timeout 30s adb wait-for-device
# adbd can close the initial transport while restarting as root on a fresh AVD.
for attempt in 1 2 3; do
    timeout 15s adb root || true
    timeout 30s adb wait-for-device || continue
    if [[ $(timeout 10s adb shell id -u | tr -d '\r') == 0 ]]; then break; fi
done
[[ $(timeout 10s adb shell id -u | tr -d '\r') == 0 ]]
adb shell getprop ro.product.cpu.abilist > device-results/abis.txt
grep -q arm64-v8a device-results/abis.txt
adb shell cmd connectivity airplane-mode enable
adb shell svc wifi disable
adb shell svc data disable
for firewall in iptables ip6tables; do adb shell "$firewall -I OUTPUT 1 ! -o lo -j REJECT"; done
adb shell settings put system font_scale "$QA_FONT"
adb shell settings put secure show_ime_with_hard_keyboard 1
if [[ "$QA_DARK" == true ]]; then adb shell cmd uimode night yes; fi
for setting in window_animation_scale transition_animation_scale animator_duration_scale; do adb shell settings put global "$setting" 1; done
adb shell dumpsys display > device-results/display.txt
adb shell wm size > device-results/viewport.txt
adb shell wm density >> device-results/viewport.txt
adb install --abi arm64-v8a prepared/app.apk > device-results/install-app.txt
adb install prepared/probe.apk > device-results/install-probe.txt
adb shell pm grant me.s0nd3r.rustgram android.permission.READ_CONTACTS
adb shell pm grant me.s0nd3r.rustgram android.permission.POST_NOTIFICATIONS
adb logcat -b all -v threadtime > device-results/logcat.txt 2>&1 &
log_pid=$!
adb shell screenrecord --bit-rate 2000000 --time-limit 180 /data/local/tmp/qa-lane.mp4 > device-results/video-status.txt 2>&1 &
rec_pid=$!
adb shell dumpsys gfxinfo me.s0nd3r.rustgram reset >/dev/null
timeout 8m adb shell am instrument -w -r --abi arm64-v8a -e qaLane "$QA_LANE" -e uiStyle "$QA_STYLE" me.s0nd3r.rustgram.styledevice/.StyleProbe | tee device-results/instrumentation.txt |
    while IFS= read -r line; do
        printf '%s\n' "$line"
        # Instrumentation finish may terminate the app; capture frames while it is alive.
        if [[ "$line" == INSTRUMENTATION_STATUS:\ stage=qa-lane-*-pass-6-passed* ]]; then
            timeout 10s adb shell dumpsys gfxinfo me.s0nd3r.rustgram framestats </dev/null > device-results/gfxinfo-framestats.txt 2>&1 || true
            timeout 10s adb shell dumpsys meminfo me.s0nd3r.rustgram </dev/null > device-results/meminfo-live.txt 2>&1 || true
        fi
    done
grep -qx "INSTRUMENTATION_RESULT: probe=qa-lane-${QA_LANE}-passed" device-results/instrumentation.txt
grep -qx 'INSTRUMENTATION_CODE: -1' device-results/instrumentation.txt
