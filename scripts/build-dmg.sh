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
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BACKGROUND_SOURCE="$ROOT_DIR/assets/dmg-background.png"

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
if [[ ! -f "$BACKGROUND_SOURCE" ]]; then
  echo "error: DMG background missing: $BACKGROUND_SOURCE" >&2
  echo "hint: run python3 scripts/generate-assets.py first" >&2
  exit 1
fi

for required_command in hdiutil ditto shasum sips; do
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
CONTENT_DIR="$STAGING_DIR/content"
MOUNT_POINT="$STAGING_DIR/mount"
RW_DMG="$STAGING_DIR/DeckBar-rw.dmg"
MOUNTED=0

cleanup() {
  if [[ "$MOUNTED" == 1 ]]; then
    hdiutil detach "$MOUNT_POINT" -quiet >/dev/null 2>&1 || hdiutil detach "$MOUNT_POINT" -force >/dev/null 2>&1 || true
  fi
  rm -rf "$STAGING_DIR"
}
trap cleanup EXIT

mkdir -p "$CONTENT_DIR/.background" "$MOUNT_POINT"
BACKGROUND_WINDOW="$STAGING_DIR/dmg-background-window.png"
sips -z 420 660 "$BACKGROUND_SOURCE" --out "$BACKGROUND_WINDOW" >/dev/null
ditto "$APP_PATH" "$CONTENT_DIR/DeckBar.app"
ln -s /Applications "$CONTENT_DIR/Applications"
cp "$BACKGROUND_WINDOW" "$CONTENT_DIR/.background/dmg-background.png"
find "$CONTENT_DIR" -name .DS_Store -type f -delete 2>/dev/null || true

hdiutil create \
  -volname "DeckBar" \
  -srcfolder "$CONTENT_DIR" \
  -ov \
  -format UDRW \
  -fs HFS+ \
  "$RW_DMG" >/dev/null

test -s "$RW_DMG"
ATTACH_OUTPUT="$(hdiutil attach -readwrite -noverify "$RW_DMG")"
MOUNT_POINT="$(printf '%s\n' "$ATTACH_OUTPUT" | awk -F '\t' '/\/Volumes\// {print $NF}' | tail -1 | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
if [[ -z "$MOUNT_POINT" || ! -d "$MOUNT_POINT" ]]; then
  echo "error: failed to locate mounted DeckBar volume" >&2
  exit 1
fi
MOUNTED=1
mkdir -p "$MOUNT_POINT/.background"
cp "$BACKGROUND_WINDOW" "$MOUNT_POINT/.background/dmg-background.png"
rm -f "$MOUNT_POINT/Applications"
ln -s /Applications "$MOUNT_POINT/Applications"

configure_finder_window() {
  if ! command -v osascript >/dev/null 2>&1; then
    return 1
  fi

  osascript >/dev/null 2>&1 <<'APPLESCRIPT'
tell application "Finder"
  tell disk "DeckBar"
    open
    delay 1
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {360, 120, 1020, 540}
    set theViewOptions to the icon view options of container window
    set arrangement of theViewOptions to not arranged
    set icon size of theViewOptions to 96
    set background picture of theViewOptions to file ".background:dmg-background.png"
    set position of item "DeckBar.app" of container window to {170, 235}
    set position of item "Applications" of container window to {490, 235}
    close
    open
    update without registering applications
    delay 1
  end tell
end tell
APPLESCRIPT
}

if configure_finder_window; then
  echo "Configured Finder install window (660x420, custom background, drag-and-drop layout)"
else
  echo "Finder window customization skipped: no usable macOS graphical session; continuing with verified compressed DMG"
fi

sync
hdiutil detach "$MOUNT_POINT" -quiet >/dev/null
MOUNTED=0

hdiutil convert "$RW_DMG" \
  -format UDZO \
  -imagekey zlib-level=9 \
  -ov \
  -o "$DMG_PATH" >/dev/null

test -s "$DMG_PATH"
hdiutil verify "$DMG_PATH" >/dev/null

SIGN_IDENTITY="${DECKBAR_SIGN_IDENTITY:--}"
SIGN_IDENTITY="${SIGN_IDENTITY#"${SIGN_IDENTITY%%[![:space:]]*}"}"
SIGN_IDENTITY="${SIGN_IDENTITY%"${SIGN_IDENTITY##*[![:space:]]}"}"
if [[ "$SIGN_IDENTITY" != "-" && -n "$SIGN_IDENTITY" ]]; then
  DMG_SIGN_ARGS=(--force --sign "$SIGN_IDENTITY")
  if [[ "$SIGN_IDENTITY" == Developer\ ID\ Application:* || "${DECKBAR_HARDENED_RUNTIME:-0}" == "1" ]]; then
    DMG_SIGN_ARGS+=(--timestamp)
  fi
  echo "Signing DMG with identity: $SIGN_IDENTITY"
  codesign "${DMG_SIGN_ARGS[@]}" "$DMG_PATH"
  codesign --verify --verbose=2 "$DMG_PATH"
else
  echo "DECKBAR_SIGN_IDENTITY is not set; skipping DMG signature."
fi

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
