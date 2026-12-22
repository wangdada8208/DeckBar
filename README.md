# DeckBar

A native macOS menu bar utility for display control, system telemetry, peripherals, clipboard history, sleep control, and AI coding quota monitoring. Built with Swift 6, one state owner, and protocol-based backends.

[中文说明](README_zh.md) · [Official Website](https://deckbar.wangdada8208.xyz/)

## Free vs Pro (¥30 One-Time Purchase)

DeckBar ships as a single unified build updated from the official website (`https://deckbar.wangdada8208.xyz/api/updates/latest.json`) — no GitHub token required.

| Feature | Free | Pro (¥30 lifetime) |
| --- | :---: | :---: |
| Menu bar telemetry (CPU / Memory / Battery) | Yes | Yes |
| Software dimming brightness overlay | Yes | Yes |
| Clipboard history (copy on click) | Latest 20 | Unlimited pins, large images, auto-paste |
| Bluetooth peripheral list & safe disk eject | Yes | Yes |
| Display sleep & idle sleep prevention | Yes | Yes |
| In-app one-click auto updates | Yes | Yes |
| AI coding quota aggregation & alerts (Claude Code / Codex / Cursor / Devin / Antigravity) | — | Yes |
| Universal Bluetooth headset high-stereo protection & 3-mode mic routing | — | Yes |
| USB-C / Thunderbolt speed & power bottleneck diagnostics | — | Yes |
| System process drilldown & safe termination | — | Yes |
| External display DDC/CI hardware brightness sync | — | Yes |
| Clamshell keep-awake helper | — | Yes |
| Smooth external mouse scrolling | — | Yes |

Pro licenses are verified completely offline using Ed25519 signatures (no activation server calls, no device fingerprinting, zero telemetry). Official signed builds can be downloaded from [deckbar.wangdada8208.xyz](https://deckbar.wangdada8208.xyz/#pricing).

## Source Builds vs Official Builds

This repository is MIT-licensed. Developers can compile DeckBar from source on macOS 14+ with Swift 6:

```sh
swift build -c release
swift test
scripts/build-app.sh
```

By default, official distribution builds enforce Pro feature gating until a valid `DECKBAR-PRO-...` license key is activated in Settings. Developers building from source can opt out explicitly by running with `DECKBAR_SOURCE_BUILD=1`. Prebuilt DMG/ZIP binaries are **not** published on GitHub Releases; official builds are distributed exclusively via the website.

## Privacy & Zero Telemetry

- No analytics, crash reporters, or third-party telemetry SDKs.
- Ed25519 license verification runs 100% locally.
- License keys are stored locally in `~/Library/Application Support/DeckBar/license.key` (`0600` inside a `0700` directory).
- DeckBar never sends clipboard contents, process lists, or credentials to any remote server.

## Build and Test on Linux

`DeckBarCore` has zero AppKit or IOKit dependencies and includes a pure Swift RFC 8032 Ed25519 verifier for cross-platform testing.

Run `scripts/install-hooks.sh` once after cloning to enable the tracked `.githooks/pre-commit` hygiene hook automatically on every commit:

```sh
scripts/install-hooks.sh
bash scripts/check-source-hygiene.sh
swift test -c release
```

## Repository Layout

```text
Sources/DeckBarCore      Portable domain logic, Ed25519 licensing, update feed, state coordinator
Sources/DeckBarMacOS     macOS backends and SwiftUI menu bar interface
Sources/DeckBar          Executable entry point
Tests/DeckBarCoreTests   Cross-platform unit tests and macOS UI/fitting-size validation
scripts/build-app.sh     macOS .app bundle assembler
verification/            TLA+ formal specifications and TLC runner
```

## License

[MIT](LICENSE) — Copyright (c) 2026 DeckBar contributors. Third-party attributions are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
