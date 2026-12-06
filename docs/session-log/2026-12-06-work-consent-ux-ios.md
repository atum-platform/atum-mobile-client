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

## Round 1 review fixes (Neon r1)

Neon's Round 1 cross-family review of Slice 3B returned five P1 blockers and four P2s. All nine are fixed in one commit.

### P1 blockers

- **A stale cached record hid new notices.** `WorkConsentCard.check()` used to stop early whenever the cached `known()` record satisfied the prompt. A brand-new notice that arrived after consent was revoked on another device was therefore silently dropped. The decision now lives in `WorkConsentCardCheck.run` (AtumNativeAPI):
  - A notice already handled this session gets no card and no read.
  - Otherwise the server is always asked. The card stays hidden (`.checking`) while the read runs, and the read refreshes the cached record.
  - The card shows unless the fresh record satisfies the prompt. A failed read still shows it.
- **The Chief of Staff room received consent actions.** The new `RoomContext.admitsWorkConsent` holds the room half of `admitsWorkConsentPrompt`: an assistant room with no company scope that is not the Chief of Staff room. `ChatScreen.workConsent` now gates on `LiveConversationStore.admitsWorkConsent`, which reads it through `kind` and `contextRevision`. `LiveAppModel.assistantModelActions(roomID:)` passes `workConsentActions()` only when `admitsWorkConsent(roomID:)` holds. That means `offersPersonalExits` must hold and the directory must classify the room as `.personal` or `.unknown`. Company rooms, conversations and quarantined rooms get no actions.
  - **Decision:** `.unknown` keeps the actions so that accounts without a company workspace still get the card. The room-context gate in `ChatScreen` still applies.
- **A stale notice survived reclassification.** `LiveConversationStore.detach()` now clears `workConsentNotice` next to `agentScreenAskEventID`.
- **A self-sent notice drew an empty bubble.** `ItemMapper` now parses any empty `m.notice`. The new `RoomContext.workConsentMapping(_:sender:isOwn:)` then decides what happens to it:
  - An admitted notice keeps its prompt.
  - Any other parsed consent notice maps to a hidden `.roomState` item. This includes a notice sent from my own account.
- **The popover could close mid-retry.** The fallback line's `.popover` was attached inside a `ViewThatFits` branch. A wider Allow, such as its error text, swapped the branch and tore the popover down. The popover now hangs off a stable `Group` outside `ViewThatFits`, and the line skips `ViewThatFits` entirely when there is no Allow.

### P2 improvements

- **Cancellation unlocks the switch.** `WorkAccountConsentSetting` gains `cancelRead(order:)` and `cancelWrite(order:)`. `AccountConnectionsModel` calls them when a read or write ends without being current, so `acceptsToggle` can no longer stay locked. A cancelled Stop using also clears its plan from `stopping` while the scope is unchanged.
- **The deep link lands on the switch.** When the master switch shows, it carries `.id(AccountSettingsRow.plans)` and the other rows give up that anchor.
- **A stricter receipt check.** The card's Allow counts as allowed only when `record?.satisfies(prompt) == true`, rather than `state == .on`.
- **Tighter spacing beside the caption.** `WorkConsentAllowOnce(compact: true)` keeps its 44 pt hit area but pulls it into the space around the line with negative vertical padding, the same way the line itself does. The Allow inside the popover keeps its full height.

### Round 1 verification

- **Swift tests:** `swift test --package-path ios` passed with 0 failures: AtumDesign 1,490, AtumChat 1,129, Drive 48, Telemetry 16 and VoiceNote 13. The new tests are:
  - `WorkAccountConsentSettingTests.testTheCardAlwaysAsksTheServerEvenWhenTheCachedRecordWasSatisfied`
  - `WorkAccountConsentSettingTests.testACancelledReadOrWriteUnlocksTheSwitch`
  - `WorkConsentCardTests.testANonAdmittedConsentNoticeMapsToHiddenRoomState`
  - Chief of Staff and company-channel denial assertions for `admitsWorkConsent`, in `WorkConsentCardTests.testOnlyTheOwnersPrivateAssistantChatAdmitsItsOwnAssistant`
- **Checks:** `xcrun swiftc -parse` (default and Swift 6) passed for every changed file, as did `design_lint.py`, `tests/test_ios_project_sources.py` and `git diff --check`.
- **Not run:** `xcodebuild`. App-target type checking and on-device checks of the popover and spacing belong to integration.
