# App chat chips: look colours and the strip's inset

- **Requests:** `REQ-MOON-LOOK-CHIPS-IOS-01` (chips nearly invisible on an app
  look) and `REQ-CHIPS-STRIP-OVERLAP-01` (strip over the last message), owner
  report 2026-12-10 on iPhone in a Moon chat on its navy look.
- **Branch:** `feat/chips-look-and-inset`, on top of `origin/feat/moon-app-chat-polish`
  (`816e8fca`).
- **Built by:** Claude Opus 5.5 (implementation sub-agent). Local commit only:
  no push, no PR, no CI, no `xcodebuild`, no simulator.

## 1. Chips take the look's colours (REQ-MOON-LOOK-CHIPS-IOS-01)

**Cause.** `AppBotChatChipsStrip` drew every chip in Kit colours
(`design.color("soft"/"ink"/"frame"/"muted")`) with no fill. On a dark look
ground the column's scheme turns dark, but a hairline Kit outline with Kit
ink over the art is a faint outline with dim text.

**Change.**

- `ios/Sources/AtumNativeAPI/LookPresentation.swift`: `LookChipColors.resolve(_:look:)`,
  one pure function from a chip tone and the chat's `ResolvedConversationLook`
  to `fill` / `ink` / `border` / `corner`; nil when the chat has no look ground
  (the Kit chip draws exactly as before). `textContrast(on:)` measures the
  label against the fill (or the ground) with the existing
  `LookColorComponents` / `LookSecondaryInk` maths. It lives beside the look
  model in `AtumNativeAPI`, not `AtumChat`, because that is where the look
  types are.
- `ios/Sources/AtumNativeAPI/ResolvedLook.swift`: `ResolvedConversationLook`
  now also carries the identity's `chat.tokens.composer` colours and its
  `radii.composer` corner. They were decoded but never resolved.
- `ios/App/Chat/Views/ChatLookViews.swift`: `ChatLookScope` already hands the
  composer `chatSendAccent` and the rows `chatBubbleLook`. It now also hands
  down the resolved look as `\.chatLook`.
- `ios/App/Chat/Views/AppBotChatChipsStrip.swift`: on a look, each chip draws
  the look's fill, border and corner behind it, with the look ink on the
  label, icon and dismiss ×. Without a look, the Kit capsule overlay is
  unchanged. Identifiers and labels are unchanged.

**Tone → token table.** This is Platform's mapping, shared with Desktop
`REQ-MOON-LOOK-CHIPS-01` (coordinator update, 2026-12-10). It replaces the
first draft, which used the app bubble for neutral and `LookAccentFill` for
accent.

| tone | fill | label, icon, × | border | corner |
|---|---|---|---|---|
| neutral | `composer.fill` | `composer.ink` | none | `radii.composer` |
| subtle | none | derived `ink_soft` | derived `line` | capsule |
| accent | pack `accent` | `#000000` or `#FFFFFF`, whichever has the higher contrast on the fill | none | capsule |
| any tone, `chat.tokens.composer` null | none | derived `ink` (`ink_soft` for subtle) | derived `line` | capsule |
| accent on a look with no `accent` | the neutral row | | | |

