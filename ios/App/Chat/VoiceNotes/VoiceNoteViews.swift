import AtumChat
import AtumVoiceNote
import SwiftUI

// Voice notes (r17 VN2), drawn as desktop draws them at `2ee373b7`:
// `voice-note/composer.tsx` (`MatrixVoiceStart` beside Send, then
// `MatrixVoiceLedge` in place of the composer surface while a note is live)
// and `player.tsx` (`MatrixVoicePlayer`, `VoiceWaveform`), shared by the
// review and the timeline. Decisions live in `VoiceNotePresentation`; every
// word is the export's `src.matrix.voice-note.copy.copies.*`.

typealias VoiceNoteWords = VoiceNotePresentation.Copy

extension LiveDesign {
    func text(_ word: VoiceNoteWords) -> String { text(word.key) }

    func transcribeWith(_ provider: VoiceNoteProvider) -> String {
        text(VoiceNoteWords.transcribeWith.key, arguments: [.text(displayName(provider))])
    }

    /// The provider's name from the export's choice key (wave 4r). A provider
    /// the pin does not name yet (`openrouter`) draws its pending name, never
    /// the raw key: `text(_:)` traps on a missing production key.
    func displayName(_ provider: VoiceNoteProvider) -> String {
        if !copy.contains(provider.displayNameKey), let pending = provider.pendingDisplayName { return pending }
        return text(provider.displayNameKey, arguments: [.text(provider.rawValue)])
    }
}

/// Desktop `VoiceWaveform`: 30 round bars in a 28 pt row, the played part at
/// 0.9 opacity and the rest at 0.32, in the current foreground colour.
struct VoiceNoteWaveform: View {
    let design: LiveDesign
    let waveform: [UInt16]
    var progress: Double = 0

    var body: some View {
        let bars = VoiceNotePresentation.bars(waveform)
        HStack(alignment: .center, spacing: design.kit.space(.s1) / 2) {
            ForEach(bars.indices, id: \.self) { index in
                Capsule()
                    .fill(.foreground)
                    .frame(maxWidth: .infinity)
                    .frame(height: VoiceNotePresentation.barHeight(bars[index]))
                    .opacity(VoiceNotePresentation.isPlayed(bar: index, progress: progress) ? 0.9 : 0.32)
            }
        }
        .frame(height: Self.height)
        .frame(minWidth: Self.minWidth)
        .accessibilityHidden(true)
    }

    static let height: CGFloat = 28
    /// Desktop `min-w-20`.
    static let minWidth: CGFloat = 80
}

/// Desktop `MatrixVoicePlayer`: play or pause, the waveform with its seek
/// (a drag on the bars, an adjustable element for VoiceOver), and the time
/// (the length at rest, the position while playing) or the play error.
struct VoiceNotePlayerView: View {
    let design: LiveDesign
    let waveform: [UInt16]
    let target: CGFloat
    let identifier: String
    /// Drag along the bars to seek. Off in the timeline, where a drag scrolls;
    /// a tap seeks everywhere, and VoiceOver adjusts the position.
    let dragSeeks: Bool
    /// The drawn height of the play control (the ledge passes the composer's
    /// circle so the ledge keeps the pill's height); the target stays 44 pt.
    let controlHeight: CGFloat?

    /// From `VoiceNotePlaybackCoordinator`: the note already playing for this
    /// `key` (a row scrolled back into view, or its local echo turned into
    /// the remote copy), else a new one. Give the view a new `id` for another
    /// note.
    @State private var playback: VoiceNotePlayback
    @State private var width: CGFloat = 0

    /// - Parameter key: the timeline row's ID, which the remote copy keeps;
    ///   nil for the review's preview, which stops when the ledge goes.
    init(design: LiveDesign, key: String? = nil, durationMilliseconds: Int?, waveform: [UInt16],
         target: CGFloat = 44, identifier: String = AccessibilityID.voiceNotePlay, dragSeeks: Bool = false,
         controlHeight: CGFloat? = nil,
         load: @escaping @MainActor () async throws -> VoiceNotePlayable) {
        self.controlHeight = controlHeight
        self.design = design
        self.waveform = waveform
        self.target = target
        self.identifier = identifier
        self.dragSeeks = dragSeeks
        _playback = State(initialValue: VoiceNotePlaybackCoordinator.shared.playback(
            key: key, durationMilliseconds: durationMilliseconds, load: load))
    }

