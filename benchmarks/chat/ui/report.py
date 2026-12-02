"""Print aggregate timings, without publishing probe identifiers or app data."""
import json
import statistics
import sys
from pathlib import Path

variant, metrics_path, cache_path = sys.argv[1:]
observed = set()
for test in json.loads(Path(metrics_path).read_text()):
    for run in test["testRuns"]:
        for metric in run["metrics"]:
            values = metric["measurements"]
            if values:
                observed.add(test["testIdentifier"])
                print(variant, test["testIdentifier"], metric["displayName"], statistics.median(values),
                      metric["unitOfMeasurement"], f"n={len(values)}")

for required in ("testRosterLaunch", "testTranscriptScroll"):
    if not any(required in name for name in observed):
        raise SystemExit(f"{variant}: no XCTest metric recorded for {required}")

pairs = {"chat.first_snapshot": "chat.open", "send.row": "send.tap"}
starts = {}
samples = {key: [] for key in pairs}
for name in ("atum-probe.1.jsonl", "atum-probe.jsonl"):
    path = Path(cache_path, name)
    if not path.exists():
        continue
    for line in path.read_text().splitlines():
        record = json.loads(line)
        point, identity, ms = record["point"], record.get("id"), record["uptimeMs"]
        if point in pairs.values():
            starts[point, identity] = ms
        elif point in pairs:
            start = starts.pop((pairs[point], identity), None)
            if start is not None and ms >= start:
                samples[point].append(ms - start)

for point, values in samples.items():
    if len(values) < 5:
        raise SystemExit(f"{variant}: expected at least five paired {point} samples, got {len(values)}")
    print(variant, point, statistics.median(values), "ms", f"n={len(values)}")
