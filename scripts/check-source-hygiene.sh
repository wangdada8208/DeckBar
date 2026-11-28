#!/bin/bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

if grep -RInE "cat >|<<'EOF'" Sources Tests >/dev/null 2>&1; then
  echo "error: shell heredoc text found inside Swift sources" >&2
  grep -RInE "cat >|<<'EOF'" Sources Tests >&2 || true
  exit 1
fi

while IFS= read -r file; do
  mac_import_line=$(grep -nE '^import (AppKit|SwiftUI|IOKit|ServiceManagement|UserNotifications|SQLite3)' "$file" | head -1 | cut -d: -f1 || true)
  if [[ -n "$mac_import_line" ]]; then
    guard_line=$(grep -n '^#if os(macOS)' "$file" | head -1 | cut -d: -f1 || true)
    if [[ -z "$guard_line" || "$mac_import_line" -lt "$guard_line" ]]; then
      echo "error: $file imports macOS-only frameworks before #if os(macOS)" >&2
      exit 1
    fi
  fi
done < <(find Sources/DeckBarMacOS -name '*.swift' -type f)

if grep -RInE 'TODO|FIXME' Sources Tests >/dev/null 2>&1; then
  echo "error: unresolved TODO or FIXME found" >&2
  grep -RInE 'TODO|FIXME' Sources Tests >&2 || true
  exit 1
fi

echo "source hygiene checks passed"
