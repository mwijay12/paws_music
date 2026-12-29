#!/usr/bin/env bash
set -euo pipefail

mkdir -p build/integration-test-results

EMU_SERIAL="$(adb devices | awk '/^emulator-[0-9]+[[:space:]]+device$/{print $1; exit}')"
if [ -z "${EMU_SERIAL:-}" ]; then
  echo "ERROR: No running Android emulator device detected via adb devices."
  adb devices -l || true
  exit 1
fi

echo "Detected emulator serial: ${EMU_SERIAL}"
adb -s "${EMU_SERIAL}" shell getprop ro.build.version.sdk || true
adb -s "${EMU_SERIAL}" shell getprop ro.build.version.release || true
adb -s "${EMU_SERIAL}" shell svc power stayon true || true
adb -s "${EMU_SERIAL}" shell input keyevent KEYCODE_WAKEUP || true
adb -s "${EMU_SERIAL}" shell wm dismiss-keyguard || true

set +e
flutter test integration_test/app_smoke_test.dart -d "${EMU_SERIAL}" --no-pub -r expanded 2>&1 \
  | tee build/integration-test-results/integration_test.log
TEST_EXIT=${PIPESTATUS[0]}
set -e

adb -s "${EMU_SERIAL}" logcat -d -v time > build/integration-test-results/emulator_logcat.txt || true
echo "Integration test exited with code: ${TEST_EXIT}"
exit "${TEST_EXIT}"
