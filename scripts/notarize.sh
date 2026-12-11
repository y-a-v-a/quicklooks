#!/usr/bin/env bash
#
# Sends build/DevQuickLook.app to Apple's notary service and staples the
# ticket to it. Run it between the build and scripts/package.sh, so the
# packages hold the stapled app.
#
# The app must be signed with a Developer ID certificate:
#
#   CODESIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
#     ./build-quicklooks.sh --build-only
#
# The notary service is reached with an App Store Connect API key:
#
#   NOTARY_KEY_PATH    path of the AuthKey_XXXXXXXXXX.p8 file
#   NOTARY_KEY_ID      the key ID, ten characters
#   NOTARY_ISSUER_ID   the issuer ID, a UUID
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$HERE/build/DevQuickLook.app"

for name in NOTARY_KEY_PATH NOTARY_KEY_ID NOTARY_ISSUER_ID; do
  [ -n "${!name:-}" ] || { echo "$name is not set" >&2; exit 64; }
done
[ -d "$APP" ] || { echo "No $APP; run ./build-quicklooks.sh --build-only first" >&2; exit 1; }

if codesign -dv "$APP" 2>&1 | grep -q '^Signature=adhoc'; then
  echo "$APP has an ad-hoc signature; build it with CODESIGN_IDENTITY set" >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
AUTH=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")

ditto -c -k --sequesterRsrc --keepParent "$APP" "$WORK/submit.zip"
xcrun notarytool submit "$WORK/submit.zip" "${AUTH[@]}" --wait \
  --output-format json > "$WORK/result.json" || true
cat "$WORK/result.json"
echo

# notarytool can exit 0 for a rejected submission, so the status decides.
STATUS="$(plutil -extract status raw "$WORK/result.json" 2>/dev/null || true)"
ID="$(plutil -extract id raw "$WORK/result.json" 2>/dev/null || true)"
if [ "$STATUS" != "Accepted" ]; then
  echo "Notarization did not succeed: status '${STATUS}'" >&2
  [ -n "$ID" ] && xcrun notarytool log "$ID" "${AUTH[@]}" >&2 || true
  exit 1
fi

xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=2 "$APP"
