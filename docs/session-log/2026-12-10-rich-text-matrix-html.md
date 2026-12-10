# Rich text: Matrix HTML for every sender (iOS)

- **Owner request (2026-12-10):** "i want the full functionality range that matrix has here - so I
  think we can do it like telegram if possible. and can links be rendered or at least previewed? I
  feel like this is pretty standard in all messaging platforms?" Link previews already worked; this
  slice is formatted messages.
- **Branch:** `feat/rich-text-matrix-html`, from `origin/feat/moon-app-chat-polish` `816e8fca`
  (the 1.0.14 line).
- **Built by:** Claude Opus 5.5 (implementation sub-agent). Local commits only: no push, no PR, no
  CI, no device or simulator build.

## Why

People's and agents' messages ignored `formatted_body`: iOS showed the plain `body` as Markdown, so
a message formatted in Element or Desktop (lists, tables, colours, spoilers, collapsible sections)
lost its formatting on iPhone. Bot API messages used `NSAttributedString`'s WebKit HTML reader on
a tiny tag allow-list, and any other tag replaced the **whole** message with its plain body.

## What changed

- **One converter for every sender.** New SPM target `AtumRichText`
  (`ios/Sources/AtumRichText/MatrixHTML.swift`): SwiftSoup parses `org.matrix.custom.html` and a
  short tree walk emits Foundation presentation intents. These are the same intents Apple's
  Markdown parser makes, so `MarkdownBlocks` and `NativeRichText` lay out both alike. Facts that
  intents cannot hold use `MatrixRichAttributes` (`ios/Sources/AtumNativeAPI/MatrixRichAttributes.swift`).
  The target is linked by the app only. The notification, share and widget extensions link
  `AtumNativeAPI` and never carry the parser.
- **People and agents** (`ItemMapper` → `ChatItem.formattedHTML` / `bubbleHTML` →
  `TimelinePipeline.absorb`): an `m.text`, `m.notice` or `m.emote` whose `format` is exactly
  `org.matrix.custom.html` renders its `formatted_body`. Any other `format`, or no formatted body,
  keeps the Markdown-from-`body` path unchanged. Edits use the SDK's latest content. The parse
  runs off the main actor and is cached in `ParsedBody`, as before (the cache key now includes
  the HTML). Two cases keep their own path: an app-bot room, whose notices' body is rewritten,
  and the Chief of Staff greeting's projection.
- **My own messages** render their Matrix HTML too: messages sent from Desktop, and the phone's
  own mention links, which become tappable. Plain messages I send still show literally (B6), and
  so does a search's highlight.
- **Bot API** (`MatrixHTML.parseBotAPI`): same converter, wider subset, per-element degradation.
  The metadata, exact-catalog-bot and unencrypted-room gates are unchanged (`AppBotMessage.swift`).
  `NSAttributedString(.html)` and its font-trait mapping are gone from `MessageMarkup`.
  `BotAPIMessage.supportedRichFeatures = ["html_full"]` is passed to the rich-block reader, so a
  block that `requires` the full subset is kept. Any other unknown feature still drops the rich
  block, and only the rich block (R3).
- **Rendering** (`ios/App/NativeRichText.swift`): new block kinds are `caption` and
  `summary(details:)`. `Block` gains `language` and `collapsedBy`. Plus: underline, sup/sub
  (baseline offset, `.caption` size, `@ScaledMetric` rise), colours and spoilers, and a code
  block's language label. The fold measure (`MessageFoldViews`) knows the new kinds and skips
  closed sections.

## Degradation rules (compare with Desktop)

| Element | iPhone rendering |
| --- | --- |
| `p` | paragraph |
| `br` | line break (a source newline right after it is ignored) |
| `b` `strong` / `i` `em` / `s` `del` `strike` / `code` | bold / italic / strikethrough / inline code |
| `u` | underline |
| `sup` / `sub` | raised / lowered, smaller (Dynamic Type) |
| `a href` | link only for `http(s)` without credentials; otherwise its text. Every tap goes through the chat link router and `LinkPolicy` |
| `h1`–`h6` | heading (levels 1–2 large, 3–6 headline) |
| `blockquote` | quote block |
| `pre` (+ `code class="language-x"`) | code block, whitespace kept, `x` as a small label (letters, digits, `+#._-`, ≤ 32), no highlighting |
| `ul` / `ol start` / `li` | bullet / numbered list (`start` clamped 0…999,999), nested lists indent, depth capped at 4 levels |
| `hr` | rule |
| `table` `caption` `thead` `tbody` `tfoot` `tr` `th` `td` | caption line, header row (the `thead`, else a first row of only `th`), equal columns. More than 12 columns: the extra cells join the last column. Blocks inside a cell flatten to text |
| `details` + `summary` | the summary is a button, closed by default; a tap opens the content. No summary: the content shows open |
| `span data-mx-spoiler` | a solid bar; a tap on the block reveals it |
| `span`/`font` `data-mx-color`, `data-mx-bg-color` | only `#RRGGBB`. Text colour only at ≥ 3:1 against the surface; background only when the text keeps ≥ 3:1 on it. Otherwise ignored |
| `mx-reply` | dropped with its content (reply fallback) |
| `img` | never loaded; its `alt` text (≤ 256 chars) as plain text, else nothing |
| `script` `style` `template` `head` `title` `iframe` `object` `embed` `noscript` `svg` `math` | dropped with content |
| `div` `section` `article` `header` `footer` `main` `nav` `aside` `figure` `figcaption` `address` `dl` `dt` `dd` `center` `hgroup` `fieldset` `legend` `form` | tag dropped, text kept, starts a new paragraph |
| any other element | tag dropped, text kept inline |
| other attributes (`style`, `class` outside `code`, `color` on `font`…) | ignored |

