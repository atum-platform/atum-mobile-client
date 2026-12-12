# 2026-12-13: Apple on this iPhone, S4u UI (REQ-APPLE-INTEGRATIONS-01 Wave 3)

- **What changed:** the iPhone UI on top of the merged S4m engine (`main@87560549`),
  everything still behind `AppleSourcesFeatureFlag` (Release compiles it to
  `false`; a founder Debug build turns it on with `-AtumAppleSourcesBridge YES`).
  - `ios/Sources/AtumChat/AppleSourcesPendingCopy.swift`: Neon's locked C0 copy
    (2026-12-13, sections B–H, 74 keys × 5 locales) verbatim, generated from the
    spec tables, namespace `shared.matrix-phone-apple-sources-copy.copy.`. The
    export wins once it carries a key (`text(_:locale:exported:)`). The section A
    purpose strings are mirrored as `purposeStrings`.
  - `ios/App/Apple/Views/`:
    - `AppleConsentSheet.swift`: the pre-transmission disclosure and the in-chat
      card (`AppleContextCard`). Third-party AI consent shows first when it is off;
      the disclosure's Allow does nothing until it is on (`AppleConsentFlow`).
    - `AppleConfirmSheet.swift`: the exact preview. It shows every value under
      `field.*` labels, the destination and the reason line. Save answers
      `.confirmed`; Cancel and a swipe down answer `.dismissed`.
    - `AppleContactPickSheet.swift`: the local picker. Labels come from the
      service (`CNLabeledValue.localizedString`), "None of these" answers
      `.dismissed`, and limited access shows `ContactAccessButton`.
    - `AppleAddedBanner.swift`: the calm line slot for "added" and "timed out".
    - `ApplePromptHost.swift`: the ChatScreen host for the card slot and sheets.
    - `AppleSourcesPresentation.swift`: the copy reader, `\.atumAppleSources`,
      `ApplePromptPresenter` (answers and timeouts) and the Settings row policy.
  - Hosts:
    - `AccountConnectionsSection.swift` adds "Apple on this iPhone" after "Data &
      tools", built from `connectionRow`. Turning a switch on shows the disclosure
      first. A denied source shows the denial line and Open Settings, Contacts
      under limited access shows `ContactAccessButton`, and restricted shows the
      restricted line. The status word can now wrap.
    - `ChatScreen.swift` shows the card in the composer stack and the sheets,
      in assistant chats only.
    - `AppRoot.swift` installs the engine in the environment only while the flag
      is on.
  - `project.yml` adds the Vietnamese base for `NSCalendarsFullAccessUsageDescription`,
    `NSRemindersFullAccessUsageDescription` and `NSContactsUsageDescription`.
    `generate-info-plist-localization.py` gains `APPLE_PENDING`, and
    `InfoPlist.xcstrings` goes from 4 to 7 keys. `PrivacyInfo.xcprivacy` declares
    `Contacts` (linked, not tracking, App Functionality). `Info.plist` and the
    pbxproj are regenerated with XcodeGen 2.46.0.
  - `verify-app-review-bundle.py` now fails an archive that is missing any of the
    three purpose strings (audit §3.3).
- **Decisions and assumptions:**
  - No S4m engine file, `LiveAppModel`, `LiveMatrixSession`, NSE or vendored
    design file was touched. The only file outside §3.2 is a one-line
    environment hook in `AppRoot.swift`.
  - The disclosure shows every time a switch goes from off to on, not only the
    first time. That needs no extra state and repeating it costs nothing.
  - The in-chat card's Allow opens the disclosure sheet (C0 §C says it shows on
    first enable "from Settings or the in-chat card"). Only that sheet's Allow
    answers `.allowed`, which may raise the iOS dialog.
  - Declining the AI prerequisite answers `.dismissed`, not `.notNow`, so it
    starts no 30-day quiet period for the source.
  - A prompt that leaves unanswered after a full 90 s on screen shows
    `confirm.timedOut` or `card.expired`. A prompt that leaves earlier (Stop, a
    remote cancel, the background, or a queued prompt that timed out early)
    shows nothing, so the app never claims a timeout that did not happen.
  - A swipe down counts as an answer only for the prompt still active and
    unanswered. A sheet that closes because its prompt finished changes nothing.
  - Prompts show only in assistant chats (`store.kind == .assistant`), and since
    R2 only in the chat of the room whose request raised them.
  - "Needs permission" with iOS never asked (`notDetermined`) shows no Open
    Settings: iOS Settings has no row for the source yet, and turning the switch
    off and on asks again.
  - `reason.destinationShared` is locked and tabled but not reached. The engine
    folds shared and unverified destinations into one reason (G4).
