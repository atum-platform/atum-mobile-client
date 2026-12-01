# W4-UI-A: Work connections, training-off, Drive scope and plan cues

Lane W4-UI-A of the wave 4 phone catch-up. The owner's rule is that parity
means live, rendered behaviour, so this lane compares the phone with what
desktop draws today, not with older phone ports.

- Branch: `feat/w4-ui-a-work-connections`, cut from `origin/feat/r18-integration`
  (PR #130) merged with `origin/feat/w4-d-repin-wave4-catchup`.
- Pin: desktop export `1675822c` (W4-D, [record](../ports/w4-d-repin-wave4-catchup.md)).
- Desktop reference: atum-desktop `main` `1675822c` (read only).
- Out of scope: side panel, bell, Researcher, persona, Stop and status
  (W4-UI-B), root headers and search (SMALL1), message touch (TOUCH2) and read
  receipts (READ1).

## 1. Settings › Connections: AI plans, relay state and consent

Desktop: `apps/desktop/src/app/connections/connections-section.tsx`
(`AccountSubscriptionsSection`, `AccountToolsSection`) and `view.ts`
(`accountPlanRows`, `accountPlanUse`).

| Desktop renders | Phone before | Phone now |
| --- | --- | --- |
| First heading `connections.aiPlans` ("AI plans" / "Gói AI") | `connections.subscriptions` ("Subscriptions") | `aiPlans`. The picker's account-read status line uses the same heading. |
| Last heading `connections.dataAndTools` ("Apps & data") | Same key, which now resolves to "Apps & data" after the repin | Unchanged code; the new words show |
| Row order: plans sorted by state, then by use. Ready plans (connected, then last seen) come before plans to connect (needs attention, then not connected). | Needs attention sorted above last seen | Desktop order. Readiness `needsRenew` sits with needs attention. |
| A ready plan the owner's assistants use (account consent on, `readPlanConsent`): line `firstRun.inUse` ("{Plan} · your assistants use it") and **Stop using**, which revokes the consent on every Mac and reads again | Not drawn | Drawn. The read is `work_subscription_read`, the same owner device-services read the phone already makes for Mac facts. Stop using sends `work_consent_revoke {provider}` and accepts only the platform's `off` record for that plan. A failed read means "not in use", as on desktop. |
| `needsRenew` (readiness `grant_missing` / `grant_expired`, phone only) | Line read the sheet's "Open Atum on your Mac to connect." | The exported phone line `connections.needsRenew` ("Connect again" / "Cần kết nối lại"). The connect sheet still says where to connect. |
| Manage (plan connected on *this* Mac), the "Pick the best plan automatically" switch, LocalPlanRows | Not drawn | Still not drawn. They are Mac-only: the phone is never "this Mac", and the auto-pick preference drives the Mac's own first-run pick. |
| Atum Free (OpenRouter) row | Not drawn | Not drawn. Desktop hard-codes English with no export, and connecting needs the picker's OpenRouter flow. Listed as a gap. |
| OpenCode Go Connect / Manage dialogs | Status only | Unchanged (existing W4-E6 follow-up). |

Relay turn lines (`relay.*`) are already mapped by `RelayTurnLine`. The phone
still has no per-room relay source (W4-E6 platform follow-up 2). Desktop
still exports `relay.greyed.*`, `chipGreyed.*`, `consentChatsLine` and
`consentScheduled`, but its current picker draws greyed notes only from the
Mac's relay view, and the phone's eligibility read gives no greyed reason.
Nothing is invented for them.

## 2. Google training-off confirmation

Desktop: `chatgpt-training-confirm.tsx`, gated in `model-picker.tsx`
`chooseRoute`.

- The card already matches desktop: title, one unticked box with the hashed
  v1 sentence, helper, transfer line, Confirm (disabled until ticked) and
  Keep. It shows Saving… while sending. A 409 re-reads, unticks and shows
  `stale`; any other answer shows `failed`. All words are the exported
  `chatgpt-training-copy.COPY.*`.
- Desktop C4 (`b79a6889`) deleted the Settings row and its Revoke
  (`chatgpt-training-settings.tsx`), so the phone no longer owes that port.
- Mac-only and still off the phone: `connectedThisMac`. `connectedAnotherMac`
  is not drawn by desktop either.
- Known differences (unchanged, documented in W4-E2):
  - Desktop asks only when its Mac-local `required` latch says the
    assistants touch Google. The phone cannot see that latch, so it asks
    whenever the confirmation is not current.
  - A failed status read shows desktop's `switchRefused` + Try again; the
    phone shows its save-failed note.

No code change in this lane.

## 3. Drive scope

- All 52 entries of `DrivePendingCopy.desktop` matched the pin byte for byte
  in all five locales: the eight W4-D named (`search`, `searchEmpty`,
  `viewMode`, `listView`, `gridView`, `preview.error`, `preview.loading`,
  `preview.unavailable`) and 44 group, kind and scope words pinned by an
  earlier repin. `DriveCopy` now reads every one from the pin, and the table
  is gone. A check against the catalog confirmed that every dynamic key
  (`groups.*`, `groups.kinds.*`, `groups.sizes.*`, `groups.dates.*`,
  `itemKinds.*`) resolves in all five locales.
- The phone-only "Searches this folder, not its subfolders." stays in
  `DrivePendingCopy.searchFolderOnly`.
- Behaviour behind the strings. The phone already has the search field, the
  scope line, the empty result, Icons/List view modes and the three preview
  states. Desktop's "This Drive" scope and subfolder search walk the Mac's
  synced Drive folder on disk (`electron/matrix/drive-search.ts`). The phone
  has no local tree and no platform search route, so whole-Drive search
  stays a platform follow-up and `searchScope.searching` is not drawn.

## 4. Plan cues in the model picker

Desktop: `model-picker.tsx` (`macsOff`, `chatgptSignedOut`),
`model-picker-list.tsx` (`pickerMachinesLine`), `model-picker-filter.tsx`
(`modelSources`, `signInAgain`). The picker stays T3-style (MP1).

| Key | Where desktop shows it | Phone |
| --- | --- | --- |
| `macsOff` "Your Macs are off" | A Work plan row's visible reason when the Macs listing that model are all off; the row is disabled | The row's subtitle, with T3's Unavailable badge; the row cannot be staged |
| `machineOn` / `machineOff` / `aMac` | The Work row's aria-label and tooltip: "MacBook Air is on · Mac mini is off" | The row's VoiceOver label (no tooltips on iOS) |
| `modelSources` "Model families" | The source rail's aria-label, never visible | The Provider filter menu's VoiceOver label. T3's visible "Provider" stays. |
| `signInAgain` | Rail tooltip of a signed-out source: "{Source} · Sign in again" | The Provider menu item of a source whose rows are all signed out |
| `chatgptSignedOut` | ChatGPT's list note when its plan needs signing in again and has no relay rows | Under "Use your ChatGPT plan" in the picker's Connect entry when the registry says ChatGPT needs attention |

The Macs come from a new optional `readMachines` on `WorkSelectionCalls`,
which only the live app enables. It runs `work_subscription_read` per
selectable plan after the eligibility read, within the picker's read budget.
A failed read leaves the plan's rows choosable, as before. The save path's
eligibility re-check does not read Macs again.

## Copy

Exported keys only. New reads:

- `connections.aiPlans`, `connections.needsRenew`
- `FIRST_RUN_CONNECTIONS_COPY.inUse`, `.stopUsing`
- `model-picker-copy.COPY.{chatgptSignedOut, signInAgain, modelSources, macsOff, machineOn, machineOff, aMac}`
- The 52 Drive keys, now read straight from the pin

No retired moniker, no paid/bonus split and no VND rate in any new string.

### Gaps (desktop has no exported words, or the phone has no source)

| Gap | Why | Next |
| --- | --- | --- |
| Atum Free (OpenRouter) row and its actions | Desktop hard-codes English in `connections-section.tsx`; not exported | Desktop moves the words into a copy table and exports them |
| `connections.aiPlans`, `dataAndTools`, `needsRenew` in ja / zh / zh-Hant | Desktop's `app/connections/copy.ts` is en/vi only; the pin repeats English | Desktop writes the three locales |
| Relay greyed notes (`relay.greyed.*`, `chipGreyed.*`) | Desktop draws them from the Mac's relay view; the phone's eligibility read has no reason | Platform adds a greyed reason to `work_plan_eligibility_read` |
| Whole-Drive search and `searchScope.searching` | Desktop searches the Mac's local Drive folder | Platform search route |
| Drive `searchFolderOnly` | Phone-only behaviour; ja/zh/zh-Hant written here | Owner-approved `mobilePhoneCopy` line in five locales |

## Verification

Swap had 551–673 MB free during the lane, under the 1.5 GB bar, so no local
build or `swift test` ran (no lock taken). All Swift checking is left to the
hosted lane check below.

- `xcrun swiftc -frontend -parse` on every changed Swift file: clean.
- `python3 -m unittest tests.test_copy_keys_in_pin tests.test_design_lint tests.test_ios_project_sources tests.test_native_catalog tests.test_info_plist_localization`: 32 tests OK.
- `python3 scripts/design_lint.py`: OK. `git diff --check`: clean.
- `python3 scripts/public_guard.py --base origin/main --head HEAD`, run on its
  own from the committed lane head: PASS, exit 0 (32 new commits over
  `origin/main`, counting the r18 and W4-D merges).

New and changed tests:

- Package: `AccountConnectionsTests` (desktop order, consent decode, revoke
  request, new words), `PhoneModelPickerCleanupTests`
  (`testWorkRowsCarryTheirMacsAndWaitWhileEveryMacIsOff`).
- App: `AccountConnectionsStateTests` (in-use read, Stop using, no reader),
  `PhoneModelPickerCopyTests` (plan cues from the pin), `DriveShareFileTests`
  (Drive words from the pin).
- UI: `AccountConnectionsUITests.testAPlanInUseOffersStopUsing`
  (`connections.in-use` scenario),
  `PhoneModelPickerWorkUITests.testWorkRowsNameTheirMacsAndAModelWithEveryMacOffWaits`
  (`-AtumScriptedPickerReads macs-mixed`).

### Hosted lane check

After the coordinator pushes the commit to `wip/w4-ui-a-work-connections`:

```sh
gh workflow run lane-check.yml --repo atum-platform/atum-mobile-client --ref main \
  -f ref=wip/w4-ui-a-work-connections \
  -f app_tests="AccountConnectionsStateTests PhoneModelPickerCopyTests DriveShareFileTests" \
  -f swift_filter="AccountConnectionsTests|WorkPlanReadinessTests|PhoneModelPickerCleanupTests|PhoneWorkSelectionTests|PhoneWorkPickerFaceTests|AgentPlaceProjectionTests|AtumCopyTests|ChatCopyContractTests"

gh workflow run ui-tests.yml --repo atum-platform/atum-mobile-client \
  --ref wip/w4-ui-a-work-connections \
  -f only="AccountConnectionsUITests AccountConnectionsPickerUITests PhoneModelPickerWorkUITests PhoneModelPickerSettledReadsUITests DriveRevampUITests"
```

## Follow-ups

1. Verify live that the phone bearer may call `work_consent_revoke`. The
   route is owner-only device-services, the same one the phone already uses
   for `work_subscription_read` and `work_selection_set`. If the platform
   refuses it, Stop using leaves the row as it was after the re-read.
2. A selected Work model whose Macs are all off stays tappable on the phone
   (T3's `isDisabled` keeps the current row enabled); desktop disables it.
