import Foundation

/// What the reader opened in one message's Matrix HTML: `<details>`
/// sections (`MarkdownBlocks.Block.Kind.summary`) and blocks whose spoilers
/// were revealed. One value per row, shared by the text view that draws the
/// blocks and the VoiceOver link actions, so both expose the same content.
///
/// Every entry is keyed on the message's `source` (`source(of:)`, a hash of
/// its blocks): an edit that changes the message starts closed and hidden
/// again, even where the converter reuses a block or section identity.
/// Set only by a tap, never on appearing (G-scroll). Pure: no UI framework.
public struct RichTextDisclosure: Hashable, Sendable {
    private struct Key: Hashable, Sendable {
        let source: Int
        let id: Int
    }

    private var opened: Set<Key> = []
    private var revealed: Set<Key> = []

    public init() {}

    /// 0 for blocks with nothing to open or reveal (every Markdown message);
    /// otherwise a hash of the blocks, so any change to them is a new source.
    public static func source(of blocks: [MarkdownBlocks.Block]) -> Int {
        guard blocks.contains(where: hasState) else { return 0 }
        var hasher = Hasher()
        hasher.combine(blocks)
        return hasher.finalize()
    }

    /// A summary to open, or a spoiler to reveal.
    public static func hasState(_ block: MarkdownBlocks.Block) -> Bool {
        switch block.kind {
        case .summary: true
        case let .tableRow(cells, _): cells.contains(where: hasSpoiler)
        default: hasSpoiler(block.text)
        }
    }

    public static func hasSpoiler(_ text: AttributedString) -> Bool {
        text.runs.contains { $0[MatrixRichAttributes.Spoiler.self] == true }
    }

    public func isOpen(_ details: Int, source: Int) -> Bool {
        opened.contains(Key(source: source, id: details))
    }

    public func isRevealed(block: Int, source: Int) -> Bool {
        revealed.contains(Key(source: source, id: block))
    }

    public mutating func toggle(_ details: Int, source: Int) {
        forgetOtherSources(than: source)
        let key = Key(source: source, id: details)
        if opened.remove(key) == nil { opened.insert(key) }
    }

    public mutating func reveal(block: Int, source: Int) {
        forgetOtherSources(than: source)
        revealed.insert(Key(source: source, id: block))
    }

    /// The blocks drawn now: those whose every enclosing section is open.
    public func visible(_ blocks: [MarkdownBlocks.Block], source: Int) -> [MarkdownBlocks.Block] {
        blocks.filter { $0.collapsedBy.allSatisfy { isOpen($0, source: source) } }
    }

    /// The links a reader can reach now, in order, with their shown text:
    /// none inside a closed section or an unrevealed spoiler.
    public func links(in blocks: [MarkdownBlocks.Block], source: Int) -> [(text: String, url: URL)] {
        visible(blocks, source: source).flatMap { block -> [(text: String, url: URL)] in
            let hidden = !isRevealed(block: block.id, source: source)
            let texts: [AttributedString] = if case let .tableRow(cells, _) = block.kind { cells } else { [block.text] }
            return texts.flatMap { text in
                text.runs[\.link].compactMap { link, range -> (text: String, url: URL)? in
                    guard let link else { return nil }
                    if hidden, text[range].runs.contains(where: { $0[MatrixRichAttributes.Spoiler.self] == true }) {
                        return nil
                    }
                    let shown = String(text[range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    return (shown.isEmpty ? link.absoluteString : shown, link)
                }
            }
        }
    }

    private mutating func forgetOtherSources(than source: Int) {
        opened = opened.filter { $0.source == source }
        revealed = revealed.filter { $0.source == source }
    }
}
