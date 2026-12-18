#!/usr/bin/env bash
# Runs inside android-emulator-runner once the emulator is up: checks that
# blocked hosts are unreachable, applies the persona's phone settings,
# installs the app and hands the emulator to Claude Code. The agent's output
# goes to results/ (encrypted later), never to the public log.
set -uo pipefail
# All runtime evidence is private until the parent's artifact encryption step.
umask 077
[[ "${PERSONA:-}" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$ ]] || { echo 'status=BLOCKED setup=invalid_persona'; exit 1; }
OUT="results/$PERSONA"
[ ! -L results ] && [ ! -L "$OUT" ] || { echo 'status=BLOCKED setup=unsafe_output'; exit 1; }
mkdir -p "$OUT" || exit 1
for artifact in logcat-before.txt logcat-continuous.txt logcat-errors.txt logcat-after.txt install.txt launch.txt runner-final.png runner-final.xml exit-info.txt runner-output.txt runner-errors.txt video; do
  [ ! -L "$OUT/$artifact" ] || { echo 'status=BLOCKED setup=unsafe_output'; exit 1; }
done
CODE=0
REC=""
LOGCAT_PID=""
RUNNER_FAILURE=runner_setup_failure
STOP_REC="$PWD/$OUT/recording-stop-$$"
REC_PREFIX="rec_${PERSONA}_$$"
stop_recording() {
  if [ -n "$REC" ]; then
    touch "$STOP_REC"
    adb shell pkill -INT screenrecord >/dev/null 2>&1 || true
    sleep 4
    kill "$REC" 2>/dev/null || true
    wait "$REC" 2>/dev/null || true
    REC=""
    mkdir -p "$OUT/video"
    while IFS= read -r f; do
      case "$f" in "$REC_PREFIX"_[0-9][0-9].mp4) adb pull "/data/local/tmp/$f" "$OUT/video/" >/dev/null 2>&1 || true ;; esac
    done < <(adb shell ls /data/local/tmp/ 2>/dev/null | tr -d '\r')
  fi
}
cleanup() {
  local status=$?
  trap - EXIT INT TERM
  stop_recording
  if [ -n "$LOGCAT_PID" ]; then
    if ! kill -0 "$LOGCAT_PID" 2>/dev/null; then
      if [ "$status" -eq 0 ]; then status=1; RUNNER_FAILURE=logcat_failure; fi
    fi
    adb logcat -b all -d -v threadtime > "$OUT/logcat-after.txt" 2>> "$OUT/logcat-errors.txt" || true
    adb shell dumpsys activity exit-info "$APP_ID" > "$OUT/exit-info.txt" 2>/dev/null || true
    # Capture terminal evidence without screen.py clearing the buffers again.
    adb exec-out screencap -p > "$OUT/runner-final.png" 2>/dev/null || true
    adb shell uiautomator dump /data/local/tmp/runner-final.xml >/dev/null 2>&1 || true
    adb exec-out cat /data/local/tmp/runner-final.xml > "$OUT/runner-final.xml" 2>/dev/null || true
    kill "$LOGCAT_PID" 2>/dev/null || true
    wait "$LOGCAT_PID" 2>/dev/null || true
  fi
  if [ "$status" -ne 0 ] && [ "${AGENT_BACKEND:-claude}" = openai ] && { [ ! -s "$OUT/findings.json" ] || [ "$RUNNER_FAILURE" = logcat_failure ]; }; then
    python3 scripts/android/openai_agent.py --persona "$PERSONA" --record-failure "$RUNNER_FAILURE" \
      >> "$OUT/runner-output.txt" 2>> "$OUT/runner-errors.txt" || true
  fi
  echo "status=finished exit=$status"
  exit "$status"
}
trap cleanup EXIT
trap 'RUNNER_FAILURE=runner_interrupted; exit 130' INT
trap 'RUNNER_FAILURE=runner_interrupted; exit 143' TERM
adb wait-for-device || exit 1
# 1. Blocked hosts must not resolve to a real IP from inside the emulator
for h in $BLOCK_HOSTS; do
  ip=$(adb shell ping -c 1 -W 2 "$h" 2>&1 | head -1 | grep -oE '\(([0-9]{1,3}\.){3}[0-9]{1,3}\)' | tr -d '()')
  case "$ip" in ""|0.0.0.0|127.*) ;; *) echo "$h reachable from the emulator ($ip): aborting"; exit 1 ;; esac
