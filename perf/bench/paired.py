#!/usr/bin/env python3
"""Pair optimized XCTest fixtures against an archived baseline on the same host."""
import csv
import math
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FIXTURE = Path("Tests/DeckBarCoreTests/PerformanceRatchetTests.swift")
FILTER = "PerformanceRatchetTests.(testHotPaths|testBrightnessRespondsWhileUSBAndQuotaAreCollecting)"


def run(package, *args):
    return subprocess.check_output(
        ["swift", "test", "--package-path", package, "-c", "release", "--filter", FILTER, *args],
        text=True,
    )


def main():
    baseline, rounds = sys.argv[1], int(sys.argv[2])
    with tempfile.TemporaryDirectory(prefix="deckbar-paired-") as directory:
        archive = subprocess.check_output(["git", "-C", ROOT, "archive", baseline])
        subprocess.run(["tar", "-x", "-C", directory], input=archive, check=True)
        (Path(directory) / FIXTURE).write_bytes((ROOT / FIXTURE).read_bytes())
        run(directory, "-Xswiftc", "-DDECKBAR_BASELINE")
        run(ROOT, "-Xswiftc", "-DDECKBAR_BASELINE")
        rows = []
        writer = csv.writer(sys.stdout)
        writer.writerow(["round", "version", "path", "milliseconds", "checksum"])
        for iteration in range(1, rounds + 1):
            pair = (("before", directory), ("after", ROOT))
            for version, package in pair if iteration % 2 else reversed(pair):
                output = run(package, "--skip-build")
                results = re.findall(r"^PERF (\S+) ([\d.]+) (\d+)$", output, re.MULTILINE)
                if len(results) != 5:
                    raise RuntimeError(output)
                for path, elapsed, checksum in results:
                    row = (iteration, version, path, float(elapsed), int(checksum))
                    rows.append(row)
                    writer.writerow(row)
        print("path,version,p50_ms,p75_ms,p95_ms,min_ms,max_ms", file=sys.stderr)
        for path in sorted({row[2] for row in rows}):
            for version in ("before", "after"):
                values = sorted(row[3] for row in rows if (row[1], row[2]) == (version, path))
                quantiles = [values[math.ceil(p * len(values)) - 1] for p in (0.50, 0.75, 0.95)]
                print(path, version, *quantiles, values[0], values[-1], sep=",", file=sys.stderr)


if __name__ == "__main__":
    main()
