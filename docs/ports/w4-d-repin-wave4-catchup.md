# W4-D repin for the wave 4 phone catch-up

On 2026-12-01, the phone imported the committed export from atum-desktop PR
#215. Both locks use schema version 1 and repository `atum-platform/atum-desktop`.

| Lock | Desktop revision | Manifest SHA-256 |
| --- | --- | --- |
| Before | `a43bea6062245d0a22bf27bd6183b23c10bc748f` | `a97df6927098ff8b40cd040b1fc7dd2e513a63536c5cb134d0166e175e3d9780` |
| After | `1675822c8ac22823c27d2e112b55fd9339e2fa60` | `193b3c38c7f31af0b7084141215c2d67b23ebb3ea36d813a372bc4036fcb644d` |

```sh
python3 scripts/import-design-exports 1675822c8ac22823c27d2e112b55fd9339e2fa60 --source "$HOME/projects/atum-desktop"
python3 scripts/import-design-exports --verify
```

The catalog grew from 4,427 to 4,468 keys across all five locales, with 41
additions, one refresh and zero removals. The copy contract gained matching
entries for all 41 additions. The five desktop-retired greeting and starter
entries remain byte-for-byte equivalent as catalog entries, including the
greeting reads in `FirstRunCards.swift`. The lock, catalog, contract, inventory
and manifest are the generated changes. The import validated all 50 manifest
members and the installed 51 files matched the committed export byte for byte.

`AppPanelCopy` now reads `openIn`, `noScreens`, and `failed` under
`src.matrix.app-bots.panel-copy.panelCopy`. It passes the app name as one
string argument to `openIn`. All three values match the former fallback in
every locale after substituting the app name. The local table and the three
pending exceptions are gone. The copy-pin tests reject the old namespace in
the catalog, contract, and Swift phone sources and tests. The iOS app test now
checks the pinned keys and the localized substitution.

## Copy available to UI lanes

| Surface | Existing fallback, stand-in, or placement | Pinned copy |
| --- | --- | --- |
| Drive scope | `DriveCopy` already prefers the pin in all eight places. The former fallback values match every locale and can be removed from `DrivePendingCopy.desktop`. | Under `src.matrix.drive-copy.matrixDriveCopy`, `search`, `searchEmpty`, `viewMode`, `listView`, `gridView`, and `preview.error`, `preview.loading`, `preview.unavailable` |
| Researcher hire | The own-assistant section in `AssistantNewSheet.swift` uses `copies.createAssistant` (Create assistant / Tạo trợ lý). | `src.matrix.roster-create-copy.copies.makeYourOwn` (Make your own / Tự tạo trợ lý) |
| Video consent wait | `TurnStatusPendingCopy` supplies English when the lookup is absent. `WorkingLineRow` already prefers the pin, which now supplies the five locales. | `shared.matrix-status-line-copy.matrixVideoConsentWaitCopy` |
| Connections | `AccountConnectionsSections` reads `connections.subscriptions` (Subscriptions / Gói đăng ký) for the first heading. Its existing `connections.dataAndTools` read now resolves to Apps & data / Ứng dụng và dữ liệu. | `src.matrix.mobile-copy.mobileScreensCopy.connections.aiPlans` (AI plans / Gói AI) for the first heading |
| Persona About | `AssistantCard` uses `purposeLabel` for its inline field (What does %1$@ help you with?). The About editor can use the new field label and has copy for its section, edit action, empty state and title. | Under `src.matrix.assistant-card.copy.assistantCardCopies`, `editorWhat`, `sectionAbout`, `aboutEdit`, `aboutEmpty`, `editorTitle` |
| Model picker | The generic `modelsSignedOut` line can give way to `chatgptSignedOut` when the state is specific to ChatGPT. The other cues are available for their matching row or control. | Under `src.matrix.model-picker-copy.COPY`, `chatgptSignedOut`, `signInAgain`, `macsOff`, `machineOn`, `machineOff`, `aMac`, `modelSources` |
| Disabled Stop | The phone has no unavailable-target hint on that control. | `src.matrix.mobile-copy.mobileScreensCopy.cloud.stopTargetUnavailable` |
| Desk routine overflow | The desk currently lists the returned routines under More. The new count copy is available when it can identify overflow. | `shared.matrix-agent-desk-copy.matrixAgentDeskCopy.moreRoutines` and the `n=0`, `n=1`, `n=null` branches |
| Run status | The other ten status keys are available when the phone has a matching state. | `checkingLine` and eight `matrixAgentStatusCopy` keys under `shared.matrix-agent-status-copy`, plus `shared.matrix-status-line-copy.matrixProgressCopy.done` |

Drive continues to use its phone-only folder-scope string. Researcher hire
continues to use `src.matrix.launch-copy.copies.gettingReady` while the chat
starts. The persona read-only message still has no desktop equivalent. The
producer record, `docs/mobile-export-wave4-phone-catchup.md` at the pinned
revision, lists every exported key and argument.

## Verification

- The importer’s `validate` and `--verify` passed. The catalog audit found zero
  retired display names across 22,464 localized values and no paid/bonus split
  or VND rate in the repin. The existing checkout price formatter is unchanged.
- Copy pin, importer, native catalog, project sources, Info.plist localization,
  and design lint unit tests passed (40 tests). `python3 scripts/design_lint.py`
  and `git diff --check` passed.
- The changed iOS files passed `swiftc -frontend -parse`. A Swift probe of the
  built `AtumCopy` module resolved all three panel keys in all five locales,
  including the exact app-name substitution. The app build and
  `AppSidePanelStateTests` are part of the hosted lane check below.
- Run the outbound guard as a standalone command from the committed lane head:
  `python3 scripts/public_guard.py --base origin/main --head HEAD`.

The focused SwiftPM run passed 49 tests with one build job and a scratch path
on the test volume. It covered `AtumCopyTests` (16), `ChatCopyContractTests`
(11), `SidePanelCopyTests` (3), and `AccountConnectionsTests` (19).

```sh
swift test --package-path ios \
  --scratch-path /Volumes/AtumTestFlight/w4-d-wave4-catchup/spm -j 1 \
  --filter 'AtumCopyTests|ChatCopyContractTests|SidePanelCopyTests|AccountConnectionsTests'
```

The coordinator can dispatch the hosted lane check after pushing the lane to
the corresponding `wip/` branch. The hosted lane builds the app and runs the
panel app test. See [Hosted lane check](../ci-lane-check.md).

```sh
gh workflow run lane-check.yml --repo atum-platform/atum-mobile-client --ref main \
  -f ref=wip/w4-d-repin-wave4-catchup \
  -f app_tests="AppSidePanelStateTests" \
  -f swift_filter="AtumCopyTests|ChatCopyContractTests|SidePanelCopyTests|AccountConnectionsTests"
```
