# r16 lane C: chats first paint and scrolling

Branch `feat/r16-l4c-first-paint`, cut from `origin/feat/r16-root-headers`
(6916285a: r15 integration plus the root-headers lane L1). Plan:
`docs/plans/r16-loading-caching.md` on `origin/docs/r16-loading-caching-plan`,
lane C. Element X iOS (AGPL) was used as a behaviour reference only; no code
was copied.

## Owner asks

- 30 Nov 2026: "we need to look at loading/ caching for better UX. Look at
  Element X code. We should aim to be the same in terms of loading/ caching UX."
- Earlier: the avatar and name blip when a chat opens. The `Model` / moniker
  blip on the agent chat's composer chip belongs to L3 and is not touched here.

## Causes found

1. **Header blip.** `ChatScreen` drew plain `Text(store.title)` until
   `chatInfoPresentation(roomID:)` returned non-nil, which needs the room in the
   live Matrix room list. Then it swapped to `ChatTitleCapsule`. That is a
   different view, so the name moved and the 32 pt face appeared. The room's
   transcript face had the same gap. Before the info arrived it got only the
   product avatar and no Matrix URI, so a person's photo missed the account
   memo and showed a monogram first.
2. **Cold transcript.** An empty transcript was `Color.clear` with nothing
   else, so a genuinely cold room was blank with no sign of progress.
3. **Media warm reopen.** Every photo box started in `.loading` and loaded
   asynchronously, even when it had just been shown. A reopened chat therefore
   showed the Photo glyph and then faded the photo in.
4. **Home roster motion.** Every change in row order was animated, including
   the swap from the disk snapshot to the live list. The non-top section
   header's identity was `home.header.<first row id>`, so it was rebuilt and
   faded whenever another row became first.

## Changes (lane C files only, plus a debug-only fixture)

