# Wave 5a F1: widget, control and Live Activity UI (1.0.1 train)

Lane F1 of `W5A-VOICE-WIDGETS`. Branch `feat/w5a-widgets-ui`, based on the
reconciled foundation commit `1c3d76ef` (F0 exit + W1). Specs:
`docs/plans/phone-wave5a/widgets.md` §2–§4 (r3), `action-button-voice.md`
§3.2–§3.3, and `widgets-voice-lanes.md` §0, §1.1, §1.2 and §2 F1, all in the
private `atum-platform` repository.

## What changed

The F0 placeholder file `ios/Widgets/WidgetPlaceholders.swift` is deleted. Each
type that `AtumWidgetsBundle.swift` and `WidgetsFoundationSmokeTests.swift`
reference now has a real implementation. Neither F0 file was edited.

| Folder | Contents |
|---|---|
| `ios/Widgets/Providers/` | `WidgetEntries.swift`: entry types. `WidgetCountsContent` is lock-safe and holds no identity. `WidgetRosterChat` is Home Screen only and has no preview field. `WidgetTimelineBuilder.swift`: pure timeline rules, chat selection, the face budget and the ImageIO downsampler. `WidgetProviders.swift`: `ChatsTimelineProvider`, `ChatTimelineProvider` and `ChatEntityCatalog`. |
| `ios/Widgets/Views/` | `WidgetDesign.swift`: palette tokens, glyphs, type, metrics, badge, glyph badge, face/monogram, count, "Updated" label and `PrivacyGate`. `ChatsWidgetViews.swift` and `ChatWidgetViews.swift`: pure `ChatsLayout`/`ChatLayout` resolution, plus every family and state. `WidgetPreviews.swift`: `#Preview` timelines built from fixtures (DEBUG only). |
| `ios/Widgets/LiveActivity/` | `VoiceCaptureLiveActivity.swift`: Lock Screen banner, Dynamic Island (expanded, compact, minimal), the phase table, the 570 s warning and the Stop button. |
| `ios/Widgets/Controls/` | `AtumControls.swift`: `AskAtumControl` and `VoiceCaptureControl` (`ControlWidgetButton`). |
| `ios/Widgets/WidgetFixtures.swift` | Synthetic chats (Atum, Lan, Minh, Team and the long Vietnamese name), totals 0/3/12/140, 10 snapshot scenarios, the gallery and placeholder entries, and capture states for every phase. |
| `ios/WidgetsTests/` | 7 new test files (below). |

### Rules implemented

- **One read per timeline.** Each provider calls
  `readSnapshot(includeIdentity:)` exactly once per `getTimeline`/`getSnapshot`.
  It passes `includeIdentity: true` only for `systemSmall`/`Medium`/`Large`.
  Accessory entries carry `roster == nil`, and accessory views take only
  `WidgetCountsContent`.
- **StandBy.** WidgetKit's `TimelineProviderContext` does not expose
  `showsWidgetContainerBackground`, and StandBy reuses the `systemSmall`
  timeline. So the view, not the provider, picks the identity-free layout from
  the environment: `ChatsLayout.counts`/`ChatLayout.glyph`. Those cases and
  their views take only counts-type values, so StandBy cannot draw a face, name
  or monogram. This is the one place where the brief's "identity only when
  `showsWidgetContainerBackground == true`" is enforced in the layout layer
  rather than the read.
- **Locked-render placeholder (§3.1).** `ChatsLayout.resolve` and
  `ChatLayout.resolve` drop to the identity-free layout when
  `redactionReasons` contains `.privacy`. They also drop to it when identity
  is missing because the phone is locked, the read was torn, or the identity
  belongs to another generation. Each identity layout is also wrapped in
  `PrivacyGate`, which applies `.privacySensitive()` and switches on the same
  environment value at its own level. Faces and names carry
  `.privacySensitive()`. Faces use `.widgetAccentedRenderingMode(.desaturated)`.
