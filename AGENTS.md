# DeckBar Contributor & Agent Guide

DeckBar is a Swift 6 macOS menu bar utility built with Swift Package Manager (`Package.swift`) and zero external package dependencies.

## Repository Layout

- `Sources/DeckBarCore`: Portable domain logic tested on both Linux and macOS.
- `Sources/DeckBarMacOS`: macOS backends and SwiftUI interface (macOS-only imports must sit behind `#if os(macOS)`).
- `Sources/DeckBar`: Main executable entry point.
- `Sources/DeckBarPowerHelper`: Privileged power helper executable.
- `Tests/DeckBarCoreTests`: Unit tests (`DeckBarCore` and `DeckBarMacOS`).
- `scripts/check-source-hygiene.sh`: Static hygiene checks run in CI on Linux and macOS.
- `scripts/install-hooks.sh`: Configures the tracked `.githooks/pre-commit` hygiene hook.
- `scripts/build-app.sh`: macOS-only release build and `dist/DeckBar.app` bundle assembler.

## Local Hook Setup

Run once after cloning to enable the tracked pre-commit hook (`.githooks/pre-commit`):

```sh
scripts/install-hooks.sh
```

This sets `git config core.hooksPath .githooks` and runs `bash scripts/check-source-hygiene.sh` (plus `shellcheck` on staged `*.sh` files if installed).

## Local Verification Commands

Run these commands from the repository root to mirror `.github/workflows/ci.yml`:

### 1. Source hygiene check (Linux & macOS)

```sh
bash scripts/check-source-hygiene.sh
```

Verifies that:
- No shell heredoc text appears inside `Sources/` or `Tests/`.
- macOS-only framework imports in `Sources/DeckBarMacOS` are guarded by `#if os(macOS)`.
- No unresolved `TODO` or `FIXME` markers exist in `Sources/` or `Tests/`.

### 2. Unit tests (Linux & macOS)

```sh
swift test
```

On official-distribution verification:

```sh
swift test -Xswiftc -DDECKBAR_OFFICIAL_DISTRIBUTION --filter testSourceBuildBypassEnvironmentPrecedence
```

### 3. macOS app bundle assembly & verification (macOS only)

```sh
swift build
swift test
scripts/build-app.sh
test -x dist/DeckBar.app/Contents/MacOS/DeckBar
plutil -lint dist/DeckBar.app/Contents/Info.plist
```

### 4. TLA+ formal invariant verification (Linux/macOS with Java 21)

DeckBar maintains 10 TLA+ models and 31 bounded safety invariants in `verification/tla/`:

```sh
TLA2TOOLS_JAR="${TMPDIR:-/tmp}/tla2tools/tla2tools.jar" verification/run-tlc.sh
```

Expected SHA-256 for `tla2tools.jar` (`v1.7.4`): `936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88`. See `.agents/skills/verify-deckbar-invariants/SKILL.md` for details.
