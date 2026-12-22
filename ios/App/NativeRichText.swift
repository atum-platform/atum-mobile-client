import SwiftUI
import UIKit
import AtumChat
import AtumNativeAPI

/// Markdown text in the chat (B17): agent and bot answers, notices and
/// people's messages. Foundation parses the markup (`MessageMarkup`, which
/// drops image loads and links that are not web links, and links bare web
/// addresses); this view lays the blocks out with plain SwiftUI text.
/// Matrix HTML (`AtumRichText.MatrixHTML`) arrives as the same blocks, plus:
///
/// - a collapsible section (`<details>`): its summary is a button, closed
///   on first layout (so a row still knows its height then); a tap opens it.
///   Its spoken value is the fold's "Show more" / "Show less".
/// - spoilers: a solid bar until the block is tapped.
/// - `<u>`, `<sup>` / `<sub>`, a table caption and a code block's language.
/// - `data-mx-color` / `data-mx-bg-color`, drawn only where the text keeps
///   3:1 on `surface` (`MatrixRichColor`), so no colour makes text
///   unreadable in either appearance.
///
/// - The blocks come from `MarkdownBlocks` (AtumNativeAPI, tested): a table
///   keeps its header row and its columns.
/// - Every row knows its final height on its first layout (G-scroll, plan
///   §2.4): no state set after appearing and no geometry feedback. Textual's
///   `StructuredText` did both (its text fragments read their container
///   size through geometry actions), and inside the lazy transcript that
///   feedback hung the main thread when content changed size
///   (`docs/decisions/2026-10-11-g-scroll.md`).
/// - Text uses the given Dynamic Type style (`.body` for messages, D7), never
///   a fixed size.
/// - The caller supplies the displayed blocks, shared with the fold and corner layout.
/// - Every link tap goes to the chat's `ChatActions.openLink`, which asks
///   `LinkPolicy` and opens allowed links inside the app (§4.2 item 6);
///   nothing is handed to the Safari app.
/// - No inline text selection, so a long press always reaches the message
///   menu (B20); "Chọn văn bản" offers selection in a sheet.
/// - Links are ink, like the text (§0.2: never iOS blue), and underlined so
///   they read as links (judged on the device round).
struct NativeRichText: View {
    let blocks: [MarkdownBlocks.Block]
    var font: Font = .body
    /// The bubble corner's room (`BubbleMeta.room`), ending the last block
    /// when it is text (`endsInText`), as desktop's `::after` spacer ends
    /// markdown's last paragraph, heading or list item.
    var metaRoom: AttributedString? = nil
    /// What the text is drawn on (the bubble's fill) and its ink, for the
    /// colour contrast rule; nil: the incoming bubble's surface and ink.
    var surface: Color? = nil
    var ink: Color? = nil

    /// Opened `<details>` sections and revealed spoilers, keyed on the
    /// message's source (`RichTextDisclosure`): the row's, so its VoiceOver
    /// link actions see what is drawn; nil keeps a value of the view's own.
    /// Set only by the reader's tap, never on appearing (G-scroll).
    var disclosure: Binding<RichTextDisclosure>? = nil
    @State private var ownDisclosure = RichTextDisclosure()
    /// `<sup>` rises by this much (`<sub>` drops by half), with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var scriptRise: CGFloat = 6

    @Environment(\.chatActions) private var actions
    @Environment(\.chatOpenURL) private var chatOpenURL
    @Environment(\.chatTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.multilineTextAlignment) private var alignment

    var body: some View {
        // `BubbleStack`, not a `VStack`: a code block, a table or a rule
        // would stretch a VStack (and its bubble) to the widest bubble even
        // under one short line; here they take the text's width, or their
/** Preserve user-visible identity, state and recovery behavior across connection changes. */
        let lastID = blocks.last?.id
        let source = RichTextDisclosure.source(of: blocks)
        let palette = RichPalette(surface: resolved(surface ?? theme?.design.kit.color(.surface, scheme: scheme)),
                                  ink: resolved(ink ?? theme?.color("ink", scheme)))
        BubbleStack(alignment: horizontalAlignment, spacing: 8) {
            ForEach(state.visible(blocks, source: source)) { block in
                view(for: block, room: block.id == lastID && Self.isText(block.kind) ? metaRoom : nil,
                     palette: palette, source: source)
            }
        }
        .font(font)
        // The transcript's one opener (`chatOpenURL`), so an unchanged value
        // leaves the text below alone; a fresh one only outside a transcript.
        .environment(\.openURL, chatOpenURL ?? OpenURLAction { url in
            actions.openLink(url.absoluteString)
            return .handled
        })
    }

    /// The text with its links underlined (their colour stays the ink).
    static func linked(_ text: AttributedString) -> AttributedString {
        guard text.runs.contains(where: { $0.link != nil }) else { return text }
        var result = text
        for run in text.runs where run.link != nil {
            result[run.range].underlineStyle = .single
        }
        return result
    }

