# 2026-12-11 · Voice capture per-recording status

- What: truthful per-recording status for Action Button captures. The 8 s window no longer
  claims "sends when you're online"; late ACKs and holds settle the overlay and Live Activity;
  direct Hermes delivery persists account-scoped ACK evidence before the queue drops media;
  Settings › Voice capture lists every recording with time, destination, local/queued state,
  the actual ACK, and processing only when reported; holds are one tap away from the Live
  Activity, the overlay and the Settings row.
- Why: Action Button recording status incident (offline inferred from an 8 s timeout, late
  ACK invisible, no evidence after media removal).
- Details and verification: `docs/implementation/2026-12-11-capture-recording-status.md`.
- Open: new copy pending Neon lock; full app build and AppTests/WidgetsTests run by the
  coordinator.
- Assembled for 1.0.18. Account-switch completion directs the person to Voice capture in the original account. Its dedicated localization key avoids older catalog text that inferred connectivity.
- Completed overlays now keep the Voice capture history action visible until dismissed. Settings distinguishes stopped and cancelled commands from successful processing and retains the actual intake destination. Regenerated and checked the catalog on the current vendor pin; nine generator tests passed.
- Review found two completion-path races. The controller now reserves the next start before awaiting ActivityKit teardown and checks both the reservation and owner on return. A fresh delivery session settles the current controller directly from its owner-scoped manifest, including a dismissed overlay with an outstanding activity. Pending copy now describes the missing acknowledgement without asserting an active network request. Added regression checks for cold attachment and overlapping start with account teardown. Held rows retain prior ACK evidence and evidence retention runs on intake and read.
- Follow-up (owner report on 1.0.17, "can't find recordings"): Voice capture is now always reachable. There is a top-level Settings index row, an always-drawn Notifications row, and See recordings on every blocked recorder state and on mic-busy or failed-start results. Before delivery attaches, the page is a read-only projection of the current owner's queue. It includes pre-update v1 items, never another account's, and keeps Share and Delete. With no identifiable owner or no readable protected data, the page says it is locked. Opening the page never sends, records, grants consent or writes. Unit and scripted cold-start UI tests were added. Native build and test runs are owed to the coordinator (selectors are in the implementation doc). Copy is pending the Neon lock.
- Follow-up review: persist the confirmed manifest before changing the send journal. A process death between writes preserves the old room/boundary, so the next pass re-holds and reconciles there. Added an interruption regression. The root now hosts Voice capture during boot, with a simulator fixture that omits RootTabs. Protected-data loss masks an open page immediately and attached-session history checks protected data availability.
- Detached history models are scoped to the exact owner and replaced on owner change. Their refresh and delete paths revalidate that owner. Replacing the active account dismisses boot history.
- Synchronized the checked-in Xcode project marketing version with project.yml (1.0.18), matching the generated project used by the mini.
- Native run: 51 focused unit tests passed, including room-rebind interruption. The no-tabs boot UI and legacy-item recorder history test passed. Removed a redundant parent accessibility identifier from the scripted Settings launcher after the top-level navigation test could not find its button.
- On 1e7be60f the top-level Settings, no-tabs launch, locked owner and explicit room confirmation UI checks passed. The legacy list test timed out counting SwiftUI containers under load. All four reads in its probe showed two rows, one held, the same digest. The UI regression now waits for both distinct user-facing delivery labels and checks their order; the probe independently checks the exact count and immutable store.
- Moved waitForAbsence to the common VoiceCaptureUITestCase so the settings and cold-start suites can both compile.
- Hosted UI shard 0 confirmed a single stop and the sent status, then failed waiting for the obsolete automatic dismissal. The regression now activates Open Voice capture, verifies Settings is visible, and confirms the stop count remains one.
- Shard 3 reached the recovery screen, then swiped the Notifications list during the second navigation. The UI test now waits for the Voice capture list and scopes the Delete action to that destination.
- Hosted shard 1 reached the last Voice capture settings test at the 120-minute job cutoff. No test assertion failed before cancellation and the interrupted result bundle could not supply counts. Allow 135 minutes per UI job for the complete suite and result finalization.
