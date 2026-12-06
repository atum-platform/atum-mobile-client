# Work consent card and Settings switch on iOS

`REQ-WORK-CONSENT-UX-01` Slice 3B builds on Slice 3A (`414629f6`). It adds the one-tap consent card, the fallback line's Allow, and the Settings master switch.

## What changed

- **Constructors.** `WorkAccountConsentRecord` and `WorkConsentPrompt` now have public initializers, which closes Neon r1's P2. `WorkConsentPrompt.resumePlan` returns the plan only for `plan_paused`.
- **Admission.** `RoomContext.admitsWorkConsentPrompt(from:)` admits a notice only under all of these conditions:
  - The room is an assistant room with no company scope and is not the Chief of Staff room.
  - The sender is the chat's own working-line assistant, and it is not this account.

  `ItemMapper` sets `ChatItem.workConsentPrompt` only for an admitted notice. Anyone else's parsed consent notice becomes a hidden `roomState` row. `ChatSubscriptionFallback.fold` treats an admitted notice like a fallback notice: it never becomes a row, and its event ID stays the read-receipt target. `latestAnswer` skips it, and the roster's `fallbackNotice` check also accepts `WorkConsentPrompt.parse`. As a result, the empty `m.notice` never appears as a bubble or a roster line.
- **Card.** `TimelineController` publishes `WorkConsentNotice.latest(buffer, context:)`, and the store exposes it as `workConsentNotice`. `ChatScreen` draws `WorkConsentCard` above the composer. It does so only in the owner's own assistant chat, never in a company room, conversation or thread. The actions come through `AssistantModelActions.workConsent`, which `LiveAppModel` builds, so `AppRoot` is unchanged. The card behaves as follows:
  - **Before showing:** it reads the account record first and stays hidden if `record.satisfies(prompt)`. A failed read shows the card, because a silent failure is worse than one tap.
  - **Allow & Continue:** calls `setWorkAccountConsent(alsoWhenScheduled: true, resumePlan: prompt.resumePlan)`. `WorkConsentAllowPhase` guards against double taps.
  - **On success:** a server `on` shows "Allowed — …" and resolves the event ID for the session. The card leaves after 1.6 s, with a fade under Reduce Motion.
  - **On failure:** the card shows "Couldn’t reach Atum — try again" and keeps the button.
  - **Not now:** resolves the event ID without writing.
- **Fallback line.** For `why == .consentOff`, the line adds a quiet Allow beside it and inside its popover, with the same write and states. It drops the Allow once the known record allows that plan. The words for the other reasons are unchanged.
- **Settings.** `AccountConnectionsActions` gains `readAccountConsent`, `setAccountConsent` and `revokeAccountConsent`. `AccountConnectionsModel.accountConsent` (`WorkAccountConsentSetting`) handles the §4.1 matrix:
  - **Loading:** no value and a wait mark, never a false Off.
  - **Errors:** a failed read keeps the last record and offers Try again. A failed write keeps the record and says so.
  - **Changes:** only a receipt moves the switch. Off calls revoke. On calls set with scheduled use and no resume plan. Either change re-reads each plan's status.
  - **Visibility:** the switch shows only with a ready plan (OpenCode Go included) or when consent is or was on.

  A plan paused while the switch is on offers Resume, which calls `set(true, plan)`. Stop using is unchanged and now also refreshes the account record.
- **Copy.** `WorkConsentPendingCopy` provides en, vi, ja, zh (zh-Hans) and zh-Hant. The proposed export keys are `src.matrix.work-consent-copy.COPY.*`, and the export wins once pinned. "Not now" and "Try again" stay the export's strings. The translated "Allow once" is "Allow", so it never reads as a one-off.

## Decisions and follow-ups

- **Session state.** The resolved notice IDs and the last known record live on `LiveAppModel` for the account scope only, and end with it.
- **Model picker.** The picker still maps a `work_consent_required` refusal to its generic failure. The picker's inline "Allow AI plans" step (blueprint Flow 1.3) is a follow-up.
- **No app build here.** `xcodebuild` was not run. The app build, the on-device card flow and AX5 or VoiceOver checks belong to integration.

## Verification

- **Swift tests:** `swift test --package-path ios` ran 2,693 tests with 0 failures: AtumDesign 1,488, AtumChat 1,128, Drive 48, Telemetry 16 and VoiceNote 13. New suites are `WorkConsentCardTests` (9) and `WorkAccountConsentSettingTests` (9).
- **Syntax:** `xcrun swiftc -parse` passed for every changed Swift file, in default and Swift 6 modes.
- **Lint and project checks:** `design_lint.py` passed with no new findings. `tests/test_ios_project_sources.py` passed 8 tests. `git diff --check` was clean.
