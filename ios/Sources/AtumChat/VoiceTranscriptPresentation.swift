import Foundation

/// What a voice-note bubble draws under its player for its folded
/// `atum.voice-transcript/1` state (`REQ-VOICE-CAPTURE-STREAMLINE-01` Wave V2b).
///
/// - `.ready`: the transcript, literal plain text (never Markdown or HTML).
///   Short notes read in full; a transcript longer than `foldsAfterLines`
///   shows its first `collapsedLines` with the chat's Show more / Show less.
/// - `.failed`: one quiet caption, "Transcript unavailable".
/// - `.empty` or no transcript: nothing; the bubble is unchanged.
public enum VoiceTranscriptPresentation {
    public enum Line: Equatable, Sendable {
        /// The literal plain transcript text.
        case transcript(String)
        /// The muted `transcriptUnavailable` caption.
        case unavailable
    }

    /// The line under the player, or nil for none.
    public static func line(_ state: VoiceTranscriptState?) -> Line? {
        switch state {
        case let .ready(text)?: .transcript(text)
        case .failed?: .unavailable
        case .empty?, nil: nil
        }
    }

    /// The line for a timeline row: only a main-timeline audio / voice
    /// message carries one (`VoiceTranscriptContract.fold` attaches it there).
    public static func line(for item: ChatItem) -> Line? {
        guard item.isAudioMessage else { return nil }
        return line(item.voiceTranscript)
    }

    /// A folded transcript shows this many lines.
    public static let collapsedLines = 6
    /// A transcript longer than this many rendered lines folds; 1–6 line
    /// notes read in full with no toggle.
    public static let foldsAfterLines = collapsedLines

    /// Whether a transcript `lines` rendered lines long folds.
    public static func folds(lines: Int) -> Bool { lines > foldsAfterLines }

    /// Whether a transcript laid out `height` tall in lines `lineHeight`
    /// tall folds (`MessageFold.lines` rounds to whole lines).
    public static func folds(height: Double, lineHeight: Double) -> Bool {
        folds(lines: MessageFold.lines(height: height, lineHeight: lineHeight))
    }

    /// The transcript's own key in the session's fold book, apart from the
    /// row's message fold.
    public static func foldID(rowID: String) -> String { rowID + "#voice-transcript" }

    /// What the message menu's Copy puts on the pasteboard for a voice note:
    /// the literal plain transcript once it is ready, else nil.
    public static func copyText(_ item: ChatItem) -> String? {
        guard case let .transcript(text)? = line(for: item) else { return nil }
        return text
    }

    /// The `.failed` caption: the pinned export's word when it carries
    /// `VoiceTranscriptPendingCopy.Key.exportKey`, else the pending 5-locale
    /// table. `pinned` answers a key from the pin, or nil when it lacks it.
    public static func unavailableText(locale: String, pinned: (String) -> String?) -> String {
        let key = VoiceTranscriptPendingCopy.Key.transcriptUnavailable
        if let word = pinned(key.exportKey) { return word }
        return VoiceTranscriptPendingCopy.text(key, locale: locale)
    }
}
