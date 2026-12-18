#!/usr/bin/env bash
set -euo pipefail
mkdir -p device-results
log_pid=''
rec_pid=''
phase=setup
cleanup() {
    local code=$?
    trap - EXIT
    printf 'exit_code=%s\nphase=%s\nlane=%s\nstyle=%s\nfont=%s\ndark=%s\nprobe=deterministic\nllm=BLOCKED-region_unavailable\n' "$code" "$phase" "$QA_LANE" "$QA_STYLE" "$QA_FONT" "$QA_DARK" > device-results/outcome.txt
    # Capture host state before emulator-runner tears the emulator down.
    adb devices -l > device-results/adb-devices.txt 2>&1 || true
    ps -eo pid,ppid,stat,comm,rss,vsz > device-results/host-processes.txt 2>&1 || true
    free -m > device-results/host-memory.txt 2>&1 || true
    ss -ltnp > device-results/host-listeners.txt 2>&1 || true
    [[ -z "$rec_pid" ]] || kill "$rec_pid" 2>/dev/null || true
    timeout 8s adb shell pkill -INT screenrecord >/dev/null 2>&1 || true
    [[ -z "$log_pid" ]] || kill "$log_pid" 2>/dev/null || true
    timeout 10s adb shell dumpsys gfxinfo me.s0nd3r.rustgram framestats > device-results/gfxinfo-after-finish.txt 2>&1 || true
    timeout 10s adb shell dumpsys meminfo me.s0nd3r.rustgram > device-results/meminfo.txt 2>&1 || true
    timeout 10s adb shell dumpsys activity exit-info me.s0nd3r.rustgram > device-results/exit-info.txt 2>&1 || true
    timeout 10s adb shell dumpsys activity lastanr > device-results/last-anr.txt 2>&1 || true
    timeout 10s adb shell dumpsys window > device-results/windows-final.txt 2>&1 || true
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
    printf 'adbd root setup attempt %s/3\n' "$attempt"
    timeout 15s adb root || true
    timeout 30s adb wait-for-device || continue
    if [[ $(timeout 10s adb shell id -u | tr -d '\r') == 0 ]]; then break; fi
done
[[ $(timeout 10s adb shell id -u | tr -d '\r') == 0 ]]
adb shell ps -A -o USER,NAME > device-results/adbd-identity.txt
grep -Eq '^root[[:space:]]+adbd[[:space:]]*$' device-results/adbd-identity.txt
adb shell getprop ro.product.cpu.abilist > device-results/abis.txt
grep -q arm64-v8a device-results/abis.txt
adb logcat -b all -v threadtime > device-results/logcat.txt 2>&1 &
log_pid=$!
adb shell cmd connectivity airplane-mode enable
adb shell svc wifi disable
adb shell svc data disable
# Install fail-closed rules BEFORE either APK, without guessing its future UID.
# Root adbd must still reply over eth0 to the host; a blanket non-lo REJECT
# also kills that transport. Exempt only root-owned adbd TCP replies, rejecting
# all other traffic (even root DNS proxies, loopback and isolated app UIDs).
# Build each chain before hooking OUTPUT; any unsupported command aborts setup.
for firewall in iptables ip6tables; do
    timeout 10s adb shell "$firewall -w 5 -N QA_OFFLINE"
    timeout 10s adb shell "$firewall -w 5 -A QA_OFFLINE -p tcp -m owner --uid-owner 0 --sport 5555 -j ACCEPT"
    timeout 10s adb shell "$firewall -w 5 -A QA_OFFLINE -j REJECT"
    timeout 10s adb shell "$firewall -w 5 -I OUTPUT 1 -j QA_OFFLINE"
    timeout 10s adb shell "$firewall -w 5 -C OUTPUT -j QA_OFFLINE"
    timeout 10s adb shell "$firewall -w 5 -C QA_OFFLINE -p tcp -m owner --uid-owner 0 --sport 5555 -j ACCEPT"
    timeout 10s adb shell "$firewall -w 5 -C QA_OFFLINE -j REJECT"
    timeout 10s adb shell "$firewall -w 5 -S" > "device-results/${firewall}-before-install.txt"
done
[[ $(timeout 10s adb shell id -u | tr -d '\r') == 0 ]]
adb shell settings put system font_scale "$QA_FONT"
adb shell settings put secure show_ime_with_hard_keyboard 1
if [[ "$QA_DARK" == true ]]; then adb shell cmd uimode night yes; fi
for setting in window_animation_scale transition_animation_scale animator_duration_scale; do adb shell settings put global "$setting" 1; done
adb shell dumpsys display > device-results/display.txt
adb shell wm size > device-results/viewport.txt
adb shell wm density >> device-results/viewport.txt
adb install --abi arm64-v8a prepared/app.apk > device-results/install-app.txt
adb install prepared/probe.apk > device-results/install-probe.txt
# Installation leaves fresh packages stopped. Validate exact package matches
# and ordinary app UIDs before any grant, activity start or instrumentation.
for package in me.s0nd3r.rustgram me.s0nd3r.rustgram.styledevice; do
    adb shell cmd package list packages -U --user 0 "$package" > "device-results/${package}-uid.txt"
    package_uid=$(tr -d '\r' < "device-results/${package}-uid.txt" | awk -v name="package:$package" '$1 == name && $2 ~ /^uid:[0-9]+$/ {sub(/^uid:/, "", $2); print $2}')
    [[ "$package_uid" =~ ^1[0-9]{4}$ ]]
done
adb shell pm grant me.s0nd3r.rustgram android.permission.READ_CONTACTS
adb shell pm grant me.s0nd3r.rustgram android.permission.POST_NOTIFICATIONS
# Preserve boot/launcher failures before doing the single setup recovery.
adb shell dumpsys activity lastanr > device-results/last-anr-before-setup.txt
# API 34 prints mCurrentFocus in the display section of the full window dump.
adb shell dumpsys window > device-results/windows-before-setup.txt
adb shell dumpsys input > device-results/input-before-setup.txt
adb shell input keyevent KEYCODE_WAKEUP
adb shell wm dismiss-keyguard
# A NexusLauncher boot ANR can leave a system-owned dialog above the app.
# Restart only that launcher during setup, never retry the UI probe.
if grep -Eq 'Application Not Responding: com\.google\.android\.apps\.nexuslauncher' device-results/windows-before-setup.txt; then
    printf 'Recovering NexusLauncher boot ANR during setup\n'
    timeout 15s adb shell am force-stop com.google.android.apps.nexuslauncher
fi
timeout 30s adb shell am start -W -a android.intent.action.MAIN -c android.intent.category.HOME > device-results/home-start.txt
grep -qx 'Status: ok' <(tr -d '\r' < device-results/home-start.txt)
for attempt in {1..15}; do
    printf 'Launcher focus setup check %s/15\n' "$attempt"
    timeout 10s adb shell dumpsys window > device-results/windows-before-instrumentation.txt
    if grep -Eq 'mCurrentFocus=Window\{[^}]* com\.google\.android\.apps\.nexuslauncher/' device-results/windows-before-instrumentation.txt &&
        ! grep -Eq 'Application Not Responding:' device-results/windows-before-instrumentation.txt; then
        break
    fi
    sleep 2
done
grep -Eq 'mCurrentFocus=Window\{[^}]* com\.google\.android\.apps\.nexuslauncher/' device-results/windows-before-instrumentation.txt
if grep -Eq 'Application Not Responding:' device-results/windows-before-instrumentation.txt; then
    printf 'Setup failed: ANR window remains before instrumentation\n' >&2
    exit 1
fi
adb shell dumpsys activity lastanr > device-results/last-anr-before-instrumentation.txt
adb shell dumpsys input > device-results/input-before-instrumentation.txt
adb shell screenrecord --bit-rate 2000000 --time-limit 180 /data/local/tmp/qa-lane.mp4 > device-results/video-status.txt 2>&1 &
rec_pid=$!
adb shell dumpsys gfxinfo me.s0nd3r.rustgram reset >/dev/null
phase=instrumentation
timeout 8m adb shell am instrument -w -r --abi arm64-v8a -e qaLane "$QA_LANE" -e uiStyle "$QA_STYLE" me.s0nd3r.rustgram.styledevice/.StyleProbe | tee device-results/instrumentation.txt |
    while IFS= read -r line; do
        printf '%s\n' "$line"
        # Instrumentation finish may terminate the app; capture frames while it is alive.
        if [[ "$line" == INSTRUMENTATION_STATUS:\ stage=qa-lane-*-pass-6-passed* ]]; then
            timeout 10s adb shell dumpsys gfxinfo me.s0nd3r.rustgram framestats </dev/null > device-results/gfxinfo-framestats.txt 2>&1 || true
            timeout 10s adb shell dumpsys meminfo me.s0nd3r.rustgram </dev/null > device-results/meminfo-live.txt 2>&1 || true
        fi
    done
phase=verification
grep -qx "INSTRUMENTATION_RESULT: probe=qa-lane-${QA_LANE}-passed" device-results/instrumentation.txt
grep -qx 'INSTRUMENTATION_CODE: -1' device-results/instrumentation.txt
phase=complete
