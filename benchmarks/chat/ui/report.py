"""Summarize both measurement blocks. Never print probe IDs or message data."""
import json
import statistics
import sys
from pathlib import Path

SEND_STAGES = ("send.tap_to_projected_batch", "send.projected_batch_to_row",
               "send.tap_to_dispatch", "send.dispatch_to_projection", "send.projection_to_batch")


def probe_durations(folder):
    pairs = {"chat.first_snapshot": "chat.open", "send.row": "send.tap"}
    starts = {}
    samples = {point: [] for point in pairs}
    room = None
    echo_batches = []
    dispatches = []
    sends = []
    for name in ("atum-probe.1.jsonl", "atum-probe.jsonl"):
        path = folder / name
        if not path.exists():
            continue
        for line in path.read_text().splitlines():
            record = json.loads(line)
            point, identity, ms = record["point"], record.get("id"), record["uptimeMs"]
            if point == "chat.open":
                room = identity
            if point == "send.dispatch":
                dispatches.append((identity, ms))
            fields = record.get("fields", {})
            if point == "timeline.batch" and "pushBack:echo" in fields.get("ops", "").split(","):
                echo_batches.append((identity, ms, fields.get("projectionStartMs")))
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
                if point == "send.row":
                    sends.append((room, start, ms))
    for point, values in samples.items():
        if len(values) != 3:
            raise ValueError(f"expected three {point} samples, got {len(values)}")
    # This UI test sends one message at a time in one foreground chat. Match
    # only the newly appended echo, excluding later delivery-state updates.
    samples.update({stage: [] for stage in SEND_STAGES})
    for room, start, end in sends:
        batches = [(ms, before) for identity, ms, before in echo_batches if identity == room and start <= ms <= end]
        if room is None or len(batches) != 1:
            continue
        batch, before = batches[0]
        samples["send.tap_to_projected_batch"].append(batch - start)
        samples["send.projected_batch_to_row"].append(end - batch)
        dispatched = [ms for identity, ms in dispatches if identity == room and start <= ms <= batch]
        if before is not None and len(dispatched) == 1 and dispatched[0] <= int(before) <= batch:
            samples["send.tap_to_dispatch"].append(dispatched[0] - start)
            samples["send.dispatch_to_projection"].append(int(before) - dispatched[0])
            samples["send.projection_to_batch"].append(batch - int(before))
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
        if name in SEND_STAGES and (len(a) != 3 or len(b) != 3):
            print(variant, name, f"matched {len(a) + len(b)} of 6 sends; timing omitted")
            continue
        print(variant, name, statistics.median(a + b), unit, f"n={len(a) + len(b)}",
              "block medians", statistics.median(a), statistics.median(b))
    for test in ("testTranscriptScroll", "testPhotoViewerZoom"):
        if not any(test in name and "hitch" in name.lower() for name, _ in first):
            print(variant, test, "XCTest returned no hitch measurement")
