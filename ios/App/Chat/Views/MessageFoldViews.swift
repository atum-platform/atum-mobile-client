import AtumChat
import AtumNativeAPI
import SwiftUI
import UIKit

/// The session's fold book (`MessageFoldBook`): one for the app's life, so a
/// reader's Show more survives scrolling, timeline diffs and reopening the
/// chat. Not observed: a row re-reads it when its own inputs change, and the
/// toggle redraws its row itself.
@MainActor
final class MessageFoldStore {
    static let session = MessageFoldStore()

    private(set) var book = MessageFoldBook()

    func readerSees(_ reading: Set<String>, among growing: Set<String>) {
        guard !growing.isEmpty else { return }
        book.readerSees(reading, among: growing)
    }

    func isFolded(_ id: String, isLong: Bool, isGrowing: Bool) -> Bool {
        book.isFolded(id, isLong: isLong, isGrowing: isGrowing)
    }

    func toggle(_ id: String, wasFolded folded: Bool) {
        book.toggle(id, wasFolded: folded)
    }
}

/// How many lines a message body takes in its bubble, worked out before
/// layout so the row knows on its first pass whether it folds (G-scroll: no
/// state set after appearing, no geometry feedback). TextKit measures each
/// markdown block with the fonts `NativeRichText` draws it in, at the widest
/// bubble's text width for this window. An estimate for a threshold with
/// a fold's worth of slack (`MessageFold.rule`); the fold itself clips the
/// real layout.
@MainActor
enum MessageFoldMeasure {
    /// The bubble's horizontal padding on both sides (`MessageBubbleRow`).
    static let bubblePadding: CGFloat = 28

    /// The body's line height at `size`: the unit of the fold.
    static func lineHeight(_ size: DynamicTypeSize) -> CGFloat {
        font(.body, size).lineHeight.rounded(.up)
    }

    /// The fold for this window at `size` (`MessageFold.rule`): by the
    /// window's height, never the transcript's, so the keyboard coming up
    /// does not refold anything.
    static func rule(_ size: DynamicTypeSize) -> MessageFold.Rule {
        MessageFold.rule(screenHeight: Double(window()?.bounds.height ?? 844), lineHeight: Double(lineHeight(size)))
    }

    /// A folded body's height: whole body lines, about 1.75 screens.
    static func foldedHeight(_ size: DynamicTypeSize) -> CGFloat {
        lineHeight(size) * CGFloat(rule(size).foldedLines)
    }

    /// Measures a message row's fold state, handling the Private CoS handover
    /// where a projected greeting (`markdownBody != body`) can briefly lack its
    /// background `parsedBody`. While `parsedBody` is nil, measure raw `body`
    /// without caching; once `parsedBody` arrives, measure and cache `markdownBody`.
    /// Matrix HTML is measured from the blocks the bubble draws (a closed
    /// section counts as its summary), mine included, and cached under its
    /// HTML (`MessageFoldSource`).
    static func isLong(item: ChatItem, id: String, parsedBody: AttributedString?,
                       blocks: @autoclosure () -> [MarkdownBlocks.Block],
                       gutter: CGFloat, flat: Bool, size: DynamicTypeSize) -> Bool {
        let source = MessageFoldSource.of(item, hasParse: parsedBody != nil)
        let needsOriginal = !source.cacheable
        return isLong(
            id: id,
            body: source.text,
            blocks: needsOriginal ? MarkdownBlocks.blocks(MessageMarkup.parse(item.body)) : blocks(),
            isOwn: !source.measuresBlocks,
            gutter: gutter,
            flat: flat,
            size: size,
            cacheable: source.cacheable,
            key: source.key,
            allowsTextShortcut: source.allowsTextShortcut
        )
    }