- **Known follow-ups:**
  - **Added banner trigger (S4m):** the engine has no echo hook for the UI. Call
    `ApplePromptPresenter.showAdded(.init(operation))` (or an equivalent seam on
    `ApplePromptQueue`) after `ledger.finish(.ok)` in `AppleDeviceBridge.write`.
    The view and copy are ready. The trigger was not faked from the Save tap,
    because a save can still fail.
  - **App Review watch list:** the copy key `consent.withdraw` puts one more
    `withdraw` into the Mach-O `strings` output (C0 §6 #1). No user-facing value
    contains it. At archive time on the mini, review that delta and record it
    with `--write-baseline`.
  - **Assembly:** the coordinator regenerates the pbxproj once on the merged
    tree (§3.3). This lane's pbxproj also churns the `AccountHandleChanges*`
    UUIDs: main's committed project did not match a fresh XcodeGen run.
  - **Contacts in Settings:** under limited access, Settings shows
    `ContactAccessButton(queryString: "")` as the spec asks. Check on a device
    that it renders well with an empty query.
- **Verified (Air, no xcodebuild):**
  - `swift test --filter AtumChatTests`: 1,436 tests, 0 failures, including 6
    new `AppleSourcesPendingCopyTests`.
  - `swiftc -parse -swift-version 6` passed on every added or modified Swift file.
  - An iOS 26 simulator typecheck under `-swift-version 6` of the six new view
    files, the Settings section code and the new AppTests passed, against the
    real `ApplePromptQueue` and an AtumChat module built for the simulator, with
    signature-matched stubs for `LiveDesign`, `AtumKit` and the engine.
  - `plutil -lint` passed on the Info.plist, PrivacyInfo and pbxproj, with no
    duplicate pbxproj IDs.
  - `design_lint` passed, as did the `test_app_review_hygiene`,
    `test_ios_project_sources`, `test_info_plist_localization` and
    `test_copy_keys_in_pin` unit tests. `scripts/tests` ran 23 tests, all
    passing.
  - The full `tests/` discover run fails only on SDK, icon and screenshot tooling
    checks, the same set as on base `87560549`.
  - `AppTests/AppleSourcesViewsStateTests.swift` is written and typechecked but
    not run (mini only).
- **Next:** the coordinator runs `AppleSourcesViewsStateTests` and an app build
  on the mini, does a cross-family review, then the F4 live proof with
  `-AtumAppleSourcesBridge YES`. The flag stays off until that proof passes and
  the owner signs off App Privacy in App Store Connect.

## R2: Sol R1 fixes (branch `feat/apple-integrations-s4u-ui-r2`, on `e5306627`)

- **P1 #1, consent swipe:** swiping the disclosure sheet down now answers
  `.dismissed`, the same as the confirm and the picker. The waiter returns at once
  and the prompts behind it move up, instead of waiting out the 90 s deadline.
  The existing test now asserts this (`testSwipingTheConsentDisclosureDownDismissesItAndUnblocksTheQueue`).
- **P1 #2, Settings after AI consent is revoked:** the disclosure's Allow in
  Settings calls `AppleSourcesEngine.turnOnFromSettings`. It re-reads AI consent
  on the main actor and passes `AppleRequestFence.settingsPermissionAuthorizer(for:)`
  into `setSwitch`. That closure is lock-backed: it checks the AI consent that
  `LiveAppModel` syncs and the source's switch on the service executor, right
  before the OS dialog, the same check the in-chat path makes. Settings no longer
  uses `unfenced`. Covered by `testRevokingAIConsentAfterSettingsAllowBlocksTheOSDialog`.
- **P1 #3, prompts in the wrong chat:** `ApplePromptQueue.enqueue(_:roomID:)` records
  the room of the request, and `AppleDeviceBridge.ask` passes `request.roomID`.
  This is the only S4m change, one line. `ApplePromptPresenter` takes the chat's
  room on every call: `prompt(_:room:)` returns the active prompt only for that
  room, and `answer` and `sheetDismissed` ignore any other room's prompt.
  `ChatScreen` passes `store.roomID`. A prompt with no room shows in no chat.
  Covered by `testAPromptForRoomAIsNeitherShownNorAnsweredInRoomB` and
  `testAPromptWithoutARoomShowsInNoChat`.
- **P1 #4, v1.0.12 metadata:** `verify-app-review-bundle.py` requires the three
  purpose strings only when one of our executables links EventKit, Contacts or
  ContactsUI (the `/System/Library/Frameworks/...` load-command paths are in the
  Mach-O bytes), or when Info.plist declares any of the three. v1.0.12
  (`d7ed43e5`) imports neither framework. Every S4m or later archive links
  EventKit, so dropping the keys cannot skip the check. The `1.0.12` fixture is
  back to having no keys and passes. New S4u fixtures check that all three keys
  pass, each missing key fails, and no keys at all fails.
- **P2, `card.denied`:** `AppleSourcesPendingCopy.denied(source:locale:exported:)`
  looks up the export with the source title as its one argument
  (`design.text(key, words:)`). The generic zero-argument reader skips
  `card.denied`. Covered by an AtumChat unit test.
- **P2, timeout line:** the queue keeps the last 16 outcomes
  (`outcome(of:)`). The presenter shows `confirm.timedOut` or `card.expired` only
  when the prompt that was on screen ended `.timedOut`. A late Stop or background
  never reads as a timeout. The clock heuristic is gone.
- **Verified (Air, no xcodebuild):**
  - `swift test --filter AtumChatTests`: 1,437 tests, 0 failures.
  - `swiftc -parse -swift-version 6` passed on every modified Swift file.
  - An iOS simulator typecheck under `-swift-version 6` (SDK 27.2, target
    `ios26.0-simulator`) passed. It used the real `ApplePromptQueue`,
    `AppleSourcesState`, `AppleSourcesService`, `AppleWriteLedgerStore` and the
    fence and engine slice of `AppleDeviceBridge.swift` (without MatrixRustSDK),
    plus every Apple view, the Settings section code, a ChatScreen-shaped host
    probe, `FakeAppleSourcesService` and `AppleSourcesViewsStateTests`.
  - `AppleSourcesViewsStateTests` also ran for real as a macOS XCTest
    executable: 14 of 14 passed. The picker-row test was left out because it
    needs `ContactAccessButton`, which is iOS-only. Reverting each fix makes the
    matching new test fail; the consent-swipe revert hangs on the deadline.
  - `plutil -lint`, `design_lint`, the 5 named `tests.*` modules (49 tests),
    `scripts/tests` (27 tests), `public_guard` and `git diff --check` all
    passed. Nothing under `ios/Vendor/AtumDesign` or `ios/Notifications`
    changed.
  - Still mini-only: running the full AppTests target and an app build.
