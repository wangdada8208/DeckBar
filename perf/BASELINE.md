# Baseline inspection

Baseline commit `f8f8b80`. The old model sends four state/history notifications for a normal telemetry publication with valid memory totals. Its menu-bar subscriber rebuilds and assigns its attributed title on each notification, and remeasures width while unpinned. The display tab subscribes to the same model.

Initial display, power, port, quota, and telemetry operations are serial at the app-model level. The coordinator already yields while async USB-C and provider operations run. DDC reads run on the display backend actor and each successful probe has a 45 ms reply delay. HID recreates and rematches the client while the SMC reader already keeps its connection. The old app applies a SwiftUI height animation and an AppKit resize animation.

The portable benchmark runs optimized builds on one host in alternating order. The same Swift fixture checks that output checksums and successful write counts agree. Run `python3 perf/bench/paired.py f8f8b80 12` to emit raw observations and nearest-rank quantiles.
