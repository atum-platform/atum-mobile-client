# Bot API 1.2 rich messages, typed buttons and push controls (iOS, Slice A2-I)

Branch `feat/bot-api-1-2-rich-ios`, base `origin/main` `46d36983`. Implements the iOS reader and
renderer for the additive `io.atum.bot_api.rich/1` Matrix block (`atum.bot-api/1.2`, wire profile
still `atum.bot-api/1.1`). The protocol source is `atum-platform`
`packages/protocol/src/bot-api-rich.ts` (`parseBotApiRichRenderModel`) and
`spec/bot-api/v1.2/README.md`. Nothing here names an app: every catalog bot reads, renders,
launches and notifies the same way.

## Reader (`ios/Sources/AtumChat/BotAPIRichMessage.swift`)

- **Entry point.** `BotAPIMessage.parse` now also returns `rich: BotAPIRichMessage?`. The rich
  block is read only after the existing v1 checks pass: unencrypted room, `itemSender` and the raw
  event `sender` equal to the expected catalog bot, and `m.new_content` alone for an `m.replace`
  (no fallback to the old content).
- **R1/R2 binding.** The v1 `bot_id` must be an RFC 9562-shaped UUID (zod's `uuid()`), the
  `public_message_id` a positive safe integer, `body` a non-empty string, and the rich block must
  repeat `bot_id` (case-insensitive) and `public_message_id` exactly. A rich block without a v1
  block is no Bot API message at all.
- **R3.** Any `requires` feature the reader does not support (it supports none today) discards the
  block. A malformed `requires` also discards it.
- **R4/R5.** Unknown top-level keys are ignored. An unknown lowercase element `kind` degrades on
  its own. A button becomes a `url` button when it has a valid single-line label and URL, and is
  dropped otherwise. An action becomes a `url` action, and an unknown card kind is dropped. Rows,
  buttons and cards left empty are removed. A layout over cards that all degraded away is ignored.
- **R6.** Known shapes are strict. Unknown keys inside cards, buttons, actions, badges, fields or
  `link_preview` reject the block, and so does an explicit `null`. The block is also rejected on:
  - **Count limits:** 1–6 cards, 1–6 fields, 1–3 card buttons, a keyboard of 1–8 rows with 1–4
    buttons each, and at most 8 `requires` entries.
  - **Text limits:** single-line UTF-16 limits with no C0 control characters or DEL, and
    `text_html` of 1–16,384 UTF-16 units.
  - **Identifier and URL formats:** `https` URLs with a host and no credentials (trimmed, as zod
    reads them), `route_id` `^[a-z][a-z0-9_-]{0,63}$`, and `start_param` / card `id`
    `^[A-Za-z0-9_-]{1,64}$`.
  - **Enums:** badge tones `neutral|positive|warning|critical`, plus the allowed `notify` and
    `layout` values. A `layout` without cards is also rejected.
- **Malformed rich, intact message.** Whatever is wrong with the rich block sets `rich = nil`. The
  v1 message, including its formatted body, v1.1 URL keyboard, photo and fallback text, is
  unchanged.
- **R7 text.** `BotAPIMessage.displayHTML` is the rich block's clean `text_html`, or `nil` (the plain
  body) when the block has none. It never uses the v1 `formatted_body`, whose tail repeats the
  cards as fallback text. Without a rich block it is still `formattedBody`, so v1.1 rendering is
  unchanged. `TimelineController` parses `displayHTML`.

## Display and tap policy (App Store 3.1.1 / 3.1.3(b))

- **`url` buttons and URL card actions.** They are drawn only when `LinkPolicy.decision(for:)` is
  `.openInApp` and `LinkPolicy.appContentDecision(for:)` is `.allow`. These messages only come
  from catalog app bots, so a commerce path is held as it is in the app chat's link router. Held
  pages draw no button, so there is no anti-steering copy, and every tap still goes through
  `ChatActions.openLink`, which is the chat's `ChatLinkRouter`.
