#!/bin/bash
set -euo pipefail

APP_BUNDLE="${1:-dist/DeckBar.app}"
APP_BIN="${APP_BUNDLE}/Contents/MacOS/DeckBar"
HELPER_BIN="${APP_BUNDLE}/Contents/Library/LaunchDaemons/com.deckbar.power-helper"
HELPER_PLIST="${APP_BUNDLE}/Contents/Library/LaunchDaemons/com.deckbar.power-helper.plist"
ICNS_FILE="${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
WORK_DIR="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"

test -x "$APP_BIN"
test -x "$HELPER_BIN"
plutil -lint "${APP_BUNDLE}/Contents/Info.plist"
plutil -lint "$HELPER_PLIST"

echo "=== AppIcon.icns round-trip & NSImage decode check ==="
ROUNDTRIP_ICONSET="${WORK_DIR}/AppIcon-roundtrip.iconset"
rm -rf "$ROUNDTRIP_ICONSET"
iconutil -c iconset "$ICNS_FILE" -o "$ROUNDTRIP_ICONSET"
ROUNDTRIP_COUNT="$(find "$ROUNDTRIP_ICONSET" -name '*.png' | wc -l | tr -d ' ')"
echo "iconutil round-trip extracted ${ROUNDTRIP_COUNT} PNG slices"
test "$ROUNDTRIP_COUNT" -ge 10
rm -rf "$ROUNDTRIP_ICONSET"

swift -e '
import AppKit
let path = CommandLine.arguments[1]
guard let img = NSImage(contentsOfFile: path) else { fatalError("NSImage failed to load \(path)") }
precondition(img.representations.count >= 8, "Expected >=8 representations, got \(img.representations.count)")
for rep in img.representations {
    guard let cg = rep.cgImage(forProposedRect: nil, context: nil, hints: nil), cg.width > 0, cg.height > 0 else {
        fatalError("Failed to decode CGImage for representation \(rep)")
    }
}
print("NSImage/CGImage verified \(img.representations.count) representations in \(path)")
' "$ICNS_FILE"

echo "=== com.deckbar.power-helper linked libraries ==="
HELPER_LIBS="$(otool -L "$HELPER_BIN")"
printf '%s\n' "$HELPER_LIBS"
if printf '%s\n' "$HELPER_LIBS" | grep -E 'AppKit|SwiftUI'; then
  echo "error: com.deckbar.power-helper must not link AppKit or SwiftUI" >&2
  exit 1
fi

echo "=== XPC protocol metadata check ==="
strings "$HELPER_BIN" | grep -F 'DeckBarClamshellHelperProtocol' >/dev/null
strings "$APP_BIN" | grep -F 'DeckBarClamshellHelperProtocol' >/dev/null
echo "DeckBarClamshellHelperProtocol present in both DeckBar and com.deckbar.power-helper"

echo "=== Bundle & ZIP byte measurements ==="
CI_ZIP="${WORK_DIR}/DeckBar-ci.zip"
rm -f "$CI_ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$CI_ZIP"
APP_BYTES="$(wc -c < "$APP_BIN" | tr -d ' ')"
HELPER_BYTES="$(wc -c < "$HELPER_BIN" | tr -d ' ')"
ICNS_BYTES="$(wc -c < "$ICNS_FILE" | tr -d ' ')"
TOTAL_BYTES="$(python3 -c 'import pathlib, sys; print(sum(p.stat().st_size for p in pathlib.Path(sys.argv[1]).rglob("*") if p.is_file() and not p.is_symlink()))' "$APP_BUNDLE")"
ZIP_BYTES="$(wc -c < "$CI_ZIP" | tr -d ' ')"
rm -f "$CI_ZIP"
echo "DeckBar_bytes=$APP_BYTES"
echo "power_helper_bytes=$HELPER_BYTES"
echo "AppIcon_icns_bytes=$ICNS_BYTES"
echo "total_uncompressed_bytes=$TOTAL_BYTES"
echo "zip_bytes=$ZIP_BYTES"
