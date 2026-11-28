#!/bin/bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

if grep -RInE "cat >|<<'EOF'" Sources Tests >/dev/null 2>&1; then
  echo "error: shell heredoc text found inside Swift sources" >&2
  grep -RInE "cat >|<<'EOF'" Sources Tests >&2 || true
  exit 1
fi

while IFS= read -r file; do
  if [[ "$(head -n 1 "$file")" != "#if os(macOS)" ]]; then
    echo "error: $file must start with #if os(macOS)" >&2
    exit 1
  fi
done < <(find Sources/DeckBarMacOS -name '*.swift' -type f)

if grep -RInE 'TODO|FIXME' Sources Tests >/dev/null 2>&1; then
  echo "error: unresolved TODO or FIXME found" >&2
  grep -RInE 'TODO|FIXME' Sources Tests >&2 || true
  exit 1
fi

echo "source hygiene checks passed"
