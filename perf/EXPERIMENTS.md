# Performance experiments

| Path | Change | Evidence |
| --- | --- | --- |
| Startup | Run display, telemetry, power, USB-C, and quota independently. Populate native cards before external DDC capability probes. | Source ordering and the overlap ratchet. Physical startup timing remains unmeasured. |
| Display | Apply the latest value immediately to the observed card. Allow one hardware write and one pending value per control. Serialize DDC transactions on a dedicated queue. | Controlled 50-event drag with a 20 ms backend, checking call count and exact final value. |
| Observation | Publish one telemetry presentation. Keep display card identity and avoid assigning unchanged titles. | 20 stable telemetry fixtures and macOS Observation tracking. |
| Effects | Give static cards and badges a translucent fill and highlight stroke. Keep native glass on header controls, shortcuts, and the active tab. | Layer placement in source and macOS hosted layout checks. GPU frame timing remains unmeasured. |
| Telemetry | Reuse hardware metadata and sensor handles. Cache disk capacity for 15 seconds and gate expensive sensors by presentation and power safety. | Cadence policy tests and cache boundaries in source. |
| Hot helpers | Build rounded menu decimals directly. Revert the CPU indexing experiment after p75 rose, and revert the ASCII parser experiment after p75 barely moved and tail latency increased. | Paired release benchmark and unchanged result checksums. |
