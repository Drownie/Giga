#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

if [[ ! -x "${ROOT_DIR}/build/helpers/GigaWhisperWorker" ]]; then
  echo "=== 0. Building GigaWhisperWorker (whisper.cpp Metal) ==="
  ./Scripts/build-whisper.sh
fi

echo "=== 1. Running all Milestone 1 + Milestone 2 unit tests ==="
swift test

echo "=== 2. Running end-to-end offline Metal Whisper integration test ==="
GIGA_RUN_WHISPER_E2E=1 swift test --filter WhisperMetalIntegrationTests

echo "=== 3. Building and signing Release Giga.app bundle ==="
BUILD_CONFIG=release ./Scripts/bundle-app.sh

APP_BIN="${ROOT_DIR}/build/Giga.app/Contents/MacOS/GigaApp"
WORKER_BIN="${ROOT_DIR}/build/Giga.app/Contents/Helpers/GigaWhisperWorker"
INFO_PLIST="${ROOT_DIR}/build/Giga.app/Contents/Info.plist"

echo "=== 4. Verifying Metal linkage & zero ScreenCaptureKit constraints ==="
otool -L "${WORKER_BIN}" | grep -qi "Metal" || {
  echo "FAIL: GigaWhisperWorker does not link Metal" >&2
  exit 1
}

if otool -L "${APP_BIN}" | grep -qi "ScreenCaptureKit"; then
  echo "FAIL: ScreenCaptureKit must NOT be linked" >&2
  exit 1
fi

if grep -q "NSScreenCaptureUsageDescription" "${INFO_PLIST}"; then
  echo "FAIL: NSScreenCaptureUsageDescription must NOT be present in Info.plist" >&2
  exit 1
fi

echo "PASS: All Milestone 2 tests, Metal E2E check, and bundle verifications succeeded."
