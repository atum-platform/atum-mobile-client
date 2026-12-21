# Google connections and write proposal UI

REQ-AGENT-CONTEXT-APPLE-GOOGLE-RELIABILITY-01, Track B UI (B-S2 in-chat
approval cards, B-S3 Settings › Connections › Google), stacked on the
reviewed Track B core at 8742afe6.

## What changed

- `LiveAppModel` owns `googleConnectionStore` and `googleProposalsStore`.
  Both are rebuilt and bound to the account whenever the domain client is
  replaced (sign-in, account switch, renewal), and are reset and dropped on
  sign-out, account deletion, client loss, or an account or installation
  change of the context (fail closed until the next client binds). Nothing
  reads Google at sign-in or in `refreshDomainReads`.
- `AppRoot` passes the stores only while `betaFeatures` is on: the
  connection store through `AccountActions.googleConnection`, the proposals
  store through the `\.atumGoogleProposals` environment value. Public, signed
  out and App Review sessions draw exactly what they drew before.
- Settings › Connections shows `GoogleConnectionSection`
  (`ios/App/Account/GoogleConnectionSection.swift`) when the store is passed;
  the earlier capability-gated placeholder row stays as the fallback. The row
  reads the status when the page opens and when the app returns. Connect and
  Reconnect call `beginConnect()`, open `authorizeUrl` in
  `ASWebAuthenticationSession` with the `atum` custom scheme
  (`prefersEphemeralWebBrowserSession = false`), then either verify the
  callback with the captured operation ID or, when the sheet was closed,
  re-read the status. Disconnect asks in a destructive confirmation dialog.
  A `revoking` status is read once more after three seconds.
- Assistant chats mount `GoogleProposalCardSlot`
  (`ios/App/Chat/Views/GoogleProposalCard.swift`) in the composer stack, after
  the Apple card. It reads the proposal list when the chat opens and when the
  app returns (forced), and 1.2 s after the newest non-own row changes, at
  most once every five seconds. The room's first pending proposal shows as
  one Liquid Glass card (`LiveGlass`, which honours Reduce Transparency) and
  is marked delivered once per (proposal, digest). Approve and Decline pass the
  displayed snapshot; both disable while either is in flight. A settled answer
  is announced to VoiceOver and stays as a calm line for four seconds; a
  failed call keeps the card with the retry line.
- `ios/Sources/AtumNativeAPI/GooglePresentation.swift` holds every decision
  the views draw (row phases and actions, card question, fields and notes,
  answer phases, conflict wording, refresh throttle, event time formatting),
  so `swift test` covers them. Every phrase is an existing vendored key in all
  five locales; no copy was added.

## Decisions and known gaps

- Only fully decoded drafts can be approved. A mailbox operation the vendored
  copy does not name, an unknown draft, or a send with no recipient offers
  Decline only, with the "doesn't match" line.
- The email body, quotes and event descriptions are line-limited to four
  lines with Show more; VoiceOver always reads the full value.
- The calendar draft model has no attendee field. Attendees are shown, under
  "People", only when the additive `attendees` wire field decodes in full.
- The vendored copy has no "Gmail and Google Calendar" title, so the row is
  titled "Google", as the existing section header was. Disconnect reuses the
  app-account disconnect phrases with "Google" as the argument.
- No `atum` URL scheme is registered in `Info.plist`: the web session catches
  its own callback.

## Verification

- `swift test --package-path ios`: see the hand-off; the 11 new
  `GooglePresentationTests` pass (all copy keys in five locales, every row
  state, callback refresh through the store, card previews, filtering,
  throttle, store-driven approve, decline, retry and conflict transitions).
- `swiftc -parse -swift-version 6` and the iOS simulator parse on all touched
  Swift files.
- Swift 6 iOS 26 simulator typecheck of both new views against the package
  modules built with `swift build --triple arm64-apple-ios26.0-simulator`, the
  real design system and `LiveDesign` sources, and small stand-ins for
  `LiveConversationStore`, `AccountConnectionsWords`, `PeopleNameWords` and
  `ChatMotion`. An injected wrong call was reported, so the check is real.
- `plutil -lint`, no duplicate object IDs, design lint (no new raw values),
  project-source, App Review hygiene, design-lint and copy-pin unittests,
  `scripts/tests`, and the public guard over 8742afe6..HEAD.
- `xcodebuild`, UI tests and a live OAuth or proposal round trip were not run
  on the MacBook Air (policy). They belong to the Mac mini lane and the
  cross-family review.