Whitespace collapses as in HTML outside `pre`. People's messages keep a newline in text as a line
break, because the phone's own mention HTML is the escaped typed text. The Bot API keeps HTML
collapsing, which is today's behaviour.

**Bounds → `body`:** more than 65,536 UTF-8 bytes (people) or 16,384 UTF-16 units (Bot API), more
than 8,192 tags or 4,096 walked elements, nesting deeper than 48, a SwiftSoup error, or nothing
visible. A cheap tag scan runs before SwiftSoup, so a pathological nest never reaches the tree
parser.

## Behaviour users will see

- Element/Desktop-formatted messages from people and agents show their lists, tables, headings,
  quotes, code blocks, colours, spoilers and collapsible sections.
- Mentions sent from the phone (and from Element) show as underlined links in the bubble.
- Bot API messages: `<u>` is now underlined. Spoilers are now hidden until tapped. `<blockquote>`
  draws a quote bar and `<pre>` a code box, where today they were indented or monospaced text in
  one paragraph. Every word, inline style and link stays the same (golden tests). One unsupported
  tag no longer replaces the whole message with its plain body.
- Search, chat-list previews, notifications, copy and forwarding are unchanged (`body`).
  "Select text" already used the stored parse, so it now shows the formatted text.

## Dependency

- **SwiftSoup 2.14.4** (`https://github.com/scinfu/SwiftSoup`, revision
  `8397a860c6955924b584c50c5265c6aac0970015`, MIT). Pinned `exact:` in `ios/Package.swift` for
  `AtumRichText` only. It was released 2026-11-12, the newest tag at least two weeks old
  (2.14.5–2.14.8 are newer than that).
- Updated with it: `ios/Package.resolved` (SwiftPM), and the app's
  `project.xcworkspace/.../Package.resolved`, regenerated by `xcodebuild -resolvePackageDependencies`
  so its `originHash` is Xcode's own (CI builds with `-disableAutomaticPackageResolution`).
  `THIRD-PARTY.json` mirrors that lock and lists the notice. `ios/project.yml` adds the product
  to `AtumMobile`; the `project.pbxproj` was regenerated with XcodeGen 2.46.0, with the
  pre-existing MacCompanionBridgeCard ID drift left as it was.
- Licence: `ios/App/Resources/ThirdPartyNotices/SwiftSoup-LICENSE.txt` (verbatim from the tag),
  indexed by `scripts/generate-ios-licences.py` → `ThirdPartyLicences.json`.
- Element X iOS's renderer is AGPL. Nothing was copied from it.

## Tests

- `ios/Tests/AtumRichText/BotAPIHTMLGoldenTests.swift`: recorded from the old WebKit reader
  **before** the switch (commit `93f36ee4`), now passing through the converter.
- `ios/Tests/AtumRichText/MatrixHTMLTests.swift`: 27 tests covering every subset tag, nesting,
  ordered start and its bounds, tables (caption, header, flattening, wide), details (nested,
  collapsed data, no summary), sup/sub, colour format and the contrast rule, spoilers, the code
  language label, `mx-reply`, `img`, unknown tags, `script`/`style`, malicious links
  (`javascript:`, `data:`, `mxc:`, credentials), bare links outside code, and bounds.
- `BotAPIRichMessageTests.testTheAppParserSupportsFullHTMLAndStillDropsUnknownFeatures`,
  `ChatItemValueTests.testBubbleHTMLIsTheFormattedBodyUnlessAnotherRendererOwnsTheMessage`.
- Moved: `MessageMarkupTests.testBotAPIHTMLRendersOnlyAfterItsDedicatedSafeParser` became
  `MatrixHTMLTests.testBotAPIHTMLRendersThroughTheConverter`, because the old API was removed.
  The image-only case lives in the golden suite.

## Verification

| Check | Result |
| --- | --- |
| `swiftc -parse -swift-version 6` on all 17 changed/new Swift files | pass |
| `NativeRichText.swift` typecheck, Swift 6, iOS 27.2 SDK, with stubs for app-only types | pass |
| `swift test` (whole package: AtumRichText 29, AtumDesign 1,599, AtumChat 1,310, Drive 51, VoiceNote 24, Telemetry 16) | 3,029 pass, 0 fail |
| `python3 scripts/design_lint.py` | OK |
| `python3 -m unittest tests.test_app_review_hygiene tests.test_ios_project_sources tests.test_phone_sdk_selection` | 31 pass |
| full `tests/` and `scripts/tests` Python suites | same failures as the untouched base (private SDK/longpoll/icon/copy-pin fixtures), none new |
| `bash scripts/pre-push-public $(git rev-parse origin/main) HEAD` | PASS (identifiers, secrets, paths, metadata) |
| App target build / AppTests / device | **not run** (no Xcode build on this host by brief; 6 GiB disk) |

