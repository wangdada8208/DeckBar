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

APP_VERSION_INPUT="${2:-${DECKBAR_VERSION:-0.13.10}}"
APP_VERSION="${APP_VERSION_INPUT%%[-+]*}"
if [[ ! "$APP_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "error: app version must use numeric major.minor.patch form, got $APP_VERSION_INPUT" >&2
  exit 1
fi

APP_BUILD_INPUT="${3:-${DECKBAR_BUILD:-24}}"
if [[ ! "$APP_BUILD_INPUT" =~ ^[0-9]+$ ]]; then
  echo "error: build number must be numeric, got $APP_BUILD_INPUT" >&2
  exit 1
fi

SIGN_IDENTITY="${DECKBAR_SIGN_IDENTITY:--}"
SIGN_IDENTITY="${SIGN_IDENTITY#"${SIGN_IDENTITY%%[![:space:]]*}"}"
SIGN_IDENTITY="${SIGN_IDENTITY%"${SIGN_IDENTITY##*[![:space:]]}"}"

SWIFT_BUILD_ARGS=(
  -Xswiftc -Osize
  -Xlinker -dead_strip
)
if [[ "${DECKBAR_OFFICIAL_DISTRIBUTION:-0}" == "1" || "$SIGN_IDENTITY" == Developer\ ID\ Application:* ]]; then
  SWIFT_BUILD_ARGS+=(-Xswiftc -DDECKBAR_OFFICIAL_DISTRIBUTION)
  echo "Building with DECKBAR_OFFICIAL_DISTRIBUTION enabled (source-build license bypass compiled out)"
fi

swift build -c release ${SWIFT_BUILD_ARGS[@]+"${SWIFT_BUILD_ARGS[@]}"} --product DeckBar
swift build -c release ${SWIFT_BUILD_ARGS[@]+"${SWIFT_BUILD_ARGS[@]}"} --product DeckBarPowerHelper
BIN_DIR="$(swift build -c release ${SWIFT_BUILD_ARGS[@]+"${SWIFT_BUILD_ARGS[@]}"} --show-bin-path)"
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
  <key>AssociatedBundleIdentifiers</key>
  <array>
    <string>com.wangdada8208.deckbar</string>
  </array>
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

APP_BIN="$APP_PATH/Contents/MacOS/DeckBar"
HELPER_BIN="$APP_PATH/Contents/Library/LaunchDaemons/com.deckbar.power-helper"
APP_BYTES_BEFORE_STRIP="$(wc -c < "$APP_BIN" | tr -d ' ')"
HELPER_BYTES_BEFORE_STRIP="$(wc -c < "$HELPER_BIN" | tr -d ' ')"
strip -x "$APP_BIN"
strip -x "$HELPER_BIN"
APP_BYTES_AFTER_STRIP="$(wc -c < "$APP_BIN" | tr -d ' ')"
HELPER_BYTES_AFTER_STRIP="$(wc -c < "$HELPER_BIN" | tr -d ' ')"

ICON_SOURCE="$ROOT_DIR/assets/AppIcon.png"
ICONSET_PREBUILT="$ROOT_DIR/assets/AppIcon.iconset"
ICONSET_SHA_FILE="$ROOT_DIR/assets/AppIcon.iconset.sha256"
if [[ ! -f "$ICON_SOURCE" ]]; then
  echo "error: icon source not found at $ICON_SOURCE" >&2
  exit 1
fi
if ! command -v iconutil >/dev/null 2>&1; then
  echo "error: iconutil is required to build AppIcon.icns" >&2
  exit 1
fi

ICON_SOURCE_SHA="$(shasum -a 256 "$ICON_SOURCE" | awk '{print $1}')"
ICONSET_EXPECTED_SHA=""
if [[ -f "$ICONSET_SHA_FILE" ]]; then
  ICONSET_EXPECTED_SHA="$(awk '{print $1}' "$ICONSET_SHA_FILE" | head -1)"
fi

if [[ -d "$ICONSET_PREBUILT" && -n "$ICONSET_EXPECTED_SHA" && "$ICONSET_EXPECTED_SHA" == "$ICON_SOURCE_SHA" ]]; then
  iconutil -c icns "$ICONSET_PREBUILT" -o "$APP_PATH/Contents/Resources/AppIcon.icns"
  python3 - "$APP_PATH/Contents/Resources/AppIcon.icns" "$ICONSET_PREBUILT" <<'PYEOF'
import os, pathlib, struct, sys, tempfile

icns_path = pathlib.Path(sys.argv[1])
iconset_dir = pathlib.Path(sys.argv[2])
png_sig = b"\x89PNG\r\n\x1a\n"
chunk_to_file = {
    b"ic11": "icon_16x16@2x.png",
    b"ic12": "icon_32x32@2x.png",
    b"ic07": "icon_128x128.png",
    b"ic13": "icon_128x128@2x.png",
    b"ic08": "icon_256x256.png",
    b"ic14": "icon_256x256@2x.png",
    b"ic09": "icon_512x512.png",
    b"ic10": "icon_512x512@2x.png",
}

raw = icns_path.read_bytes()
if len(raw) < 8 or raw[:4] != b"icns":
    raise SystemExit(f"error: invalid icns header in {icns_path}")

chunks = []
pos = 8
total_declared = struct.unpack("!I", raw[4:8])[0]
if total_declared != len(raw):
    raise SystemExit(f"error: icns length mismatch ({total_declared} != {len(raw)})")

while pos < len(raw):
    if pos + 8 > len(raw):
        raise SystemExit("error: truncated icns chunk header")
    kind, length = struct.unpack("!4sI", raw[pos:pos + 8])
    if length < 8 or pos + length > len(raw):
        raise SystemExit(f"error: invalid icns chunk length for {kind!r}")
    payload = raw[pos + 8:pos + length]
    if kind in chunk_to_file:
        candidate = iconset_dir / chunk_to_file[kind]
        if candidate.is_file():
            rep = candidate.read_bytes()
            if rep.startswith(png_sig) and len(rep) < len(payload):
                payload = rep
    chunks.append((kind, payload))
    pos += length

has_toc = any(kind == b"TOC " for kind, _ in chunks)
if has_toc:
    toc_payload = b"".join(
        struct.pack("!4sI", kind, 8 + len(payload))
        for kind, payload in chunks
        if kind != b"TOC "
    )
    chunks = [(kind, toc_payload if kind == b"TOC " else payload) for kind, payload in chunks]

body = b"".join(struct.pack("!4sI", kind, 8 + len(payload)) + payload for kind, payload in chunks)
out = b"icns" + struct.pack("!I", 8 + len(body)) + body

fd, tmp_name = tempfile.mkstemp(dir=icns_path.parent, prefix=".AppIcon.", suffix=".icns")
try:
    with os.fdopen(fd, "wb") as handle:
        handle.write(out)
    os.chmod(tmp_name, 0o644)
    os.replace(tmp_name, icns_path)
except Exception:
    if os.path.exists(tmp_name):
        os.unlink(tmp_name)
    raise
PYEOF
else
  echo "warning: pre-optimized assets/AppIcon.iconset missing or out of sync; falling back to sips" >&2
  if ! command -v sips >/dev/null 2>&1; then
    echo "error: sips is required to build AppIcon.icns fallback" >&2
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
    if [[ "$retina_size" -eq 1024 ]]; then
      cp "$ICON_SOURCE" "$ICONSET_DIR/icon_${size}x${size}@2x.png"
    else
      sips -z "$retina_size" "$retina_size" "$ICON_SOURCE" --out "$ICONSET_DIR/icon_${size}x${size}@2x.png" >/dev/null
    fi
  done
  iconutil -c icns "$ICONSET_DIR" -o "$APP_PATH/Contents/Resources/AppIcon.icns"
fi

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

# Signing identity (normalized above): stable identity keeps TCC grants
# (Microphone/Accessibility) and Keychain ACLs across updates. Ad-hoc signing
# changes the CDHash on every build, so macOS treats each update as a new app
# and asks for permissions again. Set DECKBAR_SIGN_IDENTITY to a trusted
# identity (e.g. "Developer ID Application: ..." or a local self-signed cert
# from scripts/setup-local-signing.sh); "-" or unset falls back to ad-hoc.
APP_ENTITLEMENTS="$ROOT_DIR/scripts/entitlements/DeckBar.entitlements"

sign_inside_out() {
  local identity="$1"
  shift
  local sign_args=("$@")

  # 1. Nested dynamic libraries / shared objects (deepest first).
  while IFS= read -r -d '' lib; do
    codesign --force --sign "$identity" ${sign_args[@]+"${sign_args[@]}"} "$lib"
  done < <(find "$APP_PATH/Contents" -type f \( -name '*.dylib' -o -name '*.so' \) -print0 | sort -rz)

  # 2. Nested frameworks (deepest first).
  while IFS= read -r -d '' fw; do
    codesign --force --sign "$identity" ${sign_args[@]+"${sign_args[@]}"} "$fw"
  done < <(find "$APP_PATH/Contents" -type d -name '*.framework' -print0 | sort -rz)

  # 3. Privileged helper & any other nested executables (excluding main MacOS binary).
  local helper_bin="$APP_PATH/Contents/Library/LaunchDaemons/com.deckbar.power-helper"
  if [[ -f "$helper_bin" ]]; then
    codesign --force --identifier com.deckbar.power-helper --sign "$identity" ${sign_args[@]+"${sign_args[@]}"} "$helper_bin"
  fi
  for nested_dir in "$APP_PATH/Contents/Helpers" "$APP_PATH/Contents/XPCServices" "$APP_PATH/Contents/PlugIns" "$APP_PATH/Contents/Library/LoginItems" "$APP_PATH/Contents/Library/LaunchDaemons"; do
    [[ -d "$nested_dir" ]] || continue
    while IFS= read -r -d '' item; do
      [[ "$item" == "$helper_bin" ]] && continue
      codesign --force --sign "$identity" ${sign_args[@]+"${sign_args[@]}"} "$item"
    done < <(find "$nested_dir" -type f -perm -111 ! -name '*.plist' -print0 | sort -rz)
  done

  # 4. Main app bundle (never use --deep when signing; apply entitlements to main app only).
  local main_args=(${sign_args[@]+"${sign_args[@]}"})
  if [[ "${USE_HARDENED_RUNTIME:-0}" == "1" && -f "$APP_ENTITLEMENTS" ]]; then
    plutil -lint "$APP_ENTITLEMENTS" >/dev/null
    main_args+=(--entitlements "$APP_ENTITLEMENTS")
  fi
  codesign --force --sign "$identity" ${main_args[@]+"${main_args[@]}"} "$APP_PATH"
}

if [[ "$SIGN_IDENTITY" != "-" && -n "$SIGN_IDENTITY" ]]; then
  USE_HARDENED_RUNTIME=0
  EXTRA_SIGN_ARGS=()
  if [[ "$SIGN_IDENTITY" == Developer\ ID\ Application:* || "${DECKBAR_HARDENED_RUNTIME:-0}" == "1" ]]; then
    USE_HARDENED_RUNTIME=1
    EXTRA_SIGN_ARGS=(--options runtime --timestamp)
    echo "Signing inside-out with Developer ID / Hardened Runtime identity: $SIGN_IDENTITY (runtime + timestamp)"
  else
    echo "Signing inside-out with local identity: $SIGN_IDENTITY (no Hardened Runtime/timestamp for self-signed cert)"
  fi
  sign_inside_out "$SIGN_IDENTITY" ${EXTRA_SIGN_ARGS[@]+"${EXTRA_SIGN_ARGS[@]}"}
  HELPER_BIN="$APP_PATH/Contents/Library/LaunchDaemons/com.deckbar.power-helper"
  codesign --verify --deep --strict --verbose=2 "$APP_PATH"
  codesign --verify --strict --verbose=2 "$HELPER_BIN"
  APP_DR="$(codesign -d -r - "$APP_PATH" 2>&1)"
  HELPER_DR="$(codesign -d -r - "$HELPER_BIN" 2>&1)"
  if printf '%s\n' "$APP_DR" | grep -qi 'cdhash'; then
    echo "error: main app designated requirement unexpectedly depends on cdhash: $APP_DR" >&2
    exit 1
  fi
  if printf '%s\n' "$HELPER_DR" | grep -qi 'cdhash'; then
    echo "error: helper designated requirement unexpectedly depends on cdhash: $HELPER_DR" >&2
    exit 1
  fi
  HELPER_ID="$(codesign -dv --verbose=4 "$HELPER_BIN" 2>&1 | sed -n 's/^Identifier=//p' | head -1)"
  if [[ "$HELPER_ID" != "com.deckbar.power-helper" ]]; then
    echo "error: unexpected helper identifier '${HELPER_ID:-empty}' (expected com.deckbar.power-helper)" >&2
    exit 1
  fi
  if [[ "$SIGN_IDENTITY" == Developer\ ID\ Application:* ]]; then
    APP_TEAM_ID="$(codesign -dv --verbose=4 "$APP_PATH" 2>&1 | sed -n 's/^TeamIdentifier=//p' | head -1)"
    HELPER_TEAM_ID="$(codesign -dv --verbose=4 "$HELPER_BIN" 2>&1 | sed -n 's/^TeamIdentifier=//p' | head -1)"
    if [[ -z "$APP_TEAM_ID" || "$APP_TEAM_ID" == "not set" || "$APP_TEAM_ID" != "$HELPER_TEAM_ID" ]]; then
      echo "error: TeamIdentifier mismatch between app ('${APP_TEAM_ID:-empty}') and helper ('${HELPER_TEAM_ID:-empty}')" >&2
      exit 1
    fi
  fi
  echo "Built and signed $APP_PATH with identity: $SIGN_IDENTITY"
else
  echo "WARNING: DECKBAR_SIGN_IDENTITY is not set; falling back to ad-hoc signing."
  echo "WARNING: ad-hoc builds change identity every build, so Microphone/Accessibility permissions and Keychain tokens may need to be re-granted after each update."
  echo "WARNING: run scripts/setup-local-signing.sh for a persistent local identity, or configure a Developer ID certificate (see .github/workflows/release.yml)."
  codesign --force --identifier com.deckbar.power-helper --sign - "$APP_PATH/Contents/Library/LaunchDaemons/com.deckbar.power-helper"
  codesign --force --sign - "$APP_PATH"
  codesign --verify --deep --strict --verbose=2 "$APP_PATH"
  codesign --verify --strict --verbose=2 "$APP_PATH/Contents/Library/LaunchDaemons/com.deckbar.power-helper"
  echo "Built and ad-hoc signed $APP_PATH"
fi

ICNS_BYTES="$(wc -c < "$APP_PATH/Contents/Resources/AppIcon.icns" | tr -d ' ')"
APP_SIGNED_BYTES="$(wc -c < "$APP_PATH/Contents/MacOS/DeckBar" | tr -d ' ')"
HELPER_SIGNED_BYTES="$(wc -c < "$APP_PATH/Contents/Library/LaunchDaemons/com.deckbar.power-helper" | tr -d ' ')"
TOTAL_BUNDLE_BYTES="$(python3 -c 'import pathlib, sys; print(sum(p.stat().st_size for p in pathlib.Path(sys.argv[1]).rglob("*") if p.is_file() and not p.is_symlink()))' "$APP_PATH")"
echo "Bundle size summary ($APP_PATH):"
echo "  DeckBar:                  before_strip=${APP_BYTES_BEFORE_STRIP} after_strip=${APP_BYTES_AFTER_STRIP} signed=${APP_SIGNED_BYTES}"
echo "  com.deckbar.power-helper: before_strip=${HELPER_BYTES_BEFORE_STRIP} after_strip=${HELPER_BYTES_AFTER_STRIP} signed=${HELPER_SIGNED_BYTES}"
echo "  AppIcon.icns:             ${ICNS_BYTES}"
echo "  total_uncompressed_bytes: ${TOTAL_BUNDLE_BYTES}"
