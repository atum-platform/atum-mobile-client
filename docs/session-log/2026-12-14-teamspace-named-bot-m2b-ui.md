# 2026-12-14 — Named company bot, Wave M2b UI (REQ-TEAMSPACE-SLACK-UX-NAMED-BOT-01)

Branch `feat/ios-teamspace-named-bot-m2a-core`, on top of the M2a core commit `46931dfe`.
Built by Claude Opus 5.5 (UI/UX authority). Committed locally only: no push, PR or CI.

## What changed

- **Display rules** (`ios/Sources/AtumNativeAPI/CompanyBotProfileDisplay.swift`, pure Foundation):
  - `CompanyBotIdentity.resolve(profile, companyID:)` returns the server's effective name,
    the assigned `@*_bot` handle and the `mxc://` portrait. If the profile
    is missing, disabled or for another company, it returns `.legacyFallback`,
    and the caller keeps its existing "Chief of Staff" label and generic face.
  - `decorate(_:)` gives the bot's mention candidate (matched on `agentUserId`) its name
    and handle. It never adds a candidate.
  - `CompanyBotEditorAccess` returns `.owner` only when the store's `canEdit` and the
    profile's `canEdit` are both true and the owner definition is present. It returns
    `.readOnly` for members and admins. It returns `.hidden` for disabled, forbidden,
    idle, failed or foreign profiles.
  - `CompanyBotPortraitChoice` writes only an `mxc://` from a Matrix media upload.
    An `https://` URL or a failed upload refuses the save.
  - `CompanyBotProfileEditorDraft` sends only changed fields. An unchanged legacy name
    over 40 characters is never checked again (Plan §4.1). The model, reasoning and skills
    are written back unchanged. The handle can be submitted only after a check reports
    "available" for that exact handle and no 30-day cooldown is running.
    `rebase(onto:)` keeps the owner's edits after a `409 revision_conflict`.
- **Store wiring** (`LiveAppModel.swift`):
  - `companyBotProfile` (`CompanyBotProfileStore`) is bound by `syncCompanyBotProfile()`.
    That method runs at the end of every `syncCompanyPeopleRoles()`, so it shares the
    account, domain-client, open-company, leave and Personal-space fences.
  - Every store state change goes to `CompanyWorkspaceModel.setBotIdentity`. Only the
    open company gets the identity; every other company and room gets the fallback.
    `resetAccountState` clears it.
  - `uploadCompanyBotPortrait` uploads PNG bytes through the account's Matrix client and
    returns only an `mxc://` URI.
- **Surfaces**:
  - Direct messages row (`ConversationViews.swift`): name, `@handle` subtitle,
    `CompanyBotFace`, and search on name and handle.
  - Private chat header (`openConversation` title) and Activity/Saved room labels
    (`teamSpaceRoomLabel`).
  - Channel and thread mention candidates (`LiveAppModel`, `RoomThreadsReads`).
- **Settings › AI** (`CompanySpaceViews.swift` → new `ios/App/Company/CompanyBotProfileViews.swift`,
  `AtumMobile` target only):
  - Everyone with a profile sees an identity card. The owner also sees "Customize bot",
    which opens `CompanyBotProfileEditor`.
  - The editor has:
    - A conflict banner on Liquid Glass.
    - A preview.
    - A preset portrait row and "Remove photo".
    - A display-name field with live validation.
    - A handle field with a debounced check, a fixed `_bot` hint, a pending-hold row, and
      the availability or cooldown note.
    - An instructions field and a read-only Model line.
  - Reasoning and skills are kept but not drawn (Plan §3.4 excludes them).
  - The editor closes when owner access goes away.
  - The legacy card is unchanged when the profile is off or there is no bot-profile hook.
- Strings come only from `CompanyBotProfilePendingCopy`, with the pinned export taking
  precedence, and from existing export keys (`assistantCardCopies.*`,
  `shared.matrix-alias-copy.copy.*`, `desktop.atum.account.handleFailed`,
  `roster-create-copy.handlePlaceholder`). The new code adds no raw design values.

## Known gaps / follow-ups

