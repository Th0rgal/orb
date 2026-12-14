#!/usr/bin/env bash
# Run only on a fresh x86_64 emulator. A rollback must keep the original app data.
set -euo pipefail
: "${ANDROID_SERIAL:?set ANDROID_SERIAL to a disposable x86_64 emulator}"
: "${1:?pass the debug APK from before answer recovery}"
rollback=$(realpath "$1")
cd "$(dirname "$0")/.."
app=md.thomas.orb.preview
apk=app/build/outputs/apk/debug/app-debug.apk
tests=app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
port=tcp:18766
[[ "$ANDROID_SERIAL" =~ ^emulator-[0-9]+$ ]]
[[ $(adb shell getprop ro.kernel.qemu) == 1 && $(adb shell getprop ro.product.cpu.abi) == x86_64 ]]
packages=$(adb shell pm list packages "$app")
if [[ -n "$packages" ]]; then
  echo "Refusing to overwrite an existing preview install" >&2
  exit 1
fi
sha256sum "$apk" "$tests" "$rollback"
adb install -t -g "$apk"
adb install -t "$tests"
server=
stop_fixture() {
  if [[ -n "$server" ]]; then
    adb reverse --remove "$port" || true
    kill "$server" 2>/dev/null || true
    wait "$server" || true
    server=
  fi
}
trap stop_fixture EXIT
start_fixture() {
  python3 -B TestsSupport/recovery_server.py "$@" &
  server=$!
  curl --retry 5 --retry-connrefused --retry-max-time 25 -fsS http://127.0.0.1:18766/api/health >/dev/null
  kill -0 "$server"
  adb reverse "$port" "$port"
}
run_phase() {
  local output
  echo "Phase $1 at ${SECONDS}s"
  adb shell am force-stop "$app"
  output=$(timeout 120 adb shell am instrument -w -e disposable true -e phase "$1" \
      -e class sh.sandboxed.dashboard.orb.OrbRecoveryDeviceTest#replay \
      "$app.test/androidx.test.runner.AndroidJUnitRunner")
  printf '%s\n' "$output"
  # am instrument may exit zero on a JUnit failure or an empty test filter.
  tr -d '\r' <<<"$output" | grep -Fx 'OK (1 test)'
}
start_fixture
run_phase online
curl -fsS http://127.0.0.1:18766/__counts | jq -e '.shadow_open >= 2' >/dev/null
stop_fixture
run_phase offline
start_fixture --legacy
run_phase legacy
stop_fixture

echo "Rolling back to the pre-recovery client against the new fixture at ${SECONDS}s"
start_fixture
adb shell am force-stop "$app"
adb install -r -t -d "$rollback"
adb shell dumpsys package "$app" | grep -F 'versionName=1.103.4-dev'
adb shell am start -W -n "$app/sh.sandboxed.dashboard.MainActivity" \
  --es orb_base_url http://127.0.0.1:18766 --es orb_open_mission replay-emulator
for _ in {1..15}; do
  if curl -fsS http://127.0.0.1:18766/__counts | jq -e '.legacy_open > 0' >/dev/null &&
      timeout 8 adb shell uiautomator dump /sdcard/replay.xml >/dev/null &&
      adb exec-out cat /sdcard/replay.xml | grep -F 'ORBREPLAYANSWER' >/dev/null; then
    # The old APK kept the account-scoped draft and read the compatible response.
    adb shell "run-as $app sh -c 'grep -l unsent files/Orb/*_draft_recovery_probe.json'"
    echo "Rollback rendered the saved answer and retained the draft at ${SECONDS}s"
    exit 0
  fi
  sleep 1
done
echo "Old APK did not render the saved answer" >&2
exit 1
