import Foundation

/// Long messages fold by window height (`foldedScreens` / `foldsAfterScreens`).
/// Growing messages stay open while the sender is working; user toggle choices
/// persist per event ID in `MessageFoldBook`.
public enum MessageFold {
    public static let foldedScreens = 1.75
    public static let foldsAfterScreens = 2.25
    public static let minimumHiddenLines = 8
    public static let minimumFoldedLines = 12

    public struct Rule: Equatable, Sendable {
        public let foldedLines: Int
        public let foldsAfterLines: Int

        public func isLong(lines: Int) -> Bool {
            lines > foldsAfterLines
        }
    }

    public static func rule(screenHeight: Double, lineHeight: Double) -> Rule {
        guard lineHeight > 0, screenHeight > 0 else {
            return Rule(foldedLines: minimumFoldedLines, foldsAfterLines: minimumFoldedLines + minimumHiddenLines)
        }
        let folded = max(minimumFoldedLines, Int((foldedScreens * screenHeight / lineHeight).rounded(.down)))
        let after = max(folded + minimumHiddenLines, Int((foldsAfterScreens * screenHeight / lineHeight).rounded(.down)))
        return Rule(foldedLines: folded, foldsAfterLines: after)
    }

    public static func lines(height: Double, lineHeight: Double) -> Int {
        guard lineHeight > 0, height > 0 else { return 0 }
        return Int((height / lineHeight).rounded())
    }

    /// Cheap line-count estimate from character widths and newlines (no TextKit
    /// `NSString.boundingRect` on MainActor). Latin characters average ~0.52×
    /// `fontSize`, CJK/wide scalars ~1.0× `fontSize`.
    public static func estimatedLines(in text: String, width: Double, fontSize: Double) -> Int {
        guard !text.isEmpty, width > 0, fontSize > 0 else { return 0 }
        let cols = max(1.0, width / max(4.0, fontSize * 0.52))
        var total = 0
        var runWidth = 0.0
        for scalar in text.unicodeScalars {
            if scalar == "\n" {
                total += max(1, Int(ceil(runWidth / cols)))
                runWidth = 0
            } else {
                runWidth += scalar.value >= 0x1100 ? 1.9 : 1.0
            }
        }
        if runWidth > 0 || text.last == "\n" {
            total += max(1, Int(ceil(runWidth / cols)))
        }
        return total
    }

    /// Incoming messages after my newest message while the sender is still working.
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

/// What a message's fold measures and files its cached answer under.
public struct MessageFoldSource: Equatable, Sendable {
    public let measuresBlocks: Bool
    public let text: String
    public let key: Int
    public let allowsTextShortcut: Bool
    public let cacheable: Bool

    public static func of(_ item: ChatItem, hasParse: Bool) -> MessageFoldSource {
        let html = item.bubbleHTML ?? item.botAPI?.displayHTML
        let rendersHTML = html != nil && hasParse
        let needsOriginal = !item.isOwn && !hasParse && item.markdownBody != item.body
        let measuresBlocks = !item.isOwn || rendersHTML
        let text = (item.isOwn && !rendersHTML) || needsOriginal ? item.body : item.markdownBody
        var key = text.hashValue
        if rendersHTML, let html {
            var hasher = Hasher()
            hasher.combine(text)
            hasher.combine(html)
            key = hasher.finalize()
        }
        return MessageFoldSource(measuresBlocks: measuresBlocks, text: text, key: key,
                                 allowsTextShortcut: !rendersHTML, cacheable: !needsOriginal)
    }
}

/// Session-wide fold state per event ID.
public struct MessageFoldBook: Equatable, Sendable {
    private var choices: [String: Bool] = [:]
    private var keptOpen: Set<String> = []

    public init() {}

    public mutating func readerSees(_ reading: Set<String>, among growing: some Sequence<String>) {
        for id in growing where choices[id] == nil {
            if reading.contains(id) {
                keptOpen.insert(id)
            } else {
                keptOpen.remove(id)
            }
        }
    }

    public func isFolded(_ id: String, isLong: Bool, isGrowing: Bool) -> Bool {
        guard isLong, !isGrowing else { return false }
        if let open = choices[id] { return !open }
        return !keptOpen.contains(id)
    }

    public static func showsToggle(isLong: Bool, isGrowing: Bool) -> Bool {
        isLong && !isGrowing
    }

    public mutating func toggle(_ id: String, wasFolded folded: Bool) {
        choices[id] = folded
    }
}
