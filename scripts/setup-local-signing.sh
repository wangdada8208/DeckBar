#!/bin/bash
# Create (or reuse) a persistent local self-signed Code Signing certificate
# so local DeckBar builds keep a stable designated requirement across rebuilds.
# This stabilises TCC (Bluetooth / Microphone / Accessibility) grants and
# Keychain ACLs on THIS Mac. It does NOT make the app distributable: other
# Macs will not trust this certificate. For distribution, use a Developer ID.
#
# Safety: this script never deletes, replaces, or modifies existing
# certificates/private keys. If a code-signing identity with the chosen name
# already exists, it is reused and no new certificate is created.
set -euo pipefail

NAME="${1:-DeckBar Local Signing}"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: setup-local-signing.sh must run on macOS" >&2
  exit 1
fi

# Reuse an existing identity if present (never disturb user certificates).
if security find-identity -v -p codesigning 2>/dev/null | grep -qF "\"$NAME\""; then
  echo "Existing code-signing identity found: $NAME"
  echo "Reusing it; no changes made to your keychain."
else
  echo "No code-signing identity named \"$NAME\" found."
  echo "Creating a self-signed Code Signing certificate in your login keychain..."
  echo "Keychain Access will open. Create a certificate with:"
  echo "  Name:              $NAME"
  echo "  Identity Type:     Self-Signed Root"
  echo "  Certificate Type:  Code Signing"
  echo "  Trust:             Code Signing -> Always Trust"
  echo "Then re-run this script to confirm the identity is usable."
  if command -v open >/dev/null 2>&1; then
    open -a "Keychain Access" >/dev/null 2>&1 || true
  fi
  exit 0
fi

# Verify the identity really can sign (dry-run against /bin/true copy).
TMP_BIN="$(mktemp -t deckbar-sign-test.XXXXXX)"
trap 'rm -f "$TMP_BIN"' EXIT
cp /bin/true "$TMP_BIN" 2>/dev/null || printf 'x' > "$TMP_BIN"
if codesign --force --sign "$NAME" "$TMP_BIN" >/dev/null 2>&1; then
  echo "Verified: identity \"$NAME\" can sign."
else
  echo "error: identity \"$NAME\" exists but cannot sign." >&2
  echo "Open Keychain Access > $NAME > Trust and set 'Code Signing' to 'Always Trust', then re-run." >&2
  exit 1
fi

echo ""
echo "Use this identity for DeckBar builds:"
echo "  export DECKBAR_SIGN_IDENTITY=\"$NAME\""
echo "  bash scripts/build-app.sh"
echo ""
echo "Tip: persist it in your shell profile, e.g.:"
echo "  echo 'export DECKBAR_SIGN_IDENTITY=\"$NAME\"' >> ~/.zshrc"
echo ""
echo "Note: a local self-signed identity stabilises permissions on this Mac"
echo "only. Public releases still need an Apple Developer ID certificate."
