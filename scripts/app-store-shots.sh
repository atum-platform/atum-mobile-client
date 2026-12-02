#!/bin/bash
# Run the scripted App Store capture class on a disposable 6.9-inch iPhone.
set -euo pipefail

usage() {
    echo "Usage: $0 [en|vi|ja|zh-Hans|zh-Hant ...]"
    echo "Defaults to all five locales. Override the output root with ATUM_APP_STORE_SHOTS_DIR."
}

if [[ ${1:-} == --help || ${1:-} == -h ]]; then
    usage
    exit 0
fi
if [[ $# == 0 ]]; then set -- en vi ja zh-Hans zh-Hant; fi
seen=" "
for locale in "$@"; do
    case "$locale" in
        en|vi|ja|zh-Hans|zh-Hant) ;;
        *) usage >&2; exit 2 ;;
    esac
    if [[ $seen == *" $locale "* ]]; then
        echo "Specify each locale once: $locale" >&2
        exit 2
    fi
    seen+="$locale "
done

repo=$(cd "$(dirname "$0")/.." && pwd -P)
volume=/Volumes/AtumTestFlight
output=${ATUM_APP_STORE_SHOTS_DIR:-"$volume/app-store-shots"}
if [[ ! -d $volume/tmp ]]; then
    echo "Mount $volume with its tmp directory before running the capture." >&2
    exit 1
fi

# Resolve symlinks before accepting an output path. No generated files should
# land in the public checkout even when the output root is overridden.
output=$(python3 - "$repo" "$output" <<'PY'
from pathlib import Path
import sys

repo, output = (Path(arg).resolve() for arg in sys.argv[1:])
if output == repo or repo in output.parents:
    raise SystemExit("Screenshot output must be outside the public checkout")
print(output)
PY
)
export TMPDIR="$volume/tmp"
lock="$volume/.heavy-build.lock"
exec lockf -k "$lock" /bin/bash -s -- "$repo" "$volume" "$output" "$@" <<'LOCKED'
set -euo pipefail
repo=$1
volume=$2
output=$3
shift 3

scratch=$(mktemp -d "$TMPDIR/atum-app-store-shots.XXXXXXXX")
echo "Private capture logs and test results: $scratch"
udid=
cleanup() {
    xcrun simctl shutdown all || true
    if [[ -n $udid ]]; then xcrun simctl delete "$udid" || true; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

device=$(xcrun simctl list runtimes -j | python3 -c '
import json, sys

def version(runtime):
    return tuple(map(int, runtime["version"].split(".")))

runtimes = [r for r in json.load(sys.stdin)["runtimes"]
            if r["isAvailable"] and r["platform"] == "iOS" and version(r)[0] >= 26]
for runtime in sorted(runtimes, key=lambda r: (version(r)[0] == 26, version(r)), reverse=True):
    for model in ("iPhone-17-Pro-Max", "iPhone-16-Pro-Max"):
        kind = f"com.apple.CoreSimulator.SimDeviceType.{model}"
        if any(d["identifier"] == kind for d in runtime["supportedDeviceTypes"]):
            print(kind, runtime["identifier"])
            sys.exit(0)
raise SystemExit("Install an iOS 26 or newer runtime with iPhone 17 Pro Max or iPhone 16 Pro Max support")
')
read -r device_type runtime <<< "$device"
xcrun simctl shutdown all
udid=$(xcrun simctl create "Atum App Store Capture" "$device_type" "$runtime")

derived="$volume/app-store-shots-derived-data"
spm="$volume/app-store-shots-spm"
project=(-project "$repo/ios/AtumMobile.xcodeproj" -scheme AtumMobile -configuration Debug
         -destination "platform=iOS Simulator,id=$udid" -destination-timeout 120
         -derivedDataPath "$derived" -clonedSourcePackagesDirPath "$spm"
         CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO)

xcodebuild "${project[@]}" -jobs 2 build-for-testing </dev/null 2>&1 | tee "$scratch/build.log"
app="$derived/Build/Products/Debug-iphonesimulator/AtumMobile.app"
build=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$app/Info.plist")

xcrun simctl bootstatus "$udid" -b
xcrun simctl ui "$udid" appearance light
xcrun simctl status_bar "$udid" override --time 9:41 --dataNetwork wifi \
    --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 \
    --batteryState charged --batteryLevel 100

# Match the UI shards' first-launch warm-up, using the scripted root.
xcrun simctl install "$udid" "$app"
xcrun simctl launch "$udid" com.atum.mobile -AtumScripted home.roster \
    -AtumScriptedAppStore "$1" -AtumUITestNoAnimations -AtumScriptedBetaFeatures NO
sleep 5
xcrun simctl terminate "$udid" com.atum.mobile

for locale in "$@"; do
    result="$scratch/$locale.xcresult"
    attachments="$scratch/$locale-attachments"
    TEST_RUNNER_ATUM_APP_STORE_CAPTURE_LOCALE="$locale" \
        xcodebuild "${project[@]}" -parallel-testing-enabled NO \
        -maximum-concurrent-test-simulator-destinations 1 \
        -only-testing:AtumMobileUITests/AppStoreCaptureUITests \
        -resultBundlePath "$result" test-without-building </dev/null 2>&1 | tee "$scratch/$locale.log"
    xcrun xcresulttool export attachments --path "$result" --output-path "$attachments"
    python3 - "$attachments" "$output/$build/$locale" "$repo" <<'PY'
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

attachments, target, repo = (Path(arg).resolve() for arg in sys.argv[1:])
if target == repo or repo in target.parents:
    raise SystemExit("Screenshot output must be outside the public checkout")

names = ("01-chats", "02-assistant-chat", "03-group-chat", "04-routines", "05-moon-chat", "06-drive")
manifest = json.loads((attachments / "manifest.json").read_text())
items = [item for test in manifest for item in test["attachments"] if not item["isAssociatedWithFailure"]]
shots = {}
for name in names:
    matches = [
        attachments / item["exportedFileName"] for item in items
        if item.get("suggestedHumanReadableName", "").startswith(name)
        and item["exportedFileName"].lower().endswith(".png")
    ]
    if len(matches) != 1:
        raise SystemExit(f"Expected one PNG attachment for {name}, found {len(matches)}")
    shot = matches[0]
    props = subprocess.check_output(
        ["sips", "-g", "format", "-g", "pixelWidth", "-g", "pixelHeight", str(shot)], text=True
    ).splitlines()
    props = {key.strip(): value.strip() for key, value in (line.split(": ", 1) for line in props[1:])}
    if props != {"format": "png", "pixelWidth": "1320", "pixelHeight": "2868"}:
        raise SystemExit(f"{name} must be a 1320 × 2868 portrait PNG, got {props}")
    shots[name] = shot

target.mkdir(parents=True, exist_ok=True)
with tempfile.TemporaryDirectory(dir=target) as staging:
    for name, shot in shots.items():
        shutil.copyfile(shot, Path(staging) / f"{name}.png")
    for staged in Path(staging).iterdir():
        staged.replace(target / staged.name)
print(f"Exported {len(shots)} PNGs to {target}")
PY
done
LOCKED