    var body: some View {
        HStack(spacing: design.kit.space(.s2)) {
            Button {
                Task { await playback.toggle() }
            } label: {
                Image(design.symbol(playback.playing ? "Pause" : "Play"))
                    .font(.body)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(width: target, height: controlHeight ?? target)
                    .contentShape(Rectangle().inset(by: -(target - (controlHeight ?? target)) / 2))
            }
            .buttonStyle(.plain)
            .messageControl()
            .disabled(playback.busy)
            .accessibilityLabel(design.text(playback.playing ? .pause : .play))
            .accessibilityIdentifier(identifier)

            VoiceNoteWaveform(design: design, waveform: waveform, progress: playback.progress)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { point in seek(to: point.x) }
                .gesture(DragGesture(minimumDistance: 4).onChanged { value in seek(to: value.location.x) },
                         including: dragSeeks ? .all : .subviews)
                .allowsHitTesting(playback.canSeek)
                .accessibilityElement()
                .accessibilityLabel(design.text(.position))
                .accessibilityValue(VoiceNotePresentation.clock(milliseconds: Int(playback.position * 1000)))
                .accessibilityAdjustableAction { direction in
                    let step = max(1, playback.length / 10)
                    switch direction {
                    case .increment: playback.seek(by: step)
                    case .decrement: playback.seek(by: -step)
                    @unknown default: break
                    }
                }
                .accessibilityHidden(!playback.canSeek)
                .accessibilityIdentifier(AccessibilityID.voiceNotePosition)

            Group {
                if playback.failed {
                    Text(design.text(.playFailed))
                        .lineLimit(2)
                } else {
                    Text(verbatim: VoiceNotePresentation.playerClock(playing: playback.playing,
                                                                     position: playback.position,
                                                                     length: playback.length))
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .font(.caption)
            .fixedSize(horizontal: !playback.failed, vertical: true)
            .accessibilityIdentifier(AccessibilityID.voiceNoteTime)
        }
        .frame(maxWidth: .infinity)
        .onChange(of: playback.failed) { _, failed in
            if failed { AccessibilityNotification.Announcement(design.text(.playFailed)).post() }
        }
        // Desktop keeps a note playing when it scrolls away: the coordinator
        // holds a playing note until it stops; anything else is let go.
        .onAppear { playback.attach() }
        .onDisappear { playback.detach() }
    }

    private func seek(to x: CGFloat) {
        guard width > 0 else { return }
        playback.seek(toFraction: x / width)
    }
}

/// Desktop `MatrixVoiceStart`: the quiet ghost icon beside Send, never in its
/// place (owner 2026-11-29), drawn as the dictation mic is.
struct VoiceNoteStartButton: View {
    let design: LiveDesign
    let circle: CGFloat
    let target: CGFloat
    let start: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: start) {
            Image(design.symbol("AudioLines"))
                .font(.title3.weight(.light))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(design.color("soft", scheme: scheme))
                .frame(width: circle, height: circle)
                .contentShape(Rectangle().inset(by: -(target - circle) / 2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(design.text(.record))
        .accessibilityIdentifier(AccessibilityID.voiceNoteStart)
    }
}

/// Reports the engine's phase to the composer, which shows the ledge in place
/// of its pill while a note is live; the pill keeps its identity (and the
/// field its focus) whether or not the room has an engine yet. Notes stop
/// playing when the microphone opens.
struct VoiceNotePhaseReader: View {
    @ObservedObject var engine: VoiceNoteEngine
    @Binding var phase: VoiceNotePresentation.Phase

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: engine.state.phase, initial: true) { _, value in
                phase = value
                // The coordinator refuses playback while the shared
                // microphone lease is held; this also drops a load that
                // began before a start from elsewhere.
                if value == .starting { VoiceNotePlaybackCoordinator.shared.stopAll() }
            }
            .onDisappear { phase = .idle }
    }
}

/// Desktop `MatrixVoiceLedge`: Discard, then the meter, the review player or
/// a status line, then Stop or Send as the round ink button. The consent line
/// sits above it when an assistant would transcribe the note.
struct VoiceNoteLedgeView: View {
    @ObservedObject var engine: VoiceNoteEngine
    let design: LiveDesign
    /// The room takes voice notes now (desktop `!disabled && voiceRoom`).
    let available: Bool
    let circle: CGFloat
    let target: CGFloat
    let radius: Double
    var sent: () -> Void = {}

    @Environment(\.colorScheme) private var scheme

    private var ledge: VoiceNotePresentation.Ledge {
        VoiceNotePresentation.ledge(engine.state.phase, available: available)
    }

