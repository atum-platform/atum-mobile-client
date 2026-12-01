# App Store 1.0 submission pack (iPhone)

Owner decision, 1 Dec 2026: "ship once hard blockers are cleared, and then we keep working." App Store Connect (ASC) version 1.0 is in `PREPARE_FOR_SUBMISSION`.

This pack covers everything a first iOS submission needs **except** three items other lanes own: Sign in with Apple (SIWA), account deletion and in-app purchases (IAP). Where those lanes must fill a value, it says `[SIWA lane]`, `[deletion lane]` or `[IAP lane]`.

- **Paste-ready listing copy** for all five locales: [app-store-1.0-listing.md](app-store-1.0-listing.md).
- **ASC snapshot:** the live state was read on 1 Dec 2026 with GET requests only. No ASC write was made. Review contact and demo credentials were checked for presence only and were never printed.
- **Code evidence:** paths are against `origin/main` `bb8b676a`.

Contents:

1. [Blocker scan](#1-blocker-scan): read this first.
2. [Owner input list](#2-owner-input-list)
3. [ASC field checklist](#3-asc-field-checklist)
4. [App Privacy answers](#4-app-privacy-nutrition-label-answers)
5. [Age rating answers](#5-age-rating-questionnaire)
6. [App Review notes draft](#6-app-review-notes-draft)
7. [Screenshot plan](#7-screenshot-plan)
8. [Notes for the SIWA, deletion and IAP lanes](#8-notes-for-the-siwa-deletion-and-iap-lanes)
9. [Verification and handoff](#9-verification-and-handoff)

---

## 1. Blocker scan

These are risks of rejection, or things that stop submission outright, that the SIWA, deletion and IAP lanes do **not** track. They are ordered by likely impact.

| # | Risk | Guideline | Evidence | Fix | Who |
| --- | --- | --- | --- | --- | --- |
| **B1** | **"Coming soon" and "Not available yet" placeholders show to every public account.** Version 1.0 accounts have no `betaFeatures` (`/me`, `docs/ports/me-beta-features-decoder.md`). For them, the app shows the placeholders below. | 2.1 App Completeness (placeholder content; "coming soon" features are a common rejection). 2.3 / 2.3.1 Accurate Metadata, if the listing describes them. | See the list below this table. | **Owner decision.** (a) For 1.0, hide gated surfaces from non-beta accounts instead of greying them: no Team space tab, no "Coming soon" shelves, rows or Settings section. This goes against the earlier desktop-parity choice in `docs/ports/r16-beta-gates.md`. (b) Keep the greyed surfaces and accept the risk. Giving the review account `betaFeatures` hides the placeholders from the reviewer but not from the public, and the listing would then describe features the public can't reach. Either way, remove or replace the unconditional "Not available yet" row in Connections › Apps. The revised listing copy already drops every gated claim. | Owner, then app lane |
| **B2** | **No explicit permission before personal data goes to third-party AI.** The app never asks before message content goes to third-party AI providers. | 5.1.2(i). Since the Nov 2025 update, apps must clearly disclose where personal data is shared with third parties, **including third-party AI**, and get explicit permission first. Also 5.1.1(i). | Sign-in shows only "Your assistant runs and keeps its memory on Atum's servers." (`signInCloudConsentText`, `ios/App/Auth/S6AuthViews.swift:102`), plus a Terms/Privacy line. The privacy policy says assistant content goes "through the AI gateway and OpenRouter to the AI model provider". The design export already has a consent prompt, `src.matrix.mobile-copy.mobilePhoneCopy.aiConsentTitle` ("Allow AI providers to process your task?") and `…aiConsentHelp` ("Atum sends the messages and files you choose to third-party AI providers…"), in all five locales. **Neither key is used anywhere in `ios/`.** Moon and Andy have their own consent lines (`matrixAppOnboardingCopy.moon.consent` / `.andy.consent`); assistants have none. Settings' memory footer (`memoryDisclosure`, `AccountSettingsDetail.swift:556`) informs but asks nothing. | Show a one-time consent with the exported keys before the first message reaches an assistant, or at first sign-in. Store the acceptance, as the cloud disclosure version is reported today (`LiveAppModel.swift:7159`). Keep "not now" non-destructive: assistant chat stays unavailable until consent; person-to-person chat keeps working. | App lane; owner approves the wording |
| **B3** | **Pricing and availability are not set, so ASC cannot submit.** | Submission requirement. Local law (guideline 5) for territory choice. | `GET /v1/apps/{id}/appPriceSchedule` and `…/appAvailabilityV2` both return `404 NOT_FOUND`: no price schedule or territory availability exists. | In ASC › Pricing and Availability, set the price to **Free** (Protons are the IAP; no paid download). Choose territories. **Exclude France** until a French encryption declaration exists (`docs/export-compliance.md`). **Recommend excluding mainland China:** generative-AI services there need a government licence and the app needs an ICP filing, and Atum has neither. | Owner (coordinator can enter once decided) |
| **B4** | **Moon and Andy run on paid credits bought outside the app.** | 3.1.1 / 3.1.3(b) Multiplatform Services. Items bought elsewhere and used in the app must also be offered through IAP. 2.1, if a reviewer can't get past "link your account". | Onboarding copy: "Link your Moon account to get started." "Each question uses messages from your own Moon account and is paid in Moon, not with Protons." The same holds for Andy (`matrixAppOnboardingCopy.moon.firstContact`, `.moon.terms.4`, `.andy.terms.4`). Linking uses an associated-domain web session (`ios/App/AppBots/AppLinkWebAuthPresenter.swift`). Purchase hosts are blocked in chat (`ios/Sources/AtumChat/LinkPolicy.swift:27-36`), which helps. | **[IAP lane]** to confirm the position: no purchase path or price for partner credits appears anywhere in the iOS app, and the free first messages work. Give the review account linked, funded Moon and Andy accounts, or say in the notes that linking is optional. | IAP lane, owner |
| **B5** | **The ASC App Privacy label is not set, and the manifests miss two collections.** | 5.1.1 / 5.1.2: the label must match what the app collects. | The ASC API does not expose the label, so it must be checked in the ASC UI. Two gaps against REL-9: (1) Moon's intake form collects **date of birth, birth time and birth city** (`ios/App/AppBots/AppOnboardingCopy.swift:68-77`), which is in no manifest. (2) The Share extension has its own `ios/Share/PrivacyInfo.xcprivacy`, added after REL-9 and never audited. | Enter the answers in [§4](#4-app-privacy-nutrition-label-answers), which include **Other Data**. Add `NSPrivacyCollectedDataTypeOtherDataTypes` (linked, App Functionality) to the app manifest and audit the Share manifest in a follow-up code change. | Coordinator (ASC); app lane (manifest) |
| **B6** | **The privacy policy describes a sign-in screen the iPhone doesn't have.** | 5.1.1(i): the policy must accurately describe the app. | Policy: "Share usage data is on when you install Atum and is shown on the sign-in screen." The iPhone sign-in screen has no usage-data line; the switch is only in Settings › Privacy › Reporting (`ios/App/AppRoot.swift:611`). Analytics is on by default (`ios/Sources/AtumTelemetry/TelemetryConsent.swift:3-5`). | Either add the usage-data line and switch to the phone's sign-in screen, or change the policy to say "on the Mac sign-in screen; on iPhone, in Settings › Privacy". | Owner (policy) or app lane |
| **B7** | **Required ASC fields are empty.** | Submission requirement. | Copyright is `null`. Every locale has 0 screenshots (no `appScreenshotSets`). No build is attached to version 1.0. The two newest age-rating questions, `datingAndRelationships` and `sharedLocation`, are `null`. | Copyright: owner (see [§2](#2-owner-input-list)). Screenshots: [§7](#7-screenshot-plan). Build: attach the first build that carries SIWA, deletion and IAP. Age rating: answer **No** to both ([§5](#5-age-rating-questionnaire)). | Owner, coordinator |
| **B8** | **The content rights answer may be inaccurate.** | ASC declaration (legal accuracy). | ASC has `contentRightsDeclaration = DOES_NOT_USE_THIRD_PARTY_CONTENT`. In-app, Moon and Andy are separate providers' services with their own terms (Terms §7: "Apps such as Moon and Andy are separate services. Each app's provider is responsible for it"). | Recommend changing it to "Yes, it contains third-party content, and I have the rights", based on the Moon and Andy contracts. | Owner (legal) |
| B9 | **The support URL is the marketing home page.** | 1.5 Developer Information. | `supportUrl` is `https://atumplatform.com`, the home page, which does carry a `mailto:support@atumplatform.com` link. `https://atumplatform.com/support` returns the home page with status 200 (the site serves every unknown path that way). | Acceptable as-is. Better: publish a real support page and point the field to it. | Owner (optional) |
| B10 | **Some features point to the Mac.** | 2.1 / 4.2 (completeness), low risk. | "Open Atum on your Mac to connect." (`connections.sheet.needsMac`, `AccountConnectionsSection.swift:442`). "Advanced settings for this assistant are managed on your Mac." (`modelMemoryBody`). Core chat runs against the cloud assistant without a Mac (`docs/ports/cloud-only-phone.md`). | Say in the review notes that the iPhone app works on its own and that a few advanced setups live in Atum for Mac. | Coordinator (notes) |

**B1 placeholder surfaces** (non-beta accounts):

- **Team space tab:** one of the four tabs. It is drawn subdued, labelled "Team space · Coming soon", and opens "Coming soon / This place is not ready yet." (`ios/App/Shell/RootTabs.swift:117-142`, `:243-261`; `ios/Sources/AtumChat/TeamSpaceBetaGate.swift`). Every route into Team Space lands on the same page.
- **Discover:** skills and hired assistants show "Coming soon" instead of a price (`StoreBetaGate.requiresBeta`, `ios/App/Store/StoreCommercePresentation.swift:150-165`). Apps marked `coming_soon` in the catalog show "Coming soon" or "Unavailable".
- **New assistant sheet:** the hire shelf button reads "Coming soon" (`ios/App/Chat/Views/AssistantNewSheet.swift:301-308`, `ios/App/Home/ListingHireView.swift:97-143`).
- **Assistant card:** "Find more skills · Coming soon" (`ios/App/Chat/Views/AssistantCard.swift:904-922`).
- **Settings › Team Space:** "Coming soon" (`ios/App/Account/AccountSettingsDetail.swift:737-743`).
- **Settings › Connections › Apps:** a row whose title is literally "Not available yet". It is unconditional, outside the wired branch (`ios/App/Account/AccountSettingsDetail.swift:959-965`), and shows for every account.

**Checked and not a blocker:**

- **Report and Block (1.2, 4.7.1).** Present for people, groups, assistant answers and app bots (`docs/ports/report-block.md`, `docs/ports/report-bot-messages.md`). Message reports go to the homeserver through `Room.reportContent`.
  - The Home row long-press menu does not yet have Report or Block. This is not needed: they are in the chat panel.
  - Guideline 1.2 also expects a way to filter objectionable material and timely action on reports. The review notes must state the moderation process; **owner must confirm the response time** ([§2](#2-owner-input-list)).
  - The Terms' "Acceptable use" section (§6) prohibits harassment, child sexual abuse material (CSAM), spam and impersonation. Sign-in requires 18+ and agreement to the Terms (`src.matrix.sign-in-copy.copies.legal`).
- **Info.plist usage strings.** All four are present and localized in five languages (`ios/App/Info.plist`, `ios/App/InfoPlist.xcstrings`): Face ID, microphone, speech recognition, and photo library add-only.
  - No camera, contacts, location or tracking API is used. A source search for `AVCaptureDevice`, `.camera`, `CNContactStore`, `CLLocationManager` and `ATTrackingManager` found no use.
  - Attachments use the system photo and document pickers, which need no permission string.
- **No background modes declared.** There is no `UIBackgroundModes` key. Push uses APNs with a Notification Service Extension, plus the communication-notifications entitlement and `INSendMessageIntent`.
  - Push entitlement: `ios/App/AtumMobile.entitlements` says `aps-environment = development`. App Store export re-signs it as `production`, and TestFlight builds already validate. Confirm `production` in the archived app's entitlements once, at submission.
- **Export compliance.** `ITSAppUsesNonExemptEncryption = NO` (`ios/project.yml:109`). Every uploaded build shows `usesNonExemptEncryption: false`, so no per-build question. See `docs/export-compliance.md` (France and BIS obligations).
- **Payment links.** PayOS and VietQR purchase hosts are blocked in chat (`LinkPolicy.swift`). No external purchase path was found in the app.
- **Debug and scripted code.** Excluded from Release (`ios/project.yml` Release `EXCLUDED_SOURCE_FILE_NAMES`; REL-1 in `docs/ports/release-blockers.md`).
  - No "TestFlight", "beta", lorem or TODO text found in user-facing strings.
  - The design export's `fixtures/` folder (inert JSON) still ships, which REL-1 records as deferred. It is not reviewer-visible.
- **Links.** All four return 200: `https://atumplatform.com`, `/privacy` and `/terms` (bilingual, with the legal entity and an 18+ section), and `api.atumplatform.com/.well-known/apple-app-site-association`.
- **Device scope.** iPhone only (`docs/device-scope.md`), so no iPad screenshots. The minimum OS of uploaded builds is 26.0.

---

## 2. Owner input list

Only the owner can supply these. Nothing below goes in this public repo; enter it in ASC directly.

| Item | Where in ASC | Current state | What's needed |
| --- | --- | --- | --- |
| Support URL | Version › each locale | Set to `https://atumplatform.com` | Keep it, or give a dedicated support page (B9). |
| Marketing URL | Version › each locale | Set to `https://atumplatform.com` | Confirm. |
| Privacy policy URL | App Information › each locale | Set to `https://atumplatform.com/privacy` | Confirm, and fix the sign-in wording mismatch (B6). |
| Copyright | Version › General | **Empty** | For example, `2026 <legal entity>`. The privacy policy names the operating company. ASC adds the © itself. |
| Legal entity and content rights | App Information › Content Rights | "Does not use third-party content" | Confirm or change (B8). |
| Paid Apps agreement, tax and banking | Business (Agreements) | Not readable through the API | Must be **Active** before any IAP can be sold. The Free Apps agreement is enough only for the free download. `[IAP lane]` depends on this. |
| App Review contact | Version › App Review Information | First name, last name, phone and email are set (presence-checked only) | Confirm they're current and reachable during review. |
| Demo account | Version › App Review Information › Sign-in required | Username and password are set; "sign-in required" is on | Must sign in on the **current** build through the hosted Atum sign-in page, without Google, 2FA or email codes. It must not have beta features (or must, if B1 option b is chosen). It needs a ready cloud assistant, a few seeded chats including a group with a second test person, and optionally linked Moon and Andy accounts (B4). Re-test after the SIWA and deletion lanes land, and never delete this account during review. |
| Review notes | Version › App Review Information › Notes | Set (326 chars). Mentions purchases and AI; **no** mention of deletion, report and block, permissions or SIWA | Replace with the [§6](#6-app-review-notes-draft) draft once the lanes fill their lines. |
| Moderation response time | Review notes, policy | Not stated anywhere | Confirm who reviews homeserver reports and how fast (Apple expects timely action; 24 hours is the usual statement). |
| Territories | Pricing and Availability | **Not set** (B3) | Approve the list; recommend excluding France and mainland China. |
| Price | Pricing and Availability | **Not set** (B3) | Free. |
| B1 decision | — | — | Hide gated surfaces for 1.0, or accept the placeholder risk. |
| B2 wording | — | — | Approve the third-party-AI consent screen (exported copy exists). |
| Andy positioning | Age rating | `healthOrWellnessTopics = false` | Confirm Andy is not marketed as mental-health support; if it is, answer Yes ([§5](#5-age-rating-questionnaire)). |
| Release type | Version › Version Release | `AFTER_APPROVAL` (automatic) | Confirm, or switch to manual release to coordinate with the platform. |

---

## 3. ASC field checklist

Owner column: **O** means owner input is needed; **C** means the coordinator can enter it from this pack; **L** means another lane (SIWA, deletion or IAP).

### App Information

| Field | Enter | Source | Owner | ASC now |
| --- | --- | --- | --- | --- |
| Name (per locale) | `vi` "Atum", `en-US` "Atum: AI Team", `ja` "Atum", `zh-Hans` "Atum", `zh-Hant` "Atum: AI 團隊" | Existing ASC; display name `Atum` (`ios/project.yml:106`) | C | Set |
| Subtitle (per locale) | See listing copy (`vi` changes to "Bạn nói. Atum làm.") | [listing](app-store-1.0-listing.md) | C | Set (`vi` to update) |
| Privacy Policy URL | `https://atumplatform.com/privacy` | Sign-in legal link `S6AuthViews.swift:173` | O (confirm) | Set |
| Privacy Choices URL | Leave empty (optional) | — | — | Empty |
| Bundle ID | `com.atum.mobile` | `ios/project.yml:99` | — | Set |
| SKU | Already set | — | — | Set |
| Primary language | Vietnamese | `developmentLanguage: vi` | — | Set (`vi`) |
| Category | Primary **Productivity**; secondary optional (suggest **Social Networking** or leave empty) | Product is assistant and chat | C | Primary set; no secondary |
| Content Rights | See B8 | Terms §7 | O | Does not use third-party content |
| Age Rating | [§5](#5-age-rating-questionnaire) | — | C (+ O for Andy) | Answered, result 18+; two new questions empty |
| Made for Kids | No | 18+ policy | — | No |

### Pricing and Availability

| Field | Enter | Source | Owner | ASC now |
| --- | --- | --- | --- | --- |
| Price | Free (tier 0) | Protons are IAP | O | **Not set** |
| Availability | All territories except France (and mainland China, recommended) | `docs/export-compliance.md`; B3 | O | **Not set** |
| Pre-orders | No | — | — | — |
| App distribution methods | Public | — | — | — |

### App Privacy

| Field | Enter | Source | Owner | ASC now |
| --- | --- | --- | --- | --- |
| Data collection questionnaire | [§4](#4-app-privacy-nutrition-label-answers) | REL-9 + gaps | C | Not readable through the API; verify in the UI |
| Privacy policy URL | As above | — | O | Set |

### Version 1.0 › General and per locale

| Field | Enter | Source | Owner | ASC now |
| --- | --- | --- | --- | --- |
| Screenshots (iPhone 6.9") | 3–10 per locale | [§7](#7-screenshot-plan) | C | **0** |
| App Preview video | Optional, skip for 1.0 | — | — | — |
| Promotional Text | [listing](app-store-1.0-listing.md) | — | C | Set (update) |
| Description | [listing](app-store-1.0-listing.md) | — | C | Set (**must update**: drop Team Space, invite and Activity claims) |
| Keywords | [listing](app-store-1.0-listing.md) | — | C | Set (update) |
| Support URL | See [§2](#2-owner-input-list) | — | O | Set |
| Marketing URL | See [§2](#2-owner-input-list) | — | O | Set |
| What's New | Not offered for a first version | — | — | Empty |
| Version | 1.0 | `MARKETING_VERSION 1.0.0` (ASC shows 1.0) | — | Set |
| Copyright | See [§2](#2-owner-input-list) | — | O | **Empty** |
| Routing App Coverage | Not applicable | — | — | — |
| Build | The first build containing SIWA, deletion and IAP, processed and valid | Release lane | L/C | **None attached** |
| Game Center | Off | — | — | — |
| Version release | Automatic after approval (or manual) | — | O | Automatic |
| Phased release | Optional; recommend **on** for a first public release | — | O | — |
| Reset ratings | Not applicable | — | — | — |

### App Review Information

| Field | Enter | Source | Owner | ASC now |
| --- | --- | --- | --- | --- |
| Sign-in required + demo username and password | Demo account | Owner | O | Set (verify on current build) |
| Contact first and last name, phone, email | Review contact | Owner | O | Set |
| Notes | [§6](#6-app-review-notes-draft) | — | C + L | Set (replace) |
| Attachment | Optional: a short screen recording of report and block, the deletion path and the IAP path helps | — | C | — |

### Encryption and export compliance

| Field | Enter | Source | Owner | ASC now |
| --- | --- | --- | --- | --- |
| Uses non-exempt encryption | No (set in the binary, so ASC doesn't ask) | `ITSAppUsesNonExemptEncryption = NO`; `docs/export-compliance.md` | — | Builds report `false` |
| Export compliance documents | None | Same | — | — |

### In-app purchases and agreements

| Field | Enter | Source | Owner | ASC now |
| --- | --- | --- | --- | --- |
| IAP products attached to version | `[IAP lane]` | `docs/contracts/provider/mobile-purchases/` | L | — |
| Paid Apps agreement | Active | — | O | Unknown (UI only) |
| Sign in with Apple capability and button | `[SIWA lane]` | — | L | — |
| Account deletion | `[deletion lane]` | — | L | — |

---

## 4. App Privacy (nutrition label) answers

**Q: "Do you or your third-party partners collect data from this app?"** Yes.

**Tracking:** answer **No** for every data type. Neither manifest declares tracking or tracking domains (`NSPrivacyTracking` false in all three manifests). There is no advertising identifier, no ATT prompt and no data broker; the privacy policy says "We don't sell your data or share it for advertising". ASC's legacy `usesIdfa` is unset; answer No if asked.

The tables below use ASC's own type names and purposes: *App Functionality*, *Analytics*, *Product Personalization*, *Developer's Advertising or Marketing*, *Third-Party Advertising*, *Other Purposes*. Manifest lines refer to `ios/App/PrivacyInfo.xcprivacy` (app) and `ios/Notifications/PrivacyInfo.xcprivacy` (extension); REL-9 in `docs/ports/release-blockers.md` has the full code evidence. Code line numbers taken from REL-9 are as of its audit (11 Nov) and some have drifted (for example, the `SDKTimelineSource.swift` send lines); the named functions are still the evidence.

### Data types to select

| ASC category › type | Linked to user? | Tracking? | Purposes | Manifest | Code evidence (abbreviated) |
| --- | --- | --- | --- | --- | --- |
| Contact Info › **Name** | Yes | No | App Functionality | App :63; extension :13 | Account and profile name `ios/App/Account/AccountModels.swift:76`; member names; Moon/Andy preferred name (`AppOnboardingCopy.swift:76`). |
| Contact Info › **Email Address** | Yes | No | App Functionality | App :75 | Hosted account sign-in (`MASWebAuthPresenter.swift:56`); support and deletion mail (`AccountSettingsDetail.swift:461`, `DeleteAccountRequestSheet.swift:79`). |
| User Content › **Emails or Text Messages** | Yes | No | App Functionality | App :99; extension :49 | Matrix sends (`SDKTimelineSource.swift:237`). Most rooms are **not** end-to-end encrypted by default, so they are server-readable. |
| User Content › **Photos or Videos** | Yes | No | App Functionality | App :111; extension :61 | Image upload (`SDKTimelineSource.swift:255`). |
| User Content › **Audio Data** | Yes | No | App Functionality | App :159 | Dictation into Speech; Apple's server fallback when on-device recognition isn't supported (`SpeechDictationEngine.swift:390-392`). |
| User Content › **Customer Support** | Yes | No | App Functionality | App :147 | User-initiated support and deletion email. |
| User Content › **Other User Content** | Yes | No | App Functionality | App :123; extension :73 | File attachments (`SDKTimelineSource.swift:271`). |
| Identifiers › **User ID** | Yes | No | App Functionality | App :87; extension :25 | Account ID, handle, Matrix user. |
| Identifiers › **Device ID** | Yes | No | App Functionality, Analytics | App :50; extension :37 | Installation UUID → derived analytics ID (`TelemetryConsent.swift:42-52`); APNs token (`MobilePush.swift:88`); Matrix device ID. No advertising identifier. |
| Purchases › **Purchase History** | Yes | No | App Functionality | App :135 | Signed StoreKit transaction sent to the account API (`ApplePurchaseCoordinator.swift:246`). Card data stays with Apple; **do not** select Payment Info. |
| Usage Data › **Product Interaction** | Yes | No | Analytics | App :38 | Launch, sign-in outcome, first send (`LiveReporting.swift:117-156`). |
| Diagnostics › **Crash Data** | **No** | No | App Functionality | App :13 | Sentry with `sendDefaultPii = false`, no user, scrubbed; **no diagnostic ID is attached** (`LiveReporting.swift:243-258`). |
| Diagnostics › **Other Diagnostic Data** | **No** | No | App Functionality, Analytics | App :25 | Release, build, OS and environment (Sentry and PostHog). |
| **Other Data** › Other Data Types | Yes | No | App Functionality | **Missing** (B5) | Moon intake form: date of birth, birth time, birth city (`AppOnboardingCopy.swift:68-77`). **REL-9 gap.** |

### Data types to leave unselected

| Type | Why not collected |
| --- | --- |
| Phone Number, Physical Address, Other User Contact Info | No phone or address field anywhere. |
| Health, Fitness | No HealthKit or health fields. What a person tells Andy is User Content. |
| Payment Info, Credit Info, Other Financial Info | Apple handles payment; the Proton balance is in-app currency, not financial info. |
| Precise or Coarse Location | No location API. Moon's birth city is typed text and is declared as Other Data. |
| Sensitive Info | Not requested. |
| Contacts | The address book is never read. Handle lookups resolve typed handles (`NativeDomainClient.aliasContacts`, `aliasLookup`). REL-9 did not declare this; legal may choose to declare it conservatively. |
| Browsing History | Links open in `SFSafariViewController`; nothing is recorded. |
| Search History | Search queries are sent to answer in real time. **Platform to confirm** that queries are not retained server-side; if they are, select Search History (linked, App Functionality). |
| Gameplay Content, Advertising Data, Other Usage Data | None. |
| Performance Data | App-hang tracking, tracing and network breadcrumbs are off (`LiveReporting.swift:250-254`). |

### Third-party SDKs and services (not in REL-9's table)

| Component | What it sends and where | Label impact |
| --- | --- | --- |
| **Sentry** (`sentry-cocoa` 9.31.0 SwiftPM package; ships its own privacy manifest) | Crash and diagnostic events to Sentry (US), scrubbed, with no user or ID. Settings › Privacy › Reporting › crash reports switch. | Crash Data and Other Diagnostic Data, not linked. |
| **PostHog** (no SDK: the app's own `URLSession` uploader, `LiveReporting.ensureUploadSession`) | Product events with the derived diagnostic ID; no content, IP or location (policy). | Product Interaction and Device ID (Analytics). |
| **Matrix Rust SDK** (Atum fork, `atum-matrix-rust-components-swift`, embedded framework) | Talks only to Atum's own homeserver, MAS and push gateway. | Covered by the content and identifier rows. Its own required-reason manifest must appear in the archive privacy report (REL-9 open item). |
| **Textual** (Markdown rendering) | Nothing leaves the device. | None. |
| Apple **Speech** | Audio to Apple only when on-device recognition is unavailable. | Audio Data (declared conservatively). |
| Third-party **AI model providers** (server-side, through Atum's AI gateway and OpenRouter) | Message content sent to assistants. | Covered as User Content, App Functionality. **Needs in-app permission (B2)**. The label doesn't model "sharing" separately. |
| **Moon / Andy** (partner services) | Name and chat content after the in-app consent. | Covered by Name, User Content and Other Data. |

**Is analytics opt-in? No, it is opt-out.** Both reporting switches default to on for a fresh install (`TelemetryConsent.swift:3-5`: a missing value reads as on) and can be turned off in Settings › Privacy › Reporting. Because none of it is tracking, ATT is not required, but the analytics rows above must stay in the label: Apple's "optional disclosure" exemption does not cover analytics. Fix B6 so the policy matches.

---

## 5. Age rating questionnaire

ASC already holds answers that produce the top tier: the API shows `SEVENTEEN_PLUS` (the 18+ tier), France 18 and Brazil self-rated 16. That matches the 18+ requirement in the Terms, the privacy policy §10 and the sign-in line. Confirm the values below in the UI, and answer the two `null` questions.

| Question (ASC) | Answer | Reason |
| --- | --- | --- |
| Cartoon or Fantasy Violence | None | No such content is provided by the app. |
| Realistic Violence | None | Same. |
| Prolonged Graphic or Sadistic Realistic Violence | None | Same. |
| Profanity or Crude Humor | None | Same. AI and user content are covered by the User-Generated Content and Unrestricted Web Access answers, which already give the top tier. |
| Mature or Suggestive Themes | None | Same. |
| Horror or Fear Themes | None | Same. |
| Medical or Treatment Information | None | No medical features. |
| Alcohol, Tobacco, or Drug Use or References | None | Same. |
| Sexual Content or Nudity | None | Same. The Terms prohibit CSAM. |
| Graphic Sexual Content and Nudity | None | Same. |
| Guns or Other Weapons | None | Same. |
| Simulated Gambling | None | Moon is astrology readings, not gambling. |
| Contests | None | — |
| Gambling (real money) | No | — |
| Loot Boxes | No | Pets are bought as specific listed items; hatching makes a pet from your own photo or description, not a random paid reward. |
| Health or Wellness Topics | No | Andy is described as "a companion who listens", not a health service. **Owner to confirm** (see [§2](#2-owner-input-list)). |
| Messaging and Chat | Yes | Person, group, assistant and app chats. |
| User-Generated Content | Yes | Messages, photos and files from other people. Report and Block exist. |
| Unrestricted Web Access | Yes | Any link in chat opens in `SFSafariViewController` (`ios/App/Chat/Views/SafariView.swift`). |
| Social Media | No | Private chats and groups; no public feed or profiles to browse. |
| Advertising | No | No ads. |
| Parental Controls | No | — |
| Age Assurance | No | Age is self-declared at sign-in (18+). |
| Dating and Relationships | **No** (currently `null`) | No dating features. |
| Shared Location | **No** (currently `null`) | No location use. |
| Age rating override | None | The computed tier is already the highest. |
| Developer age rating info URL | Optional: `https://atumplatform.com/terms` | Terms §2–3 state 18+. |

AI assistants can write any text a person asks for, within model-provider safety filters. Apple's content questions describe what the app itself provides, and the UGC and web-access answers already put the app in the 18+ tier, so the outcome does not change.

---

## 6. App Review notes draft

Paste this into **App Review Information › Notes** (limit 4,000 characters; this draft is 2,960 characters as written, so keep the lanes' filled lines short). The demo credentials go in the **Sign-in information** fields, never in the notes. Bracketed lines are for the other lanes and the owner.

```
Atum is an AI assistant and chat app. Each account gets its own AI assistant (it runs in Atum's cloud), and can chat with people, groups and integrated apps (Moon, Andy). The app is for users 18+.

SIGN IN
1. Tap Continue. A system sign-in sheet opens the Atum account page.
2. Sign in with the demo account in the Sign-in Information fields. [SIWA lane: "Sign in with Apple" is offered on <where>.]
3. You land on Chats. The demo account has a ready assistant and a few sample chats, including a group with a second test person.
The iPhone app works on its own. A few advanced setups (Google connection, an assistant's advanced Model & Memory settings) are done in Atum for Mac, and the app says so where they appear.

WHERE THINGS ARE
- Settings: tap your avatar at the top left of Chats.
- Account deletion: [deletion lane: path, e.g. Settings > Account > Delete account].
- In-app purchases: [IAP lane: path, e.g. Discover tab > Protons]. Protons are a consumable bought with Apple in-app purchase and spent on items in Discover.
- Third-party AI: [B2: describe the consent screen shown before the first assistant message].

SAFETY: USER-GENERATED AND AI CONTENT (Guideline 1.2)
- Report a message: long-press any message, photo or file from someone else, including assistant and app answers, then Report. An optional reason can be added.
- Report or block a person: open a chat, tap the title or the "..." button to open the chat panel, then Report person or Block. In a group, Members > "..." on a member also offers Block and Report person.
- Reports go to Atum's moderation team, which reviews them [owner: within 24 hours] and removes content or closes accounts that break our Terms (Acceptable use, section 6).
- Users must be 18+ and accept the Terms and Privacy Policy on the sign-in screen.
- Assistant replies are generated by AI models through Atum's AI gateway. Moon and Andy are separate partner apps; each asks for consent before it receives your name and messages, and has its own terms page in the app.

PERMISSIONS (each asked only when the feature is used)
- Microphone and Speech Recognition: only when you tap the mic in the message box, to turn speech into text. On-device recognition is used when the device supports it.
- Face ID: to confirm that only you approve an action your assistant asks permission for.
- Photos (add only): to save an image you choose to your library.
- Notifications: new-message alerts. The push carries only an event ID; the Notification Service Extension fetches the message to show sender and text.
- No background modes, location, contacts, camera or tracking.

OTHER
- Encryption: standard only (TLS, Matrix Olm/Megolm in the open-source SDK); ITSAppUsesNonExemptEncryption = NO.
- Moon and Andy need a linked account with each partner. [IAP lane/owner: say whether the demo account has them linked and how a reviewer can try them.]
- Contact: the App Review contact above, or support@atumplatform.com.
```

---

## 7. Screenshot plan

This is a plan only; the UI suite was not run for this pack.

### Required sizes (iPhone-only app)

| Requirement | Detail |
| --- | --- |
| Required set | One **6.9-inch** iPhone set, portrait: 1320×2868 (iPhone 17 Pro Max / 16 Pro Max simulator), or 1290×2796 or 1260×2736. ASC scales it down for the smaller iPhone sizes. A 6.5-inch set (1284×2778 or 1242×2688) is the fallback only if no 6.9-inch set is provided. |
| iPad | None: `TARGETED_DEVICE_FAMILY = 1`, see `docs/device-scope.md`. |
| Count | 1–10 per locale. Plan **6 per locale × 5 locales**. A locale without its own screenshots falls back to the primary (`vi`), but localized shots are better. |
| Format | PNG or JPEG, no alpha needed, RGB. Status bar cleaned (below). |

### What to capture

Capture as an account **without** beta features. Do not show Team Space, hires or skills, so screenshots don't advertise "Coming soon" surfaces (B1). Until B1 is resolved, the tab bar will still show the subdued Team space icon.

| # | Screen | Existing hook or scenario | Notes |
| --- | --- | --- | --- |
| 1 | Chats (roster with assistant, people and a group) | `home.roster` scenario (`HomeShellUITests`) | Hero shot. |
| 2 | Assistant chat with a rich answer | `chat.long-answer` or `chat.bubbles` (`TranscriptUITests`, `ChatLookUITests`) | Shows a real assistant answer layout. |
| 3 | Group chat with people and an assistant | `chat.bubbles-group` | Supports "add your assistants to group chats". |
| 4 | Routines list with a swipe-to-pause row | `AssistantsWave3UITests` `keepScreenshot("as6-routine-rows")` | Supports the routines claim. |
| 5 | Moon app chat | `bot.moon-chat` (`Wave2MediaBotUITests`, `AppSidePanelUITests`) | Shows the apps claim. |
| 6 | Drive | `DriveRevampUITests` `-1-icons-recents` (`-AtumScriptedDrive`) | Shows Drive viewing. |
| opt | Discover pets shelf | `StoreCommerceUITests` with `-AtumScriptedBetaFeatures NO`, scrolled to Pets | Only if no "Coming soon" row is in frame. |
| opt | Dictation in the composer | `chat.keyboard` + mic state | Only if the system dictation UI looks clean. |

Avoid the model picker: its provider logos and names are third-party trademarks in metadata (guideline 5.2.1). Check that scripted fixtures use only fictional people, with no real names, phone numbers or brands, before using any frame.

### How to produce them

1. **Add one capture-only class** (`ios/UITests/AppStoreCaptureUITests.swift`). Like `KitBoardCaptureUITests`, it captures and does not check anything; add it to `LOCAL_ONLY` in `.github/workflows/ui-tests.yml`.
   - For each scenario above, launch with `AtumLaunchArguments.arguments(scenario:)` plus `-AtumUITestNoAnimations`, `-AtumScriptedBetaFeatures NO`, and the locale pair `-AppleLanguages (vi|en|ja|zh-Hans|zh-Hant)` with `-AppleLocale` (as `TeamSpaceDailyUITests.swift:10` does).
   - Call the existing `keepScreenshot(_:of:)`. The `TranscriptUITestSupport` variant also writes a PNG to its evidence folder.
2. **Simulator:** iPhone 17 Pro Max (or 16 Pro Max) on iOS 26, Light appearance. Clean the status bar first:

   ```
   xcrun simctl status_bar booted override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
   ```

3. **Run on the build Mac under the heavy-build lock.** It is LOCAL_ONLY UI work (see the repo's lane rules). Export the attachments with:

   ```
   xcrun xcresulttool export attachments --path <result>.xcresult --output-path <out>
   ```

4. **Keep the output out of this public repo.** The public guard denies any `screenshots/` or `captures/` path and `scripts/*screenshot*`. Store the PNGs in the private release checkout or local storage, then upload them in ASC under each locale › iPhone 6.9" Display.
5. Optional: add captions or frames in a design tool. The raw frames must stay true to the shipping UI (guideline 2.3.3).

---

## 8. Notes for the SIWA, deletion and IAP lanes

These are observations only; this pack does not change those areas.

- **SIWA.** The Terms say "you sign in with Google or with email", and sign-in goes through the hosted page (`MASWebAuthPresenter`). Guideline 4.8 applies because Google sign-in is offered. The review notes have a placeholder for where SIWA appears.
- **Deletion.** Today: Settings › Account › Delete account… opens an email draft to the privacy mailbox, and deletion is done by hand within 30 days (`docs/ports/account-identity-deletion.md` AC-2a). The notes' placeholder should carry the lane's final path.
- **IAP.**
  - Moon and Andy use partner credits (B4).
  - The Paid Apps agreement is an owner item.
  - The listing copy deliberately states no prices, Proton exchange rates or bonus splits.

---

## 9. Verification and handoff

Session log: 1 Dec 2026, documentation-only change; no app code changed.

**Read:**

- Release, compliance and scope docs: `docs/ports/release-blockers.md` (REL-1, REL-9, REL-10), `docs/export-compliance.md`, `docs/device-scope.md`, `docs/app-icon.md`.
- Report and block docs: `docs/ports/report-block.md`, `docs/ports/report-bot-messages.md`, `docs/ports/r16-beta-gates.md`.
- App configuration: `ios/project.yml`, both `Info.plist` files, `InfoPlist.xcstrings`, the entitlements.
- The exported copy catalog.
- The code paths cited above.

**ASC (GET only)** for the app record:

- App information and its localizations.
- Age rating declaration.
- Primary and secondary category.
- Version localizations and their screenshot sets.
- App Review detail: fields checked for presence and keywords only, never printed.
- Version build.
- Recent builds: all valid, minimum OS 26.0, non-exempt encryption false.
- Price schedule and availability: both 404.

No POST, PATCH or DELETE was made.

**Public pages:** `atumplatform.com`, `/privacy`, `/terms`, `/support` and the apple-app-site-association file, fetched read-only.

**Lengths:** every listing field was measured in characters with Python; all are within ASC limits (counts are in the listing file).

**`.gitignore`:** the repo-wide `**/release/` rule (meant for build output) also matched `docs/release/`, so a `!docs/release/` exception was added. Every other `release/` directory stays ignored.

**Guard:** `python3 scripts/public_guard.py --base origin/main --head HEAD` was run on its own and passed (exit 0; gitleaks: no leaks).

**Not done** (by instruction): no push, PR, CI run, UI suite run, ASC write, build or deploy.

**Next steps, in order:**

1. Owner decides B1, B2 wording, B3 territories, B8, and the [§2](#2-owner-input-list) items.
2. App lane implements the B1 and B2 code changes and the B5 manifest change.
3. Coordinator enters [§3](#3-asc-field-checklist)–[§6](#6-app-review-notes-draft) in ASC after the SIWA, deletion and IAP builds land.
4. Coordinator captures screenshots per [§7](#7-screenshot-plan).
5. Coordinator attaches the build and submits.
