# App Review pack: AtumMobile 1.0.12 (resubmission after Guideline 2.5.19)

- **Request:** `REQ-ASC-2519-REJECT-01` (rejected version 1.0, the build of 2026-12-04 23:08,
  2026-12-09 15:08 ICT, Guideline 2.5.19, repeated-submission warning).
- **Plan:** `plan-asc-2519-remediation-20261209.md` (coordinator session memory),
  §3 gates, §5 Slice B, §6 asks, §7 text for Apple.
- **Written by:** Slice B (gates and review readiness), 2026-12-09 (ICT).
- **Status:** draft for the coordinator. Nothing here is sent to Apple until every
  box in [§4](#4-release-candidate-device-acceptance-checklist) and
  [§5](#5-platform-confirmations-p-1p-5) is ticked on the exact release candidate.

This file is in a public repository. It holds **no credentials, no account
identifiers and no transaction IDs**. The demo username and password go only in
App Store Connect › App Review Information › Sign-in information.

## Contents

1. [The rule this release follows](#1-the-rule-this-release-follows)
2. [Notes for Review (paste-ready)](#2-notes-for-review-paste-ready)
3. [Resolution Center reply (paste-ready)](#3-resolution-center-reply-paste-ready)
4. [Release candidate device acceptance checklist](#4-release-candidate-device-acceptance-checklist)
5. [Platform confirmations P-1…P-5](#5-platform-confirmations-p-1p-5)
6. [App Store Connect steps (coordinator)](#6-app-store-connect-steps-coordinator)
7. [Before sending: sentence-by-sentence check](#7-before-sending-sentence-by-sentence-check)

---

## 1. The rule this release follows

- **Nothing is hidden from App Review.** Some features depend on an account
  entitlement (`/me` `betaFeatures`). An account without the entitlement gets
  **no placeholder UI** for them: no tab, no row, no "Coming soon". The **App
  Review demo account has the entitlement** and reviews every gated feature, and
  the Notes for Review below name each one and where it is.
- **Nothing is compile-time dormant** and nothing is switched on for the public
  after approval that the review account could not reach in the approved build
  (standing rule P-7). Widening the audience of Team Space or skills later is a
  server change that reveals nothing Apple has not reviewed. Assistant listings
  (hires) need a new submission.
- **The two unreleased-feature "Coming soon" surfaces are removed in 1.0.12:**
  - The empty Discover "Assistants · Coming soon" shelf is deleted
    (`ios/App/Store/StoreScreen.swift`).
  - The model picker no longer carries the announced, not-yet-served
    "Sonnet 5.5 · Coming soon" row at all (`PhoneModelPickerProjection.lineupRows`);
    it was already filtered from the list, and is now gone from the binary too.
  - Note for engineers: two defensive fallback states still reference the shared
    `desktop.atum.discover.comingSoon` string — `StoreItemSheet`'s disabled
    fallback button if a skill entitlement is revoked while a skill sheet is
    already open, and `RootTabs`'s tab accessibility value (`RootTabs.swift`),
    which is transiently assigned to the Team Space tab while
    `CompanyWorkspaceModel` is still loading (`phase != .ready`) and clears to
    the tab's badge description as soon as workspace data loads. Neither draws
    a visible "Coming soon" placeholder on normal browsable tabs, Discover
    shelves, or the model picker once loaded.
- Purchases are on for everyone before submission and stay on. The only later use
  of the server switch is an incident kill switch, and the notes say so.

## 2. Notes for Review (paste-ready)

Paste the block below into **App Review Information › Notes** (limit 4,000
characters; the block is about 3,500). The demo credentials go in the Sign-in
information fields, never in the notes.

```
Atum is an AI assistant and chat app for adults (18+). Each account has its own AI assistant that runs in Atum's cloud. You can chat with your assistant, with people and groups, keep files in Drive, get skills and pets in Discover, and work with a team in Team Space.

SIGN IN
1. Open the app and tap Continue with email (Sign in with Apple and Google are also offered; please use the demo account).
2. Sign in with the demo account from the Sign-in Information fields. No code is sent to an inbox; no second factor is needed.
3. You land on Chats. The demo account has a ready assistant and sample chats.

TABS: Chats, Team Space, Drive, Discover. Settings: tap your avatar at the top of Chats.

IN-APP PURCHASE
- Two consumable Proton packs, sold only with Apple in-app purchase: com.atum.mobile.protons.100k and com.atum.mobile.protons.500k.
- Path 1: Discover > the Proton balance at the top > pick a pack > Buy.
- Path 2: Settings > Protons.
- Protons are spent on items in Discover (skills for an assistant, pets).
- There is no other payment method in the app. Links to third-party payment pages are blocked inside the app and never open.

FEATURES THAT DEPEND ON THE ACCOUNT
Team Space and skills in Discover are available to enrolled accounts. The demo account is enrolled, so you can review both. Accounts that are not enrolled see no placeholder for them.
- Team Space: the Team Space tab opens the demo company. Open a channel, read and send messages. The company menu ("...") has Company overview, Members and Leave company.
- Skills: Discover lists skills with prices. Open one, choose which assistant gets it, then Get. The skill then appears on that assistant.
- Assistant listings (hiring a ready-made assistant) are not offered in this version. When they are, they will be submitted for review first.

USER-GENERATED AND AI CONTENT (Guideline 1.2)
- Report a message: long-press a message, photo or file from someone else (including assistant and app answers) > Report. An optional reason can be added.
- Report or block a person: open the chat, tap its title or "..." to open the chat panel > Report person or Block. In a group: Members > "..." on a member > Block or Report person.
- Leave: chat panel > Leave group; Team Space > company menu > Leave company.
- Reports go to Atum's moderation team, which acts on them within 24 hours and removes content or closes accounts that break our Terms (Acceptable use).
- Users must be 18+ and accept the Terms and Privacy Policy at sign-in.

ACCOUNT DELETION
Settings > Account > Delete account. The sheet explains what is deleted and asks for confirmation; deletion then completes on our servers.

OPERATIONAL SWITCH
Purchases can be paused server-side during an incident (for example, an Apple or payment-ledger outage). It only pauses buying; it does not add, unlock or reveal any feature.

PERMISSIONS (asked only when the feature is used)
- Microphone and Speech Recognition: when you tap the mic, to turn speech into text or record a voice note.
- Face ID: to confirm an action your assistant asks permission for.
- Photos (add only): to save an image you choose.
- Notifications: new-message alerts.
- No location, contacts, camera or tracking.

OTHER
- Encryption: standard only (TLS; Matrix end-to-end encryption in the open-source SDK). ITSAppUsesNonExemptEncryption = NO.
- Privacy Policy: https://atumplatform.com/privacy
- Terms: https://atumplatform.com/terms
- Contact: the App Review contact above, or support@atumplatform.com. We answer the same day.
```

Notes on the text (not for pasting):

- "Tap Continue with email" and the Sign in with Apple / Google line follow the
  current welcome screen (`ios/App/Auth/S6AuthViews.swift`). Re-read the first
  screen of the release candidate before pasting.
- The deletion sentence follows `docs/plans/rel-del-account-deletion.md`
  (entry `Settings › Account › Delete account…`). If the release candidate's
  sheet differs, change only that sentence.
- "No camera": the app declares no camera usage string (`ios/App/Info.plist`).
  `UIBackgroundModes` is `audio, processing` (voice capture); Apple does not ask
  for it in the notes, but do not write "no background modes".
- The 24-hour moderation time is the owner's stated service level for this
  submission; if the owner has not confirmed it, write "promptly" instead.

## 3. Resolution Center reply (paste-ready)

```
Thank you for the review.

Atum has never had gifting of any kind: there is no way to send an item, credit or payment to another person, in the app or on our servers.

What you found were leftover resources. The iOS app bundled the complete text catalogue we share with our desktop app. It included unused text such as "Gift", bank-transfer and QR checkout labels, a payout message and setup instructions for a different app. None of it was reachable on iPhone. Two unused code values (a "gift" grant source and a payout-related account-deletion code) were also present.

In version 1.0.12 we removed them: the catalogue no longer contains that text, the unused values and the unused gift icon are gone from the code, and our release process now scans the final build for these terms before upload. We also removed the two unreleased-feature "Coming soon" placeholders (the empty Assistants shelf in Discover and an announced model row in the model picker).

The app's only purchase is two consumable Proton packs, sold through Apple in-app purchase. Protons are spent on items in Discover. The app offers no other payment method and blocks links to third-party payment pages.

Some features (Team Space and skills in Discover) are available to enrolled accounts. The review account is enrolled and can reach every feature in the build. The Notes for Review list each feature and where to find it. Assistant listings are not offered in this version.

Please tell us if anything is unclear and we will answer the same day.
```

Do not send until §7 is complete. The second and third paragraphs depend on
Slice A (string and symbol removal, build scan) being in the uploaded build; the
fifth depends on P-1 and P-4.

## 4. Release candidate device acceptance checklist

Run on the **exact release candidate** (same build number that will be
submitted), installed from TestFlight on a clean device, signed in as the App
Review demo account. Record date, build number, device, iOS version and the
result of each item in the release record (private), not here.

| # | Check | Pass when | Result |
|---|---|---|---|
| 1 | **Sign-in from outside Vietnam.** Sign in from a network outside Vietnam (US VPN or a US carrier). | Sign-in completes; no step needs a code sent to an inbox Apple cannot read; no captcha or bot challenge. | ☐ |
| 2 | **Team Space.** | Four tabs, including Team Space. The seeded company opens; a channel shows messages; sending works; long-press Report and company menu › Leave company are reachable (do not actually leave). | ☐ |
| 3 | **Skills in Discover.** | Discover lists skills with prices. A skill's sheet lets you choose an assistant and get it; the skill then shows on that assistant. | ☐ |
| 4 | **Protons.** | Discover › Proton balance › pack sheet shows **both** packs with StoreKit prices. One sandbox purchase credits the balance **once** (keep the transaction ID in the private release record only). Settings › Protons shows the same balance. | ☐ |
| 5 | **No unreleased-feature placeholders.** Wait for tabs and Team Space to finish loading, then walk every tab, Discover shelves, the model picker (every provider), Settings and its sections, the new-assistant sheet and an assistant card. | No empty Assistants shelf in Discover, no announced "Coming soon" model row in the model picker, and no visible "Coming soon" / "Not available yet" / "Sắp có" placeholder on any reachable surface of the demo account once loaded (the Team Space tab's accessibility value transiently reads `desktop.atum.discover.comingSoon` only while workspace data is still loading, and clears once ready). | ☐ |
| 6 | **Account deletion.** | Settings › Account › Delete account reaches the disclosure sheet (cancel; do not delete the review account). | ☐ |

Also confirm on the same build:

- The Notes for Review paths in §2 match what you tapped, word for word.
- The `scripts/verify-app-review-bundle.py` result on the exported `.ipa` (Slice
  A, plan §4.2/§4.3) is hard-banned 0, before upload.

## 5. Platform confirmations P-1…P-5

Each needs a written confirmation from Platform (link to the message or ticket
in the private release record). Upload waits on P-1 to P-4.

| # | Ask | Confirmation needed | Received |
|---|---|---|---|
| P-1 | App Review account provisioned | Entitlement on; member of a seeded demo company (two channels, a few messages, a second member); `canCreate` true (so no "creating companies is not open yet" line); one active assistant; enough promo Protons for one skill and one pet; on the sandbox purchase allowlist. | ☐ |
| P-2 | Apple can reach us | Why there were 0 sign-ins and 0 requests from Apple's network between 5 and 9 Dec. Sign-in pages and API reachable from US networks and Apple's `17.0.0.0/8` range (no geo rule, WAF rule or bot challenge); sign-in needs no out-of-band code. | ☐ |
| P-3 | Production checkout open | `apple_products('production')`: both packs enabled; `apple_checkout_enabled = true` in production **before submission**, kept on. `GET /api/matrix/v1/store/apple/products` answers: review account → `sandbox`, open; ordinary account → `production`, open. | ☐ |
| P-4 | No hires | No `agent` listings and no hire-shelf listings on production for any account (including the review account); hire acquisition refused server-side; stays so until legal P5 and a new submission. | ☐ |
| P-5 | No payout blocker | `seller_payout_pending` is not emitted for any account today. (Informational: the client shows the generic blocked state if it is.) | ☐ |

Optional P-6 (`atum.mobile-purchases/1.3` device-environment hint, plan §3.3) is
**not built** in this release unless the coordinator confirms Platform has it
scheduled before the cut (Slice B item B4, deferred).

## 6. App Store Connect steps (coordinator)

1. Version number **1.0.12** on the rejected record (or a new 1.0.12 version if
   the record refuses the edit). `MARKETING_VERSION` on the release train must
   match: `ios/project.yml:23` reads `1.0.10` on `main` at `bf958951`.
2. Attach both consumables (`com.atum.mobile.protons.100k`, `.500k`) to the
   version with review screenshots.
3. Demo account in Sign-in information; "sign-in required" on.
4. Replace Notes for Review with §2; reply in the Resolution Center with §3.

## 7. Before sending: sentence-by-sentence check

- [ ] Every path in §2 was tapped on the release candidate (§4).
- [ ] "The review account is enrolled and can reach every feature" holds: P-1 and
      P-4 confirmed, §4 items 2–3 passed.
- [ ] "Removed them … scans the final build": Slice A merged into the release
      candidate, bundle scan hard-banned 0.
- [ ] "Removed the two Coming soon placeholders": §4 item 5 passed.
- [ ] "Blocks links to third-party payment pages": `LinkPolicy.purchaseHosts`
      unchanged in the release candidate.
- [ ] Moderation time confirmed by the owner (or replaced by "promptly").
- [ ] No credential, account identifier or transaction ID was pasted into this
      file or the notes.
