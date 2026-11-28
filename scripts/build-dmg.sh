#!/bin/bash
set -euo pipefail

usage() {
  echo "usage: $0 <path-to-DeckBar.app> <output.dmg>" >&2
}

if [[ $# -ne 2 ]]; then
  usage
  exit 1
fi

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: scripts/build-dmg.sh must run on macOS" >&2
  exit 1
fi

APP_PATH="$1"
DMG_PATH="$2"

while [[ "$APP_PATH" == */ && "$APP_PATH" != "/" ]]; do
  APP_PATH="${APP_PATH%/}"
done

if [[ "$DMG_PATH" != *.dmg ]]; then
  echo "error: output path must end in .dmg" >&2
  exit 1
fi

if [[ ! -d "$APP_PATH" ]]; then
  echo "error: app bundle not found at $APP_PATH" >&2
  exit 1
fi
if [[ ! -x "$APP_PATH/Contents/MacOS/DeckBar" ]]; then
  echo "error: app executable missing or not executable: $APP_PATH/Contents/MacOS/DeckBar" >&2
  exit 1
fi
if [[ ! -f "$APP_PATH/Contents/Info.plist" ]]; then
  echo "error: app Info.plist missing: $APP_PATH/Contents/Info.plist" >&2
  exit 1
fi

for required_command in hdiutil ditto shasum; do
  if ! command -v "$required_command" >/dev/null 2>&1; then
    echo "error: required command not found: $required_command" >&2
    exit 1
  fi
done

OUTPUT_DIR="$(dirname "$DMG_PATH")"
mkdir -p "$OUTPUT_DIR"
DMG_BASENAME="$(basename "$DMG_PATH")"
ZIP_PATH="${DMG_PATH%.dmg}.zip"
ZIP_BASENAME="$(basename "$ZIP_PATH")"
SUMS_PATH="$OUTPUT_DIR/SHA256SUMS.txt"

rm -f "$DMG_PATH" "$ZIP_PATH" "$SUMS_PATH"

TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
STAGING_DIR="$(mktemp -d "$TMP_BASE/deckbar-dmg.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT

ditto "$APP_PATH" "$STAGING_DIR/DeckBar.app"
ln -s /Applications "$STAGING_DIR/Applications"
find "$STAGING_DIR" -name .DS_Store -type f -delete 2>/dev/null || true

hdiutil create \
  -volname "DeckBar" \
  -srcfolder "$STAGING_DIR" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$DMG_PATH"

test -s "$DMG_PATH"

ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"
test -s "$ZIP_PATH"

(
  cd "$OUTPUT_DIR"
  shasum -a 256 "$DMG_BASENAME" "$ZIP_BASENAME" > "SHA256SUMS.txt"
)
test -s "$SUMS_PATH"

echo "Created $DMG_PATH"
echo "Created $ZIP_PATH"
echo "Created $SUMS_PATH"