    var body: some View {
        let ledge = self.ledge
        VStack(alignment: .leading, spacing: design.kit.space(.s2)) {
            if let provider = ledge.consent { consent(provider) }
            HStack(spacing: design.kit.space(.s2)) {
                discard(enabled: ledge.discardEnabled)
                middle(ledge.middle)
                if ledge.showsRecordAgain {
                    VoiceNoteStartButton(design: design, circle: circle, target: target) { start() }
                }
                round(ledge.round)
            }
            .frame(minHeight: circle)
            // Desktop draws the review error after the player inside its wide
            // row. A phone row has no width for it beside the waveform and
            // Send at any text size, so it reads on its own line under the
            // row, in the same order and desktop's `text-xs` normal ink.
            if let error = ledge.reviewError {
                Text(design.text(error))
                    .font(.caption)
                    .foregroundStyle(design.color("ink", scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, design.kit.space(.s2))
                    .padding(.bottom, design.kit.space(.s1))
                    .accessibilityIdentifier(AccessibilityID.voiceNoteStatus)
            }
        }
        .padding(.horizontal, design.kit.space(.s1))
        .padding(.vertical, design.kit.space(.s1))
        .modifier(LiveGlass(design: design, radius: radius))
        .chatMotion(.quick, value: ledge)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.voiceNoteLedge)
        .onChange(of: VoiceNotePresentation.announcement(ledge), initial: true) { _, line in
            guard let line else { return }
            AccessibilityNotification.Announcement(spoken(line)).post()
        }
    }

    // MARK: Parts

