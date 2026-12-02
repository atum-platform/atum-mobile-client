# Wave 4 iPhone turn state

Built on r17 (`cf8f9489`), which already integrated the Matrix working
footer, Company progress and exact scheduled Stop. See [the original app
wiring](w4-ab-wiring.md) and [Stop follow-ups](w4-stop-followups.md) for
that baseline. Desktop references below are pinned to `a43bea60`.

| Item | Native reference and phone decision |
| --- | --- |
| [Interims #75](https://github.com/atum-platform/atum-desktop/pull/75) | `plugins/platforms/matrix/presentation.py:649–669` forwards native remarks immediately; `plugins/platforms/matrix/adapter.py:1481–1493,3493–3506` sends Matrix text and relations. The phone reads `io.atum.interim: true` only on interim text through the existing SDK mapper. An SDK replacement retains the original row ID and can finalize it. For a separate final event, the phone suppresses a marked, repeated remark as soon as the same sender and thread post identical text replying to the same source. Unlinked remarks use the publisher's `Turn ended` redaction (`apps/desktop/src/matrix/publish-result.ts:264–278`); unmarked text and distinct narration remain visible. |
| [Status #63](https://github.com/atum-platform/atum-desktop/pull/63) | `apps/desktop/shared/matrix-progress-marker.ts:127–178` defines `working`/`waiting` descriptors; `apps/desktop/src/matrix/message.ts:524–534` and `apps/desktop/shared/matrix-agent-status-copy.ts:13–36` define outcome codes such as `failed` and `stopped`. The phone preserves the existing working footer and maps known notice codes from the selected assistant. A terminal notice settles the reply it names; a known nonterminal status leaves the question open. Unknown codes retain the existing event and body. As in `apps/desktop/src/matrix/app.tsx:1574–1579`, `failed` uses the exported `shared.matrix-agent-status-copy.matrixAgentStatusCopy.failed` and other outcome notices keep their bodies. An unexported working descriptor falls back to the body or typing indicator. |
| [Company progress #22](https://github.com/atum-platform/atum-desktop/pull/22) | `apps/desktop/shared/matrix-company-presentation.ts:451–480` admits only markers matching the bound agent, room, audience and thread. r17 already projects them in the selected Company thread and private Chief of Staff chat, with exact settlement and expiry. As in `apps/desktop/src/matrix/company-presentation-hooks.ts:33–63`, a new matching channel marker from a sender the thread has never bound now withdraws the previous proof and restarts the authenticated binding read. The marker cannot bind itself, and repeated SDK publications of the event do not restart the read. |
| [Scheduled Stop #87](https://github.com/atum-platform/atum-desktop/pull/87) | `apps/desktop/src/matrix/cloud-stop.ts:78–111,119–137` requires a bound Hermes agent and exact live job/execution IDs. The phone now uses the existing roster `runtime: "hermes"` capability before exposing or sending scheduled Stop. It reuses authenticated `POST /api/host/stop`, its deterministic request ID and the pending retry (`apps/desktop/electron/matrix/device/host-stop.ts:24–59`). Only the exact interrupted receipt reports stopped; a finished receipt just settles the run. The composer still uses the export keys documented in [Stop wording](w4-e5-stop-wording.md). |

## Verification

- SwiftPM: `swift test --package-path ios --scratch-path /Volumes/AtumTestFlight/w4-a-spm --jobs 2`. Regressions cover marker replacement and correlated duplicate removal, recognized and unknown status codes, targeted settlement, Company binding refresh and replay, and capability-gated scheduled Stop. The existing package cases cover exact request and receipt correlation, retry and stale executions.
- `swiftc -frontend -parse` passed on the touched app files; all eight copy-pin checks passed. Hosted verification owns app compilation; this lane uses no local Xcode build, simulator or UI test.
- Public boundary: `python3 scripts/public_guard.py --base origin/main --head HEAD`.

## Follow-ups

- A native top-level interim can have the same Matrix shape as a final reply. The publisher needs to send an explicit interim marker for reliable turn-state and deduplication in that case. The phone does not infer an interim from repeated text alone.
- The design export has no `shared.matrix-status-line-copy.matrixVideoConsentWaitCopy`. Until it lands, the phone uses the publisher body or typing indicator. No new layout or wording is needed; the UI lane can verify the existing working footer and Stop control on-device.
