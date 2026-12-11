#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_CONFIG="${BUILD_CONFIG:-release}"
APP_BUNDLE="${ROOT_DIR}/build/Giga.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

cd "${ROOT_DIR}"

echo "Building GigaApp (${BUILD_CONFIG})..."
swift build -c "${BUILD_CONFIG}" --product GigaApp

BIN_PATH="$(swift build -c "${BUILD_CONFIG}" --show-bin-path)/GigaApp"
if [[ ! -f "${BIN_PATH}" ]]; then
  echo "Error: Built binary not found at ${BIN_PATH}" >&2
  exit 1
fi

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/GigaApp"
chmod +x "${MACOS_DIR}/GigaApp"
cp "${ROOT_DIR}/Config/Info.plist" "${CONTENTS_DIR}/Info.plist"

SIGN_IDENTITY="${GIGA_SIGN_IDENTITY:--}"
echo "Signing Giga.app with identity '${SIGN_IDENTITY}'..."
if [[ "${SIGN_IDENTITY}" == "-" ]]; then
  codesign --force --deep --sign - \
    --identifier "com.giga.app" \
    --entitlements "${ROOT_DIR}/Config/Giga.entitlements" \
    "${APP_BUNDLE}"
else
  codesign --force --deep --options runtime --sign "${SIGN_IDENTITY}" \
    --entitlements "${ROOT_DIR}/Config/Giga.entitlements" \
    "${APP_BUNDLE}"
fi

echo "Verifying code signature..."
codesign --verify --verbose=2 "${APP_BUNDLE}"

echo "Built bundle: ${APP_BUNDLE}"
