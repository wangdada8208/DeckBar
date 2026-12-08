#!/usr/bin/env python3
"""Build archived sources with identical macOS probes and alternate AB/BA runs."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[2]
PROBES = ROOT / "perf/bench"
FILTER = "PowerMeasurementTests/testMeasure"
BASELINE = "05f821cd2836f31f2ce3f3c5298fbea89e901ac0"

# Insert counters into copies only. Any missing anchor fails the measurement.
ANCHORS = {
    "Telemetry/MacTelemetryBackend.swift": [
        ("func captureSnapshot(using profile: TelemetryRateProfile) async throws -> SystemSnapshot {", "telemetry"),
    ],
    "Power/MacPowerBackend.swift": [
        ("func batteryStatus() async throws -> BatteryStatus {", "power"),
    ],
    "Clipboard/MacClipboardMonitor.swift": [
        ("let currentCount = pasteboard.changeCount\n        guard", "clipboard"),
        ("try JSONEncoder().encode(entries).write(to: file, options: .atomic)", "historyWrite"),
    ],
    "UI/MenuBarStatusView.swift": [
        ("guard newSnapshot != snapshot else { return false }", "statusApply"),
        ("snapshot = newSnapshot", "statusChange"),
        ("override func draw(_ dirtyRect: NSRect) {", "statusDraw"),
    ],
    "Telemetry/MacProcessInspector.swift": [
        ("let processReadStart = ContinuousClock.now", "processScan"),
        ("try process.run()", "nettopLaunch"),
    ],
    "MacCommandRunner.swift": [
        ("do { try process.run() } catch { throw CommandFailure.launchFailed }", "commandLaunch"),
    ],
}


def instrument(package):
    macos = package / "Sources/DeckBarMacOS"
    for name, anchors in ANCHORS.items():
        path = macos / name
        source = path.read_text()
        for anchor, metric in anchors:
            if metric == "telemetry" and "demand: TelemetryDemand) async throws" in source:
                anchor = anchor.replace("profile: TelemetryRateProfile)", "profile: TelemetryRateProfile, demand: TelemetryDemand)")
            if metric == "processScan" and anchor not in source:
                anchor = "let processRead = Self.readAllProcesses(currentUID: currentUID)"
            if source.count(anchor) != 1:
                raise RuntimeError(f"Expected one {metric} anchor in {path}")
            probe = f'PowerMeasurementCounters.increment("{metric}")'
            if anchor.endswith("{"):
                position = source.index(anchor) + len(anchor)
                source = source[:position] + f"\n        {probe}" + source[position:]
            elif metric in ("historyWrite", "nettopLaunch", "commandLaunch"):
                position = source.index(anchor) + len(anchor)
                source = source[:position] + f"\n            {probe}" + source[position:]
            else:
                source = source.replace(anchor, f"{probe}\n        {anchor}", 1)
        path.write_text(source)
    for name, destination in (
        ("PowerMeasurementCounters.swift", macos),
        ("PowerMeasurementTests.swift", package / "Tests/DeckBarCoreTests"),
    ):
        (destination / name).write_bytes((PROBES / name).read_bytes())
    model = macos / "UI/DeckBarAppModel.swift"
    original = "return process.isLowPowerModeEnabled ||"
    source = model.read_text()
    if original in source:
        model.write_text(source.replace(original, "return PowerMeasurementCounters.simulatedLowPower || process.isLowPowerModeEnabled ||", 1))


def prepare(parent, ref, label):
    package = parent / label
    package.mkdir()
    with subprocess.Popen(["git", "-C", ROOT, "archive", ref], stdout=subprocess.PIPE) as archive:
        subprocess.run(["tar", "-x", "-C", package], stdin=archive.stdout, check=True)
        if archive.wait():
            raise RuntimeError(f"git archive failed for {ref}")
    instrument(package)
    subprocess.run(
        ["swift", "test", "list", "--package-path", package, "-c", "release"],
        stdout=sys.stderr, check=True,
    )
    return package


def measure(package, label, iteration, scenario):
    environment = os.environ | {"DECKBAR_MEASUREMENT_SCENARIO": scenario}
    result = subprocess.run(
        ["swift", "test", "--skip-build", "--package-path", package, "-c", "release", "--filter", FILTER],
        env=environment, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
    )
    print(result.stdout, file=sys.stderr, end="")
    result.check_returncode()
    observations = re.findall(r"^DECKBAR_MEASUREMENT (.+)$", result.stdout, re.MULTILINE)
    if len(observations) != 1:
        raise RuntimeError(f"Expected one observation for {label} {scenario}")
    print(json.dumps({"side": label, "round": iteration, "scenario": scenario} | json.loads(observations[0])), flush=True)


def main():
    mode = sys.argv[1]
    if mode not in ("baseline", "paired"):
        raise ValueError(f"Unknown mode {mode}")
    head = subprocess.check_output(["git", "-C", ROOT, "rev-parse", "HEAD"], text=True).strip()
    scenarios = ("idle", "menu", "sleep-notification", "low-power-notification", "network-detail")
    print(json.dumps({"baseline": BASELINE, "candidate": head if mode == "paired" else None,
                      "host": list(os.uname()), "mode": mode}), flush=True)
    with tempfile.TemporaryDirectory(prefix="deckbar-power-") as directory:
        parent = Path(directory)
        pair = [("before", prepare(parent, BASELINE, "before"))]
        if mode == "paired":
            pair.append(("after", prepare(parent, head, "after")))
        for iteration in range(1, (6 if mode == "paired" else 2)):
            for scenario in scenarios:
                for label, package in pair if iteration % 2 else reversed(pair):
                    measure(package, label, iteration, scenario)


if __name__ == "__main__":
    main()
