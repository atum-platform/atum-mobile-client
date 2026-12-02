#!/usr/bin/env bash
# Sample a disposable simulator, with the existing account-free Debug fixtures.
set -euo pipefail
udid=${IOS_DESTINATION##*id=}
app="${LANE_TEST_PRODUCTS:-$RUNNER_TEMP/dd/Build/Products}/Debug-iphonesimulator/AtumMobile.app"
xcrun simctl boot "$udid" 2>/dev/null || true
xcrun simctl bootstatus "$udid" -b
xcrun simctl install "$udid" "$app"
for fixture in home.roster chat.keyboard; do
  launch=$(xcrun simctl launch "$udid" com.atum.mobile -AtumScripted "$fixture")
  pid=${launch##*: }
  [[ "$pid" =~ ^[0-9]+$ ]]
  report="$RUNNER_TEMP/$fixture-sample.txt"
  /usr/bin/sample "$pid" 5 2 -file "$report"
  xcrun simctl terminate "$udid" com.atum.mobile
  echo "$fixture: most frequently sampled app frames (inclusive samples; counts overlap)"
  # Retain code symbols only. The report header and binary-image inventory contain host details.
  python3 - "$report" <<'PY'
import re
import sys
from pathlib import Path

graph = Path(sys.argv[1]).read_text().split("Call graph:", 1)[1].split("Total number in stack", 1)[0]
counts = {}
for line in graph.splitlines():
    match = re.match(r"^[ |+!:]*([0-9]+)\s+(.+?)\s+\(in AtumMobile(?:\.debug\.dylib)?\)", line)
    if match:
        count, symbol = match.groups()
        counts[symbol] = max(counts.get(symbol, 0), int(count))
if not counts:
    raise SystemExit("sample did not resolve any app frames")
for symbol, count in sorted(counts.items(), key=lambda entry: -entry[1])[:40]:
    print(count, symbol)
PY
done
