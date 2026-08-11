#!/bin/bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${PROJECT_ROOT}/build"
DIST_DIR="${PROJECT_ROOT}/dist"
APP_NAME="Audio Route Guard"
VERSION="${VERSION:-1.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-3}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
APP_EXECUTABLE="${APP_BUNDLE}/Contents/MacOS/AudioRouteGuard"
HELPER_EXECUTABLE="${APP_BUNDLE}/Contents/Resources/audio-route-guard"
DMG_PATH="${DIST_DIR}/Audio-Route-Guard-v${VERSION}-universal.dmg"
ZIP_PATH="${DIST_DIR}/Audio-Route-Guard-v${VERSION}-universal.zip"

rm -rf "${BUILD_DIR}" "${DIST_DIR}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources" "${DIST_DIR}"

xcrun clang \
  -arch arm64 -arch x86_64 \
  -fobjc-arc -fblocks \
  -framework Foundation -framework CoreAudio \
  "${PROJECT_ROOT}/src/AudioRouteGuard.m" \
  -o "${HELPER_EXECUTABLE}"

xcrun clang \
  -arch arm64 -arch x86_64 \
  -fobjc-arc -fblocks \
  -framework Cocoa -framework CoreAudio \
  "${PROJECT_ROOT}/src/AudioRouteGuardMenu.m" \
  -o "${APP_EXECUTABLE}"

cp "${PROJECT_ROOT}/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
cp "${PROJECT_ROOT}/assets/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
plutil -replace CFBundleShortVersionString -string "${VERSION}" "${APP_BUNDLE}/Contents/Info.plist"
plutil -replace CFBundleVersion -string "${BUILD_NUMBER}" "${APP_BUNDLE}/Contents/Info.plist"
chmod 755 "${APP_EXECUTABLE}" "${HELPER_EXECUTABLE}"

if [[ "${SIGN_IDENTITY}" == "-" ]]; then
  codesign --force --sign - "${HELPER_EXECUTABLE}"
  codesign --force --deep --sign - "${APP_BUNDLE}"
else
  codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${HELPER_EXECUTABLE}"
  codesign --force --deep --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
fi

codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"

STAGING_DIR="${BUILD_DIR}/dmg"
mkdir -p "${STAGING_DIR}"
ditto "${APP_BUNDLE}" "${STAGING_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGING_DIR}/Applications"

diskutil image create from \
  --format UDZO \
  --volumeName "${APP_NAME}" \
  "${STAGING_DIR}" \
  "${DMG_PATH}"

ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${ZIP_PATH}"
(
  cd "${DIST_DIR}"
  shasum -a 256 "$(basename "${DMG_PATH}")" "$(basename "${ZIP_PATH}")" > SHA256SUMS.txt
)

echo "Built:"
echo "  ${DMG_PATH}"
echo "  ${ZIP_PATH}"
echo "  ${DIST_DIR}/SHA256SUMS.txt"