## Deferred

- `img` rendering (authenticated `mxc://` media, sizing, emoji-sized custom emotes).
- Syntax highlighting for code blocks.
- Composer-side formatting (sending Markdown → HTML from the phone).
- Spoiler reason (`data-mx-spoiler="…"`) is not shown. The bubble's spoken label is its `body`,
  as for every bubble. Link actions follow the drawn content (Round 2).
- Extension binary size is unaffected by design (app-only target); measure the app size delta on
  the next archive.

## Round 2 (review fixes, same branch)

An independent review held the branch on five P1s. All are fixed:

1. **People's formatting in app-bot rooms.** The room-wide guard dropped every formatted message
   in an app-bot room. Now `ChatItem.admitsFormattedHTML` (`ios/Sources/AtumChat/ChatItem.swift:238`,
   used at `ios/App/Chat/SDK/ItemMapper.swift:172`) excludes only two senders. A catalog bot's
   HTML renders through its authorised Bot API envelope only; its envelope checks are unchanged.
   An app-bot room's own bot keeps its rewritten notice body. People, me included, keep their
   formatting and mention links in every room.
2. **Rejected company-turn edits.** The projection restores the accepted `formattedHTML`
   together with `body` (`ios/Sources/AtumChat/CompanyTurnMarker.swift:211`).
3. **Edits no longer reveal content.** Opened sections and revealed spoilers live in
   `RichTextDisclosure` (`ios/Sources/AtumNativeAPI/RichTextDisclosure.swift`). It is keyed on
   (source, id), where the source is a hash of the message's blocks (`source(of:)`, 0 for
   Markdown). Any edit is a new source, so it starts closed and hidden even where the converter
   reuses identities. Only a tap changes it.
4. **Fold measures what is drawn.** `MessageFoldSource` (`ios/Sources/AtumChat/MessageFoldSource.swift`,
   used at `ios/App/Chat/Views/MessageFoldViews.swift:57`) measures Matrix HTML from the drawn
   blocks, mine included, with a closed section counted as its summary. Its cache key includes
   the HTML, so a formatting-only edit is measured again. The plain-text shortcut no longer
   decides an HTML message. Markdown and plain messages keep today's measure and key.
5. **VoiceOver links follow the drawn content.** `MessageBubbleRow` owns the disclosure value
   (`:60`) and passes it to `NativeRichText` by binding. It builds the link actions with
   `disclosure.links(in:source:)` (`:107`) from the same blocks and state: no links in a closed
   section or an unrevealed spoiler. Messages without sections or spoilers keep the stored
   parse's links.

P2s, also done: markup inside HTML comments no longer counts toward the nesting pre-scan, while
the size and walk limits stay. Code-block colours are measured against the code fill, and
caption backgrounds against the caption's quiet ink.

Tests added: `RichTextDisclosureTests` (3), `MessageFoldSourceTests` (3),
`ChatItemValueTests.testFormattedHTMLIsKeptForPeopleInAppBotRoomsAndNotForTheBot`,
`MatrixHTMLTests.testMarkupInsideCommentsDoesNotCountTowardTheNestingBound`, and the accepted-HTML
assertion in `CompanyTurnProjectionTests.testSameRevisionCompanyInterimKeepsAcceptedContentAndTakesIncomingMetadata`.

| Round 2 check | Result |
| --- | --- |
| `swiftc -parse -swift-version 6` on all 15 changed/new Swift files | pass |
| `NativeRichText.swift` typecheck, Swift 6, iOS 27.2 SDK, with stubs plus a binding caller | pass |
| `swift test --filter` AtumRichTextTests (33), MarkdownBlocks (6), MessageMarkup (6), BotAPIRichMessage (26), ChatItemValue (3), CompanyTurnProjection (9), MessageFoldSource (3) | all pass |
| `python3 scripts/design_lint.py` | OK |
| `python3 -m unittest tests.test_app_review_hygiene tests.test_ios_project_sources` | pass |
| `bash scripts/pre-push-public $(git rev-parse origin/main) HEAD` | PASS |
| App target build / AppTests / device | not run (no Xcode build on this host) |

## Round 2 review follow-up (coordinator, 2026-12-10)

Sol R2 verified round-1 P1s 1-4 FIXED; P1 5 remained for one path: my own rich message under in-chat search highlight is drawn as plain `body` with no blocks, and the VoiceOver link builder fell back to the cached parse links, exposing links inside closed details/unrevealed spoilers. Fix: an outgoing bubble that is not drawing its rich text (`rendersOwnRichText == false`, which includes a search paint) offers no link actions (`MessageBubbleRow.links`). Parse-checked; app target not built.