    /// `linked`, plus Matrix HTML's inline facts (`MatrixRichAttributes`):
    /// underline, sup/sub, colours that read on `palette`, and spoilers
    /// hidden until `block` is revealed. Markdown text has none of them and
    /// comes back from `linked` as it always did.
    private func styled(_ text: AttributedString, block: Int, palette: RichPalette,
                        source: Int) -> AttributedString {
        guard text.runs.contains(where: Self.isRich) else { return Self.linked(text) }
        var result = Self.linked(text)
        let hidden = !state.isRevealed(block: block, source: source)
        for run in text.runs where Self.isRich(run) {
            let range = run.range
            if run[MatrixRichAttributes.Underline.self] == true {
                result[range][AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] = .single
            }
            if let script = run[MatrixRichAttributes.Script.self] {
                result[range][AttributeScopes.SwiftUIAttributes.BaselineOffsetAttribute.self] =
                    script == .superscript ? scriptRise : -scriptRise / 2
                result[range][AttributeScopes.SwiftUIAttributes.FontAttribute.self] = .caption
            }
            let color = run[MatrixRichAttributes.TextColor.self].flatMap { palette.text($0) }
            if let color {
                result[range][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = Color(lookHex: color)
            }
            if let fill = run[MatrixRichAttributes.BackgroundColor.self],
               palette.background(fill, under: color) {
                result[range][AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] = Color(lookHex: fill)
            }
            if hidden, run[MatrixRichAttributes.Spoiler.self] == true {
                result[range][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = .clear
                result[range][AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] =
                    theme?.color("muted", scheme) ?? Color.secondary
                result[range][AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] = nil
                result[range].link = nil
            }
        }
        return result
    }

    private static func isRich(_ run: AttributedString.Runs.Run) -> Bool {
        run[MatrixRichAttributes.Underline.self] != nil || run[MatrixRichAttributes.Script.self] != nil
            || run[MatrixRichAttributes.TextColor.self] != nil || run[MatrixRichAttributes.BackgroundColor.self] != nil
            || run[MatrixRichAttributes.Spoiler.self] != nil
    }

    /// A code block sits on its own fill and a caption is drawn in the quiet
    /// ink: their colours are measured against those.
    private func blockPalette(_ kind: MarkdownBlocks.Block.Kind, _ palette: RichPalette) -> RichPalette {
        switch kind {
        case .code:
            RichPalette(surface: resolved(theme?.color("cell", scheme)) ?? palette.surface, ink: palette.ink)
        case .caption:
            RichPalette(surface: palette.surface, ink: resolved(theme?.quiet(scheme)) ?? palette.ink)
        default:
            palette
        }
    }

    private var state: RichTextDisclosure { disclosure?.wrappedValue ?? ownDisclosure }

    private func update(_ change: (inout RichTextDisclosure) -> Void) {
        if let disclosure { change(&disclosure.wrappedValue) } else { change(&ownDisclosure) }
    }

    /// A text block that hides a spoiler until the reader taps it.
    @ViewBuilder private func revealing(_ content: some View, block: MarkdownBlocks.Block,
                                        text: AttributedString, source: Int) -> some View {
        if RichTextDisclosure.hasSpoiler(text), !state.isRevealed(block: block.id, source: source) {
            content
                .contentShape(Rectangle())
                .onTapGesture { update { $0.reveal(block: block.id, source: source) } }
        } else {
            content
        }
    }

    /// An opaque sRGB colour for the contrast rule, in this appearance.
    private func resolved(_ color: Color?) -> LookColorComponents? {
        guard let color else { return nil }
        let style: UIUserInterfaceStyle = scheme == .dark ? .dark : .light
        let resolved = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        func unit(_ value: CGFloat) -> Double { Double(min(1, max(0, value))) }
        return LookColorComponents(red: unit(red), green: unit(green), blue: unit(blue))
    }

    /// The fold's words, as `MessageFoldToggle` reads them.
    private func foldWord(_ key: MessageFoldPendingCopy.Key) -> String {
        guard let design = theme?.design else { return MessageFoldPendingCopy.text(key, locale: "en") }
        if design.copy.contains(key.exportKey) { return design.text(key.exportKey) }
        return MessageFoldPendingCopy.text(key, locale: design.locale)
    }

    /// Whether the markup's last block is text a bubble's corner can share
    /// a line with: a paragraph, a heading or a list item (desktop
    /// `data-matrix-meta-flow='markdown'`). A code block, a table, a quote or
    /// a rule gives the corner its own row.
    static func endsInText(_ blocks: [MarkdownBlocks.Block]) -> Bool {
        // A collapsible section changes which block ends the message when it
        // opens: the corner keeps a row of its own.
        guard let last = blocks.last, !blocks.contains(where: { !$0.collapsedBy.isEmpty }) else { return false }
        return isText(last.kind)
    }

    private static func isText(_ kind: MarkdownBlocks.Block.Kind) -> Bool {
        switch kind {
        case .paragraph, .heading, .listItem, .continuation: true
        default: false
        }
    }

    private var horizontalAlignment: HorizontalAlignment {
        switch alignment {
        case .center: .center
        case .trailing: .trailing
        default: .leading
        }
    }

    @ViewBuilder private func view(for block: MarkdownBlocks.Block, room: AttributedString?,
                                   palette: RichPalette, source: Int) -> some View {
        let text = styled(block.text, block: block.id, palette: blockPalette(block.kind, palette), source: source)
        switch block.kind {
        case .paragraph:
            revealing(CornerRoomText(text, room: room)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("rich-text.paragraph"), block: block, text: block.text, source: source)
        case let .heading(level):
            revealing(CornerRoomText(text, room: room)
                .font(level <= 2 ? .title3.weight(.semibold) : .headline)
                .fixedSize(horizontal: false, vertical: true), block: block, text: block.text, source: source)
        case let .listItem(marker):
            revealing(HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: marker)
                    .monospacedDigit()
                    .frame(minWidth: 14, alignment: .trailing)
                CornerRoomText(text, room: room)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(block.depth) * 16), block: block, text: block.text, source: source)
        case .continuation:
            revealing(CornerRoomText(text, room: room)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, CGFloat(block.depth) * 16 + 20), block: block, text: block.text, source: source)
        case .code:
            VStack(alignment: .leading, spacing: theme?.design.kit.space(.s1) ?? 4) {
                if let language = block.language {
                    Text(verbatim: language)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(theme?.quiet(scheme) ?? Color.secondary)
                        .accessibilityIdentifier("rich-text.code-language")
                }
                revealing(Text(text)
                    .font(.system(.callout, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true), block: block, text: block.text, source: source)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(theme?.color("cell", scheme) ?? Color.secondary.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(theme?.color("frame", scheme) ?? Color.secondary.opacity(0.2), lineWidth: 1))
        case .quote:
            revealing(HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(theme?.color("muted", scheme).opacity(0.6) ?? Color.secondary)
                    .frame(width: 2)
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .fixedSize(horizontal: false, vertical: true), block: block, text: block.text, source: source)
        case .rule:
            Divider()
        case let .tableRow(cells, isHeader):
            let shown = cells.map { styled($0, block: block.id, palette: palette, source: source) }
            revealing(VStack(alignment: .leading, spacing: 6) {
                TableColumns(spacing: 12) {
                    ForEach(shown.indices, id: \.self) { index in
                        Text(shown[index])
                            .fontWeight(isHeader ? .semibold : nil)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if isHeader { Divider() }
            }, block: block, text: cells.reduce(into: AttributedString()) { $0.append($1) }, source: source)
        case .caption:
            revealing(Text(text)
                .font(.footnote)
                .foregroundStyle(theme?.quiet(scheme) ?? Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("rich-text.caption"), block: block, text: block.text, source: source)
        case let .summary(details):
            let open = state.isOpen(details, source: source)
            Button {
                update { $0.toggle(details, source: source) }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: theme?.design.kit.space(.s1) ?? 4) {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .accessibilityHidden(true)
                    Text(text)
                        .fontWeight(.semibold)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .messageControl()
            .accessibilityValue(Text(verbatim: foldWord(open ? .showLess : .showMore)))
            .accessibilityIdentifier("rich-text.summary")
        }
    }
}

/// The colours a Matrix HTML colour is measured against (3:1,
/// `MatrixRichColor`): the surface under the text and the text's ink. An
/// unknown surface or ink accepts no colour.
private struct RichPalette {
    let surface: LookColorComponents?
    let ink: LookColorComponents?

    /// `hex` as the text colour, when it reads on the surface.
    func text(_ hex: String) -> String? {
        guard let surface, let color = LookColorComponents(hex: hex),
              MatrixRichColor.reads(color, on: surface) else { return nil }
        return hex
    }

    /// Whether `hex` may fill behind text drawn in `color` (or the ink).
    func background(_ hex: String, under color: String?) -> Bool {
        guard let fill = LookColorComponents(hex: hex),
              let text = color.flatMap(LookColorComponents.init(hex:)) ?? ink else { return false }
        return MatrixRichColor.reads(text, on: fill)
    }
}

/// One table row: equal columns, as the `HStack` of stretchy cells drew them,
/// so every row of a table lines up at the same width. Its natural width is
/// enough for the widest cell in every column, so a small table in a bubble
/// that hugs its content (`BubbleStack`) keeps each cell on one line when it
/// fits; offered less, the columns share the width and the cells wrap.
struct TableColumns: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let gaps = spacing * CGFloat(subviews.count - 1)
        let width = proposal.width ?? (CGFloat(subviews.count) * widestCell(subviews) + gaps)
        let column = columnWidth(width, count: subviews.count)
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: column, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let column = columnWidth(bounds.width, count: subviews.count)
        for (index, subview) in subviews.enumerated() {
            let x = bounds.minX + CGFloat(index) * (column + spacing)
            subview.place(at: CGPoint(x: x, y: bounds.minY),
                          proposal: ProposedViewSize(width: column, height: nil))
        }
    }

    private func widestCell(_ subviews: Subviews) -> CGFloat {
        subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
    }

    private func columnWidth(_ width: CGFloat, count: Int) -> CGFloat {
        max(0, (width - spacing * CGFloat(count - 1)) / CGFloat(max(1, count)))
    }
}
