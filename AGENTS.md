# DeckBar Contributor & Agent Guide

DeckBar is a Swift 6 macOS menu bar utility built with Swift Package Manager (`Package.swift`) and zero external package dependencies.

## Repository Layout

- `Sources/DeckBarCore`: Portable domain logic tested on both Linux and macOS.
- `Sources/DeckBarMacOS`: macOS backends and SwiftUI interface (macOS-only imports must sit behind `#if os(macOS)`).
- `Sources/DeckBar`: Main executable entry point.
- `Sources/DeckBarPowerHelper`: Privileged power helper executable.
- `Tests/DeckBarCoreTests`: Unit tests (`DeckBarCore` and `DeckBarMacOS`).
- `scripts/check-source-hygiene.sh`: Static hygiene checks run in CI on Linux and macOS.
- `scripts/build-app.sh`: macOS-only release build and `dist/DeckBar.app` bundle assembler.

## Local Verification Commands

Run these commands from the repository root to mirror `.github/workflows/ci.yml`:

### 1. Source hygiene check (Linux & macOS)

```sh
scripts/check-source-hygiene.sh
```

Verifies that:
- No shell heredoc text appears inside `Sources/` or `Tests/`.
- macOS-only framework imports in `Sources/DeckBarMacOS` are guarded by `#if os(macOS)`.
- No unresolved `TODO` or `FIXME` markers exist in `Sources/` or `Tests/`.

### 2. Unit tests (Linux & macOS)

```sh
swift test
```

Compiles all debug targets and runs the `DeckBarCoreTests` suite.

### 3. macOS app bundle assembly & verification (macOS only)

```sh
scripts/build-app.sh
test -x dist/DeckBar.app/Contents/MacOS/DeckBar
plutil -lint dist/DeckBar.app/Contents/Info.plist
```

`scripts/build-app.sh` builds both `DeckBar` and `DeckBarPowerHelper` in release mode into `.build/` and assembles a fresh `dist/DeckBar.app` bundle.

## Build Artifacts

- `.build/` holds SwiftPM incremental build artifacts (cached in CI per OS and Swift toolchain version).
- `dist/` holds assembled `.app` bundles (excluded from CI caching and git).
