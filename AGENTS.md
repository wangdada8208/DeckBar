# AGENTS.md

Instructions for contributors and coding agents working in the DeckBar repository.

## Local CI Checks

Run these checks from the repository root to mirror `.github/workflows/ci.yml`.

### 1. Source Hygiene

Checks for disallowed shell heredocs in Swift sources, unguarded macOS-only imports in `Sources/DeckBarMacOS`, and unresolved `TODO`/`FIXME` markers:

```sh
scripts/check-source-hygiene.sh
```

### 2. Swift Build and Tests

- **Linux (`DeckBarCore` cross-platform tests, Swift 6.0.3 in CI):**

  ```sh
  swift test
  ```

- **macOS (full build, tests, and app bundle assembly):**

  ```sh
  swift build
  swift test
  scripts/build-app.sh
  ```

### 3. TLA+ Formal Invariant Verification

DeckBar maintains 10 TLA+ models and 31 bounded safety invariants in `verification/tla/`. CI runs the default bounded check on every pull request and push to `main` or `feat/v1-core`.

- **Runtime requirement:** Java 21
- **TLC artifact:** Official TLA+ Toolbox `v1.7.4` `tla2tools.jar`
- **Expected SHA-256:** `936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88`
- **Do not commit `tla2tools.jar`** to the repository; store it outside the working tree and pass its path via `TLA2TOOLS_JAR`.

Download and verify `tla2tools.jar`:

```sh
mkdir -p "${TMPDIR:-/tmp}/tla2tools"
curl -fsSL \
  "https://github.com/tlaplus/tlaplus/releases/download/v1.7.4/tla2tools.jar" \
  -o "${TMPDIR:-/tmp}/tla2tools/tla2tools.jar"

# Verify SHA-256 on Linux:
printf '%s  %s\n' \
  "936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88" \
  "${TMPDIR:-/tmp}/tla2tools/tla2tools.jar" | sha256sum -c -

# Verify SHA-256 on macOS:
printf '%s  %s\n' \
  "936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88" \
  "${TMPDIR:-/tmp}/tla2tools/tla2tools.jar" | shasum -a 256 -c -
```

Run all 31 bounded safety invariants (the exact check run in CI):

```sh
TLA2TOOLS_JAR="${TMPDIR:-/tmp}/tla2tools/tla2tools.jar" verification/run-tlc.sh
```

Exit codes:
- `0`: all checked invariants passed.
- `1`: an invariant violation was found.
- `2`: tool, checksum, or configuration error (for example, missing `TLA2TOOLS_JAR`).

Optional local-only modes (not run in CI):

```sh
# Check a single model or invariant:
TLA2TOOLS_JAR="${TMPDIR:-/tmp}/tla2tools/tla2tools.jar" verification/run-tlc.sh Updater InterruptedHelperLeavesTarget

# Run mutation checks (requires Python 3):
TLA2TOOLS_JAR="${TMPDIR:-/tmp}/tla2tools/tla2tools.jar" verification/run-tlc.sh --mutations

# Run retained diagnostic checks (expected to exit 1 with known counterexamples):
TLA2TOOLS_JAR="${TMPDIR:-/tmp}/tla2tools/tla2tools.jar" verification/run-tlc.sh --diagnostics
```

See `.agents/skills/verify-deckbar-invariants/SKILL.md` for full model-to-source mappings and trace maintenance guidance.
