# DeckBar

DeckBar is a native macOS menu bar app for display control, system telemetry, and sleep control. V1 uses one process, one state owner, and protocol-based backends.

[中文说明](README_zh.md)

## Integrated v1.0 scope

- Built-in and external display brightness.
- DDC/CI brightness, contrast, volume, and mute packets for Apple Silicon external displays.
- Software dimming when hardware DDC is not available.
- One-click display sleep while the system keeps running.
- Timed or indefinite idle sleep prevention.
- CPU, memory, disk, network, temperature, fan, and power telemetry.
- USB-C and Thunderbolt port inspection with current negotiated speed, power, display alt-mode, and bottleneck warnings.
- Clamshell sleep control through a privileged helper, with battery, temperature, watchdog, and app-exit restoration.
- Local quota monitoring for Claude Code, Codex, Antigravity / Gemini, Devin, and Cursor.
- DeckBar does not show invented data for unavailable hardware or unavailable providers.

## Repository layout

```text
Sources/DeckBarCore      Portable domain logic and state coordinator
Sources/DeckBarMacOS     macOS backends and menu bar UI
Sources/DeckBar          Executable entry point
Tests/DeckBarCoreTests   Linux-compatible unit tests
scripts/build-app.sh     macOS app bundle assembler
docs/DESIGN.md           Product and architecture design
```

`DeckBarCore` has no AppKit or IOKit dependency. It builds and tests on Linux. macOS-only code is behind `#if os(macOS)`.

## Build and test on Linux

Install Swift 6.0.3 or newer, then run:

```sh
swift build
swift test
```

## Build the app on macOS

Use macOS 14 or newer and Swift 6 or newer:

```sh
swift build
swift test
scripts/build-app.sh
```

The script writes `dist/DeckBar.app`. The bundle ID is `com.wangdada8208.deckbar`.

## Hardware boundaries

USB-C inspection reports the currently negotiated hardware state. It does not infer a cable or device maximum that the current connection did not negotiate.

DDC/CI support depends on the display and the connection. If a display does not answer DDC/CI, DeckBar uses a dimming overlay for brightness control. The overlay ignores mouse events and disappears when the app exits.

The external-only display mode blacks out the built-in panel only when an external display is online. When the external display disappears, DeckBar restores the built-in panel.

Sleep prevention uses `IOPMAssertionCreateWithName`. It prevents idle system sleep. Clamshell control uses the optional `DeckBarPowerHelper` launch daemon. macOS must approve that helper before lid-close sleep can be disabled. The helper restores normal sleep when the lease expires, safety limits trigger, or the app exits.

Sensor support varies by Mac model. DeckBar returns no value for an unavailable sensor instead of failing the telemetry snapshot.
