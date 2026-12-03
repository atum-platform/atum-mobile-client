#!/usr/bin/env bash
# Use only a disposable simulator. Both builds run the exact same test driver.
set -euo pipefail
: "${IOS_DESTINATION:?Expected platform=iOS Simulator,id=...}"
: "${RUNNER_TEMP:?Expected a fresh runner directory}"
baseline=${1:?Expected baseline commit SHA}
[[ "$baseline" =~ ^[[:xdigit:]]{40}$ ]] || exit 2
if [[ "${SEND_TIMING_ONLY:-false}" == true && "${ROSTER_TIMING_ONLY:-false}" == true ]]; then
  echo "Select only one focused comparison" >&2
  exit 2
fi
if ! git cat-file -e "$baseline^{commit}" 2>/dev/null; then
  git fetch --no-tags --depth=1 origin "$baseline"
fi
udid=${IOS_DESTINATION##*id=}
root=$(mktemp -d "$RUNNER_TEMP/chat-pair.XXXXXX")
xcrun simctl boot "$udid" 2>/dev/null || true
xcrun simctl bootstatus "$udid" -b

build_action=build-for-testing
if [[ "${ROSTER_TIMING_ONLY:-false}" == true && -z "${APP_TESTS:-}" ]]; then build_action=build; fi
for variant in baseline candidate; do
  revision=$(git rev-parse HEAD)
  if [[ "$variant" == baseline ]]; then revision=$baseline; fi
  echo "$variant $revision"
  checkout="$root/$variant"
  mkdir -p "$checkout"
  git archive "$revision" | tar -x -C "$checkout"
  if [[ "${ROSTER_TIMING_ONLY:-false}" == true ]]; then
    python3 benchmarks/chat/ui/instrument-roster.py "$checkout"
  else
    cat benchmarks/chat/ui/ChatInteractionBench.swift >> "$checkout/ios/UITests/ChatFirstPaintUITests.swift"
  fi
  args=(-project "$checkout/ios/AtumMobile.xcodeproj" -scheme AtumMobile -configuration Debug
        -destination "$IOS_DESTINATION" -destination-timeout 60 -derivedDataPath "$root/dd-$variant"
        -clonedSourcePackagesDirPath "$root/spm" -disableAutomaticPackageResolution -jobs 3
        COMPILER_INDEX_STORE_ENABLE=NO CODE_SIGNING_ALLOWED=NO)
  if [[ "${OPTIMIZE_SWIFT:-false}" == true ]]; then
    args+=(SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule)
  fi
  xcodebuild "${args[@]}" "$build_action" > "$root/build-$variant.log" || {
    tail -100 "$root/build-$variant.log"; exit 1;
  }
  if [[ "${OPTIMIZE_SWIFT:-false}" == true ]]; then
    for module in AtumMobile AtumChat; do
      awk -v name="$module" '/builtin-SwiftDriver --/ && index($0, " -module-name " name " ") &&
        / -O / && / -whole-module-optimization / && / -D ?DEBUG / { found = 1 }
        END { exit !found }' "$root/build-$variant.log" || {
        echo "$variant $module: missing optimized compiler invocation with Debug fixtures" >&2; exit 1;
      }
      echo "$variant $module: verified -O -whole-module-optimization with DEBUG" | tee -a "$GITHUB_STEP_SUMMARY"
    done
  fi
  # test-without-building needs only the products; free object files before building the other revision.
  python3 -c 'import shutil, sys; shutil.rmtree(sys.argv[1])' "$root/dd-$variant/Build/Intermediates.noindex"
done

swiftc -O -parse-as-library benchmarks/chat/ui/roster-ready.swift -o "$root/roster-ready"

