"""Compare accessibility frames from two successful runs of ChatLayoutComparison."""
import json
import math
import sys
from pathlib import Path


def frames(path):
    marker = "ATUM_LAYOUT_FRAMES "
    records = [line.partition(marker)[2] for line in path.read_text().splitlines() if marker in line]
    if len(records) != 1:
        raise ValueError(f"{path.name} has {len(records)} layout records, expected one")
    result = json.loads(records[0])
    if not isinstance(result, dict) or not result:
        raise ValueError("expected named layout frames")
    for name, frame in result.items():
        if (not isinstance(frame, list) or len(frame) != 4
                or not all(type(v) in (int, float) and math.isfinite(v) for v in frame)
                or min(frame[2:]) <= 0):
            raise ValueError(f"invalid frame for {name}")
    return result


def compare(baseline, candidate):
    if baseline.keys() != candidate.keys():
        raise ValueError(f"element names differed: {sorted(baseline.keys() ^ candidate.keys())}")
    largest = 0
    changed = []
    for name, original in sorted(baseline.items()):
        current = candidate[name]
        delta = max(abs(a - b) for a, b in zip(original, current))
        largest = max(largest, delta)
        if delta > 1:
            changed.append(f"{name}: {original} -> {current} (max difference {delta:g} pt)")
    print(f"Compared {len(baseline)} element frames; maximum coordinate or size difference {largest:g} pt.")
    if changed:
        raise ValueError("Layout differences over one point:\n" + "\n".join(changed))


if __name__ == "__main__":
    compare(*(frames(Path(path)) for path in sys.argv[1:]))
