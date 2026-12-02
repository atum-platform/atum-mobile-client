#!/usr/bin/env bash
# Use only a disposable simulator. Both builds run the exact same test driver.
set -euo pipefail
: "${IOS_DESTINATION:?Expected platform=iOS Simulator,id=...}"
: "${RUNNER_TEMP:?Expected a fresh runner directory}"
baseline=${1:?Expected baseline commit SHA}
[[ "$baseline" =~ ^[[:xdigit:]]{40}$ ]] || exit 2
if ! git cat-file -e "$baseline^{commit}" 2>/dev/null; then
  git fetch --no-tags --depth=1 origin "$baseline"
fi
udid=${IOS_DESTINATION##*id=}
root=$(mktemp -d "$RUNNER_TEMP/chat-pair.XXXXXX")
xcrun simctl boot "$udid" 2>/dev/null || true
xcrun simctl bootstatus "$udid" -b

for variant in baseline candidate; do
  revision=$(git rev-parse HEAD)
  if [[ "$variant" == baseline ]]; then revision=$baseline; fi
  echo "$variant $revision"
  checkout="$root/$variant"
  mkdir -p "$checkout"
  git archive "$revision" | tar -x -C "$checkout"
  cat benchmarks/chat/ui/ChatInteractionBench.swift >> "$checkout/ios/UITests/ChatFirstPaintUITests.swift"
  args=(-project "$checkout/ios/AtumMobile.xcodeproj" -scheme AtumMobile -configuration Debug
        -destination "$IOS_DESTINATION" -destination-timeout 60 -derivedDataPath "$root/dd-$variant"
        -clonedSourcePackagesDirPath "$root/spm" -disableAutomaticPackageResolution -jobs 3
        COMPILER_INDEX_STORE_ENABLE=NO CODE_SIGNING_ALLOWED=NO)
  xcodebuild "${args[@]}" build-for-testing > "$root/build-$variant.log" || {
    tail -100 "$root/build-$variant.log"; exit 1;
  }
  # Avoid inherited preferences, on-disk caches or logs from the other build.
  xcrun simctl uninstall "$udid" com.atum.mobile 2>/dev/null || true
  xcrun simctl install "$udid" "$root/dd-$variant/Build/Products/Debug-iphonesimulator/AtumMobile.app"
  # Prime the simulator's process/automation caches equally. Performance tests launch afresh.
  xcrun simctl launch "$udid" com.atum.mobile -AtumScripted home.roster
  xcrun simctl terminate "$udid" com.atum.mobile
  # Collect only this scenario's probe log; the scroll test opens a different chat.
  testing=(-parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1)
  xcodebuild "${args[@]}" "${testing[@]}" -only-testing:AtumMobileUITests/ChatInteractionBench/testOpenAndSend test-without-building
  container=$(xcrun simctl get_app_container "$udid" com.atum.mobile data)
  mkdir -p "$root/probes-$variant"
  cp "$container"/Library/Caches/atum-probe*.jsonl "$root/probes-$variant/"
  result="$root/$variant.xcresult"
  xcodebuild "${args[@]}" "${testing[@]}" -only-testing:AtumMobileUITests/ChatInteractionBench \
    -skip-testing:AtumMobileUITests/ChatInteractionBench/testOpenAndSend -resultBundlePath "$result" test-without-building
  xcrun xcresulttool get test-results metrics --path "$result" > "$root/$variant-metrics.json"
  python3 benchmarks/chat/ui/report.py "$variant" "$root/$variant-metrics.json" "$root/probes-$variant" | tee -a "$GITHUB_STEP_SUMMARY"
  # Keep result bundles and summaries. Drop this disposable build before the next revision.
  python3 -c 'import shutil, sys; shutil.rmtree(sys.argv[1])' "$root/dd-$variant"
done
