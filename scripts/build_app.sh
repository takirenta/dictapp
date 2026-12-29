#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

APP_NAME="Quirel"
PRODUCT_NAME="DictApp"
VERSION="1.33.0"
BUILD_NUMBER="1"
BUNDLE_ID="local.hermes.quirel"
APP_BUNDLE="${ROOT_DIR}/build/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
BINARY_PATH="${ROOT_DIR}/app/.build/release/${PRODUCT_NAME}"

cd "${ROOT_DIR}/app"
swift build -c release

if [[ ! -x "${BINARY_PATH}" ]]; then
    echo "error: built binary not found at ${BINARY_PATH}" >&2
    exit 1
fi

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
cp "${BINARY_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

ICON_SRC=""
for candidate in \
    "${ROOT_DIR}/app/AppIcon.icns" \
    "${ROOT_DIR}/app/Resources/AppIcon.icns" \
    "${ROOT_DIR}/app/Sources/DictApp/AppIcon.icns"; do
    if [[ -f "${candidate}" ]]; then
        ICON_SRC="${candidate}"
        break
    fi
done

ICON_PLIST_ENTRY=""
if [[ -n "${ICON_SRC}" ]]; then
    cp "${ICON_SRC}" "${RESOURCES_DIR}/AppIcon.icns"
    ICON_PLIST_ENTRY="    <key>CFBundleIconFile</key>
    <string>AppIcon</string>"
fi

if [[ -f "${ROOT_DIR}/app/Resources/GaijiTables.json" ]]; then
    cp "${ROOT_DIR}/app/Resources/GaijiTables.json" "${RESOURCES_DIR}/GaijiTables.json"
fi

cat > "${CONTENTS_DIR}/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>local.hermes.quirel.url</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>quirel</string>
            </array>
        </dict>
    </array>
${ICON_PLIST_ENTRY}
</dict>
</plist>
PLIST

printf 'APPL????' > "${CONTENTS_DIR}/PkgInfo"

codesign --force --sign - "${APP_BUNDLE}"

echo "${APP_BUNDLE}"
