# REL-B2: third-party AI consent, usage-data choice, privacy manifests

Lane REL-B2 for App Store 1.0 (owner decision, 1 Dec 2026: ship once the hard
blockers clear). Source audit: `docs/release/app-store-1.0.md` on
`origin/docs/rel-sub-app-store-pack`, items B2, B5 and B6.

- Branch: `feat/rel-b2-ai-consent-privacy`, based on `origin/feat/r17-integration`
  (release PR #129, which carries the auth rework).
- Scope: the iPhone app only. No server, platform or privacy-policy text changes.
  The policy-text changes this lane proposes are listed for the owner at the end.

## 1. Inventory

### Apple's requirement

Guideline 5.1.2(i), updated November 2025: an app must clearly disclose where
personal data will be shared with third parties, **including third-party AI**,
and must get explicit permission before sharing it
([Apple news, 13 Nov 2025](https://developer.apple.com/news/?id=ey6d8onl);
[App Review Guidelines §5.1.2](https://developer.apple.com/app-store/review/guidelines/#data-use-and-sharing)).
Atum's assistants answer through Atum's AI gateway and OpenRouter. The privacy
policy says so, which means whatever the person sends an assistant reaches a
third-party model provider. Developer-forum reports show App Review rejecting
apps where the reviewer never saw the consent, so the question has to appear
in the reviewer's normal path. Here it appears right after sign-in.

### What the desktop does (atum-desktop `da496acd`, read-only)

| Topic | Desktop behaviour | Evidence |
| --- | --- | --- |
| Third-party AI consent | **None.** The `aiConsentTitle`, `aiConsentHelp`, `allow` and `notNow` keys exist only in the catalog marked "Phone-only shared material for P0; no desktop screen consumes this catalog". No desktop screen asks before sending content to assistants. | `apps/desktop/src/matrix/mobile-copy.ts:136-168` |
| Closest desktop consents | (1) Per-app consent for Moon and Andy, recorded on the server with a `disclosure_version` (`botConsent`). (2) "Runs in Atum Cloud; creating accepts the Cloud terms." when an assistant is created. (3) The account's cloud placement reports the active cloud disclosure version on `POST /assistant`. | `app-bots/setup-card.tsx:262-726`, `roster-create-copy.ts:24`; phone mirror at `ios/App/LiveAppModel.swift` `placeAssistantInCloud` |
| Server record of AI consent | **None.** atum-platform (`06ed82f4c`) has no AI-provider consent endpoint. The only server consents are app-bot consent and the cloud disclosure version. | `grep` over atum-platform |
| Design intent | The design export has an `ai-consent` screen (title, help, **Allow** → cloud consent, **Not now** → chat). It also has an "Allow AI providers…" row in Settings and in Reply settings that opens that screen. | `ios/Sources/AtumPrototype/Fixtures/native-catalog.json`, screens `ai-consent`, `settings`, `reply-settings`, `cloud-consent` |
| Usage-data ("Share usage data") | One install-wide switch, **on by default**. It is kept in a local settings file, not on the server. A missing file means the default (on), and a damaged file means off. It lives in Settings › Privacy & security › Reporting. | `electron/atum-observability.ts:27-77`, `src/matrix/desktop-settings.tsx:26-160` |
| Usage-data on sign-in | The doc comment on `MatrixSignIn` says the footer includes "usage sharing (one small switch, on unless the person turns it off)". The **approved sign-in board renders no switch**, though: `SignInFooter` draws only the legal line and the language, and `MatrixUsageSharing` is defined but mounted nowhere. | `src/matrix/sign-in.tsx:71-105`, `desktop-settings.tsx:53` |

**Desktop/policy mismatch (reported, not guessed at):** the policy says usage
data "is shown on the sign-in screen". The desktop documents that placement
but doesn't render it today. See the owner decisions at the end.

### The phone's exported copy

All four keys are in `ios/Vendor/AtumDesign/Localizable.xcstrings` in en, vi,
ja, zh and zh-Hant. Before this lane, `ios/` never used them.

| Key | en |
| --- | --- |
| `src.matrix.mobile-copy.mobilePhoneCopy.aiConsentTitle` | Allow AI providers to process your task? |
| `src.matrix.mobile-copy.mobilePhoneCopy.aiConsentHelp` | Atum sends the messages and files you choose to third-party AI providers to answer and carry out your task. |
| `src.matrix.mobile-copy.mobilePhoneCopy.allow` | Allow |
| `src.matrix.mobile-copy.mobilePhoneCopy.notNow` | Not now |

The usage-data switch reuses Settings' existing `shareUsageData` and
`shareUsageDataHelp` (`shared.matrix-settings-revamp-copy.phoneSettingsCopy.*`).

### Where the phone's first run can host the prompts

- `AppRoot.body` switches on `LiveAppModel.stage`. The welcome screen
  (`S6WelcomeScreen`) covers `.signedOut` and the in-progress sign-in stages.
  The shell mounts in `.signedIn(account)`, behind an optional launch-restore
  cover.
- Hosting the AI question on the sign-in path could hold or loop sign-in, which
  the owner's hard rule forbids. It is therefore a sheet on the mounted
  signed-in shell, presented only once the launch cover is gone.
- The usage-data switch goes on the welcome screen under the legal line, where
  the policy and the desktop's documentation place it.

### Paths that send content to assistants

| Path | Code | Handling |
| --- | --- | --- |
| Assistant chat composer (text, attachments, voice notes, model picker) | `ChatScreen` → `ChatComposer` | Gated: the consent card takes the composer's place in `store.kind == .assistant` chats. |
| Empty-chat starter prompts | `EmptyChatGreeting.onPickStarter` | Gated: disabled while the card shows. It only fills the draft anyway. |
| Share extension → app delivery | `ShareIntake.directory` → `ShareQueueDelivery` | Gated: the Share directory drops `.atum` and `.assistant` chats until the person allows. |
| Forward to own assistant | `LiveAppModel.forwardScope` (`RoomForwarding.swift`) | Gated: an own assistant is no destination until the person allows. |
| Agent Screen "Ask" | `LiveAppModel.agentScreenEntry` | Gated: no Screen entry until the person allows. |
| Moon and Andy | `AppOnboarding*`, platform `botConsent` | Unchanged: they keep their own server-recorded consent, as on the desktop. |
| ChatGPT-with-Google training | `ChatGPTTrainingConfirm` | Unchanged: it has its own server-recorded confirmation. |
| Voice-note transcription with Groq | `VoiceNoteTranscription` | Unchanged: it asks on its own. |
| Group chats with assistant members; Team Space agent rooms that aren't `.assistant`; assistant instructions and routines edited in Settings | various | **Not gated.** These are known gaps for the owner (see below). |

### Moon intake

`AppOnboardingViews.intake` collects `preferred_name`, `dob`, `birth_time`,
`birth_city` and `gender` (field labels at `AppOnboardingCopy.swift:66-77`,
required schema at `AtumNativeAPI/AppOnboarding.swift:50-56`).
`LiveAppModel.submitAppIntake` → `NativeDomainClient.submitAppIntake` posts the
fields to `apps/<slug>/bot/intake` on the account's authenticated domain
client, so the data is linked to the account. Preferred name is already
declared as `Name`. Date of birth, birth time, birth city and gender match no
specific Apple type: birth city describes neither the user's nor the device's
location, and gender is not in Apple's Sensitive Info list. They therefore go
under **Other Data Types**, linked, for App Functionality.

### Share extension data use

`ios/Share` reads the app-published `ShareDirectory` (account and chat list)
from the App Group. It copies the shared items (text, links, images, videos
and files) and the caption into an App Group job folder (`ShareQueue`). It
donates `INSendMessageIntent` interactions locally. The extension has **no
network code**: the app uploads the job later (`ShareQueueDelivery`).
Required-reason APIs on the extension's path: `ShareQueue.begin` reads
`.creationDateKey` on its own App Group folders (FileTimestamp C617.1). The
extension's own sources use no UserDefaults, boot time or disk capacity.
`ShareQueue.diskBytes` sums `.fileSizeKey`, which is not a required-reason API.

### Existing REL-9 audit

`docs/ports/release-blockers.md` § REL-9 had tables for the app and the
Notifications extension only. The Share extension was added after REL-9 and
had an empty `NSPrivacyCollectedDataTypes`.

## 2. What was built

### (a) Third-party AI consent

- **Store and rule** (`ios/Sources/AtumChat/AIProviderConsent.swift`):
  - `AIProviderConsentChoice` is `allowed` or `declined`.
  - `AIProviderConsentStore` keeps one value per account in UserDefaults. The
    key is a SHA-256 digest of the Matrix user ID, never the ID itself. An
    unreadable value reads as unanswered, never as Allow. The value survives
    sign-out.
  - `AIProviderConsentPolicy` holds the shared rule for the prompt, assistant
    content and Forward.
- **Once, after sign-in** (`AppRoot`, `AIProviderConsentSheet`):
  - The sheet appears on the mounted `.signedIn` shell when the account has no
    answer and the launch cover is gone.
  - It cannot be swiped away. Allow and Not now both close it with a local
    write that cannot fail.
  - If it ever closes without an answer, it is not presented again until the
    next launch, so it can't loop.
  - Sign-in itself is untouched.
- **Declining keeps a way forward:**
  - Not now leaves the normal shell: chats with people, Settings and Sign out
    all work.
  - Assistant chats stay open and readable. The card (title, help, **Allow**)
    replaces only the composer (`ChatScreen.composerArea`), and Back leaves.
  - Share and Forward hide assistant targets, and the Agent Screen entry is
    hidden.
- **Changing the answer later:** Settings › Privacy › Memory has a switch
  labelled with the exported title and help (`account.ai-provider-consent`),
  following the design export's Settings row.
- **Logging:** `atum.session stage=ai_provider_consent outcome=allowed|declined`
  is logged locally. Nothing goes to the network.
- **Storage:** the choice is device-local, because neither the desktop nor the
  platform records it.

### (b) Usage-data choice at first run

- `S6WelcomeScreen` takes an optional `usageDataEnabled` and
  `setUsageDataEnabled`. The live `AppRoot` passes `LiveReporting.shared`, so
  the switch is the same `TelemetryConsent.usageDataKey` value as Settings ›
  Privacy › Reporting.
- The default stays on for a fresh install. That matches both the desktop and
  the policy.
- Fixtures and previews that predate the switch pass nothing and draw no
  switch, so their screenshots are unchanged.
- The crash-reports switch stays in Settings only. The policy names only usage
  data on the sign-in screen.

### (c) Privacy manifests

- `ios/App/PrivacyInfo.xcprivacy`: added `NSPrivacyCollectedDataTypeOtherDataTypes`
  for Moon's intake (date of birth, birth time, birth city and gender). It is
  linked, not tracking, and for App Functionality.
- `ios/Share/PrivacyInfo.xcprivacy`: the extension now declares the content it
  stages, following the Notifications extension's conservative precedent:
  `EmailsOrTextMessages` (shared text, links and caption), `PhotosorVideos` and
  `OtherUserContent` (files). Each is linked, not tracking, and for App
  Functionality. FileTimestamp C617.1 stays, with its evidence now recorded.
  These types are already in the app manifest, so the aggregate label doesn't
  change.
- `tests/test_ios_project_sources.py` now checks the Share manifest and
  `OtherDataTypes`.
- `docs/ports/release-blockers.md` REL-9 tables are updated.

### Debug fixtures and tests

- **S6 scenario `consent.first-run`** (`S6ScriptedHost`): the real welcome with
  its switch, a scripted sign-in, and the real sheet and rule over a store that
  starts empty on each launch. It has probe texts for the answer and the
  usage-data switch, plus a Sign out.
- **Scripted chat flag `-AtumScriptedAIConsentDeclined`**
  (`AtumLaunchArguments.scriptedAIConsentDeclinedFlag`): an assistant chat
  shows the card, and Allow is logged to `ai-consent.txt`.
- **Unit tests:**
  - `ios/Tests/AtumChat/AIProviderConsentTests.swift` (7 tests): per-account
    storage, survives sign-out and sign-in, an unreadable value is never
    Allow, the key holds no ID, the prompt shows once, only Allow reaches
    assistants, and the Forward scope.
  - `ios/Tests/ShareQueueTests.swift` `testAssistantChatsNeedAIProviderConsent`.
- **UI tests** in `ios/UITests/S6SystemUITests.swift`:
  - `testU18UsageSwitchAndAIConsentOnceAfterSignIn`: the switch is on and
    turns off; nothing is asked before sign-in; the question appears after
    sign-in; Not now keeps the shell and Sign out; sign-out then sign-in
    doesn't ask again.
  - `testU19AssistantChatAsksBeforeContentReachesAI`: the card replaces the
    composer; Allow restores it and is logged; a people chat is never gated.
- **No new project files.** `xcodegen generate` on the clean base rewrote about
  1,000 lines of unrelated pbxproj, so it was reverted. New code lives in
  existing app files and in SwiftPM targets, which pick up new files
  automatically.

## 3. Verification

Swap had only 809 MB free (and later 748 MB), below the 1.5 GB threshold, so
**the local Debug compile was skipped**. No `swift test` or `xcodebuild` ran
locally. The Swift evidence comes from the hosted lane check below.

| Check | Result |
| --- | --- |
| `plutil -lint` on the app, Share and Notifications manifests | OK |
| `python3 -m unittest -v tests.test_ios_project_sources` | 6 tests OK, including the extended manifest test |
| `python3 -m unittest discover -s tests` | 7 failures and 34 errors: **identical to clean HEAD** (all are SDK-pin and SDK-artifact tests this lane does not touch) |
| `python3 scripts/design_lint.py` | OK (561 baseline findings) |
| `git diff --check` | OK |
| `xcrun swiftc -parse` on every changed and new Swift file | OK (syntax only, not a type check) |
| `python3 scripts/public_guard.py --base origin/main --head HEAD` | exit 0 (see the session log) |

### Hosted lane-check dispatch (coordinator)

After the coordinator pushes this commit to `wip/rel-b2-ai-consent-privacy`:

```sh
gh workflow run lane-check.yml --ref main \
  -f ref=wip/rel-b2-ai-consent-privacy \
  -f app_tests="S6PresentationTests AccountSettingsStateTests" \
  -f swift_filter="AIProviderConsentTests|ShareQueueTests|ChatActionParityTests|AppBotPolicyTests"
```

UI evidence (hosted `ui-tests.yml`):

```sh
gh workflow run ui-tests.yml --ref wip/rel-b2-ai-consent-privacy \
  -f only="S6SystemUITests/testU18UsageSwitchAndAIConsentOnceAfterSignIn S6SystemUITests/testU19AssistantChatAsksBeforeContentReachesAI"
```

The Debug build-for-testing in the lane check is the first full type check of
this lane.

## 4. Copy gaps

None of the shipped words were invented. Every string is an exported key.
These gaps were found:

1. **No key explains *why* an assistant chat's composer is missing** beyond
   the question itself. The card reuses the title and help, which is enough.
   A shorter in-chat variant would need new copy.
2. **No "withdraw" wording.** The Settings switch reuses the question as its
   label. A statement-style label (for example "AI providers may process your
   tasks") would need new copy in all five locales.

## 5. Owner decisions

1. **Policy text (B6). Proposed, not applied.** The phone now shows the
   usage-data switch on the sign-in screen, which matches the policy. **The
   desktop's approved sign-in board does not** (`MatrixUsageSharing` is
   unmounted). Either the desktop mounts it, or the policy says: "Share usage
   data is on when you install Atum. On iPhone you can change it on the
   sign-in screen and in Settings › Privacy; on Mac, in Settings › Privacy &
   security."
2. **Policy text (B2). Proposed.** Under third-party AI, add: "Before anything
   you send reaches an assistant, the app asks 'Allow AI providers to process
   your task?'. You can change this in Settings › Privacy. Until you allow it,
   assistant chats, sharing to assistants and forwarding to assistants are
   unavailable; chats with people keep working."
3. **Approve the B2 wording** (the exported copy, as already listed in the
   audit's §2).
4. **Known gaps, left ungated:**
   - group chats that include an assistant;
   - Team Space agent rooms whose chat kind isn't `.assistant`;
   - assistant instructions, routines and new-assistant definitions edited in
     Settings.

   Gating these needs product rules, for example whether a group with an
   assistant should block people too.
5. **Device-local storage.** The choice is per account on this device. A
   reinstall or a new phone asks again. A platform endpoint would be needed to
   store it with the account.
6. **App Store Connect label:** add Other Data › Other Data Types (linked, App
   Functionality), as the audit's §4 says.
- 1 Dec (coordinator): lane check 46566692479 failed on a duplicate `@MainActor` on `testU18…` (`S6SystemUITests.swift:661`). Removed the extra attribute.

## 6. Finalize (REL-B4/B2, 1 Dec 2026)

The owner accepted every recommendation. The details are in
`docs/implementation/2026-12-01-rel-b4-b2-finalize.md`,
`docs/release/b4-iap-position.md` and `docs/release/privacy-label-1.0.md`.
Changes against §2 and §5 above:

- **Wording:** the phone copy (`AIConsentPendingCopy`, five locales) now
  replaces the export's `aiConsentTitle`/`aiConsentHelp`. It names OpenRouter
  and the model provider, says what happens on Not now, and gives the
  Settings path. Copy gaps 1 and 2 (§4) are closed.
- **Known gaps 4a and 4b (§5) are closed:** groups and team rooms with an
  assistant or company agent member, and Chief of Staff rooms, are gated in
  the composer, Share and Forward.
- **Storage (§5 item 5) is superseded:** the choice now lives in Matrix
  account data (`io.atum.ai_provider_consent`). The device store is its
  cache, so a reinstall or a new phone doesn't ask again.
- **Gap 4c (§5)** is still open: Settings editors for assistant
  instructions and routines.
