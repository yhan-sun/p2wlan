#!/usr/bin/env bash
set -euo pipefail

# Isolated macOS native tests for the Lite Tray helper and handoff contract.
# Tests never touch the user's real daemon, accounts, clipboard, settings or
# installed app. Process tests compile a test-hook helper with a temporary
# state directory and a throwaway main-app fixture.

FLUTTER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT_DIR="$(cd "$FLUTTER_DIR/../.." && pwd)"
HOST_ARCH="$(uname -m)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/p2wlan-lite-tray-tests.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
PIDS=()
cleanup() {
  set +e
  set +u
  for pid in "${PIDS[@]}"; do
    kill -9 "$pid" 2>/dev/null || true
  done
  # Only kill fixture main/helper processes whose command line is inside WORK.
  while IFS= read -r pid; do
    if [[ -n "$pid" ]]; then kill -9 "$pid" 2>/dev/null || true; fi
  done < <(pgrep -f "$WORK/.*P2WLAN.app/Contents/MacOS/P2WLAN" 2>/dev/null || true)
  while IFS= read -r pid; do
    if [[ -n "$pid" ]]; then kill -9 "$pid" 2>/dev/null || true; fi
  done < <(pgrep -f "$WORK/.*/p2wlan-lite-tray --parent-pid" 2>/dev/null || true)
  rm -rf "$WORK"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

pass_count=0
pass() {
  pass_count=$((pass_count + 1))
  echo "PASS $*"
}

wait_for_line() {
  local file="$1" expected="$2" timeout_tenths="${3:-30}"
  local i
  for ((i = 0; i < timeout_tenths; i++)); do
    if grep -qx "$expected" "$file" 2>/dev/null; then
      return 0
    fi
    sleep 0.1
  done
  return 1
}

wait_for_exit() {
  local pid="$1" timeout_tenths="${2:-50}"
  local i
  for ((i = 0; i < timeout_tenths; i++)); do
    if ! kill -0 "$pid" 2>/dev/null; then
      return 0
    fi
    sleep 0.1
  done
  return 1
}

kill_app_processes() {
  local executable="$1"
  while IFS= read -r pid; do
    if [[ -n "$pid" ]]; then kill -9 "$pid" 2>/dev/null || true; fi
  done < <(pgrep -f "$executable" 2>/dev/null || true)
}

echo "== 1. Build and verify production helper packaging =="
PROD_HELPER="$WORK/P2WLANLiteTray.app"
bash "$FLUTTER_DIR/scripts/build_lite_tray_macos.sh" --output "$PROD_HELPER" >/dev/null
HELPER_BIN="$PROD_HELPER/Contents/MacOS/p2wlan-lite-tray"
HELPER_INFO="$PROD_HELPER/Contents/Info.plist"
[[ -x "$HELPER_BIN" ]] || fail "helper executable missing"
[[ -f "$HELPER_INFO" ]] || fail "helper Info.plist missing"
[[ -f "$PROD_HELPER/Contents/Resources/tray_icon.png" ]] || fail "helper tray icon missing"
[[ "$(plutil -extract CFBundleIdentifier raw "$HELPER_INFO")" == "com.p2wlan.client.lite-tray" ]] || fail "helper bundle id mismatch"
[[ "$(plutil -extract CFBundleExecutable raw "$HELPER_INFO")" == "p2wlan-lite-tray" ]] || fail "helper executable name mismatch"
[[ "$(plutil -extract LSUIElement raw "$HELPER_INFO")" == "true" ]] || fail "helper is not LSUIElement"
EXPECTED_VERSION="$(awk '/^version:[[:space:]]*/ { sub(/^version:[[:space:]]*/, ""); sub(/\+.*/, ""); print; exit }' "$FLUTTER_DIR/pubspec.yaml")"
[[ "$(plutil -extract CFBundleShortVersionString raw "$HELPER_INFO")" == "$EXPECTED_VERSION" ]] || fail "helper version mismatch"
ARCHS="$(lipo -archs "$HELPER_BIN")"
[[ "$ARCHS" == *arm64* && "$ARCHS" == *x86_64* ]] || fail "helper is not universal: $ARCHS"
codesign --verify --strict --verbose=2 "$PROD_HELPER" >/dev/null 2>&1 || fail "helper signature invalid"
[[ "$(codesign -dv --verbose=4 "$PROD_HELPER" 2>&1 | awk -F= '/^Identifier=/{print $2}')" == "com.p2wlan.client.lite-tray" ]] || fail "helper signing identifier mismatch"
if strings "$HELPER_BIN" | grep -qE '/Users/|p2wlan-native|/private/tmp/'; then
  fail "helper embeds a development path"
fi
pass "production helper built universal, signed, versioned and free of dev paths"

echo "== 2. Swift core/lifecycle/validation tests =="
xcrun swiftc \
  -O -parse-as-library -swift-version 5 \
  -target "${HOST_ARCH}-apple-macos12.0" \
  -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
  -framework Cocoa -framework Security \
  "$FLUTTER_DIR/macos/Runner/LiteTrayShared.swift" \
  "$FLUTTER_DIR/macos/Runner/LiteTrayValidation.swift" \
  "$FLUTTER_DIR/macos/Runner/LiteTrayBridgeCore.swift" \
  "$FLUTTER_DIR/macos/LiteTray/Tests/LiteTrayCoreTests.swift" \
  -o "$WORK/core-tests"
"$WORK/core-tests" "$PROD_HELPER" > "$WORK/core-tests.log"
grep -q 'ALL NATIVE CORE TESTS PASSED' "$WORK/core-tests.log" || fail "core tests incomplete"
pass "Swift core, lock, lifecycle, localization, layout and signature validation tests"

echo "== 3. Isolated process/handoff fixture =="
TEST_HELPER_APP="$WORK/testhelper/P2WLANLiteTray.app"
mkdir -p "$TEST_HELPER_APP/Contents/MacOS" "$WORK/fixture/P2WLAN.app/Contents/MacOS"
mkdir -p "$WORK/fixture/P2WLAN.app/Contents/Library/LoginItems" "$WORK/state"
xcrun swiftc \
  -O -gnone -parse-as-library -swift-version 5 \
  -DLITE_TRAY_TESTING \
  -target "${HOST_ARCH}-apple-macos12.0" \
  -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
  -module-name P2WLANLiteTray -framework Cocoa -framework Security \
  -o "$TEST_HELPER_APP/Contents/MacOS/p2wlan-lite-tray" \
  "$FLUTTER_DIR/macos/Runner/LiteTrayShared.swift" \
  "$FLUTTER_DIR/macos/Runner/LiteTrayValidation.swift" \
  "$FLUTTER_DIR/macos/LiteTray/Sources/LiteTrayMain.swift"
sed \
  -e "s/__VERSION__/${EXPECTED_VERSION}/" \
  -e 's/__BUILD__/177/' \
  "$FLUTTER_DIR/macos/LiteTray/Info.plist" > "$TEST_HELPER_APP/Contents/Info.plist"
codesign --force --sign - --identifier com.p2wlan.client.lite-tray "$TEST_HELPER_APP" >/dev/null 2>&1
ditto "$TEST_HELPER_APP" "$WORK/fixture/P2WLAN.app/Contents/Library/LoginItems/P2WLANLiteTray.app"

cat > "$WORK/fixture/P2WLAN.app/Contents/MacOS/P2WLAN.c" <<'C'
#include <stdlib.h>
#include <unistd.h>
int main(int argc, char **argv) {
  unsigned seconds = argc > 1 ? (unsigned)atoi(argv[1]) : 5;
  sleep(seconds);
  return 0;
}
C
clang -O2 -o "$WORK/fixture/P2WLAN.app/Contents/MacOS/P2WLAN" \
  "$WORK/fixture/P2WLAN.app/Contents/MacOS/P2WLAN.c"
rm "$WORK/fixture/P2WLAN.app/Contents/MacOS/P2WLAN.c"
cat > "$WORK/fixture/P2WLAN.app/Contents/Info.plist" <<'PL'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.p2wlan.client</string>
<key>CFBundleExecutable</key><string>P2WLAN</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PL
FIXTURE_PARENT="$WORK/fixture/P2WLAN.app/Contents/MacOS/P2WLAN"
FIXTURE_HELPER="$WORK/fixture/P2WLAN.app/Contents/Library/LoginItems/P2WLANLiteTray.app/Contents/MacOS/p2wlan-lite-tray"
# The helper validates the running main app's fixed layout and signing
# authority before relinquishing its own status item. Keep the fixture signed
# with the same ad-hoc identifiers as the nested test helper.
codesign --force --sign - --identifier com.p2wlan.client "$WORK/fixture/P2WLAN.app" >/dev/null 2>&1
codesign --verify --deep --strict --verbose=2 "$WORK/fixture/P2WLAN.app" >/dev/null 2>&1 || fail "fixture app signature invalid"
export P2WLAN_LITE_TRAY_TEST_STATE_DIR="$WORK/state"

# 3a. READY confirmation and single-instance lock.
"$FIXTURE_PARENT" 8 & P1=$!
PIDS+=("$P1")
sleep 0.2
"$FIXTURE_HELPER" --parent-pid "$P1" > "$WORK/ready.out" 2> "$WORK/ready.err" & H1=$!
PIDS+=("$H1")
wait_for_line "$WORK/ready.out" READY 30 || fail "helper did not print READY"
[[ "$(cat "$WORK/state/helper.pid")" == "$H1" ]] || fail "helper pid file not written"
set +e
"$FIXTURE_HELPER" --parent-pid "$P1" > "$WORK/second.out" 2> "$WORK/second.err"
SECOND_RC=$?
set -e
[[ "$SECOND_RC" -ne 0 ]] || fail "second helper unexpectedly succeeded"
grep -qx ALREADY_RUNNING "$WORK/second.out" || fail "second helper did not report ALREADY_RUNNING"
pass "helper confirms READY and rejects a second instance"

# 3b. Timeout cleanup when old UI never exits.
kill -9 "$H1" 2>/dev/null || true
wait "$H1" 2>/dev/null || true
rm -f "$WORK/state"/*
"$FIXTURE_HELPER" --parent-pid "$P1" > "$WORK/timeout.out" 2> "$WORK/timeout.err" & H2=$!
PIDS+=("$H2")
wait_for_line "$WORK/timeout.out" READY 30 || fail "timeout helper did not print READY"
START="$SECONDS"
wait_for_exit "$H2" 70 || fail "helper did not self-clean after parent-exit grace timeout"
ELAPSED=$((SECONDS - START))
[[ "$ELAPSED" -ge 4 ]] || fail "helper exited before timeout grace ($ELAPSED s)"
[[ ! -e "$WORK/state/helper.pid" ]] || fail "timeout helper did not remove pid file"
kill -9 "$P1" 2>/dev/null || true
wait "$P1" 2>/dev/null || true
rm -f "$WORK/state"/*
pass "helper self-cleans and releases lock after grace timeout"

# 3c. Parent exits -> helper stays active; reopened main app -> helper exits.
"$FIXTURE_PARENT" 1 & P2=$!
PIDS+=("$P2")
sleep 0.15
"$FIXTURE_HELPER" --parent-pid "$P2" > "$WORK/active.out" 2> "$WORK/active.err" & H3=$!
PIDS+=("$H3")
wait_for_line "$WORK/active.out" READY 30 || fail "active helper did not print READY"
sleep 1.4
kill -0 "$H3" 2>/dev/null || fail "helper exited after parent exit instead of staying active"
pass "helper stays active after old UI exits"
open -n "$WORK/fixture/P2WLAN.app"
wait_for_exit "$H3" 40 || fail "helper did not relinquish when main app reopened"
kill_app_processes "$WORK/fixture/P2WLAN.app/Contents/MacOS/P2WLAN"
pass "helper relinquishes unique tray when main app reopens"

# 3d. Signed copy at another path is verified by layout + signing authority and
# causes the old helper to relinquish itself (no name-only kill).
mkdir -p "$WORK/copy_ok" "$WORK/copy_bad"
cp -R "$WORK/fixture/P2WLAN.app" "$WORK/copy_ok/P2WLAN.app"
cp -R "$WORK/fixture/P2WLAN.app" "$WORK/copy_bad/P2WLAN.app"
codesign --verify --deep --strict --verbose=2 "$WORK/copy_ok/P2WLAN.app" >/dev/null 2>&1 || fail "copy_ok fixture signature invalid"
# Keep the main app's valid bundle/signature identity, but give its nested
# helper a mismatched signing identifier so candidate verification fails.
codesign --force --sign - --identifier com.example.not-helper \
  "$WORK/copy_bad/P2WLAN.app/Contents/Library/LoginItems/P2WLANLiteTray.app" >/dev/null 2>&1
codesign --force --sign - --identifier com.p2wlan.client "$WORK/copy_bad/P2WLAN.app" >/dev/null 2>&1
codesign --verify --deep --strict --verbose=2 "$WORK/copy_bad/P2WLAN.app" >/dev/null 2>&1 || fail "copy_bad fixture signature invalid"

"$FIXTURE_PARENT" 1 & P3=$!
PIDS+=("$P3")
sleep 0.15
rm -f "$WORK/state"/*
"$FIXTURE_HELPER" --parent-pid "$P3" > "$WORK/cross.out" 2> "$WORK/cross.err" & H4=$!
PIDS+=("$H4")
wait_for_line "$WORK/cross.out" READY 30 || fail "cross-path helper did not print READY"
sleep 1.4
kill -0 "$H4" 2>/dev/null || fail "cross-path helper exited before parent exit"
open -n "$WORK/copy_ok/P2WLAN.app"
wait_for_exit "$H4" 40 || fail "helper did not relinquish for a verified main app at another path"
kill_app_processes "$WORK/copy_ok/P2WLAN.app/Contents/MacOS/P2WLAN"
pass "helper relinquishes for verified same-authority main app at another path"

# 3e. Unverified same-bundle-id copy must not make the old helper exit or be killed.
"$FIXTURE_PARENT" 1 & P4=$!
PIDS+=("$P4")
sleep 0.15
rm -f "$WORK/state"/*
"$FIXTURE_HELPER" --parent-pid "$P4" > "$WORK/unverified.out" 2> "$WORK/unverified.err" & H5=$!
PIDS+=("$H5")
wait_for_line "$WORK/unverified.out" READY 30 || fail "unverified helper did not print READY"
sleep 1.4
kill -0 "$H5" 2>/dev/null || fail "unverified helper exited before parent exit"
open -n "$WORK/copy_bad/P2WLAN.app"
sleep 0.8
kill -0 "$H5" 2>/dev/null || fail "helper relinquished for unverified signing identifier"
kill -9 "$H5" 2>/dev/null || true
wait "$H5" 2>/dev/null || true
kill_app_processes "$WORK/copy_bad/P2WLAN.app/Contents/MacOS/P2WLAN"
pass "unverified copy with matching bundle id cannot trigger helper relinquish or kill"

echo "== 4. Bridge core/runner isolated tests =="
BRIDGE_FIXTURE="$WORK/bridge_fixture/P2WLAN.app"
mkdir -p "$WORK/bridge_fixture"
cp -R "$WORK/fixture/P2WLAN.app" "$BRIDGE_FIXTURE"
xcrun swiftc \
  -O -parse-as-library -swift-version 5 \
  -target "${HOST_ARCH}-apple-macos12.0" \
  -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
  -framework Cocoa -framework Security \
  "$FLUTTER_DIR/macos/Runner/LiteTrayShared.swift" \
  "$FLUTTER_DIR/macos/Runner/LiteTrayValidation.swift" \
  "$FLUTTER_DIR/macos/Runner/LiteTrayBridgeCore.swift" \
  "$FLUTTER_DIR/macos/LiteTray/Tests/LiteTrayBridgeTests.swift" \
  -o "$BRIDGE_FIXTURE/Contents/MacOS/P2WLAN"
codesign --force --sign - --identifier com.p2wlan.client "$BRIDGE_FIXTURE" >/dev/null 2>&1
codesign --verify --deep --strict --verbose=2 "$BRIDGE_FIXTURE" >/dev/null 2>&1 || fail "bridge fixture signature invalid"
rm -f "$WORK/state"/*
set +e
"$BRIDGE_FIXTURE/Contents/MacOS/P2WLAN" late-retry > "$WORK/bridge-late.out" 2> "$WORK/bridge-late.err"
BRIDGE_LATE_RC=$?
set -e
if [[ "$BRIDGE_LATE_RC" -ne 0 ]] || ! grep -qx 'ALL BRIDGE TESTS PASSED' "$WORK/bridge-late.out"; then
  cat "$WORK/bridge-late.out" >&2 || true
  cat "$WORK/bridge-late.err" >&2 || true
  fail "bridge late-retry/state tests failed"
fi
pass "bridge core/runner replaces expiring accepted helper and rejects dead/late answers"

cat > "$WORK/bridge_helper_hang.c" <<'C'
#include <unistd.h>
int main(void) {
  sleep(5);
  return 0;
}
C
cat > "$WORK/bridge_helper_exit.c" <<'C'
int main(void) {
  return 0;
}
C
make_bridge_helper_fixture() {
  local name="$1"
  local source="$2"
  local destination="$WORK/$name/P2WLAN.app"
  mkdir -p "$WORK/$name"
  cp -R "$BRIDGE_FIXTURE" "$destination"
  local helper="$destination/Contents/Library/LoginItems/P2WLANLiteTray.app"
  clang -O2 -o "$helper/Contents/MacOS/p2wlan-lite-tray" "$source"
  codesign --force --sign - --identifier com.p2wlan.client.lite-tray "$helper" >/dev/null 2>&1
  codesign --force --sign - --identifier com.p2wlan.client "$destination" >/dev/null 2>&1
  codesign --verify --deep --strict --verbose=2 "$destination" >/dev/null 2>&1 || fail "$name fixture signature invalid"
}
make_bridge_helper_fixture bridge_timeout "$WORK/bridge_helper_hang.c"
rm -f "$WORK/state"/*
set +e
"$WORK/bridge_timeout/P2WLAN.app/Contents/MacOS/P2WLAN" expect-timeout --timeout 0.4 > "$WORK/bridge-timeout.out" 2> "$WORK/bridge-timeout.err"
BRIDGE_TIMEOUT_RC=$?
set -e
if [[ "$BRIDGE_TIMEOUT_RC" -ne 0 ]] || ! grep -qx 'ALL BRIDGE TESTS PASSED' "$WORK/bridge-timeout.out"; then
  cat "$WORK/bridge-timeout.out" >&2 || true
  cat "$WORK/bridge-timeout.err" >&2 || true
  fail "bridge timeout test failed"
fi
pass "bridge runner rejects hanging helper within bounded total launch timeout"

make_bridge_helper_fixture bridge_exit "$WORK/bridge_helper_exit.c"
rm -f "$WORK/state"/*
set +e
"$WORK/bridge_exit/P2WLAN.app/Contents/MacOS/P2WLAN" expect-exit --timeout 2 > "$WORK/bridge-exit.out" 2> "$WORK/bridge-exit.err"
BRIDGE_EXIT_RC=$?
set -e
if [[ "$BRIDGE_EXIT_RC" -ne 0 ]] || ! grep -qx 'ALL BRIDGE TESTS PASSED' "$WORK/bridge-exit.out"; then
  cat "$WORK/bridge-exit.out" >&2 || true
  cat "$WORK/bridge-exit.err" >&2 || true
  fail "bridge early helper exit test failed"
fi
pass "bridge runner reports helper exit before READY"

echo "== SUMMARY =="
echo "PASS_COUNT=$pass_count"
echo "ALL LITE TRAY NATIVE TESTS PASSED"
