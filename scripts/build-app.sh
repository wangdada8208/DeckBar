#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: scripts/build-app.sh must run on macOS" >&2
  exit 1
fi

APP_PATH="${1:-$ROOT_DIR/dist/DeckBar.app}"
if [[ "$APP_PATH" != *"DeckBar.app" ]]; then
  echo "error: output path must end in DeckBar.app" >&2
  exit 1
fi

APP_VERSION_INPUT="${2:-${DECKBAR_VERSION:-0.10.0}}"
APP_VERSION="${APP_VERSION_INPUT%%[-+]*}"
if [[ ! "$APP_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "error: app version must use numeric major.minor.patch form, got $APP_VERSION_INPUT" >&2
  exit 1
fi

APP_BUILD_INPUT="${3:-${DECKBAR_BUILD:-11}}"
if [[ ! "$APP_BUILD_INPUT" =~ ^[0-9]+$ ]]; then
  echo "error: build number must be numeric, got $APP_BUILD_INPUT" >&2
  exit 1
fi

swift build -c release --product DeckBar
swift build -c release --product DeckBarPowerHelper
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
  cp THIRD_PARTY_NOTICES.md "$APP_PATH/Contents/Resources/"

plutil -lint "$APP_PATH/Contents/Library/LaunchDaemons/com.deckbar.power-helper.plist" >/dev/null
else
  echo "error: DeckBarPowerHelper release executable not found at $HELPER_EXECUTABLE" >&2
  exit 1
fi

ICON_SOURCE="$ROOT_DIR/assets/AppIcon.png"
if [[ ! -f "$ICON_SOURCE" ]]; then
  echo "error: icon source not found at $ICON_SOURCE" >&2
  exit 1
fi
if ! command -v sips >/dev/null 2>&1 || ! command -v iconutil >/dev/null 2>&1; then
  echo "error: sips and iconutil are required to build AppIcon.icns" >&2
  exit 1
fi

TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
ICON_WORK_DIR="$(mktemp -d "$TMP_BASE/deckbar-icon.XXXXXX")"
trap 'rm -rf "$ICON_WORK_DIR"' EXIT
ICONSET_DIR="$ICON_WORK_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
for size in 16 32 128 256 512; do
  retina_size=$((size * 2))
  sips -z "$size" "$size" "$ICON_SOURCE" --out "$ICONSET_DIR/icon_${size}x${size}.png" >/dev/null
  sips -z "$retina_size" "$retina_size" "$ICON_SOURCE" --out "$ICONSET_DIR/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET_DIR" -o "$APP_PATH/Contents/Resources/AppIcon.icns"

cat > "$APP_PATH/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>DeckBar</string>
  <key>CFBundleExecutable</key>
  <string>DeckBar</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.wangdada8208.deckbar</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>DeckBar</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${APP_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${APP_BUILD_INPUT}</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.utilities</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSBluetoothAlwaysUsageDescription</key>
  <string>DeckBar 需要读取已连接蓝牙外设的电量状态以展示低电量提醒。</string>
  <key>NSMicrophoneUsageDescription</key>
  <string>仅在你手动开启 AirPods 极速开麦时，DeckBar 才会访问麦克风以空载预热连接。DeckBar 不会录音或存储任何音频。</string>
  <key>NSUserNotificationAlertStyle</key>
  <string>alert</string>
  <key>NSHumanReadableCopyright</key>
  <string>Copyright © 2026 DeckBar contributors</string>
</dict>
</plist>
PLIST

plutil -lint "$APP_PATH/Contents/Info.plist" >/dev/null
test -f "$APP_PATH/Contents/Resources/AppIcon.icns"
test -x "$APP_PATH/Contents/MacOS/DeckBar"
test -x "$APP_PATH/Contents/Library/LaunchDaemons/com.deckbar.power-helper"

codesign --force --sign - "$APP_PATH/Contents/Library/LaunchDaemons/com.deckbar.power-helper"
codesign --force --deep --sign - "$APP_PATH"
codesign --verify --deep --strict --verbose=2 "$APP_PATH"
codesign --verify --strict --verbose=2 "$APP_PATH/Contents/Library/LaunchDaemons/com.deckbar.power-helper"

echo "Built and ad-hoc signed $APP_PATH"
