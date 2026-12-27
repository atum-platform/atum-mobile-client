#!/usr/bin/env bash
# Use the .xctestrun from a Debug build-for-testing on an isolated hosted runner.
set -euo pipefail

if [[ $# != 3 || ! -f "$1" || ! "$2" =~ ^[[:xdigit:]-]{36}$ || -e "$3" ]]; then
    echo "Usage: $0 <built.xctestrun> <disposable iPhone simulator UDID> <new result.xcresult>" >&2
    exit 2
fi

run_file=$1
device=$2
result=$3
umask 077
scratch=$(mktemp -d "${TMPDIR:-/tmp}/atum-rc3-oauth.XXXXXXXX")
# Keep the copy beside the original so Xcode's __TESTROOT__ still finds the build.
run_copy="$(dirname "$run_file")/.$(basename "$scratch").xctestrun"
trap 'rm -f "$run_copy" "$scratch"/{ca.pem,ca.key,server.pem,server.key,server.csr,server.ext,server.p12}; rmdir "$scratch"' EXIT

# Generate a temporary CA and a server identity valid only for the loopback IP.
# Trust the CA only inside the disposable simulator.
/usr/bin/openssl req -new -x509 -newkey rsa:2048 -nodes -sha256 -days 1 \
    -subj "/CN=Atum RC3 disposable test CA" -addext "basicConstraints=critical,CA:TRUE" \
    -addext "keyUsage=critical,keyCertSign" -keyout "$scratch/ca.key" -out "$scratch/ca.pem"
/usr/bin/openssl req -new -newkey rsa:2048 -nodes -sha256 -subj "/CN=127.0.0.1" \
    -keyout "$scratch/server.key" -out "$scratch/server.csr"
cat > "$scratch/server.ext" <<'EOF'
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=IP:127.0.0.1
EOF
/usr/bin/openssl x509 -req -in "$scratch/server.csr" -CA "$scratch/ca.pem" -CAkey "$scratch/ca.key" \
    -set_serial 1 -days 1 -sha256 -extfile "$scratch/server.ext" -out "$scratch/server.pem"
/usr/bin/openssl verify -CAfile "$scratch/ca.pem" "$scratch/server.pem"
/usr/bin/openssl pkcs12 -export -inkey "$scratch/server.key" -in "$scratch/server.pem" \
    -passout pass:loopback-fixture -out "$scratch/server.p12"

python3 - "$run_file" "$run_copy" "$scratch/server.p12" <<'PY'
import base64
import plistlib
import sys
from pathlib import Path

source, target, identity = map(Path, sys.argv[1:])
run = plistlib.loads(source.read_bytes())
if "TestConfigurations" in run:
    targets = [test for config in run["TestConfigurations"] for test in config["TestTargets"]]
else:
    targets = list(run.values())
selected = [test for test in targets if test.get("TestBundlePath", "").endswith("/AtumMobileTests.xctest")]
if len(selected) != 1:
    raise SystemExit("Expected one built AtumMobileTests target in the .xctestrun")
test = selected[0]
test.setdefault("EnvironmentVariables", {})["ATUM_RC3_LOOPBACK_PKCS12"] = base64.b64encode(identity.read_bytes()).decode("ascii")
test.setdefault("CommandLineArguments", []).append("-AtumExpiredSessionPreview")
target.write_bytes(plistlib.dumps(run))
PY

xcrun simctl bootstatus "$device" -b
xcrun simctl keychain "$device" add-root-cert "$scratch/ca.pem"
xcodebuild test-without-building -xctestrun "$run_copy" \
    -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO \
    -only-testing:AtumMobileTests/MatrixSecurityTests/testPublishedCombinedOAuthAdmissionAndInterruptedCleanup \
    -only-testing:AtumMobileTests/MatrixSecurityTests/testPublishedPullRotatesInPlaceAcrossSwiftAndRust \
    -only-testing:AtumMobileTests/MatrixSecurityTests/testPublishedPullConfirmsRefusalOnce \
    -only-testing:AtumMobileTests/MatrixSecurityTests/testPublishedPullTransientAndLegacy \
    -only-testing:AtumMobileTests/MatrixSecurityTests/testPublishedPullRetiresWhileDispatched \
    -only-testing:AtumMobileTests/MatrixSecurityTests/testPublishedPullFencesReplacementAndAllowsVerifiedAbort \
    -resultBundlePath "$result"

xcrun xcresulttool get test-results summary --path "$result" | python3 -c '
import json, sys
summary = json.load(sys.stdin)
if summary["passedTests"] != 6 or summary["skippedTests"] or summary["failedTests"]:
    raise SystemExit("Expected all six RC3 OAuth fixtures to pass")
'