| Surface | Before | After |
| --- | --- | --- |
| Chat header (`ChatScreen.swift`) | Plain title text, then the capsule with a face when the room info resolves. | `ChatHeaderIdentity` drives a single capsule branch. Before the info resolves, it comes from lane B's `ChatHeaderSeed`, the validated roster row with the same name and face sources (`matrixAvatarURL`, sha, candidates, eclipse, Founder raven, app seal) that `chatInfoPresentation` later reads. The face is keyed by room ID and seeded from `AtumAvatarArtMemo`, so the photo Home decoded is on the first frame and stays there when the info replaces the seed. While only the seed is known, a tap opens nothing (no hint, no button trait). The panel opens once the info exists. Company channels, conversations and threads ignore the seed and keep their own headers. With no seed and no info, the old plain title is still drawn. |
| Room face in rows and greeting | Product avatar only until the info resolves. | The same identity, so the Matrix URI is known on the first frame. |
| Cold room (`TranscriptView.swift`) | Blank. | `TranscriptColdLoadingMark` shows the chat's small atom, centred, after 500 ms (Element X's cold-list delay). It is read aloud as "Loading" (`desktop.common.loading`, Home's word) and has the identifier `chat.transcript.loading`. It shows only when there are no rows, the start of the room has not been reached (that case is the empty state), and lane A has not reported `.unavailable`. A fast load never flashes it. Rows replace it in place. |
| Reading anchor | Rows are held by `holdAnchor` and diffs wait during a drag. | Unchanged mechanism. A new UI test proves that a room-info and member refresh landing while I read leaves the reading row in place. |
| Photos (`MediaRows.swift`) | Glyph, then a fade-in on every open. Decoded in `body` on every render. | `ChatMediaDecodedMemo` is a main-actor, synchronous, bounded memo (40 images, 48 MB of decoded bytes) of decoded thumbnails. Keys combine the Matrix user ID, the thumbnail handle and the pixel size. It follows `AtumAvatarArtMemo`'s account scope, so sign-out or an account switch empties it and a decode from an ended scope is dropped. A warm photo is drawn on the first frame with no cross-fade, and a refresh that fails offline no longer removes a photo already shown. The box still takes the event's `ImageBox` size whatever its contents. Thumbnail bytes stay in the SDK. |
| Home (`HomeScreen.swift`) | All reorders animated. The header identity followed the first row. | `HomePresentation.rowsProvenance` is `.cached` or `.live` and defaults to `.live`. The list animates order changes only after it has been live for one update (`HomeRowMotion`), so the swap from cached to live rows, and any reorder that comes with it, lands without motion. Later live reorders animate as before. The section header's ID is now `home.header.<section id>`. |
| `LoadingEarlierRow`, `ChatFaces`, `AtumAvatar` | | No change needed. The face fix already seeds synchronously. The seed now gives it the right source. |

`Nguyệt Thực` renders nowhere. The header uses only the roster row's or room
info's title, and the UI tests assert the moniker is absent before and after the
info resolves.

## Contracts for lanes A and B

Lane B wiring in `AppRoot.chatHost`. These are additive arguments; the defaults
keep today's behaviour:

```swift
ChatScreen(
    …,
    agentScreen: model.agentScreenEntry(roomID: roomID),
    // Personal chats only. Pass nil for company channels and conversations.
    headerSeed: model.chatHeaderSeed(roomID: roomID),
    transcriptAvailability: model.conversationTimelineUnavailable ? .unavailable : .automatic
)
```

- `LiveAppModel.chatHeaderSeed(roomID:)` is B's code. It returns
  `ChatHeaderSeed(room: conversationOpenedRoom, subtitle: …)` when
  `conversationOpenedRoom?.id == roomID` and the room is neither a company
  channel nor a conversation (`companyWorkspace.claim` /
  `isConversationRoom`). The subtitle is the same line `chatInfoPresentation`
  will give: `agentForRoom(roomID)?.title` for an assistant, the Founder line
  for the Founder room, the topic for a group, and nil otherwise. It must not
  be shown for one title and then a different one. If B overrides the title
  (Private Chief of Staff), it must use the value the info will show.
- `transcriptAvailability` is `.unavailable` once lane A reports that the room
  has no local timeline. Today that is `attachFailed`. The store exposes no
  public flag for it, so lane A adds one (for example
  `LiveConversationStore.timelineAvailability`). Until then `.automatic` is
  correct, except that a room that cannot be opened keeps its quiet mark.
- `HomePresentation.rowsProvenance` is `.cached` while `presentation.rows`
  come from `ChatListSnapshot` or lane A's initial cached room-list
  publication, and `.live` after the first live replacement. Leaving it at the
  default `.live` keeps today's animation.
- Lane A: a replacement timeline should not publish an empty `reset` before its
  first cached batch. An empty publication would drop the scroll view and the
  reading anchor. If lane A's initial cached publication reaches the store
  before the first frame, the transcript paints rows on frame one with no other
  change.
- Project registration (B): `ios/UITests/ChatFirstPaintUITests.swift` and
  `ios/AppTests/ChatFirstPaintTests.swift` are new files. `project.yml`
  already globs both folders, so `xcodegen generate` adds them. The committed
  `project.pbxproj` was not regenerated in this lane, to avoid conflicts with
  other lanes.

## Debug fixture

`ios/App/Chat/Views/ScriptedChatHost.swift` (Debug only, no lane owner) gains
`-AtumScriptedLateInfo <s>`, which holds the room info back while the chat
opens on a seed built from the same scripted info, and `-AtumScriptedColdOpen
<s>`, which holds the first rows back. Existing scenarios are unchanged.

## Tests

- `ChatFirstPaintUITests` (scripted, Vietnamese):
  `testKnownChatPaintsHeaderAndRowsOnFirstFrame`,
  `testRefreshInPlaceKeepsTheRowBeingRead`,
  `testColdRoomShowsADelayedSpokenMarkThenRows` and
  `testEmptyRoomShowsTheGreetingNotTheMark`.
- `ChatFirstPaintTests` (unit): the cold-mark rule, seed and info parity
  (same memo source), the row seed, app seals, memo scoping and bounds, and
  Home motion.

## Verification

Local xcodebuild was not run because the Mac mini's swap is nearly full.

- `xcrun swiftc -parse` ran on every touched and new Swift file. It parses
  only and does not type-check.
- `python3 scripts/design_lint.py` exited 0.
- `python3 scripts/public_guard.py --base origin/main --head HEAD` exited 0
  ("PASS: 50 new commits"; no leaks found) on the feature commit.
- Hosted CI should run the classes `AtumMobileUITests/ChatFirstPaintUITests`,
  `AtumMobileTests/ChatFirstPaintTests`, and, as regressions,
  `TranscriptUITests`, `GScrollUITests`, `HomeShellUITests`,
  `HomeChatsWave3UITests`, `AgentPlacePetUITests`, `ChatInfoUITests` and
  `Wave2MediaBotUITests`.

## Known risks and follow-ups

- The code has not been type-checked locally. The first hosted build is the
  first compile.
- `ChatMediaMemoryCache`, which holds the raw bytes and predates this lane, is
  not account-scoped. The new decoded memo is. Scoping the byte cache is a
  follow-up for whoever owns `ChatMediaPresentation.swift`.
- The cold mark spins for as long as a never-opened room stays offline. The
  connection glyph in the bar explains it.

### 30 Nov 2026 · deterministic room-info publication

In run 46306473743 the six-second late-info timer expired during XCTest's
scroll and settling calls. The two seeded-chat UI tests now start with
`-AtumScriptedHoldRoomInfo` and write `release-room-info` to their individual
probe directory after measuring the header or reading row. They still
require the resolved header, stable geometry and retained reading position.
The cold-open fixture retains its own timed behavior. The changed Swift
sources parsed locally. Rerun `ChatFirstPaintUITests` on the assembled head.