- The 8 preset portrait PNGs (`company-bot-portrait-01…08`, the `AV` pack) are not in
  `Assets.xcassets` yet. Until they ship, the preset row and the local default preset
  face are not drawn: presets are offered only when their image is bundled. Every other
  part of the editor works. Adding the asset set turns the row on without code changes.
- Not done here, per the Plan's M2 scope: choosing a custom photo (crop and upload), the
  DM intro, hiding legacy welcomes, notification titles, and per-send mention-ledger
  identity.

## M2 review and fixes

The server supplies a localized default even when `isNamed` is false. Keep that flag
for the editor nudge and show the effective name everywhere. The chat header reads
room info as well as the conversation title, so both use the current private bot.
Channel and thread pickers decorate original room members when drawn, including
when the profile arrives after the roster. Pending handles remain private.

The router now signals actual space changes synchronously. The workspace's last
selected company can outlive the switch to Personal. Account teardown, loss of
membership, owner demotion and definitive refusals invalidate outstanding operations
and clear owner data. An editor checks its opening generation across portrait upload
and both writes. A reopened draft keeps the handle and preset and repeats availability
validation. A conflict uses a fresh GET with the same refusal handling as an ordinary
read. The changed-field write remains a POST under the frozen v1 contract.

Regression cases cover suspended saves, checks and reads, denial during conflict
recovery, disabled payloads, server defaults and draft restoration. Recheck the
filtered package suite, all App sources with Swift 6 parse, simulator typechecking,
project and Python checks, design lint and the public guard on the local commit.
The simulator typecheck uses temporary Matrix and Textual declarations. A full
linked build and device interaction still belong to the Mac build lane.

## Original builder verification

- `swift test --package-path ios --filter 'CompanyBotProfile|CompanySpacePolicy'` passed:
  40 AtumDesignTests tests (17 new in `CompanyBotProfileDisplayTests`) and 7 AtumChat
  tests. The trap removed `ios/.build`.
- Swift 6 `swiftc -typecheck`, `arm64-apple-ios26.0-simulator`, iPhoneSimulator 27.2 SDK.
  Modules were emitted from source, with an empty `MatrixRustSDK` stand-in:
  - Primaries: `CompanyBotProfileViews`, `CompanySpaceViews`, `CompanyWorkspaceViews` and
    `ConversationViews`, with every App file that does not import the SDK as secondaries,
    plus `CompanyWorkspaceModel`. The primaries had 0 errors.
  - `CompanyWorkspaceModel` showed only missing SDK-file types; its edited regions had
    no errors.
  - A probe copying the new `LiveAppModel` methods verbatim, with stand-ins: 0 errors.
  - An injected argument swap was caught, so the check is real.
- Full `ios/App/**/*.swift` Swift 6 `-parse` passed.
- `plutil -lint` passed, with no duplicate object IDs.
- `tests/test_ios_project_sources.py`, `tests/test_info_plist_localization.py`,
  `tests/test_copy_keys_in_pin.py`, `tests/test_app_review_hygiene.py`,
  `tests/test_scroll_edge_seam.py` and `tests/test_design_lint.py` passed.
- `scripts/design_lint.py` passed. `public_guard.py --base main` passed.
- Not run: `xcodebuild` (MacBook Air rule), App, UI and test targets, simulator, device.

## 2026-12-15 — Preset portrait pack 1

The app catalog now includes all eight portraits in the order used by the Swift
manifest. This enables the owner editor's preset row and the local default on
the settings card and Direct messages row. The existing save path uploads PNG
data to Matrix and writes the resulting media URI. Creator integration and
custom photo selection remain separate work.

The public workflow lists its Python tests explicitly. The Ubuntu `resources`
job now runs `tests.test_company_bot_portraits` so a missing asset, a changed
digest or a mismatch with the Swift catalog fails CI. The test uses pinned
digests and requires no Desktop checkout.

Local checks matched all eight files byte for byte with Desktop pack 1.
`actool` and `assetutil` confirmed eight flat, universal 512 × 512 RGB images
for both iOS and the simulator. The portrait, App Review hygiene and project
source tests passed, as did design lint. A live owner save and reopen still
needs verification on a signed-in device.
