#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

bash "${SCRIPT_DIR}/build_app.sh"

cd "${ROOT_DIR}"
mkdir -p build
hdiutil create \
    -volname Quirel \
    -srcfolder build/Quirel.app \
    -ov \
    -format UDZO \
    build/Quirel-1.26.0-beta.dmg

echo "${ROOT_DIR}/build/Quirel-1.26.0-beta.dmg"
