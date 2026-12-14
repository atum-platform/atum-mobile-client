# Agent composer anti-blip (2026-12-14)

Owner report: "when I use agent chat … the composer has this blip where the old
mic button shows up and disappears repeatedly when the agent starts answering,
and on mobile the thinking level of the model in the picker also
appears/disappears in a blip … feels like duplicate composer renders."

Scope: Atum iOS only (`fix/agent-composer-mic-effort-antiblip`, base
`origin/main` `f79695eb`). The desktop composer is a separate repository and is
not changed here.

## Root causes

There is no duplicate composer. `ChatScreen.composer(modelVisible:)` builds one
`ChatComposer`, and its identity is stable while the agent answers. The blips
come from how a single composer reads its state.

### 1. The mic pops in and out during one turn

The trailing controls are `Stop` or `[mic] Send`
(`ios/App/Chat/Views/Composer.swift:282-293` on base). The mic follows
`VoiceNotePresentation.showsStart`
(`ios/Sources/AtumChat/VoiceNotePresentation.swift:144-148`), which depends on
three readings. Each of them changes at a different moment of one turn:

| Moment | Reading | Before the fix |
|---|---|---|
| Tap Send | The draft clears in the same frame (`ConversationStore.swift:864`). The local echo arrives later, after the async consent fence and the SDK queue (`ConversationStore.swift:1695` `sendTail` Task). `sending` came only from the rows (`ConversationStore.swift:1981`, `VoiceNotePresentation.swift:155`). | **Mic pops in** |
| Echo lands (`.sending`) | `sendInFlight` is true | Mic leaves |
| Server accepts (`.sent`) | `sendInFlight` is false. Stop is not shown yet because `AssistantTurnStop.observe` selects a turn only when `working` is true (`AssistantTurnStop.swift:268`). | **Mic pops in** |
| Agent types or shows progress | Stop shows | Mic leaves |

The 300–1000 ms windows were animated by `.chatMotion(.quick)` and
`ChatMotion.controlSwap`, so they showed as a repeated blink.

### 2. The thinking level pops in and out on the model chip

The level `Text(verbatim: summary)` (`Composer.swift:838-842`) had layout
priority 0, below the name's `.layoutPriority(1)` (`Composer.swift:834`). It was
therefore the one view the composer's controls row squeezed out whenever the
mic (44 pt plus 8 pt spacing) came in beside Send. It came back when Stop took
the place of both. This means cause 1 drove cause 2: every mic blip was also a
blip of the thinking level.

The data path was checked and ruled out as the cause. A background refresh can
unsettle the reads: `LiveModelBootstrapStore.swift:1041` marks a missing Work
selection `.loading`, so `shownChip` falls back to the durable cached face. That
cached face carries the effort (`AgentModelChipSnapshot.chipShown`,
`AgentModelBootstrapCache.swift:130`), and `chipEffort` returns the same level
for the cached face and the live face. A new regression test pins this.

## Fix

- `VoiceNotePresentation.awaitingAnswer(rows, context:)` covers my assistant's
  chat only. It is true from my settled newest question until the agent answers
  or ends it, which is B10's own waiting rule (`Delivery.awaitsAnswer`, the
  same predicate as the quiet no-answer line). When the no-answer line shows
  (desktop `cloudQuietMs`, 2 min), the wait ends, so an agent that never
  answers cannot take the mic away permanently. `showsStart` takes
  `awaitingAnswer`, and the store mirrors it as
  `LiveConversationStore.isAwaitingAnswer`.
- `ComposerSendHandoff` (AtumChat) holds `sending` from the tap until the
  send's own row appears in the transcript (a new own local or held row). It is
  released early when the send never reaches the SDK: refused, restored, or
  dropped. The store's `hasSendInFlight` is now
  `sendInFlight(rows) || handoff.isPending`.
- In the chip, the level Text gets `.layoutPriority(2)` (no fixed size), so the
  name scales or truncates first. A 375 pt row at xxxLarge still never
  overflows, and at accessibility sizes the level stays only in
  `accessibilityValue`, as before.

Invariants kept:
- The mic is only ever beside Send.
- The mic is absent in rooms without voice-note transport.
- Stop replaces Send while a turn is live, and Stop never sticks after the turn
  ends.
- The mic returns once the assistant is idle: after an answer, a stop notice, a
  failed send, a refused send, or the quiet no-answer line.
- 44 pt targets are unchanged.

One turn now goes: `[mic] Send` → `Send` (typing) → `Stop` → `[mic] Send`. The
mic leaves once and comes back once.

## Verification (Air, `swift test` in `ios/ios`)

- New: `Tests/AtumChat/ComposerAntiBlipTests.swift` (7 tests). These replay a
  whole turn (tap → echo → accept → typing → lapse → interim → working line →
  reply) through the store's and composer's decisions and assert exactly 2 mic
  toggles and 2 Stop toggles. They also assert that the pre-fix rule
  (`showedMicBeforeFix`) blipped at the tap and at the accept. Failed send,
  refused send, stopped turn, no-answer timeout and room-kind scoping are
  covered too.
- New: `PhoneModelPickerProjectionTests.testTheChipLevelSurvivesCachedRefreshAndLiveFaces`.
- Full package: 3,711 XCTests, 0 failures (AtumDesignTests 1906, AtumChatTests
  1593, AtumDriveTests 102, AtumTelemetryTests 50, AtumRichTextTests 35,
  AtumVoiceNoteTests 25).
- App-target files (`Composer.swift`, `ConversationStore.swift`): syntax was
  checked with `swiftc -parse`. The full Xcode app build was **not** run on the
  Air: only 2.4 GiB of disk was free, and the build needs the Matrix SDK
  xcframework, so it belongs to the Mac mini per the two-Mac policy. The
  Xcode/CI build, or the mini, must confirm the App-target type-check.
