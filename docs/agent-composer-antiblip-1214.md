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

The cached face already retains effort during a background Work read. A
separate gap occurred when only the destination read and a cached model name
were available. The newly resolved Atum face discarded the destination's
level and could overwrite the rich cache. The face now carries the matching
offer's level or, without that offer, the matching saved Atum choice's
`managedEffort`. An effort-only change updates the face. No level is inferred
from a name, another model, a subscription, or a fallback warning.

## Fix

- `VoiceNotePresentation.awaitingAnswer(rows, context:)` covers my assistant's
  chat only. It is true from my settled newest question until the agent answers
  or ends it, which is B10's own waiting rule (`Delivery.awaitsAnswer`, the
  same predicate as the quiet no-answer line). When the no-answer line shows
  (desktop `cloudQuietMs`, 2 min), the wait ends, so an agent that never
  answers cannot take the mic away permanently. `showsStart` takes
  `awaitingAnswer`, and the store mirrors it as
  `LiveConversationStore.isAwaitingAnswer`.
- A recent unanswered question on another device uses the same remaining
  two-minute window. The store schedules the projector's deadline and ticks
  it even without a new message. Hidden agent redactions leave that wake
  intact. The quiet line releases a Stop latched through a typing lapse.
  A confirmed or settled Stop keeps its disabled glyph until the terminal
  notice, answer or quiet line. Live typing and live working lines defer B10.
- `ComposerSendHandoff` tracks one token per text, reply or attachment.
  Only dispatched tokens consume new SDK echoes in queue order. Held rows
  independently carry the sending mark. Refusal or partial failure releases
  just the affected tokens. A missing echo expires after the core's existing
  five-second grace from queue acceptance, even without another publication.
  Raw assistant voice notes match the exact returned event ID. Closing
  clears the display state and leaves the existing send queue intact.
- The chip reserves a 52 pt name prefix when the level is drawn, keeps the
  chevron at intrinsic size and gives the level priority 2 with scaling.
  At xxLarge and above it reduces inner gaps and insets to 4 pt. A 375 pt
  composer with three 44 pt controls has 179 pt for the chip after 32 pt
  of insets and four 8 pt gaps. This is a layout budget. Device rendering
  remains to be confirmed. At accessibility sizes VoiceOver reads the level
  through `accessibilityValue`.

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

- The tests in `Tests/AtumChat/ComposerAntiBlipTests.swift` replay a
  whole turn (tap → echo → accept → typing → lapse → interim → working line →
  reply) through the store's and composer's decisions and assert exactly 2 mic
  toggles and 2 Stop toggles. They also assert that the pre-fix rule
  (`showedMicBeforeFix`) blipped at the tap and at the accept. Failed send,
  refused send, stopped turn, no-answer timeout and room-kind scoping are
  covered too, along with overlapping sends, missing echoes, partial media
  failure, redacted progress, voice events, and the quiet wake after Stop.
- New: `PhoneModelPickerProjectionTests.testTheChipLevelSurvivesCachedRefreshAndLiveFaces`.
- `PhoneModelPickerProjectionTests.testDestinationOnlyRefreshPreservesTheAtumLevelAndAChangedOfferUpdatesTheFace`
  covers partial reads and level-only updates. Native API tests run under
  `AtumDesignTests` in this package.
- App-target files (`Composer.swift`, `ConversationStore.swift`, `VoiceNoteMatrix.swift`): syntax was
  checked with `swiftc -parse`. The full Xcode app build was **not** run on the
  Air given the disk budget and the need for the Matrix SDK
  xcframework, so it belongs to the Mac mini per the two-Mac policy. The
  Xcode/CI build, or the mini, must confirm the App-target type-check.
