import Foundation

/// The voice note's composer and player decisions on plain values, as
/// desktop `voice-note/composer.tsx` and `player.tsx` draw them
/// (desktop `2ee373b7`; copy at
/// `c0db677f`, wave 4r). The views draw what these return; the engine
/// (`AtumVoiceNote.VoiceNoteEngine`) owns capture, review and send.
public enum VoiceNotePresentation {
    /// The words the ledge and the player read, all from the desktop export
    /// (`src.matrix.voice-note.copy.copies.*`).
    public enum Copy: String, CaseIterable, Sendable {
        case record, discard, stop, send, starting, preparing
        /// The phone's own denied line ("Settings"), never desktop's Mac line.
        case microphoneDeniedPhone
        case tooShort, recordFailed, sendFailed, transcriptionUnavailable
        case transcribeWith, ok, notNow
        case play, pause, position, playFailed

        public static let prefix = "src.matrix.voice-note.copy.copies."
        /// Every word, `notNow` included, is the export's
        /// `copies.<name>` (wave 4r, desktop `c0db677f`, adds `copies.notNow`:
        /// "Not now" in every locale, as desktop draws it).
        public var key: String { Self.prefix + rawValue }
    }

    /// What went wrong, as the engine reports it.
    public enum Failure: String, Equatable, Sendable {
        case microphoneDenied, tooShort, recordFailed, sendFailed, transcriptionUnavailable

        public var copy: Copy {
            switch self {
            case .microphoneDenied: .microphoneDeniedPhone
            case .tooShort: .tooShort
            case .recordFailed: .recordFailed
            case .sendFailed: .sendFailed
            case .transcriptionUnavailable: .transcriptionUnavailable
            }
        }
    }

    /// The engine's state without its payloads.
    public enum Phase: Equatable, Sendable {
        case idle
        case starting
        case recording
        case finishing
        case review(consent: VoiceNoteProvider?)
        case sending
        case failed(Failure, hasDraft: Bool)
    }

    /// What sits in the ledge's middle, between Discard and the round button.
    public enum Middle: Equatable, Sendable {
        /// Nothing: the ledge is closed (idle). Never a status line, so the
        /// one update in which a closing ledge still draws says nothing.
        case empty
        /// The red dot, the elapsed time and the live waveform.
        case meter
        /// The review player over the captured note.
        case player
        /// A status line: starting, preparing, or an error without a note.
        case status(Copy)
    }

    /// The round ink button at the ledge's trailing edge.
    public enum Round: Equatable, Sendable {
        case none
        case stop
        case send(enabled: Bool)
    }

    public struct Ledge: Equatable, Sendable {
        /// The composer shows the ledge in place of the field (desktop hides
        /// its composer surface while a note is live).
        public let isShown: Bool
        public let middle: Middle
        /// An error under a note that is still there to retry or discard.
        public let reviewError: Copy?
        public let consent: VoiceNoteProvider?
        public let discardEnabled: Bool
        /// Record again after an error that left no note.
        public let showsRecordAgain: Bool
        public let round: Round
    }

    /// Desktop `MatrixVoiceLedge`. `available` is the room's current
    /// admission (desktop's `!disabled && voiceRoom`).
    public static func ledge(_ phase: Phase, available: Bool) -> Ledge {
        switch phase {
        case .idle:
            return Ledge(isShown: false, middle: .empty, reviewError: nil, consent: nil,
                         discardEnabled: false, showsRecordAgain: false, round: .none)
        case .starting:
            return Ledge(isShown: true, middle: .status(.starting), reviewError: nil, consent: nil,
                         discardEnabled: true, showsRecordAgain: false, round: .none)
        case .recording:
            return Ledge(isShown: true, middle: .meter, reviewError: nil, consent: nil,
                         discardEnabled: true, showsRecordAgain: false, round: .stop)
        case .finishing:
            return Ledge(isShown: true, middle: .status(.preparing), reviewError: nil, consent: nil,
                         discardEnabled: true, showsRecordAgain: false, round: .none)
        case let .review(consent):
            return Ledge(isShown: true, middle: .player, reviewError: nil, consent: consent,
                         discardEnabled: true, showsRecordAgain: false,
                         round: .send(enabled: available && consent == nil))
        case .sending:
            return Ledge(isShown: true, middle: .player, reviewError: nil, consent: nil,
                         discardEnabled: false, showsRecordAgain: false, round: .send(enabled: false))
        case let .failed(failure, hasDraft: true):
            return Ledge(isShown: true, middle: .player, reviewError: failure.copy, consent: nil,
                         discardEnabled: true, showsRecordAgain: false, round: .send(enabled: available))
        case let .failed(failure, hasDraft: false):
            return Ledge(isShown: true, middle: .status(failure.copy), reviewError: nil, consent: nil,
                         discardEnabled: true, showsRecordAgain: available, round: .none)
        }
    }

    /// What VoiceOver hears for the ledge (desktop's `role="status"` lines).
    public enum Announcement: Equatable, Sendable {
        case copy(Copy)
        case transcribeWith(VoiceNoteProvider)
    }

