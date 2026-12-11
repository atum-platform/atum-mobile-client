import Foundation

/// Long messages fold (owner, 2026-11-11; by height since 2026-12-11): a
/// text bubble taller than about two and a quarter screens shows its first
/// screen and three quarters, the last line fading, with "Show more" on the
/// bubble's time row (leading; the time trails), WhatsApp's "Read more"
/// (owner, 2026-12-11). Open, the same row says "Show less". Desktop has no
/// such control; this is a phone addition.
///
/// - The rule is in screen heights, worked out in body lines for the window
///   and text size (`rule`): the window, not the transcript's visible
///   height, so the keyboard coming up never refolds anything.
/// - The threshold has slack (`foldsAfterScreens` over `foldedScreens`, and
///   never fewer than `minimumHiddenLines`), so a fold always hides a
///   meaningful amount: a message is never folded to save a few lines.
/// - Folded is the open layout clipped: the full text is laid out once at
///   the bubble's one width and the fold only shortens its frame, so Show
///   more leaves every line already read where it was (owner, 2026-12-11).
/// - A message still growing (the agent is still working after it) never
///   folds and shows no toggle. Once final it folds like any other long
///   message (owner, 2026-11-12), unless the reader opened it, or was
///   reading its text below the fold line in a chat scrolled away from the
///   bottom at that moment: folding it then would take away the lines being
///   read. The transcript keeps the bottom pinned while following and holds
///   the row being read otherwise, so the fold never moves what is on screen.
/// - The reader's choice is kept per event for the app session
///   (`MessageFoldBook`), so scrolling, timeline diffs and reopening the chat
///   do not undo it.
/// - VoiceOver reads the whole text either way; the toggle is its own button.
public enum MessageFold {
    /// A folded body shows this many screen heights of text (WhatsApp runs
    /// almost two before its Read more).
    public static let foldedScreens = 1.75
    /// A body taller than this many screen heights folds.
    public static let foldsAfterScreens = 2.25
    /// A fold always hides at least this many lines.
    public static let minimumHiddenLines = 8
    /// A folded body never shows fewer lines than this, however short the
    /// window or large the text.
    public static let minimumFoldedLines = 12

    /// The fold for one window height and body line height, in body lines.
    public struct Rule: Equatable, Sendable {
        /// A folded body shows this many lines.
        public let foldedLines: Int
        /// A body longer than this many lines folds.
        public let foldsAfterLines: Int

        /// Whether a body `lines` rendered lines long is long enough to fold.
        public func isLong(lines: Int) -> Bool {
            lines > foldsAfterLines
        }
    }

    /// The fold for a window `screenHeight` points tall whose body text is
    /// `lineHeight` points a line. Whole lines, rounded down, so the clip
    /// lands on a line's edge for plain body text.
    public static func rule(screenHeight: Double, lineHeight: Double) -> Rule {
        guard lineHeight > 0, screenHeight > 0 else {
            return Rule(foldedLines: minimumFoldedLines, foldsAfterLines: minimumFoldedLines + minimumHiddenLines)
        }
        let folded = max(minimumFoldedLines, Int((foldedScreens * screenHeight / lineHeight).rounded(.down)))
        let after = max(folded + minimumHiddenLines, Int((foldsAfterScreens * screenHeight / lineHeight).rounded(.down)))
        return Rule(foldedLines: folded, foldsAfterLines: after)
    }

    /// A bubble that may fold keeps the width its text sets, never trimmed
    /// to its words (`BubbleStack`'s `tightens`): trimming probes the body's
    /// height at narrower widths, which a folded body's fixed clip always
    /// passes, so the folded text wrapped up to a space narrower than the
    /// open text and Show more reflowed the lines already read.
    public static func tightensBubble(showsToggle: Bool) -> Bool {
        !showsToggle
    }

    /// `height` points of text in lines of `lineHeight` points, rounded to
    /// the nearest line (rich text adds a little spacing between blocks).
    public static func lines(height: Double, lineHeight: Double) -> Int {
        guard lineHeight > 0, height > 0 else { return 0 }
        return Int((height / lineHeight).rounded())
    }

    /// The incoming messages that may still grow: those after my newest
    /// message while the sender still shows it is working after them (its
    /// typing row, or a live `io.atum.progress` line). Only text kinds fold,
    /// so only they are named.
    public static func growingIDs(in rows: [ChatRow]) -> Set<String> {
        var working = false
        var growing = Set<String>()
        for row in rows.reversed() {
            let item = row.item
            switch item.kind {
            case .typing:
                working = true
            case .message, .notice:
                if item.isProgressLine {
                    if item.progress?.phase != .settled { working = true }
                    continue
                }
                if item.isOwn { return growing }
                if working { growing.insert(row.id) }
            case .image, .file:
                if item.isOwn { return growing }
            default:
                continue
            }
        }
        return growing
    }
}

/// The fold state of every message the reader has met this session, by row
/// ID (the event ID for a remote event, kept through a local echo's
/// settling). Plain values; the app keeps one for the session.
public struct MessageFoldBook: Equatable, Sendable {
    /// The reader's own choices: true = open, false = folded.
    private var choices: [String: Bool] = [:]
    /// Growing messages whose text below the fold line the reader had on
    /// screen, in a chat scrolled away from the bottom, the last time the
    /// transcript looked: they stay open once final. Only growing messages
    /// are updated (`readerSees`), so what was true when a message turned
    /// final is what it keeps.
    private var keptOpen: Set<String> = []

    public init() {}

    /// Of the messages still `growing`, those in `reading` have text below
    /// their fold line on the reader's screen (detached) and stay open when
    /// they become final; every other growing message folds when final. A
    /// message the reader has toggled keeps the reader's choice.
    public mutating func readerSees(_ reading: Set<String>, among growing: some Sequence<String>) {
        for id in growing where choices[id] == nil {
            if reading.contains(id) {
                keptOpen.insert(id)
            } else {
                keptOpen.remove(id)
            }
        }
    }

    /// Whether the message `id` shows folded now.
    public func isFolded(_ id: String, isLong: Bool, isGrowing: Bool) -> Bool {
        guard isLong, !isGrowing else { return false }
        if let open = choices[id] { return !open }
        return !keptOpen.contains(id)
    }

    /// Whether the message shows the Show more / Show less toggle: any long
    /// message once it is final, folded or not.
    public static func showsToggle(isLong: Bool, isGrowing: Bool) -> Bool {
        isLong && !isGrowing
    }

    /// The reader tapped the toggle on `id`, which showed `folded`.
    public mutating func toggle(_ id: String, wasFolded folded: Bool) {
        choices[id] = folded
    }
}
