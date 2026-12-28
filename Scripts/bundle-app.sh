#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_CONFIG="${BUILD_CONFIG:-release}"
APP_BUNDLE="${ROOT_DIR}/build/Giga.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
HELPERS_DIR="${CONTENTS_DIR}/Helpers"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
WORKER_BIN="${ROOT_DIR}/build/helpers/GigaWhisperWorker"

cd "${ROOT_DIR}"

if [[ ! -x "${WORKER_BIN}" ]]; then
  echo "GigaWhisperWorker missing; building whisper.cpp + worker..."
  "${ROOT_DIR}/Scripts/build-whisper.sh"
fi

echo "Building GigaApp (${BUILD_CONFIG})..."
swift build -c "${BUILD_CONFIG}" --product GigaApp

BIN_PATH="$(swift build -c "${BUILD_CONFIG}" --show-bin-path)/GigaApp"
if [[ ! -f "${BIN_PATH}" ]]; then
  echo "Error: Built binary not found at ${BIN_PATH}" >&2
  exit 1
fi

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${HELPERS_DIR}" "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/GigaApp"
chmod +x "${MACOS_DIR}/GigaApp"
cp "${WORKER_BIN}" "${HELPERS_DIR}/GigaWhisperWorker"
chmod +x "${HELPERS_DIR}/GigaWhisperWorker"
cp "${ROOT_DIR}/Config/Info.plist" "${CONTENTS_DIR}/Info.plist"
cp "${ROOT_DIR}/Assets/Giga.icns" "${RESOURCES_DIR}/Giga.icns"

SIGN_IDENTITY="${GIGA_SIGN_IDENTITY:--}"
echo "Signing Giga.app and embedded GigaWhisperWorker with identity '${SIGN_IDENTITY}'..."
if [[ "${SIGN_IDENTITY}" == "-" ]]; then
  codesign --force --sign - \
    --identifier "com.giga.whisper-worker" \
    "${HELPERS_DIR}/GigaWhisperWorker"
  codesign --force --deep --sign - \
    --identifier "com.giga.app" \
    --entitlements "${ROOT_DIR}/Config/Giga.entitlements" \
    "${APP_BUNDLE}"
else
  codesign --force --options runtime --sign "${SIGN_IDENTITY}" \
    "${HELPERS_DIR}/GigaWhisperWorker"
  codesign --force --deep --options runtime --sign "${SIGN_IDENTITY}" \
    --entitlements "${ROOT_DIR}/Config/Giga.entitlements" \
    "${APP_BUNDLE}"
fi

echo "Verifying code signature..."
codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"

echo "Built bundle: ${APP_BUNDLE}"
