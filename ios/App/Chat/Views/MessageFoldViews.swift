import AtumChat
import AtumNativeAPI
import SwiftUI
import UIKit

/// Session-wide fold state (`MessageFoldBook`), not observed globally.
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

/// Cheap O(1)/linear fold threshold check without main-thread TextKit
/// `NSString.boundingRect` block walking.
@MainActor
enum MessageFoldMeasure {
    static let bubblePadding: CGFloat = 28

    static func lineHeight(_ size: DynamicTypeSize) -> CGFloat {
        font(.body, size).lineHeight.rounded(.up)
    }

    static func rule(_ size: DynamicTypeSize) -> MessageFold.Rule {
        MessageFold.rule(screenHeight: Double(window()?.bounds.height ?? 844), lineHeight: Double(lineHeight(size)))
    }

    static func foldedHeight(_ size: DynamicTypeSize) -> CGFloat {
        lineHeight(size) * CGFloat(rule(size).foldedLines)
    }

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

    static func isLong(id: String, body: String, blocks: @autoclosure () -> [MarkdownBlocks.Block], isOwn: Bool,
                       gutter: CGFloat, flat: Bool, size: DynamicTypeSize, cacheable: Bool = true,
                       key sourceKey: Int? = nil, allowsTextShortcut: Bool = true) -> Bool {
        let rule = Self.rule(size)
        if allowsTextShortcut, body.utf16.prefix(200).count < 200,
           body.reduce(0, { $1.isNewline ? $0 + 1 : $0 }) < rule.foldsAfterLines / 2 {
            return false
        }
        let width = textWidth(gutter: gutter, flat: flat)
        let key = CacheKey(id: id, body: sourceKey ?? body.hashValue, isOwn: isOwn, width: Int(width),
                           threshold: rule.foldsAfterLines, size: size)
        if cacheable, let known = cache[key] { return known }
        let bodyFont = font(.body, size)
        let lines = isOwn
            ? MessageFold.estimatedLines(in: body, width: Double(width), fontSize: Double(bodyFont.pointSize))
            : estimatedBlockLines(blocks(), width: Double(width), fontSize: Double(bodyFont.pointSize),
                                  lineHeight: Double(bodyFont.lineHeight.rounded(.up)))
        let long = rule.isLong(lines: lines)
        if cacheable {
            if cache.count > 2_000 { cache.removeAll() }
            cache[key] = long
        }
        return long
    }

    static func columnWidth(gutter: CGFloat, flat: Bool) -> CGFloat {
        let row = (window()?.bounds.width ?? 390) - 2 * ChatLayout.sideMargin
        if flat { return max(120, row - MessageBubbleRow.flatFace - MessageBubbleRow.flatGap) }
        return CGFloat(BubbleGeometry.maxWidth(row: Double(row), gutter: Double(gutter),
                                               margin: Double(ChatLayout.sideMargin)))
    }

    static func transcriptFolds(_ text: String, width: CGFloat, size: DynamicTypeSize) -> Bool {
        let key = CacheKey(id: "#voice-transcript", body: text.hashValue, isOwn: true, width: Int(width),
                           threshold: VoiceTranscriptPresentation.foldsAfterLines, size: size)
        if let known = cache[key] { return known }
        let sub = font(.subheadline, size)
        let lines = MessageFold.estimatedLines(in: text, width: Double(width), fontSize: Double(sub.pointSize))
        let folds = VoiceTranscriptPresentation.folds(lines: lines)
        if cache.count > 2_000 { cache.removeAll() }
        cache[key] = folds
        return folds
    }

    private struct CacheKey: Hashable {
        var id: String
        var body: Int
        var isOwn: Bool
        var width: Int
        var threshold: Int
        var size: DynamicTypeSize
    }

    private static var cache: [CacheKey: Bool] = [:]

    private static func textWidth(gutter: CGFloat, flat: Bool) -> CGFloat {
        flat ? columnWidth(gutter: gutter, flat: true) : max(60, columnWidth(gutter: gutter, flat: false) - bubblePadding)
    }

    private static func window() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.keyWindow ?? scene?.windows.first
    }

    private static func font(_ style: UIFont.TextStyle, _ size: DynamicTypeSize) -> UIFont {
        UIFont.preferredFont(forTextStyle: style,
                             compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size)))
    }

    private static func estimatedBlockLines(_ blocks: [MarkdownBlocks.Block], width: Double,
                                            fontSize: Double, lineHeight: Double) -> Int {
        var visibleCount = 0
        var total = 0
        for block in blocks where block.collapsedBy.isEmpty {
            visibleCount += 1
            let text = String(block.text.characters)
            switch block.kind {
            case .paragraph, .caption:
                total += max(1, MessageFold.estimatedLines(in: text, width: width, fontSize: fontSize))
            case let .heading(level):
                let scale = level <= 2 ? 1.18 : 1.05
                total += max(1, Int(ceil(Double(MessageFold.estimatedLines(in: text, width: width,
                                                                           fontSize: fontSize * scale)) * scale)))
            case .listItem, .continuation:
                let indent = Double(block.depth) * 16 + 20
                total += max(1, MessageFold.estimatedLines(in: text, width: max(40, width - indent), fontSize: fontSize))
            case .code:
                let codeLines = max(1, MessageFold.estimatedLines(in: text, width: max(40, width - 20),
                                                                  fontSize: fontSize * 0.95))
                total += codeLines + (block.language != nil ? 2 : 1)
            case .quote:
                total += max(1, MessageFold.estimatedLines(in: text, width: max(40, width - 10), fontSize: fontSize))
            case .rule:
                total += 1
            case let .tableRow(cells, isHeader):
                let count = Double(max(1, cells.count))
                let column = max(24, (width - 12 * (count - 1)) / count)
                let rowLines = cells.map {
                    max(1, MessageFold.estimatedLines(in: String($0.characters), width: column, fontSize: fontSize))
                }.max() ?? 1
                total += rowLines + (isHeader ? 1 : 0)
            case .summary:
                total += max(1, MessageFold.estimatedLines(in: text, width: max(40, width - 20), fontSize: fontSize))
            }
        }
        if visibleCount > 1, lineHeight > 0 {
            total += Int((Double(visibleCount - 1) * 8.0 / lineHeight).rounded())
        }
        return total
    }
}

extension View {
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

struct MessageFoldToggle: View {
    let rowID: String
    let folded: Bool
    let action: () -> Void

    @Environment(\.chatRowEnvironment.theme) private var theme

    static let reach: CGFloat = 12

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .leading) {
                Text(verbatim: word(.showMore)).hidden()
                Text(verbatim: word(.showLess)).hidden()
                Text(verbatim: word(folded ? .showMore : .showLess))
            }
            .font(.subheadline.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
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