    /// The line VoiceOver hears when it changes: a review error, the status
    /// line, or the consent question. A closed ledge says nothing, so
    /// Send, Discard and a discarded recording never announce "Starting
    /// microphone…".
    public static func announcement(_ ledge: Ledge) -> Announcement? {
        guard ledge.isShown else { return nil }
        if let error = ledge.reviewError { return .copy(error) }
        if case let .status(word) = ledge.middle { return .copy(word) }
        if let provider = ledge.consent { return .transcribeWith(provider) }
        return nil
    }

    /// Desktop `MatrixVoiceStart` beside Send: only in an admitted room, with
    /// nothing typed or attached, outside edit and reply, not while a message
    /// is sending (desktop `!sending`), and never in place of Send or Stop
    /// (owner 2026-11-29). It is the composer's one microphone (owner,
    /// 2026-12-12): the in-app dictation control is retired, and a room
    /// without a voice-note transport (`available` false) draws no mic.
    /// `draftHasText` is `ComposerRules.canSend` of the draft (the store's
    /// mirror), so the composer never reads the draft for it.
    ///
    /// `awaitingAnswer` (anti-blip, 2026-12-14): in my assistant's chat the
    /// turn a send starts is one state from the tap to the answer. Without
    /// it the mic popped in when the server accepted the question and out
    /// again when the agent's typing brought Stop, a few hundred ms later.
    public static func showsStart(available: Bool, draftHasText: Bool, hasAttachments: Bool, isEditing: Bool,
                                  isReplying: Bool, showsTurnStop: Bool, sending: Bool,
                                  awaitingAnswer: Bool = false) -> Bool {
        available && !draftHasText && !hasAttachments && !isEditing && !isReplying
            && !showsTurnStop && !sending && !awaitingAnswer
    }

    /// My assistant has not answered my newest question yet (B10's waiting
    /// window, `Delivery.awaitsAnswer`) and the quiet no-answer line is not
    /// showing. The line (desktop `cloudQuietMs`, 2 min, re-projected by the
    /// store's own wake) ends the wait, so an agent that never answers never
    /// takes the mic away for good. People chats, app chats and company
    /// views never wait here.
    public static func awaitingAnswer(_ rows: [ChatRow], context: RoomContext) -> Bool {
        guard context.kind == .assistant, context.isJoined, !context.companyView,
              !rows.contains(where: \.showsNoAnswer) else { return false }
        return Delivery.awaitsAnswer(rows.map(\.item), context: context)
    }

    /// Desktop's `sending` lasts from the tap until the server accepts the
    /// message. The phone queues a send at once (B6), so the same window is a
    /// message from this device still on its way.
    public static func sendInFlight(_ rows: [ChatRow]) -> Bool {
        rows.contains { row in
            guard row.item.isLocalEcho, case .sending = row.item.delivery else { return false }
            return true
        }
    }

    /// Desktop `voiceTime`: whole seconds as `m:ss`.
    public static func clock(milliseconds: Int) -> String {
        let seconds = max(0, milliseconds) / 1000
        let remainder = seconds % 60
        return "\(seconds / 60):" + (remainder < 10 ? "0" : "") + "\(remainder)"
    }

    /// Desktop `VoiceWaveform` always draws 30 bars, sampling the waveform.
    public static let barCount = 30

    public static func bars(_ waveform: [UInt16]) -> [UInt16] {
        (0..<barCount).map { index in
            let source = index * waveform.count / barCount
            return waveform.indices.contains(source) ? waveform[source] : 0
        }
    }

    /// A bar's height in points: `max(2, peak / 45)`, at most about 23 pt for
    /// the 1024 peak, inside the 28 pt waveform row.
    public static func barHeight(_ peak: UInt16) -> Double {
        max(2, Double(peak) / 45)
    }

    /// Played bars are drawn at 0.9 opacity, the rest at 0.32.
    public static func isPlayed(bar index: Int, progress: Double) -> Bool {
        Double(index) / Double(barCount) < progress
    }

    /// The player's time: the position while playing, else the note's length.
    public static func playerClock(playing: Bool, position: TimeInterval, length: TimeInterval) -> String {
        clock(milliseconds: Int(((playing ? position : length) * 1000).rounded(.down)))
    }
}

public extension VoiceNoteProvider {
    /// Desktop `copy.transcriptionProvider(provider)`, the name in
    /// "Transcribe with %@?": the export's choice key
    /// `copies.transcriptionProvider.provider=<raw value>` (wave 4r, desktop
    /// `c0db677f`), read with the raw value as its one choice argument. The
    /// export gives every locale desktop's English names, as desktop draws them.
    var displayNameKey: String {
        VoiceNotePresentation.Copy.prefix + "transcriptionProvider.provider=" + rawValue
    }

    /// The name drawn while the pinned export does not carry this provider's
    /// choice key yet (REQ-CAPTURE-DELIVERY-01): `openrouter` is queued on
    /// desktop as `transcriptionProvider.provider=openrouter` = "OpenRouter"
    /// in every locale for the next reviewed export. The app asks the pin
    /// first, so the exported string wins as soon as it lands. Nothing here is
    /// hand-edited into `ios/Vendor/AtumDesign`; nil for a provider the pin
    /// already names.
    var pendingDisplayName: String? {
        switch self {
        case .openrouter: "OpenRouter"
        default: nil
        }
    }
}
