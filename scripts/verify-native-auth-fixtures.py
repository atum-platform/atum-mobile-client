#!/usr/bin/env python3
"""Verify the pinned public auth pack, optionally against a fresh platform export."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

PACK = Path(__file__).resolve().parents[1] / "ios/Tests/Fixtures/native-auth-http-v1"
COMMAND = ("ATUM_WRITE_NATIVE_AUTH_FIXTURES=1 pnpm --filter shell exec vitest run "
           "src/lib/__tests__/native-auth-contract.test.ts")
VERSION = 1


def read_pack(directory):
    provenance_bytes = (directory / "PROVENANCE.json").read_bytes()
    response_bytes = (directory / "responses.json").read_bytes()
    provenance = json.loads(provenance_bytes)
    responses = json.loads(response_bytes)
    commit = provenance["platformCommit"]
    if (provenance["schemaVersion"] != VERSION or responses["schemaVersion"] != VERSION
            or not re.fullmatch(r"[a-f0-9]{40}", commit)
            or responses["platformCommit"] != commit
            or provenance["generator"] != COMMAND
            or provenance["responseSHA256"] != hashlib.sha256(response_bytes).hexdigest()):
        raise ValueError("stale native auth fixture provenance")
    return provenance_bytes, response_bytes, responses


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--platform-pack", type=Path, help="Versioned fixture directory exported by the platform")
    args = parser.parse_args()
    try:
        pack = read_pack(PACK)
        if args.platform_pack is not None and pack != read_pack(args.platform_pack):
            raise ValueError("vendored native auth fixtures differ from the platform export")
    except (OSError, ValueError, KeyError, TypeError) as exc:
        print(f"Native auth fixture check failed: {exc}", file=sys.stderr)
        return 1
    print(f"Native auth fixture provenance verified ({len(pack[2]['responses'])} HTTP responses)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
