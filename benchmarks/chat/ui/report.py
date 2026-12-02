"""Summarize both measurement blocks. Never print probe IDs or message data."""
import json
import statistics
import sys
from pathlib import Path


def probe_durations(folder):
    pairs = {"chat.first_snapshot": "chat.open", "send.row": "send.tap"}
    starts = {}
    samples = {point: [] for point in pairs}
    for name in ("atum-probe.1.jsonl", "atum-probe.jsonl"):
        path = folder / name
        if not path.exists():
            continue
        for line in path.read_text().splitlines():
            record = json.loads(line)
            point, identity, ms = record["point"], record.get("id"), record["uptimeMs"]
            if point in pairs.values():
                key = (point, identity)
                if key in starts:
                    raise ValueError(f"ambiguous {point} start")
                starts[key] = ms
            elif point in pairs:
                start = starts.pop((pairs[point], identity), None)
                if start is None or start > ms:
                    raise ValueError(f"unpaired {point} publication")
                samples[point].append(ms - start)
    for point, values in samples.items():
        if len(values) != 3:
            raise ValueError(f"expected three {point} samples, got {len(values)}")
    return {(point, "ms"): values for point, values in samples.items()}


def measurements(folder):
    samples = probe_durations(folder)
    tests = set()
    for test in json.loads((folder / "metrics.json").read_text()):
        for run in test["testRuns"]:
            for metric in run["metrics"]:
                values = metric["measurements"]
                if values:
                    name = test["testIdentifier"]
                    tests.add(name)
                    key = (f'{name} {metric["displayName"]}', metric["unitOfMeasurement"])
                    samples.setdefault(key, []).extend(values)
    for required in ("testRosterLaunch", "testTranscriptScroll", "testPhotoViewerZoom"):
        if not any(required in name for name in tests):
            raise ValueError(f"no XCTest metric recorded for {required}")
    return samples


if __name__ == "__main__":
    variant, early, late = sys.argv[1:]
    first, second = measurements(Path(early)), measurements(Path(late))
    if first.keys() != second.keys():
        raise SystemExit(f"{variant}: the two blocks reported different metrics")
    for (name, unit), a in first.items():
        b = second[name, unit]
        print(variant, name, statistics.median(a + b), unit, f"n={len(a) + len(b)}",
              "block medians", statistics.median(a), statistics.median(b))
    for test in ("testTranscriptScroll", "testPhotoViewerZoom"):
        if not any(test in name and "hitch" in name.lower() for name, _ in first):
            print(variant, test, "XCTest returned no hitch measurement")