done
# 2. Phone language (the emulator boots in en-US; google_apis images allow adb root)
if [ "$(adb shell getprop persist.sys.locale | tr -d '\r')" != "$LOCALE" ]; then
  adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
  adb shell "setprop persist.sys.locale $LOCALE; setprop ctl.restart zygote"; sleep 10; adb wait-for-device
  for i in $(seq 1 60); do [ "$(adb shell getprop sys.boot_completed | tr -d '\r')" = 1 ] && break; sleep 3; done
fi
# 3. App + persona settings. The package inside the APK wins over app_id
# (which may be the iOS bundle id)
AAPT2=$(ls "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/aapt2 2>/dev/null | sort -V | tail -1)
PKG=$([ -n "$AAPT2" ] && "$AAPT2" dump packagename app.apk 2>/dev/null | tr -d '\r')
if [ -n "$PKG" ] && [ "$PKG" != "$APP_ID" ]; then echo "Package read from the APK (differs from app_id)"; APP_ID=$PKG; fi
export APP_ID
# The package string comes from the APK (an attacker-controlled artifact) and is passed to
# `adb shell`, which joins its arguments into one command the device shell parses: a package
# named `x; id` would run `id` on the emulator, as root when `adb root` ran above.
# scripts/device_state.py already refuses such a value; the same rule applies here.
case "$APP_ID" in ""|*[!A-Za-z0-9._-]*) echo "::error::invalid app id from the APK or app_id: refusing to pass it to adb"; exit 1 ;; esac
if [ "${AGENT_BACKEND:-claude}" = openai ] && [ "$APP_ID" != me.s0nd3r.rustgram ]; then
  echo 'status=BLOCKED setup=wrong_app'; exit 1
fi
# Start the continuous reader before installation/first launch; screen.py's -c
# cannot erase bytes already written to this file by the independent reader.
adb logcat -b all -d -v threadtime > "$OUT/logcat-before.txt" 2> "$OUT/logcat-errors.txt" || { RUNNER_FAILURE=logcat_failure; exit 1; }
adb logcat -b all -v threadtime > "$OUT/logcat-continuous.txt" 2>> "$OUT/logcat-errors.txt" &
LOGCAT_PID=$!
sleep 1
kill -0 "$LOGCAT_PID" 2>/dev/null || { RUNNER_FAILURE=logcat_failure; exit 1; }
if ! { adb install -r -g app.apk || adb install -r app.apk; } > "$OUT/install.txt" 2>&1; then
  RUNNER_FAILURE=install_failure; exit 1
fi
adb shell settings put system font_scale "${FONT_SCALE:-1.0}"
[ "${THEME:-light}" = dark ] && adb shell cmd uimode night yes
# High contrast text and color blindness filter. Animations are already off on every emulator (disable-animations in the workflow).
# Color blindness simulation is applied directly to screenshots in scripts/android/screen.py, since SurfaceFlinger's
# display daltonizer does not affect `adb exec-out screencap`.
A11Y=""
if [ "${INCREASE_CONTRAST:-false}" = true ]; then
  adb shell settings put secure high_text_contrast_enabled 1 && A11Y="$A11Y, high contrast text on"
fi
if [ -n "${COLOR_FILTER:-}" ]; then
  export COLOR_FILTER
  A11Y="$A11Y, color filter $COLOR_FILTER (your screenshots show the colors as a person with $COLOR_FILTER sees them: report what can only be told apart by color, not the changed colors themselves)"
