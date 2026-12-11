#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

echo "=== 1. Running unit & integration tests ==="
swift test

echo "=== 2. Running 3-hour synthetic continuous soak test (10,800s @ 48 kHz dual-track) ==="
GIGA_RUN_3H_SOAK=1 swift test -c release --filter ThreeHourSyntheticSoakTests

echo "=== 3. Building and signing Giga.app bundle ==="
BUILD_CONFIG=release ./Scripts/bundle-app.sh

APP_BIN="${ROOT_DIR}/build/Giga.app/Contents/MacOS/GigaApp"
INFO_PLIST="${ROOT_DIR}/build/Giga.app/Contents/Info.plist"

echo "=== 4. Verifying zero ScreenCaptureKit linkage & permissions ==="
if otool -L "${APP_BIN}" | grep -qi "ScreenCaptureKit"; then
  echo "FAIL: ScreenCaptureKit must NOT be linked in Milestone 1" >&2
  exit 1
fi

if grep -q "NSScreenCaptureUsageDescription" "${INFO_PLIST}"; then
  echo "FAIL: NSScreenCaptureUsageDescription must NOT be present in Info.plist" >&2
  exit 1
fi

grep -q "NSMicrophoneUsageDescription" "${INFO_PLIST}"
grep -q "NSAudioCaptureUsageDescription" "${INFO_PLIST}"

echo "PASS: All Milestone 1 automated checks and bundle verifications succeeded."