- **`route` buttons and route card actions.** They are drawn only when all of these hold:
  - the chat's own catalog app sent the message (`knowsApp`);
  - `LinkPolicy.holdsAppRoute(routeID, purchaseRouteID:)` is false;
  - the fallback `url` passes the same URL check.

  A tap calls `LiveAppModel.openAppRoute(_:routeID:startParam:)`, which is the existing signed
  launch with its existing gates: linked app, accepted consent, a declared session-required route,
  and not the purchase route. After the launch response is validated, the client appends
  `#atum_start_param=<start_param>` (`BotAPIRichMessage.launchURL`). The parameter is a fragment,
  so it never reaches a server, never changes the signed query and never travels to another
  origin. When the route cannot launch on the phone, the fallback page opens through the link
  router, without the parameter.
- **`reply` buttons.** They send only from the newest incoming event in a one-to-one app chat, and
  only when that event is a rich Bot API message (`BotAPIRichMessage.replyRowID`, published as
  `chatBotReplyRowID`). Older reply buttons are drawn disabled.
  - **What a tap does.** It sends the text as the user's ordinary message through
    `ConversationCore.sendBotReply`. This is the same `.send` effect and held-send path as the
    composer, so the consent fence and SDK queue still apply. The draft, reply chip and edit are
    not touched.
- **Keyboard precedence.** When a rich block is present its typed keyboard replaces the v1.1 URL
  keyboard, which repeats it for older clients, so no button is drawn twice.
- **`link_preview`.** Bot API messages still preview nothing by default (`off`). `{mode: "url"}`
  previews only a page that passes `opens(_:)` and `LinkPolicy.firstPreviewURL`.

## UI (`ios/App/Chat/Views/BotAPIRichViews.swift`)

- **Cards.** Cards sit under the bubble as Kit `surface` cards with a hairline and `shadow-1`. A card
  that opens something gets a faint ring in the app's accent, and only when `AppBrand` contrast
  allows it.
- **Card contents.** Each card shows, in order:
  - the eyebrow (`ink-2`) and a semantic badge (`ok`, `warn` or `danger` Kit roles, or the quiet
    fill for neutral; never an app colour);
  - the title (`.headline`) and subtitle;
  - label/value fields, which stack at accessibility sizes;
  - the footer;
  - up to three buttons.
- **Layout.** `stack` is vertical. `carousel` is a horizontal view-aligned scroller of 264 pt
  cards, and falls back to a stack at accessibility text sizes. Spacing and radii use Kit tokens,
  and design lint passes with no new baseline.
- **Accessibility.** A tappable card reads as one link element. URL and route buttons carry the
  link trait. The identifiers are `bot-api.cards.<row>`, `bot-api.card.<row>.<i>`,
  `bot-api.card.<row>.<i>.button.<j>` and `bot-api.button.<row>.<r>.<c>`.

## Push controls (`ios/Notifications/`, `RichPushPresentation`)

- **Room directory.** `NotificationRoomEntry` has a new optional `botUserID`, written by
  `NotificationRoomPublisher` for app chats from the signed catalog (`LiveProductRoom.appBotUserID`).
  A directory written before this change still decodes.
  `NotificationRoomDirectory.catalogBotUserID(roomID:ownUserID:)` returns a bot only for this
  account's app chats.
- **Reading the controls.** `MatrixNotificationFetcher.presentation` passes that bot as the expected
  sender. `BotAPIPushControls.verified` parses the SDK's raw event (never the push payload) with the
  full `BotAPIMessage.parse` checks. It needs `roomInfo.isEncrypted == false` (an unknown state is
  refused), and the SDK sender, the raw event sender and the recorded bot must all match.
