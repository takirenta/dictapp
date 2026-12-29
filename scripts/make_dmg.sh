#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

bash "${SCRIPT_DIR}/build_app.sh"

cd "${ROOT_DIR}"
mkdir -p build
STAGE="$(mktemp -d)"
cp -R build/Quirel.app "${STAGE}/Quirel.app"
ln -s /Applications "${STAGE}/Applications"

hdiutil create \
    -volname Quirel \
    -srcfolder "${STAGE}" \
    -ov \
    -format UDZO \
    build/Quirel-1.31.0-beta.dmg
rm -rf "${STAGE}"

echo "${ROOT_DIR}/build/Quirel-1.31.0-beta.dmg"
