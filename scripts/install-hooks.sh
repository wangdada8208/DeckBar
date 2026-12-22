#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(git -C "$SCRIPT_DIR/.." rev-parse --show-toplevel)"

cd "$REPO_ROOT"

git config core.hooksPath .githooks
chmod +x .githooks/pre-commit

ACTIVE_HOOKS_PATH="$(git config --get core.hooksPath)"
echo "Configured core.hooksPath: $ACTIVE_HOOKS_PATH"
