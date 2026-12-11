#!/usr/bin/env bash
#
# Packs build/DevQuickLook.app into build/dist for a release:
#
#   DevQuickLook-<version>.zip
#   DevQuickLook-<version>.dmg
#   SHA256SUMS.txt
#
# Run ./build-quicklooks.sh --build-only first. With CODESIGN_IDENTITY set,
# the disk image is signed with that certificate too.
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$HERE/build/DevQuickLook.app"
DIST="$HERE/build/dist"
VERSION="$("$HERE/build-quicklooks.sh" --version)"
NAME="DevQuickLook-${VERSION}"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"

[ -d "$APP" ] || { echo "No $APP; run ./build-quicklooks.sh --build-only first" >&2; exit 1; }
codesign --verify --deep --strict "$APP"

rm -rf "$DIST"
mkdir -p "$DIST"

ditto -c -k --sequesterRsrc --keepParent "$APP" "$DIST/$NAME.zip"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/DevQuickLook.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "DevQuickLook $VERSION" -srcfolder "$STAGE" \
  -fs HFS+ -format UDZO "$DIST/$NAME.dmg"
if [ "$CODESIGN_IDENTITY" != "-" ]; then
  codesign --sign "$CODESIGN_IDENTITY" --timestamp "$DIST/$NAME.dmg"
fi

(cd "$DIST" && shasum -a 256 "$NAME.zip" "$NAME.dmg" > SHA256SUMS.txt)

ls -lh "$DIST"