fi
if [ -n "${NETWORK:-}" ]; then
  case "$NETWORK" in
    slow)  NET_SPEED="edge"; NET_DELAY="edge" ;;
    flaky) NET_SPEED="edge"; NET_DELAY="500:3000" ;;   # same speed as slow, replies come 0.5 to 3 s late: gsm speed (14.4 kbit/s) left the app as good as offline
    *)     NET_SPEED="";     NET_DELAY="" ;;
  esac
  if [ -n "$NET_SPEED" ]; then
    if adb emu network speed "$NET_SPEED" >/dev/null 2>&1 && adb emu network delay "$NET_DELAY" >/dev/null 2>&1; then
      A11Y="$A11Y, $NETWORK network (the phone is on a $NETWORK connection: report spinners that never stop, double submits or errors with no message, not normal loading time)"
      echo "Network $NETWORK, as the emulator reports it:"
      adb emu network status 2>/dev/null | grep -E 'speed|latency' || true
    else
      adb emu network speed full >/dev/null 2>&1 || true
      adb emu network delay none >/dev/null 2>&1 || true
      echo "Could not set $NETWORK network: persona runs without it"
    fi
  fi
fi
adb emu geo fix "${GEO#*,}" "${GEO%,*}" >/dev/null 2>&1   # longitude first
if ! { adb shell am force-stop "$APP_ID" && adb shell monkey -p "$APP_ID" -c android.intent.category.LAUNCHER 1; } > "$OUT/launch.txt" 2>&1; then
  RUNNER_FAILURE=cold_launch_failure; exit 1
fi
sleep 5
if ! adb shell pidof "$APP_ID" >> "$OUT/launch.txt" 2>&1; then
  RUNNER_FAILURE=cold_launch_failure; exit 1
fi
# map=changes: what changed since the kept map of this app, with no model. The robot maps the app
# (scripts/android/crawl.py), scripts/map_diff.py compares it with traces/<app>/map.json, then the
# kept traces of replay_traces, if any, replay once each below: a trace that still passes went
# through screens that did not change. No agent is called (docs/dashboard.md, "Only what changed")
if [ "${MAP:-none}" = changes ]; then
  CHANGES_DIR="results/$PERSONA/changes-map"
  ECR_REAL_ADB="$(command -v adb)"; export ECR_REAL_ADB   # the shim's real adb: without it the robot sees nothing
  PATH="$PWD/scripts/android/shim:$PATH" python3 scripts/android/crawl.py "$CHANGES_DIR" --app-id "$APP_ID" --persona "$PERSONA" || true
  KEPT=$(python3 scripts/map_diff.py find --app-id "$APP_ID" --traces "${REPLAY_TRACES:-traces}" 2>/dev/null)
  if [ -n "$KEPT" ]; then
    python3 scripts/map_diff.py compare "$KEPT" "$CHANGES_DIR" || true
  else
    python3 scripts/map_diff.py save "$CHANGES_DIR" --app-id "$APP_ID" --out "results/$PERSONA/map.json" || true
    echo "changes: no kept map for this app yet. This run's map is results/$PERSONA/map.json in the encrypted results: commit it as traces/<app>/map.json"
  fi
  REPLAY_TIMES=1   # a check of what changed, not a measure of flakiness
  [ -n "${REPLAY_TRACES:-}" ] || { echo "Changes checked, $(find "results/$PERSONA" -type f | wc -l) files"; exit 0; }
fi
# Replays only (replay_traces): the traces kept in that folder for this persona are replayed on this
# phone, several times, with no agent and no model key (scripts/replay_set.py, docs/replay.md)
if [ -n "${REPLAY_TRACES:-}" ]; then
  # repair: "3" or "3, public" (scripts/repair.py): proposals of the agent, checked by ecr repair
  REPAIR_N=$(printf '%s' "${REPAIR:-}" | tr -cd '0-9' | cut -c1); case "${REPAIR:-}" in *public*) export PUBLIC_PROPOSALS=true ;; esac
  [ -n "$REPAIR_N" ] && [ "$REPAIR_N" != 0 ] && { source scripts/llm_env.sh || exit 1; }
  python3 scripts/replay_set.py "$REPLAY_TRACES" --persona "$PERSONA" --ecr .ecr --out "results/$PERSONA" \
    --times "${REPLAY_TIMES:-20}" --closed-group "${REPLAY_CLOSED_GROUP:-}" --apk app.apk --repair "${REPAIR_N:-0}" || true   # never fails the run
  echo "Replays finished, $(find "results/$PERSONA" -type f | wc -l) files"
  exit 0