    private func discard(enabled: Bool) -> some View {
        Button { engine.cancel() } label: {
            Image(design.symbol("Trash2"))
                .font(.body)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(design.color("soft", scheme: scheme))
                .frame(width: target, height: circle)
                .contentShape(Rectangle().inset(by: -(target - circle) / 2))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(design.text(.discard))
        .accessibilityIdentifier(AccessibilityID.voiceNoteDiscard)
    }

    @ViewBuilder private func middle(_ middle: VoiceNotePresentation.Middle) -> some View {
        switch middle {
        case .empty:
            EmptyView()
        case .meter:
            HStack(spacing: design.kit.space(.s2)) {
                Circle()
                    .fill(design.color("danger", scheme: scheme))
                    .frame(width: Self.dot, height: Self.dot)
                    .accessibilityHidden(true)
                Text(verbatim: VoiceNotePresentation.clock(milliseconds: engine.elapsedMilliseconds))
                    .font(.caption)
                    .monospacedDigit()
                    .fixedSize()
                    .accessibilityAddTraits(.updatesFrequently)
                    .accessibilityIdentifier(AccessibilityID.voiceNoteTime)
                VoiceNoteWaveform(design: design, waveform: engine.livePeaks)
                    .foregroundStyle(design.color("ink", scheme: scheme))
            }
            .frame(maxWidth: .infinity)
        case .player:
            if let draft = engine.state.draft {
                let preview = draft.preview
                VoiceNotePlayerView(design: design, key: nil, durationMilliseconds: draft.metadata.duration,
                                    waveform: draft.metadata.waveform, target: target, dragSeeks: true,
                                    controlHeight: circle) {
                    VoiceNotePlayable(url: preview.url, owner: preview)
                }
                .id(ObjectIdentifier(preview))
                .foregroundStyle(design.color("ink", scheme: scheme))
            }
        case let .status(word):
            Text(design.text(word))
                .font(.subheadline)
                // Desktop draws every status line, errors included, in normal ink.
                .foregroundStyle(design.color("ink", scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier(AccessibilityID.voiceNoteStatus)
        }
    }

    @ViewBuilder private func round(_ round: VoiceNotePresentation.Round) -> some View {
        switch round {
        case .none:
            EmptyView()
        case .stop:
            inkCircle(symbol: "Square", label: .stop, enabled: true, id: AccessibilityID.voiceNoteStop) {
                Task { await engine.stop() }
            }
        case let .send(enabled):
            inkCircle(symbol: "ArrowUp", label: .send, enabled: enabled, id: AccessibilityID.voiceNoteSend) {
                Task {
                    await engine.send()
                    if case .idle = engine.state { sent() }
                }
            }
        }
    }

    /// The composer's round ink Send, with desktop's 12 % idle tint when it
    /// cannot be pressed (`.atum-composer-send:disabled`).
    private func inkCircle(symbol: String, label: VoiceNoteWords, enabled: Bool, id: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(design.symbol(symbol))
                .font(.callout)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(enabled ? design.color("onInk", scheme: scheme) : design.color("muted", scheme: scheme))
                .frame(width: circle, height: circle)
                .background {
                    Circle().fill(enabled ? design.color("ink", scheme: scheme)
                                          : design.color("ink", scheme: scheme).opacity(0.12))
                }
                .frame(width: target, height: circle)
                .contentShape(Rectangle().inset(by: -(target - circle) / 2))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(design.text(label))
        .accessibilityIdentifier(id)
        .chatMotionTransition(ChatMotion.controlSwap)
    }

    /// "Transcribe with {provider}?", OK and Not now (desktop
    /// `data-matrix-voice-consent`).
    private func consent(_ provider: VoiceNoteProvider) -> some View {
        let line = design.transcribeWith(provider)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: design.kit.space(.s2)) {
                consentLine(line)
                consentButtons(provider)
            }
            VStack(alignment: .leading, spacing: design.kit.space(.s2)) {
                consentLine(line)
                HStack(spacing: design.kit.space(.s2)) { consentButtons(provider) }
            }
        }
        .padding(.horizontal, design.kit.space(.s2))
        .padding(.top, design.kit.space(.s1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.voiceNoteConsent)
    }

    private func consentLine(_ line: String) -> some View {
        HStack(spacing: design.kit.space(.s2)) {
            Image(design.symbol("AudioLines"))
                .font(.subheadline)
                .foregroundStyle(design.color("soft", scheme: scheme))
                .accessibilityHidden(true)
            Text(line)
                .font(.subheadline)
                .foregroundStyle(design.color("ink", scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func consentButtons(_ provider: VoiceNoteProvider) -> some View {
        Button {
            Task {
                await engine.send(confirming: provider)
                if case .idle = engine.state { sent() }
            }
        } label: {
            Text(design.text(.ok))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(design.color("onInk", scheme: scheme))
                .padding(.horizontal, design.kit.space(.s3))
                .frame(minHeight: circle)
                .background(Capsule().fill(design.color("ink", scheme: scheme)))
                .contentShape(Rectangle().inset(by: -(target - circle) / 2))
        }
        .buttonStyle(.plain)
        .disabled(!available)
        .fixedSize()
        .accessibilityIdentifier(AccessibilityID.voiceNoteConsentOK)
        Button { engine.dismissConsent() } label: {
            Text(design.text(.notNow))
                .font(.subheadline)
                .foregroundStyle(design.color("soft", scheme: scheme))
                .padding(.horizontal, design.kit.space(.s2))
                .frame(minHeight: target)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityIdentifier(AccessibilityID.voiceNoteConsentNotNow)
    }

    // MARK: State

    private func start() {
        VoiceNotePlaybackCoordinator.shared.stopAll()
        Task { await engine.start() }
    }

    /// The words of a line desktop marks `role="status"`.
    private func spoken(_ line: VoiceNotePresentation.Announcement) -> String {
        switch line {
        case let .copy(word): design.text(word)
        case let .transcribeWith(provider): design.transcribeWith(provider)
        }
    }

    /// Desktop's `size-2` recording dot.
    private static let dot: CGFloat = 8
}

/// A sent or received `m.audio` voice note in the timeline (desktop
/// `rich-row.tsx` `case 'voice'`): the player in the bubble, 288 pt at most
/// (desktop `w-72`), with the row's time in its corner. V2b: under the
/// player, past a hairline, the note's transcript (`VoiceTranscriptPresentation`).
struct VoiceNoteBubble: View {
    let row: ChatRow
    let media: ChatMedia
    let trailing: Bool
    let fill: Color
    let shape: AnyShape
    let speech: RowSpeech
    var meta: AnyView? = nil
    /// The folded `atum.voice-transcript/1` line; nil draws the bubble as before.
    var transcript: VoiceTranscriptPresentation.Line? = nil
    /// The row's face gutter and flat-run layout, for the transcript's fold.
    var gutter: CGFloat = 0
    var flat = false

    @Environment(\.chatTheme) private var theme
    @Environment(\.chatMediaAccess) private var access
    @Environment(\.chatLocalMediaFiles) private var localMediaFiles
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        if let theme {
            let design = theme.design
            let ink = trailing ? design.kit.color(.onBubbleOwn, scheme: scheme) : theme.color("ink", scheme)
            VStack(alignment: .trailing, spacing: 0) {
                VoiceNotePlayerView(design: design, key: row.id,
                                    durationMilliseconds: media.voiceDurationMilliseconds,
                                    waveform: media.voiceWaveform,
                                    identifier: AccessibilityID.voiceNoteBubble(id: row.id),
                                    load: Self.loader(media: media, local: localMediaFiles[row.id], access: access))
                // One view per note: a reused row with another note starts
                // fresh. A note that is playing stays with the coordinator
                // under the row's ID, so the remote copy replacing the local
                // echo (a new `media`) picks the same player up.
                .id(media)
                if let transcript {
                    VoiceTranscriptSection(row: row, line: transcript, design: design, ink: ink,
                                           trailing: trailing, gutter: gutter, flat: flat, hasMeta: meta != nil)
                }
                if let meta { meta }
            }
            .foregroundStyle(ink)
            .padding(.horizontal, design.kit.space(.s2))
            .padding(.vertical, design.kit.space(.s1))
            .frame(maxWidth: Self.width)
            .background(fill, in: shape)
            .contentShape(shape)
            .accessibilityElement(children: .contain)
            .accessibilityLabel { _ in
                Text(verbatim: speech.sender)
                Text(verbatim: speech.time)
                if let delivery = speech.delivery { Text(verbatim: delivery) }
            }
        }
    }

    private static func loader(media: ChatMedia, local: URL?,
                               access: ChatMediaAccess) -> @MainActor () async throws -> VoiceNotePlayable {
        {
            if let local, FileManager.default.fileExists(atPath: local.path) {
                return try await VoiceNotePlayable.media(LiveMediaFile(scriptedURL: local))
            }
            guard let file = await access.file(media) else { throw VoiceNotePlaybackError.unavailable }
            return try await VoiceNotePlayable.media(file)
        }
    }

    /// Desktop `w-72`.
    static let width: CGFloat = 288
}

/// Plain m.audio keeps its file controls and shares the voice bubble's literal transcript.
struct VoiceTranscriptSection: View {
    let row: ChatRow
    let line: VoiceTranscriptPresentation.Line
    let design: LiveDesign
    let ink: Color
    let trailing: Bool
    let gutter: CGFloat
    let flat: Bool
    let hasMeta: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale
    @Environment(\.chatRowInteractions) private var interactions
    /// Bumped by the transcript's fold toggle: the session's fold book is not observed.
    @State private var foldTick = 0

    var body: some View {
        let kit = design.kit
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            Rectangle()
                .fill(ink.opacity(Self.hairlineOpacity))
                .frame(height: 1 / displayScale) // design-lint: allow hairline
                .accessibilityHidden(true)
            switch line {
            case let .transcript(text):
                transcriptText(text, design: design)
            case .unavailable:
                Text(verbatim: VoiceTranscriptPresentation.unavailableText(locale: design.locale) { key in
                    design.copy.contains(key) ? design.text(key) : nil
                })
                .font(.caption)
                .foregroundStyle(trailing ? ink.opacity(BubbleMeta.ownOpacity) : kit.color(.ink3, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier(AccessibilityID.voiceNoteTranscript(id: row.id))
            }
        }
        .padding(.horizontal, kit.space(.s1))
        .padding(.top, kit.space(.s1))
        .padding(.bottom, hasMeta ? 0 : kit.space(.s1))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func transcriptText(_ text: String, design: LiveDesign) -> some View {
        let _ = foldTick
        let foldID = VoiceTranscriptPresentation.foldID(rowID: row.id)
        let folds = MessageFoldMeasure.transcriptFolds(text, width: transcriptWidth(design), size: dynamicTypeSize)
        let folded = MessageFoldStore.session.isFolded(foldID, isLong: folds, isGrowing: false)
        Text(verbatim: text)
            .font(.subheadline)
            .lineLimit(folded ? VoiceTranscriptPresentation.collapsedLines : nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            // VoiceOver reads the whole transcript, folded or not.
            .accessibilityLabel(Text(verbatim: text))
            .accessibilityIdentifier(AccessibilityID.voiceNoteTranscript(id: row.id))
        if folds {
            MessageFoldToggle(rowID: foldID, folded: folded) {
                // Show more: the transcript takes its hold before the row grows.
                if folded { interactions.opening(row.id) }
                MessageFoldStore.session.toggle(foldID, wasFolded: folded)
                foldTick &+= 1
                if !folded { interactions.folded(row.id) }
            }
        }
    }

    /// The transcript's wrap width: the bubble (288 pt at most, narrower in
    /// a small window's group) less its padding and the section's inset.
    private func transcriptWidth(_ design: LiveDesign) -> CGFloat {
        let bubble = min(VoiceNoteBubble.width, MessageFoldMeasure.columnWidth(gutter: gutter, flat: flat))
        return max(60, bubble - 2 * design.kit.space(.s2) - 2 * design.kit.space(.s1))
    }

    /// The divider's ink: the bubble's own text, faint, so it reads on the
    /// own (ink) fill and on `surface` alike in light and dark.
    private static let hairlineOpacity = 0.18
}
