#!/usr/bin/env bash
set -euo pipefail
: "${IOS_DESTINATION:?Expected a simulator destination}"
: "${RUNNER_TEMP:?Expected a temporary build directory}"
udid=${IOS_DESTINATION##*id=}
products="${LANE_TEST_PRODUCTS:-$RUNNER_TEMP/dd/Build/Products}/Debug-iphonesimulator"
work=$(mktemp -d "$RUNNER_TEMP/queue-restart.XXXXXX")
mkdir "$work/store"
xcrun --sdk iphonesimulator swiftc -parse-as-library -swift-version 6 -target arm64-apple-ios26.0-simulator \
  -I "$products" -Xcc "-I$products/include" -F "$products/PackageFrameworks" \
  -framework MatrixRustSDK -Xlinker -rpath -Xlinker "$products/PackageFrameworks" \
  ios/AppTests/ChatActionsHomeserver.swift benchmarks/ios/QueueRestart.swift -o "$work/probe"

xcrun simctl bootstatus "$udid" -b
xcrun simctl spawn "$udid" "$work/probe" server "$work" &
server=$!
trap 'touch "$work/finished"; wait "$server" || true' EXIT
xcrun simctl spawn "$udid" "$work/probe" write "$work"
# The process that queued the messages has exited before the restored client starts.
xcrun simctl spawn "$udid" "$work/probe" restore "$work"
touch "$work/finished"
wait "$server"
trap - EXIT