- **Timeline.** `[entry(now)]`, plus `entry(observedAt + 6 h)` when that is in
  the future. The policy is `.never`. `isOld` is computed per entry with W1's
  `>=` rule. At most 6 faces are decoded per timeline, downsampled to the
  family's point size × 3 and capped at 168 px.
- **Gallery and placeholder.** Both always use `WidgetFixtures` and never
  touch the store. The tests check that the store is never read.
- **Chat widget.** It shows the configured entity, or else the Atum chat, or
  else the first chat. A different generation, an unknown key or zero chats
  shows the missing-chat state, which routes Home. On accessories, and while
  locked, the target resolves from counts alone (the configured key or
  `atumRoomKey`).
- **`ChatEntityQuery`.** `ChatEntityCatalog` resolves only keys that are in the
  current generation. Suggestions come from identity, and a locked or
  signed-out phone suggests nothing. While locked, `entities(for:)` keeps an
  existing configuration resolvable from the counts file with the generic
  "Chat" title, never a name.
- **Live Activity.** While recording, the whole card and each expanded Island
  region is a `Button(intent: VoiceCaptureStopIntent)`. The intent carries
  `fromDynamicIsland` for the stop trigger. Compact and minimal use
  `atum-capture://stop?id=<lowercased uuid>` only while recording. The other
  phases (saving, sent, savedOnPhone, tooShort, micBusy, failed) are status
  cards with no Stop. The 8 pt red dot pulses through `symbolEffect(.pulse)`
  and stays static with Reduce Motion. Line 2 uses `capture.la.tapToSend`.
  `VoiceCapturePresentation.stopNeedsUnlock` switches it to
  `tapToSendUnlock` if Gate V1 row 6 requires that.
- **Accessibility.** Identity-free surfaces use "Chats, {n} unread", "Chat,
  unread" or "Chat". Home Screen tiles, rows and the Chat face use the exported
  `a11yNamedUnread` key ("{name}, {n} unread"). A dot mark reads the name with
  the value "Unread".