**Measured** (unit-tested, `LookChipColorsTests`; alpha composited over the ground's base):

| look | tone | colours | label contrast | chip vs ground |
|---|---|---|---|---|
| Moon navy `#0E1D60` | neutral | `#F7F6F2` / `#151515`, pill | 16.89 | fill 14.24 |
| Moon navy | accent | `#D8612F` / `#000000` | 5.67 (white would be 3.70) | fill 4.16 |
| Moon navy | subtle | none / `#FFFFFFF2`, line `#FFFFFFA6` | 13.95 on base, 4.92 on `worst` `#606A96` | line 7.17 |
| Moon navy, no composer | all | none / `#FFFFFFFF` (`#FFFFFFF2` subtle), line | 15.40 on base, 5.25 on `worst` | line 7.17 |
| light cream `#F4EFE6` (Moon tokens) | neutral | `#F7F6F2` / `#151515`, pill | 16.89 | **fill 1.06** |
| light cream | accent | `#D8612F` / `#000000` | 5.67 | fill 3.23 |
| light cream | subtle | none / `#151515F2`, line `#151515A6` | 14.20 on base, 12.71 on `worst` | line 5.39 |

The black-or-white accent label never falls under 4.58:1 on any opaque fill
(worst case near `#4B7D87`), so the accent tone always passes AA.

**Gaps reported to Platform (mapping kept, nothing substituted).**

- A neutral chip has no border, so a `composer.fill` close to a light
  ground's base is not distinguishable. Moon's tokens on a cream ground give
  1.06:1 (non-text target 3:1). The label still reads (16.89:1).
- No client-side check exists that `composer.ink` reads on `composer.fill`.
  Platform publication validates `bubble_foreground` against the bubbles
  (`validateTokenContrast`), but nothing here shows it validates the composer
  pair. `textContrast(on:)` measures it if Platform wants a test.
- Subtle `ink_soft` on Moon's `worst` region is 4.92:1. It passes, with
  little margin.

## 2. The strip never covers the last message (REQ-CHIPS-STRIP-OVERLAP-01)

**Finding.** The strip already sits in the composer's stack inside the chat's
`.safeAreaBar(edge: .bottom)`, so it is part of the transcript's bottom inset;
no new height plumbing was needed. What failed was keeping a following chat
pinned when that inset changes: `TranscriptView` keeps the bottom with
`defaultScrollAnchor(.bottom, for: .sizeChanges)`, which covers content and
viewport size changes, not a safe-area inset change. The composer's own
`.composerGrew` signal runs in a task after layout and can be judged against
the old geometry (`skipsPinnedBottom`, whose comment assumes the size anchor
covers it), and the geometry path goes through several early returns, so the
newest row could stay under the newly grown bar.

**Change.** `ios/App/Chat/Views/TranscriptView.swift`: `TranscriptGeometry`
also records `insetBottom` (`contentInsets.bottom`). In `geometryChanged`, when
the bottom inset changes after the first measurement, the chat is following,
nobody is dragging, and the content end is no longer pinned, the view scrolls
to the bottom right there, where the new inset has landed.

| case | handled by |
|---|---|
| first render with chips present | the strip is in the bar from the first layout; the open's `initialOffset` bottom anchor and forced bottom (`.opened`). If the strip lands a pass later, the inset rule re-pins. |
| chips arrive after the transcript rendered | inset rule: following → re-pinned; scrolled up (detached) → offset kept, nothing jumps |
| keyboard shown | same inset rule (keyboard safe area), beside the existing `.keyboardWillShow` follow input |

## Verification

| check | result |
|---|---|
| `swiftc -parse -swift-version 6` on the 6 changed Swift files | pass |
| `swift test --filter "AppBotChatChipsTests\|LookPackTests\|RoomLookTests\|LookAssetTests\|LookPresentationTests\|LookChipColorsTests"` | pass (LookChipColors 5, LookPresentation 16, AppBotChatChips 14, LookAsset 7, RoomLook 7, LookPack) |
| `python3 scripts/design_lint.py` | OK (its notes about lower counts in other files predate this change) |
| `python3 -m unittest tests.test_app_review_hygiene` | 17 tests OK |
| `bash scripts/pre-push-public origin/main HEAD` | see the commit report |
| Xcode app build, simulator, device | not run (disk) |

`AppBotChatChipsTests.testChipsSourcesNameNoApp` caught an app name in the
strip's comment (the request ID). The strip now names no app.

## Deferred

- No device or simulator run (the build Mac had under 5 GiB of disk), so the
  overlap fix still needs an on-device check of the three cases.
- No UI test: none exists for the chips strip.
- The dismiss × hit area is still 30 × 36 pt, as it was before this change
  (not 44 pt). Growing it changes the strip's height, so it was left alone.
- No pressed-state tint for look chips (Kit chips have none either).

## Follow-up (coordinator, 2026-12-10)

Agreed with Moon/Platform for both clients: a neutral chip whose fill is under 3:1 against the look ground takes the derived `line` hairline; an accent chip on a look with no `accent` uses the neutral row (already the case). Validation of `composer.ink` on `composer.fill` is a Platform look-schema item; no client substitution.

## Review (2026-12-10)

Cross-family review R1 returned HOLD on one item: nothing validates that a look's `composer.ink` reads on `composer.fill`, so a published look could declare a failing pair. Coordinator waiver: this is a look-publication validation on the Platform side (agreed with Moon and Platform the same day, no client substitution so both clients keep one mapping); it is not an iOS defect and does not block this change. Deferred follow-ups from the same review: resolve the ink ramp for the selected background variant when a dark ground has only a light ramp; merge the composer-grew and inset re-pin into one bottom-scroll path; reuse `LookColorComponents.tone` for the accent ink. App-named request IDs were removed from production comments. On-device check of first open, late chips and keyboard is still owed.

Update, same day: Platform confirmed look submissions already refuse `composer.ink` on `composer.fill` under 4.5:1 at publication (`atum-platform` `packages/protocol/src/look-pack.ts:471-486`, run by the publish pipeline), so the review blocker is covered upstream and needs no client check.

Alignment with Desktop PR #334 (2026-12-10): every tone takes `radii.composer` when composer tokens exist (was neutral only), and an unmeasurable composer fill draws the hairline (was no hairline). Hover has no iOS equivalent (touch); no pressed state on either look or Kit chips.

Ships as 1.0.15: rebased onto `main@db419f1a` (v1.0.14, PR #179) and `MARKETING_VERSION` bumped to 1.0.15.

## Combined with the P0 scroll-loop fix (2026-12-10)

The inset re-pin added here now issues its scroll through the transcript command API (`viewport.scroll.command`) introduced by the v1.0.14 watchdog fix (`docs/session-log/2026-12-10-v1014-scroll-update-loop.md`), shipped together in 1.0.15.