    /// Whether the body folds: longer than the rule's `foldsAfterLines`.
    /// When `cacheable` is false (such as a handover's temporary fallback to the
    /// raw body before `parsedBody` for `markdownBody` arrives), bypass cache reads
    /// and writes so a transient estimate never shadows the projected markdown.
    /// `isOwn` measures `body` as plain text; otherwise the blocks. `key`
    /// files the answer (default: the body's hash).
    static func isLong(id: String, body: String, blocks: @autoclosure () -> [MarkdownBlocks.Block], isOwn: Bool,
                       gutter: CGFloat, flat: Bool, size: DynamicTypeSize, cacheable: Bool = true,
                       key sourceKey: Int? = nil, allowsTextShortcut: Bool = true) -> Bool {
        let rule = Self.rule(size)
        // Cheap first: under 200 characters wrap to well under half the
        // threshold even in a narrow bubble with CJK text, so with fewer
        // than half its lines in breaks such a body never reaches it. Not
        // for HTML, whose blocks can outgrow it.
        if allowsTextShortcut, body.utf16.prefix(200).count < 200,
           body.reduce(0, { $1.isNewline ? $0 + 1 : $0 }) < rule.foldsAfterLines / 2 {
            return false
        }
        let width = textWidth(gutter: gutter, flat: flat)
        let key = CacheKey(id: id, body: sourceKey ?? body.hashValue, isOwn: isOwn, width: Int(width),
                           threshold: rule.foldsAfterLines, size: size)
        if cacheable, let known = cache[key] { return known }
        let height = isOwn
            ? textHeight(body, font: font(.body, size), width: width)
            : blocksHeight(blocks(), width: width, size: size)
        let long = rule.isLong(lines: MessageFold.lines(height: Double(height), lineHeight: Double(lineHeight(size))))
        if cacheable {
            if cache.count > 2_000 { cache.removeAll() }
            cache[key] = long
        }
        return long
    }

    /// The text width of the widest bubble in this window, with a face gutter
    /// `gutter` points wide (`BubbleGeometry.maxWidth`), or of a flat run's
    /// text column.
    private static func textWidth(gutter: CGFloat, flat: Bool) -> CGFloat {
        flat ? columnWidth(gutter: gutter, flat: true) : max(60, columnWidth(gutter: gutter, flat: false) - bubblePadding)
    }

    /// The widest bubble in this window with a face gutter `gutter` points
    /// wide (`BubbleGeometry.maxWidth`), or a flat run's content column.
    static func columnWidth(gutter: CGFloat, flat: Bool) -> CGFloat {
        let window = windowWidth()
        let row = window - 2 * ChatLayout.sideMargin
        if flat { return max(120, row - MessageBubbleRow.flatFace - MessageBubbleRow.flatGap) }
        return CGFloat(BubbleGeometry.maxWidth(row: Double(row), gutter: Double(gutter),
                                               margin: Double(ChatLayout.sideMargin)))
    }

    /// Whether a voice note's transcript folds (V2b,
    /// `VoiceTranscriptPresentation.folds`): `text` laid out in `.subheadline`
    /// at `width`, measured before layout like a message body. Cached.
    static func transcriptFolds(_ text: String, width: CGFloat, size: DynamicTypeSize) -> Bool {
        let key = CacheKey(id: "#voice-transcript", body: text.hashValue, isOwn: true, width: Int(width),
                           threshold: VoiceTranscriptPresentation.foldsAfterLines, size: size)
        if let known = cache[key] { return known }
        let line = font(.subheadline, size)
        let height = textHeight(text, font: line, width: width)
        let folds = VoiceTranscriptPresentation.folds(height: Double(height), lineHeight: Double(line.lineHeight))
        if cache.count > 2_000 { cache.removeAll() }
        cache[key] = folds
        return folds
    }

    private struct CacheKey: Hashable {
        var id: String
        var body: Int
        var isOwn: Bool
        var width: Int
        /// The rule's threshold in lines: the window's height changes it.
        var threshold: Int
        var size: DynamicTypeSize
    }

    private static var cache: [CacheKey: Bool] = [:]

    private static func windowWidth() -> CGFloat {
        window()?.bounds.width ?? 390
    }

