# Session log: REL-B2 third-party AI consent and privacy manifests (iPhone)

1 Dec 2026, App Store 1.0 hard blockers B2, B5 and B6. The full inventory,
design and owner decisions are in
[`docs/plans/rel-b2-ai-consent-privacy.md`](../plans/rel-b2-ai-consent-privacy.md).

## What changed

### B2: third-party AI consent

- "Allow AI providers to process your task?" appears once per account, after
  sign-in succeeds. It is a sheet on the signed-in shell, never on the sign-in
  path.
- The answer is stored per account on this device. Neither the desktop nor the
  platform records one.
- Not now keeps the app usable: chats with people, Settings and Sign out all
  work.
- Until the person allows:
  - assistant chats show the question in place of the composer;
  - Share and Forward hide assistant targets;
  - the Agent Screen entry is hidden.
- Settings › Privacy › Memory has a switch to change the answer later.

### B6: usage-data switch at sign-in

- The welcome screen now carries the "Share usage data" switch. It is the same
  `TelemetryConsent` value as Settings and stays on for a fresh install.

### B5: privacy manifests

- The app manifest declares Other Data Types for Moon's intake (date of birth,
  birth time, birth city and gender).
- The Share extension manifest was audited. It now declares the content it
  stages, and its FileTimestamp reason is documented.
- The REL-9 tables in `docs/ports/release-blockers.md` are updated.

## Why

- Guideline 5.1.2(i), as updated in November 2025, requires explicit
  permission before personal data goes to third-party AI.
- The privacy policy places the usage-data choice on the sign-in screen.
- The manifests missed Moon's intake data, and the Share manifest had never
  been audited.

## Verification

- Python, lint and parse checks passed: plist lint, project and manifest tests,
  design lint, diff check, and `swiftc -parse`. The repo-wide Python suite has
  the same failures as clean HEAD (SDK-pin tests only).
- `python3 scripts/public_guard.py --base origin/main --head HEAD`, run on
  its own, exited 0 ("PASS: 49 new commits"), both before and after this log
  was amended.
- The local Debug compile was **skipped** because only about 750 to 800 MB of
  swap was free, under the 1.5 GB threshold. No Swift test or UI test ran
  locally. The hosted lane-check and ui-tests dispatch commands are in the plan
  doc, section 3.

## Next steps

1. The coordinator pushes the branch to `wip/rel-b2-ai-consent-privacy` and
   dispatches the lane check and UI tests from the plan doc.
2. The owner decides the policy text (B2 and B6), the desktop sign-in usage
   switch, and the ungated group and Team Space paths.
3. The App Store Connect label gets Other Data Types.