# The dedicated roster diagnostic repeats the pair in reverse block order.
rounds=(1 2)
if [[ "${ROSTER_TIMING_ONLY:-false}" == true ]]; then rounds+=(3 4); fi
for round in "${rounds[@]}"; do
  if [[ "$round" == 1 || "$round" == 4 ]]; then order=(baseline candidate); else order=(candidate baseline); fi
  for variant in "${order[@]}"; do
    products="$root/dd-$variant/Build/Products"
    xcrun simctl uninstall "$udid" com.atum.mobile 2>/dev/null || true
    xcrun simctl install "$udid" "$products/Debug-iphonesimulator/AtumMobile.app"
    container=$(xcrun simctl get_app_container "$udid" com.atum.mobile data)
    for sample in 0 1 2 3; do
      launch=$(xcrun simctl launch "$udid" com.atum.mobile -AtumScripted home.roster \
        -AppleLanguages '(vi)' -AppleLocale vi_VN -UIPreferredContentSizeCategoryName UICTContentSizeCategoryL)
      probe_args=("${launch##*: }" "$container/Library/Caches/atum-probe.jsonl")
      if [[ "${ROSTER_TIMING_ONLY:-false}" == true ]]; then probe_args+=("$root/stages.json"); fi
      ms=$("$root/roster-ready" "${probe_args[@]}")
      xcrun simctl terminate "$udid" com.atum.mobile
      if (( sample > 0 )); then
        echo "$variant block $round sample $sample process-to-ready-roster $ms ms" | tee -a "$GITHUB_STEP_SUMMARY"
        if [[ "${ROSTER_TIMING_ONLY:-false}" == true ]]; then
          echo "$variant block $round sample $sample roster-stages $(cat "$root/stages.json")" | tee -a "$GITHUB_STEP_SUMMARY"
        fi
      fi
    done
    if [[ "${ROSTER_TIMING_ONLY:-false}" == true ]]; then continue; fi
    specifications=("$products"/*.xctestrun)
    [[ ${#specifications[@]} == 1 && -f "${specifications[0]}" ]]
    args=(-xctestrun "${specifications[0]}" -destination "$IOS_DESTINATION" -destination-timeout 60
          -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1)
    dir="$root/results-$variant-$round"
    mkdir -p "$dir"
    xcodebuild "${args[@]}" -only-testing:AtumMobileUITests/ChatInteractionBench/testOpenAndSend test-without-building
    container=$(xcrun simctl get_app_container "$udid" com.atum.mobile data)
    cp "$container"/Library/Caches/atum-probe*.jsonl "$dir/"
    # Preserve the numeric samples before another UI test can exhaust the job timeout.
    python3 benchmarks/chat/ui/report.py --probe-block "$round" "$variant" "$dir" | tee -a "$GITHUB_STEP_SUMMARY"
    if [[ "${SEND_TIMING_ONLY:-false}" == true ]]; then continue; fi
    xcodebuild "${args[@]}" -only-testing:AtumMobileUITests/ChatInteractionBench \
      -skip-testing:AtumMobileUITests/ChatInteractionBench/testOpenAndSend -resultBundlePath "$dir/metrics.xcresult" test-without-building
    xcrun xcresulttool get test-results metrics --path "$dir/metrics.xcresult" > "$dir/metrics.json"
  done
done
if [[ "${ROSTER_TIMING_ONLY:-false}" != true ]]; then
  for variant in baseline candidate; do
    report_args=("$variant" "$root/results-$variant-1" "$root/results-$variant-2")
    if [[ "${SEND_TIMING_ONLY:-false}" == true ]]; then report_args=(--probes-only "${report_args[@]}"); fi
    python3 benchmarks/chat/ui/report.py "${report_args[@]}" | tee -a "$GITHUB_STEP_SUMMARY"
  done
fi

# Later AppTests and profiling can use the candidate already built by this comparison.
if [[ -n "${GITHUB_ENV:-}" ]]; then
  echo "LANE_BASE_TEST_PRODUCTS=$root/dd-baseline/Build/Products" >> "$GITHUB_ENV"
  echo "LANE_TEST_PRODUCTS=$root/dd-candidate/Build/Products" >> "$GITHUB_ENV"
fi