    private static func window() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.keyWindow ?? scene?.windows.first
    }

    private static func font(_ style: UIFont.TextStyle, _ size: DynamicTypeSize, weight: UIFont.Weight? = nil,
                             monospaced: Bool = false) -> UIFont {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
        if monospaced { return UIFont.monospacedSystemFont(ofSize: base.pointSize, weight: weight ?? .regular) }
        if let weight { return UIFont.systemFont(ofSize: base.pointSize, weight: weight) }
        return base
    }

    private static func textHeight(_ text: String, font: UIFont, width: CGFloat) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let rect = (text as NSString).boundingRect(with: CGSize(width: max(1, width), height: .greatestFiniteMagnitude),
                                                   options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                   attributes: [.font: font], context: nil)
        return rect.height.rounded(.up)
    }

    /// `NativeRichText`'s blocks, stacked with its 8 pt spacing.
    private static func blocksHeight(_ blocks: [MarkdownBlocks.Block], width: CGFloat, size: DynamicTypeSize) -> CGFloat {
        let body = font(.body, size)
        var total: CGFloat = 0
        // A closed `<details>` section's content is not drawn on first layout.
        for (index, block) in blocks.filter({ $0.collapsedBy.isEmpty }).enumerated() {
            if index > 0 { total += 8 }
            let text = String(block.text.characters)
            switch block.kind {
            case .paragraph:
                total += textHeight(text, font: body, width: width)
            case let .heading(level):
                let heading = level <= 2 ? font(.title3, size, weight: .semibold) : font(.headline, size)
                total += textHeight(text, font: heading, width: width)
            case .listItem:
                total += textHeight(text, font: body, width: width - CGFloat(block.depth) * 16 - 20)
            case .continuation:
                total += textHeight(text, font: body, width: width - CGFloat(block.depth) * 16 - 20)
            case .code:
                total += textHeight(text, font: font(.callout, size, monospaced: true), width: width - 20) + 20
                if block.language != nil { total += font(.caption2, size).lineHeight.rounded(.up) + 4 }
            case .quote:
                total += textHeight(text, font: body, width: width - 10)
            case .rule:
                total += 1
            case let .tableRow(cells, isHeader):
                let count = CGFloat(max(1, cells.count))
                let column = max(1, (width - 12 * (count - 1)) / count)
                let cellFont = isHeader ? font(.body, size, weight: .semibold) : body
                total += cells.map { textHeight(String($0.characters), font: cellFont, width: column) }.max() ?? 0
                if isHeader { total += 7 }
            case .caption:
                total += textHeight(text, font: font(.footnote, size), width: width)
            case .summary:
                total += textHeight(text, font: font(.body, size, weight: .semibold), width: width - 20)
            }
        }
        return total
    }
}

extension View {
    /// A folded body: the open layout clipped to its first
    /// `MessageFoldMeasure.foldedHeight`, the last line fading out. The text
    /// is laid out whole at its one width (`fixedSize`: the clip never
    /// offers it a shorter height to fit) and only its frame is shortened,
    /// so Show more grows the frame and every line already read keeps its
    /// breaks and its place (owner, 2026-12-11). Element X never proposes a
    /// height to message text either (`FormattedBodyText`, `fixedSize`);
    /// the pattern is reused, not its code.
    @ViewBuilder func messageFold(_ folded: Bool, size: DynamicTypeSize) -> some View {
        if folded {
            let lineHeight = MessageFoldMeasure.lineHeight(size)
            self
                .fixedSize(horizontal: false, vertical: true)
                .frame(height: MessageFoldMeasure.foldedHeight(size), alignment: .top)
                .clipped()
                .mask {
                    VStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                            .frame(height: lineHeight)
                    }
                }
        } else {
            self
        }
    }
}

/// The fold's toggle: "Show more" when folded and "Show less" when open
/// (`MessageFoldPendingCopy` until the export carries the keys). In a bubble
/// it sits on the time row, leading, with the time trailing
/// (`BubbleCornerLayout`'s accessory, WhatsApp's Read more, owner
/// 2026-12-11), so it adds no row of its own. It lays out at its words'
/// height and reaches 44 pt only for touch and VoiceOver (the Kit's smallest
/// tap target, the accessibility audit's hit-area rule): the reach overhangs
/// the row above and below without thickening it. It keeps the wider word's
/// width either way, so the time row (and the bubble) do not change width
/// when it flips. Its own button for VoiceOver; the message element above it
/// reads the whole text either way.
struct MessageFoldToggle: View {
    let rowID: String
    let folded: Bool
    let action: () -> Void

    @Environment(\.chatTheme) private var theme

    /// How far the touch target reaches above and below the words.
    static let reach: CGFloat = 12

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .leading) {
                Text(verbatim: word(.showMore)).hidden()
                Text(verbatim: word(.showLess)).hidden()
                Text(verbatim: word(folded ? .showMore : .showLess))
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.vertical, Self.reach)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: word(folded ? .showMore : .showLess)))
        .accessibilityIdentifier("message.fold.\(rowID)")
        .padding(.vertical, -Self.reach)
    }

    private func word(_ key: MessageFoldPendingCopy.Key) -> String {
        guard let design = theme?.design else { return MessageFoldPendingCopy.text(key, locale: "en") }
        // PENDING-COPY: src.matrix.mobile-copy.mobileChatCopy.showMore / showLess
        if design.copy.contains(key.exportKey) { return design.text(key.exportKey) }
        return MessageFoldPendingCopy.text(key, locale: design.locale)
    }
}
