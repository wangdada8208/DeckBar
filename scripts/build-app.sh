#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_PATH="${1:-$ROOT_DIR/dist/DeckBar.app}"
if [[ "$APP_PATH" != *"DeckBar.app" ]]; then
  echo "error: output path must end in DeckBar.app" >&2
  exit 1
fi

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
EXECUTABLE="$BIN_DIR/DeckBar"

if [[ ! -x "$EXECUTABLE" ]]; then
  echo "error: release executable not found at $EXECUTABLE" >&2
  exit 1
fi

rm -rf "$APP_PATH"
mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"
cp "$EXECUTABLE" "$APP_PATH/Contents/MacOS/DeckBar"
chmod +x "$APP_PATH/Contents/MacOS/DeckBar"
HELPER_EXECUTABLE="$BIN_DIR/DeckBarPowerHelper"
if [[ -x "$HELPER_EXECUTABLE" ]]; then
  mkdir -p "$APP_PATH/Contents/Library/LaunchDaemons" "$APP_PATH/Contents/Resources"
  cp "$HELPER_EXECUTABLE" "$APP_PATH/Contents/Library/LaunchDaemons/com.deckbar.power-helper"
  chmod +x "$APP_PATH/Contents/Library/LaunchDaemons/com.deckbar.power-helper"
  cat > "$APP_PATH/Contents/Library/LaunchDaemons/com.deckbar.power-helper.plist" <<'HELPERPLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.deckbar.power-helper</string>
  <key>BundleProgram</key>
  <string>Contents/Library/LaunchDaemons/com.deckbar.power-helper</string>
  <key>MachServices</key>
  <dict>
    <key>com.deckbar.power-helper</key>
    <true/>
  </dict>
  <key>RunAtLoad</key>
  <false/>
</dict>
</plist>
HELPERPLIST
fi

cat > "$APP_PATH/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>DeckBar</string>
  <key>CFBundleIdentifier</key>
  <string>com.wangdada8208.deckbar</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>DeckBar</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSUserNotificationAlertStyle</key>
  <string>alert</string>
  <key>NSHumanReadableCopyright</key>
  <string>Copyright © 2026 DeckBar contributors</string>
</dict>
</plist>
PLIST

if command -v plutil >/dev/null 2>&1; then
  plutil -lint "$APP_PATH/Contents/Info.plist" >/dev/null
fi

echo "Built $APP_PATH"