fi
# 4. Optional screen recording, kept in results/ (encrypted like the rest)
if [ "${RECORD_VIDEO:-false}" = true ]; then
  adb shell settings put system show_touches 1
  SZ=$(adb shell wm size | grep -oE '[0-9]+x[0-9]+' | tail -1); W=${SZ%x*}; H=${SZ#*x}
  RW=$((W * 2 / 3 / 16 * 16)); RH=$((H * RW / W / 16 * 16))   # 2/3 size, multiples of 16 for the encoder
  # screenrecord stops at 180 s: chain files until the agent is done
  ( i=0; opt="--size ${RW}x${RH}"
    while [ ! -f "$STOP_REC" ] && [ $i -lt 40 ]; do
      i=$((i + 1)); t0=$(date +%s)
      adb shell screenrecord $opt --bit-rate 4000000 --time-limit 180 "/data/local/tmp/${REC_PREFIX}_$(printf %02d $i).mp4" >/dev/null 2>&1   # out of the shared storage: the app's gallery would show it
      [ $(($(date +%s) - t0)) -lt 3 ] && opt=""   # size refused: native size
    done ) &
  REC=$!
fi
# 5. The agent: only the listed tools, nothing else (another model API if llm_base_url is set).
# Its adb goes through scripts/android/shim/adb, which notes each tap and runs the real adb:
# scripts/ecr_trace.py turns these notes into a path that replays with no model.
# With map=robot or robot+agent, a robot with no model maps the screens first (scripts/android/crawl.py);
# with robot+agent, an agent is called only when the robot met a form it could not pass.
ECR_REAL_ADB="$(command -v adb)"
export ECR_REAL_ADB
# The app under test writes the text this agent reads, so a tool grant is a trust boundary.
# Read is the files the briefs name (not the workspace: .git/config holds a token), writes stay
# in results/. No `cat`: Read covers the same files.
ALLOWED="Bash(adb:*),Bash(python3 scripts/android/screen.py:*),Bash(python3 scripts/android/type.py:*),Bash(sleep:*),Bash(ls:*),Bash(mkdir:*),Read(AGENT_BRIEF.md),Read(briefs/**),Read(personas.json),Read(bug_report.md),Read(results/**),Write(./results/**),Edit(./results/**)"
SETTINGS="Device: ${DEVICE}, font scale x${FONT_SCALE:-1.0}, theme ${THEME:-light}${A11Y}, language $LOCALE."
CODE=0
# The map maker's agent, for the forms the robot could not pass: map_agent <model> <folder>
map_agent() {
  local model=$1 dir=$2
  mkdir -p "$dir"
  ECR_ACTION_LOG="$PWD/$dir/actions.tsv"; export ECR_ACTION_LOG; : > "$ECR_ACTION_LOG"
  adb shell am force-stop "$APP_ID"; adb shell pm clear "$APP_ID" >/dev/null   # a clean start, as the trace's launchApp
  adb shell monkey -p "$APP_ID" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; sleep 6
  PATH="$PWD/scripts/android/shim:$PATH" claude -p "Read briefs/map.md and personas.json. A robot with no model already mapped this app: results/$PERSONA/report.md lists the screens it found and, under 'Forms the robot could not pass', the forms where it stopped. Do not map again what it found: go to each of those forms, find what they need to go further (test data only) and map the screens behind them. Your folder is $dir: take screenshots with python3 scripts/android/screen.py $dir NN, and write report.md and findings.json there. PERSONA=$PERSONA PLATFORM=android APP_ID=$APP_ID. $SETTINGS" \
    --model "$model" --max-turns 200 --output-format json --tools "$AGENT_TOOLS" --allowedTools "$ALLOWED" --system-prompt "$AGENT_SYSTEM_PROMPT" \
    > results/agent-output.json 2> results/agent-errors.txt
  CODE=$?
  python3 scripts/agent_status.py results/agent-output.json results/agent-errors.txt "$PERSONA" || true
  python3 scripts/ecr_trace.py "$dir" --persona "$PERSONA" --app-id "$APP_ID" --agent-output results/agent-output.json || true
}
case "${MAP:-none}" in
  robot|robot+agent|robot+haiku)
    PATH="$PWD/scripts/android/shim:$PATH" python3 scripts/android/crawl.py "results/$PERSONA" --app-id "$APP_ID" --persona "$PERSONA" || true
    BLOCKED=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1])).get("blocked", [])))' "results/$PERSONA/findings.json" 2>/dev/null || echo 0)
    if [ "$MAP" != robot ] && [ "$BLOCKED" -gt 0 ]; then
      source scripts/llm_env.sh || exit 1
      AGENT_DIR="results/$PERSONA/agent"
      # robot+haiku: Haiku tries the forms first; the model input (Sonnet by default) is
      # called only when Haiku opened no screen the robot had not found
      if [ "$MAP" = robot+haiku ] && [ -z "${LLM_BASE_URL:-}" ] && [ "${MODEL:-sonnet}" != haiku ]; then
        map_agent haiku "$AGENT_DIR"
        NEW=$(python3 scripts/map_stats.py "results/$PERSONA" --agent-output results/agent-output.json --new-by-agent 2>/dev/null || echo 0)
        if [ "${NEW:-0}" -gt 0 ]; then
          echo "map: Haiku opened $NEW more screens, no larger model called"
        else
          echo "map: Haiku opened no new screen, the forms go to ${MODEL:-sonnet}"
          mv "$AGENT_DIR" "results/$PERSONA/agent-haiku"; mv results/agent-output.json results/agent-output-haiku.json
          map_agent "${MODEL:-sonnet}" "$AGENT_DIR"
        fi
      else
        map_agent "${MODEL:-sonnet}" "$AGENT_DIR"
      fi
    elif [ "$MAP" != robot ]; then
      echo "map: the robot passed every form, no agent called"
    fi
    python3 scripts/map_stats.py "results/$PERSONA" --agent-output results/agent-output.json --haiku-output results/agent-output-haiku.json || true ;;
  *)
    if [ "${AGENT_BACKEND:-claude}" = openai ]; then
      # The OpenAI runner owns its action log and does not load Anthropic config.
      python3 scripts/android/openai_agent.py --persona "$PERSONA" \
        > "$OUT/runner-output.txt" 2> "$OUT/runner-errors.txt"
      CODE=$?
      RUNNER_FAILURE=runner_failure
      python3 scripts/ecr_trace.py "$OUT" --persona "$PERSONA" --app-id "$APP_ID" \
        >> "$OUT/runner-output.txt" 2>> "$OUT/runner-errors.txt" || true
    else
    source scripts/llm_env.sh || exit 1
    ECR_ACTION_LOG="$PWD/results/$PERSONA/actions.tsv"
    export ECR_ACTION_LOG
    : > "$ECR_ACTION_LOG"
    PATH="$PWD/scripts/android/shim:$PATH" claude -p "Read $BRIEF and personas.json, then do the mission until the final report. PERSONA=$PERSONA PLATFORM=android APP_ID=$APP_ID. $SETTINGS Report anything that does not fit this screen (cut text, off-screen buttons, broken layout)." \
      --model "${MODEL:-sonnet}" --max-turns 400 --output-format json --tools "$AGENT_TOOLS" --allowedTools "$ALLOWED" --system-prompt "$AGENT_SYSTEM_PROMPT" \
      > results/agent-output.json 2> results/agent-errors.txt
    CODE=$?
    python3 scripts/agent_status.py results/agent-output.json results/agent-errors.txt "$PERSONA" || true
    python3 scripts/ecr_trace.py "results/$PERSONA" --persona "$PERSONA" --app-id "$APP_ID" --agent-output results/agent-output.json || true   # never fails the run
    # When traces are kept for this persona and app (traces/<app>/<persona>/): did the agent reach their last screen?
    python3 scripts/goal_check.py "results/$PERSONA" --persona "$PERSONA" --app-id "$APP_ID" || true
    fi
    ;;
esac
stop_recording
# 6. Optional: the path just written is replayed on the same phone, with no model (docs/replay.md)
if [ "${REPLAY_PATH:-false}" = true ]; then
  for d in "results/$PERSONA" "results/$PERSONA"/map-* "results/$PERSONA/agent"; do
    [ -f "$d/trace.json" ] && { python3 scripts/ecr_replay.py "$d" --ecr .ecr --persona "$PERSONA" || true; }   # never fails the run
  done
fi
echo "Agent finished (exit $CODE), $(find "results/$PERSONA" -type f | wc -l) files"
exit "$CODE"