- **Copy.** Every string comes from `WidgetCopy`, `CaptureIntentCopy` or one
  table key in `WidgetLocalizable` (`a11yNamedUnread`, read through a local
  helper because `WidgetCopy.swift` is F0's file). No preview text exists
  anywhere. A test checks the entry, identity and roster types by reflection.

## One hunk in an F0-owned file (flag for the coordinator)

`ios/Shared/AtumIntents/AtumWidgetIntents.swift`: `ChatEntityQuery`'s two
bodies now call `ChatEntityCatalog.live()` under `#if ATUM_WIDGET_EXTENSION`.
The app build still returns `[]`. This is the spot F0 marked "F1 connects this
to the generation-consistent W1 snapshot store." The brief puts the
`ChatEntityQuery` behaviour in F1's scope and does not list the file as
off-limits. It is the only F0-owned file touched: +10/−1 lines, and no other
hunk changed. If the coordinator prefers F0 to own it, cherry-pick that hunk
into F0's history. The catalog itself lives in `Widgets/Providers`. The widget
extension runs the configuration queries.

## Tests (`AtumWidgetsTests`, hosted run only)

| File | Covers |
|---|---|
| `WidgetTimelineTests` | Entry dates and `.never`. `isOld` at 6 h − 1 s, 6 h and 6 h + 1 s. The timeline turns old at exactly 6 h. One read per timeline, with identity requested only by system families. Every scenario × family state. Store unavailable means signed out. `appIconCount` is authoritative, with the `99+` cap. The gallery uses the fixture when a signed-in snapshot exists. Chat selection. The ≤ 6 face budget and pixel sizes. Identity from another generation is ignored. Chat resolution order and missing cases. |
| `WidgetLayoutTests` | Each family's layout. Fewer than 4 tiles. Accessibility sizes give 3 tiles and 4 rows. StandBy is identity-free in every family and state. The `.privacy` branch is checked against the unredacted branch. A locked timeline is identity-free. Accessories are counts-only in all 10 scenarios. Compile-time checks that the identity-free views take only counts types. No preview fields. Signed-out, empty and old states. Every Chat layout state. |
| `ChatEntityQueryTests` | Suggestions, and that locked, signed-out or other-generation states give no suggestions. Only current-generation keys resolve. Locked resolution exposes no name. Wiring of the shared query. |
| `WidgetPaletteTests` | Each of the 7 `WidgetColors` sets, light and dark, equals the app's `AtumKit` + `AtumKitLegacyRoles` resolution, with the `phone-design.json` fallback for `onDanger` and separator alpha 0.08/0.12, to 1/255 per channel. Compiled runtime colours are compared too when the catalog is in the bundle. All 5 Phosphor symbolsets are present. |
| `WidgetCopyCoverageTests` | Every `WidgetCopy` key, `a11yNamedUnread` and every `CaptureIntentCopy` key exist in the catalogs. `unreadCount` renders at 0, 1 and 2. `a11yNamedUnread` puts the name before the count. `updatedAt` includes the time. These tests read the `.xcstrings` files because the hostless bundle resolves `.main` to the test runner. Until K0 is imported, the catalog carries "Temporary pre-import copy" and the tests require en + vi. After the import they require all five locales automatically, reading plural `other` variants. |
| `VoiceCaptureLiveActivityTests` | The phase table, the Stop-only-while-recording rule, the 570 s warning boundary and the stale path, the ordered timer range, the stop URL, the stop intent fields, a Lock Screen render of every phase and staleness, and instantiation of every bundle member with its kind. |
| `WidgetFitTests` | Device classes 158/338/354 and 170/364/382 at `.large` and `.accessibility3`, in en and vi, with the long-name and `99+` fixtures. `99+` fits after `minimumScaleFactor(0.6)`. Names stay within 1 line (medium) or 2 lines (Chat small). Every Chats layout, Chat layout and accessory is hosted in a `UIHostingController`. Reference PNGs are attached as `XCTAttachment`s, as evidence only. |

These tests can only run in the hosted F1 lane-check:
`gh workflow run lane-check.yml --ref wip/widgets-ui -f ref=wip/widgets-ui -f extension_tests='AtumWidgets:AtumWidgetsTests' -f python_tests='test_generate_*.py'`.
This lane does not run `xcodebuild`, so the hosted executed count is the
coordinator's evidence. The reference PNGs come from that run's result bundle.
Gate W1 records the device matrix: tinted, clear, StandBy, Today View locked
(W-O1) and the Island.

## Verification (local, at the commit below)

- `swift test --package-path ios`: **2,698 passed, 0 failed** (20 + 16 + 48 +
  1,499 + 1,115), the same as the base. F1 has no SwiftPM sources.
- `xcrun swiftc -parse` and `-parse -swift-version 6` across all 21
  added or modified Swift files, including `AtumWidgetsBundle.swift` and
  `WidgetsFoundationSmokeTests.swift`: 42/42 clean.
- iOS Simulator SDK 27.2 (`arm64-apple-ios26.0-simulator`), `swiftc -typecheck`
  against locally emitted `AtumChat`/`AtumNativeAPI` modules, with zero errors
  and zero warnings in every configuration:
  - extension: `Widgets/**` + `Shared/AtumIntents/**` with
    `-D ATUM_WIDGET_EXTENSION`, Swift 5 and 6, with and without `DEBUG`;
  - test target: the same sources, minus the bundle, plus `WidgetsTests/**` and
    `App/DesignSystem/AtumKit.swift` with XCTest, Swift 5 and 6, with and
    without `DEBUG`;
  - app side: `Shared/AtumIntents/**` without the extension flag, Swift 6.
  The only warnings came from emitting the AtumNativeAPI module, and they are
  in existing W1/AtumNativeAPI files that F1 did not touch.
- `python3 scripts/design_lint.py`: OK. It scans `ios/App` only, so there are
  no new findings, and the existing below-baseline notes are unchanged.
- `git diff --check 1c3d76ef HEAD`: clean.
  `bash scripts/pre-push-public 1c3d76ef HEAD`: PASS.

## Assembly notes

1. Regenerate the project from the unchanged `project.yml`. `Widgets/**`
   already compiles the new subfolders into `AtumWidgets` and, minus the
   bundle, into `AtumWidgetsTests`.
2. C1 / I1: request the recording activity with
   `staleDate: startedAt + 570 s` (`VoiceCaptureTiming.warningDate`). WidgetKit
   then re-renders the stale activity with the warning colour, with no push and
   no per-second update. Without it, the colour changes only on the next phase
   update.
3. Gate V1 row 6 decides `VoiceCapturePresentation.stopNeedsUnlock`.
4. Known limits, recorded rather than built: without identity and with no Atum
   room, a Chat accessory with no configuration shows the missing glyph,
   because counts have no Home order. Whether the red dot's pulse animates in a
   Live Activity is up to iOS, and Gate V1/W1 record it.
5. The K0 import (CA) automatically turns on the five-locale copy assertion.
6. Fixture chats are named `atumChat`, `lanChat`, `minhChat` and `teamChat`.
   A member spelled `.lan` matches the public guard's private-hostname
   pattern (`*.lan`), so keep the `Chat` suffix.

## r2: Neon r1 review fixes (1 P1, 4 P2)

On top of `81640634`:

- **P1, `.accented` / `.vibrant` rendering (widgets.md §2.6).**
  `WidgetRenderingMode.contentStyle(_:)` in `WidgetDesign.swift` returns
  `.primary` under `.accented`, and the palette colour otherwise. It colours
  the badge pill text, the signed-out `Sign in` label, and chat names in
  `ChatsTile`, `ChatsRow` and `ChatFaceView`. The text keeps its contrast over
  tinted and clear Liquid Glass. When `accessory == true` (Lock Screen,
  `.vibrant`), the `WidgetGlyphBadge` dot is monochrome `.primary`, or
  `.secondary` for a quiet dot, and no palette colours are used.
- **P2, company-only unreads.** `WidgetCountsContent` is `.empty` only when
  there are no marks and `appIconCount == 0`. When a system family has an
  empty roster and a non-zero total, `ChatsLayout.resolve` falls back to
  `.counts(counts, style)`. That case shows the authoritative total, not "All
  caught up" or empty tiles.
- **P2, Dynamic Island.** The compact trailing timer has
  `minimumScaleFactor(0.75)` and a 56 pt maximum width, so `10:00` never
  truncates. When the phase is not recording, the compact glyph uses
  `WidgetPalette.ink`. `sent` and `savedOnPhone` are no longer red.
- **P2, fixtures.** `WidgetFixtures.chatEntry(family:)` now takes a family.
  The Chat provider's placeholder and gallery pass `context.family`, so
  `accessoryCircular` previews carry `identity == nil`.
- **P2, locale and tests.** The "Updated" label and the inline and
  rectangular accessories format with `@Environment(\.locale)`. `ChatsSmallView`
  is one accessibility element, so VoiceOver no longer reads `Chats` twice.
  `WidgetCopyCoverageTests` reads Xcode `substitutions` plurals (selector →
  `other`, plus every category), following `generate-widget-localization.py`.
  `WidgetFitTests` resolves each layout at each type size, for both the fresh
  and the old entry. New tests cover company-only unreads, accessory
  placeholder identity and the accented content rule.

r2 verification: `swift test --package-path ios` gave 2,698 passed and 0
failed. `swiftc -parse` in Swift 5 and Swift 6 passed 26/26 (every modified
file, plus the bundle and the smoke test). The simulator SDK 27.2 typecheck
gave 0 errors and 0 warnings in every configuration: the extension and the
test target in Swift 5 and 6, DEBUG and Release, and the app side (no flag) in
Swift 5 and 6. The design lint, `git diff --check` and `pre-push-public` are
recorded in the commit report.