- **What the controls do.**
  - **`notify: "silent"`.** The alert becomes `.passive` with no sound, and `keepingInterruption`
    keeps it that way after the communication update. A generic alert becomes `.passiveGeneric`.
  - **`push_preview`.** It replaces the body only when the alert already shows content. A
    suppressed alert (self, ignored, filtered or redacted) stays suppressed, and a generic alert
    never gains the text.

## Tests

- **`ios/Tests/AtumChat/BotAPIRichMessageTests.swift` (24 tests).**
  - **Shared vectors.** Every `reader_vectors` case in the shared
    `Tests/AtumChat/Fixtures/bot-api-rich-v1.json` is checked against its golden render model, both
    directly and through the app parser.
  - **Authority.** Sender spoofing (item sender and raw sender), encrypted rooms, `m.replace` reads
    only `m.new_content`, and mismatched `bot_id` or `public_message_id`.
  - **Rules and limits.** `requires`, R4/R5 degradation, and 34 malformed-shape cases that each keep
    the v1 message.
  - **Policy.** `LinkPolicy` holding for payment hosts, commerce paths, commerce or purchase routes
    and held fallback pages, plus the route fragment.
  - **Replies and push.** Reply-row gating, `sendBotReply`, push controls, and the directory lookup.
- **`ios/NotificationsTests/NotificationServiceTests.swift` (3 new tests).** A verified silent push
  is `.passive` with `sound == nil`, also after `keepingInterruption`. A verified `push_preview`
  becomes the body. A spoofed sender, a spoofed raw sender, an encrypted room, an unknown
  encryption state, no recorded bot or a different recorded bot all leave the alert unchanged.
- **Differential check.** This was a local run only and is not committed. 105 generated block
  variants were run through the TypeScript reference (`dist/esm/bot-api-rich.js`) and the Swift
  reader. All 105 matched, including trimmed URLs, `HTTPS` scheme case, a username-only URL, UTF-16
  emoji limits, degradation and layout edge cases.

## Verification

- **Swift tests:** `swift test --package-path ios -j 2` exited 0 with 2,827 tests and 0 failures:
  AtumDesign 1,546, AtumChat 1,194, Drive 51, VoiceNote 20 and Telemetry 16.
- **Simulator build:** this `xcodebuild` command reached `** TEST BUILD SUCCEEDED **` and exited 0:

  ```sh
  xcodebuild -project ios/AtumMobile.xcodeproj -scheme AtumMobile -configuration Debug \
    -destination 'generic/platform=iOS Simulator' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
    CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO build-for-testing
  ```

  It compiled the app, its embedded `AtumNotifications` extension and `AtumMobileTests`. No
  simulator runtime is installed on this MacBook Air, so no tests were run.
- **Not built here:** the `AtumNotificationsTests` bundle (scheme `AtumNotifications`). Disk fell
  to 840 MiB after the app build, so it was skipped. Its three new tests passed only
  `swiftc -swift-version 6 -parse`. Hosted lane-check should run `AtumNotifications:AtumNotificationsTests`.
- **Lint and project:**
  - `python3 scripts/design_lint.py` is OK, with no new findings over the baseline.
  - `git diff --check` is clean.
  - `project.pbxproj` gains only the new view file's four entries, as XcodeGen 2.46.0 generates
    them. The worktree-named `LICENSE` group churn from `xcodegen generate` was not kept.

## Risks and follow-ups

- **Rich reply sends immediately.** A reply button sends without a confirmation step, as Telegram's
  keyboard buttons do. This is gated to the newest bot message in the one-to-one app chat. Any
  change here is an owner UX choice.
- **Fallback page when a route cannot launch.** When `openAppRoute` refuses (for example, the app is
  not linked), the fallback page opens unauthenticated in `AppContentBrowser` or Safari through the
  link router. It is not the "Continue on Mac" sheet.
- **No `requires` features.** The reader supports no `requires` features yet, so any `requires`
  entry discards the block until a feature is implemented.
- **Desktop.** Desktop renders the rich block separately. Only the composer path exists in
  `client/apps/desktop`.
