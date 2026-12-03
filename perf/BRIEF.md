# DeckBar v0.5.0 performance brief

- Startup is usable when the status item can receive a click and available display cards accept input. Built-in controls can appear before external monitor capability probes finish.
- Popover opening starts at the status-item click and ends when the selected tab accepts input. The build prewarms the host and schedules selected-tab refreshes after opening.
- Slider response starts on submission and ends when the card shows the requested level. Hardware completion is a separate event. The ratchet requires the final normalized value `1.0` and at most five hardware calls per 50 input events.
- Telemetry has separate counters for display-state invalidations and status-bar title updates on stable text. Both budgets are zero across 20 refreshes. Real WindowServer GPU duration, display enumeration, and end-to-end popover latency require a physical Mac.
- Preserve display controls, sleep policies, USB-C and quota inspection, updates, and the Liquid Glass styling on primary interactions. Release after checks succeed. Roll back through a follow-up release or reinstall v0.4.0.
