import Foundation

/// What a message's fold measures (`MessageFold`): the blocks the bubble
/// draws, or my own plain text, and the key its cached answer is filed
/// under. Matrix HTML (people's `bubbleHTML`, a Bot API `displayHTML`) is
/// measured from its drawn blocks, mine included, and keyed on that HTML
/// too, so an edit that only changes formatting is measured again.
public struct MessageFoldSource: Equatable, Sendable {
    /// The blocks (`NativeRichText`'s), or else `text` as one plain run.
    public let measuresBlocks: Bool
    /// The plain text for the short-message shortcut and the plain measure.
    public let text: String
    /// The cache key for this rendering.
    public let key: Int
    /// The plain text alone decides a short message (no HTML involved).
    public let allowsTextShortcut: Bool
    /// False while a projected greeting waits for its parse: measure, never file.
    public let cacheable: Bool

    /// `hasParse`: the pipeline's parse for the current item is in hand.
    public static func of(_ item: ChatItem, hasParse: Bool) -> MessageFoldSource {
        let html = item.bubbleHTML ?? item.botAPI?.displayHTML
        let rendersHTML = html != nil && hasParse
        // A Chief of Staff handover: the projection's parse is not in yet.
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
