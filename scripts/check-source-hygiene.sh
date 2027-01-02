#!/bin/bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

# 1. No shell heredoc text inside Swift sources (any common spelling).
if grep -RInE "cat[[:space:]]*>|cat[[:space:]]*>>|<<-?['\"]?(EOF|PLIST|HELPERPLIST)['\"]?|<<'EOF'|<<\"EOF\"" Sources Tests >/dev/null 2>&1; then
  echo "error: shell heredoc text found inside Swift sources" >&2
  grep -RInE "cat[[:space:]]*>|cat[[:space:]]*>>|<<-?['\"]?(EOF|PLIST|HELPERPLIST)['\"]?|<<'EOF'|<<\"EOF\"" Sources Tests >&2 || true
  exit 1
fi

# 2. macOS-only imports in DeckBarMacOS must sit behind #if os(macOS).
#    Every mac-only import must appear after the FIRST "#if os(macOS)" guard
#    (files whose first lines are conditional already-established split
#    patterns, e.g. a protocol stub before the guard, keep working as long
#    as no mac-only import precedes the guard).
MAC_ONLY='AppKit|SwiftUI|IOKit|ServiceManagement|UserNotifications|SQLite3|Security|ApplicationServices|AVFoundation|AudioToolbox|Carbon\.HIToolbox|CoreAudio|CoreBluetooth|DiskArbitration|IOBluetooth|LocalAuthentication|Network|QuartzCore|ImageIO|CryptoKit|CoreGraphics|CoreServices|notify|Darwin|CoreFoundation|os'
while IFS= read -r file; do
  guard_line=$(grep -n '^#if os(macOS)' "$file" | head -1 | cut -d: -f1 || true)
  while IFS= read -r import_line; do
    [[ -z "$import_line" ]] && continue
    first_import_line="${import_line%%:*}"
    if [[ -z "$guard_line" || "$first_import_line" -lt "$guard_line" ]]; then
      echo "error: $file imports macOS-only frameworks before #if os(macOS) (line $first_import_line)" >&2
      exit 1
    fi
  done < <(grep -nE "^import (${MAC_ONLY})(\.|$)" "$file" || true)
done < <(find Sources/DeckBarMacOS Sources/DeckBarPowerHelperCore -name '*.swift' -type f)

# 3. No unresolved TODO/FIXME marker (case-insensitive).
if grep -RIniE '\b(TODO|FIXME)\b' Sources Tests >/dev/null 2>&1; then
  echo "error: unresolved TODO or FIXME found" >&2
  grep -RIniE '\b(TODO|FIXME)\b' Sources Tests >&2 || true
  exit 1
fi

echo "source hygiene checks passed"
