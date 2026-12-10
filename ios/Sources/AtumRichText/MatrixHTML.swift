import Foundation
import AtumNativeAPI
import SwiftSoup

/// Matrix `org.matrix.custom.html` → the chat's native blocks, for every
/// sender: people, agents and Bot API messages.
///
/// SwiftSoup (MIT) parses the HTML into a tree; this walk keeps the spec's
/// subset as Foundation presentation intents (paragraphs, headings, lists,
/// quotes, code blocks, rules, tables), the same intents Apple's Markdown
/// parser makes, so `MarkdownBlocks` lays both out alike. What intents cannot
/// say rides on `MatrixRichAttributes` (underline, sup/sub, colours,
/// spoilers, captions, collapsible sections, code language).
///
/// - Degradation is per element: an element outside the subset keeps its
///   text and loses its tag. `script`, `style`, `mx-reply` (the reply
///   fallback) and other non-content elements go with their content. `img`
///   is never loaded: it leaves its `alt` text, nothing else.
/// - Links are kept only when they are web links (`MessageMarkup.canOpen`, no
///   credentials); every tap still goes through the chat's link router.
/// - Bounds (input size, element count, nesting) and parse failures return
///   nil: the caller shows the message's `body` as it does today.
/// - Pure and off the main actor: no WebKit HTML reader, no UI framework.
public enum MatrixHTML {
    public struct Limits: Sendable, Equatable {
        public var maxUTF8Bytes: Int?
        public var maxUTF16: Int?
        public var maxElements: Int
        public var maxDepth: Int
        /// People's HTML keeps a newline in text as a line break (the phone's
        /// own mention HTML is the escaped typed text); the Bot API keeps
        /// today's HTML collapsing.
        public var preservesNewlines: Bool

        public static let people = Limits(maxUTF8Bytes: 65_536, maxUTF16: nil, maxElements: 4_096, maxDepth: 48,
                                          preservesNewlines: true)
        public static let botAPI = Limits(maxUTF8Bytes: nil, maxUTF16: 16_384, maxElements: 4_096, maxDepth: 48,
                                          preservesNewlines: false)
    }

    /// Deeper lists draw at this depth (0-based: four levels of indent).
    public static let maxListDepth = 4
    /// Wider tables join the remaining cells into the last column.
    public static let maxTableColumns = 12

    /// The message's formatted body, or nil when it cannot be shown (bounds,
    /// a parse failure, or nothing visible): the caller falls back to `body`.
    public static func parse(_ html: String, limits: Limits = .people) -> AttributedString? {
        guard !html.isEmpty else { return nil }
        if let max = limits.maxUTF8Bytes, html.utf8.count > max { return nil }
        if let max = limits.maxUTF16, html.utf16.count > max { return nil }
        guard TagScan.fits(html, maxTags: limits.maxElements * 2, maxDepth: limits.maxDepth) else { return nil }
        guard let document = try? SwiftSoup.parseBodyFragment(html), let body = document.body() else { return nil }
        let builder = Builder(limits: limits)
        do {
            for child in body.getChildNodes() { try builder.walk(child, Style(), depth: 1) }
            builder.flush()
        } catch {
            return nil
        }
        var value = builder.out
        guard value.characters.contains(where: { !$0.isWhitespace }) else { return nil }
        MessageMarkup.sanitize(&value)
        return value
    }

    /// A Bot API message's `formatted_body` (authorised by its exact
    /// `io.atum.bot_api/1` metadata upstream), else its literal body.
    public static func parseBotAPI(_ html: String, fallback: String) -> AttributedString {
        parse(html, limits: .botAPI) ?? MessageMarkup.parsePlain(fallback)
    }
}

// MARK: - Walk

private struct BoundsExceeded: Error {}

private struct Style {
    var intent: InlinePresentationIntent = []
    var link: URL?
    var underline = false
    var script: ScriptPosition?
    var color: String?
    var background: String?
    var spoiler = false
}

/// Where flushed inline text goes: its block kind, parent intent and role.
private struct Frame {
    var container: PresentationIntent?
    var kind: PresentationIntent.Kind = .paragraph
    var role: MatrixBlockRole?
    var language: String?
}

private final class Builder {
    let limits: MatrixHTML.Limits
    var out = AttributedString()
    private var pending = AttributedString()
    private var identity = 0
    private var frame = Frame()
    private var details: [Int] = []
    private var listDepth = 0
    private var preDepth = 0
    /// Inside a table cell: blocks become spaces, the cell stays one line set.
    private var inlineOnly = 0
    private var elements = 0
    /// The last thing added was a `<br>`: a newline right after it in the
    /// source (Element writes `<br />\n`) is not a second line.
    private var afterBreak = false

    init(limits: MatrixHTML.Limits) { self.limits = limits }

    private func nextIdentity() -> Int {
        identity += 1
        return identity
    }

    /// Element names dropped together with their content.
    private static let dropped: Set<String> = [
        "script", "style", "mx-reply", "template", "head", "title", "iframe", "object", "embed",
        "noscript", "svg", "math",
    ]
    /// Elements outside the subset that still separate blocks (their text
    /// stays; only the tag goes).
    private static let blockish: Set<String> = [
        "p", "div", "section", "article", "header", "footer", "main", "nav", "aside", "figure", "figcaption",
        "address", "dl", "dt", "dd", "center", "hgroup", "fieldset", "legend", "form", "li", "summary",
        "caption", "tr", "thead", "tbody", "tfoot",
    ]

    func walk(_ node: Node, _ style: Style, depth: Int) throws {
        if let text = node as? TextNode {
            appendText(text.getWholeText(), style)
            return
        }
        guard let element = node as? Element else { return } // comments, data
        elements += 1
        guard elements <= limits.maxElements, depth <= limits.maxDepth else { throw BoundsExceeded() }
        let tag = element.tagNameNormal()
        if Self.dropped.contains(tag) { return }
        var style = style
        switch tag {
        case "br":
            appendRun("\n", Style())
            afterBreak = true
            return
        case "img":
            let alt = (try? element.attr("alt")) ?? ""
            if !alt.isEmpty { appendText(String(alt.prefix(256)), Style()) }
            return
        case "hr":
            guard inlineOnly == 0 else { return separator() }
            flush()
            appendRule()
            return
        case "b", "strong": style.intent.insert(.stronglyEmphasized)
        case "i", "em": style.intent.insert(.emphasized)
        case "u": style.underline = true
        case "s", "del", "strike": style.intent.insert(.strikethrough)
        case "code": if preDepth == 0 { style.intent.insert(.code) }
        case "sup": style.script = .superscript
        case "sub": style.script = .subscript
        case "a":
            if let url = Self.safeLink((try? element.attr("href")) ?? "") { style.link = url }
        case "span", "font":
            if tag == "span", element.hasAttr("data-mx-spoiler") { style.spoiler = true }
            if let color = MatrixRichColor.validated((try? element.attr("data-mx-color")) ?? "") {
                style.color = color
            }
            if let color = MatrixRichColor.validated((try? element.attr("data-mx-bg-color")) ?? "") {
                style.background = color
            }
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let level = Int(tag.dropFirst()) ?? 1
            return try block(element, style, depth: depth, kind: .header(level: level))
        case "blockquote":
            return try container(element, style, depth: depth, kind: .blockQuote)
        case "pre":
            return try preformatted(element, style, depth: depth)
        case "ul", "ol":
            return try list(element, style, depth: depth, ordered: tag == "ol")
        case "table":
            return try table(element, style, depth: depth)
        case "details":
            return try collapsible(element, style, depth: depth)
        default:
            if Self.blockish.contains(tag) { return try block(element, style, depth: depth, kind: nil) }
        }
        try children(element, style, depth: depth)
    }

    private func children(_ element: Element, _ style: Style, depth: Int) throws {
        for child in element.getChildNodes() { try walk(child, style, depth: depth + 1) }
    }

    /// A block of inline text: a paragraph, or a heading with `kind`.
    private func block(_ element: Element, _ style: Style, depth: Int, kind: PresentationIntent.Kind?) throws {
        guard inlineOnly == 0 else {
            separator()
            try children(element, style, depth: depth)
            return separator()
        }
        flush()
        let saved = frame
        if let kind { frame.kind = kind }
        try children(element, style, depth: depth)
        flush()
        frame = saved
    }

    /// A container of blocks (a quote).
    private func container(_ element: Element, _ style: Style, depth: Int, kind: PresentationIntent.Kind) throws {
        guard inlineOnly == 0 else { return try block(element, style, depth: depth, kind: nil) }
        flush()
        let saved = frame
        frame.container = PresentationIntent(kind, identity: nextIdentity(), parent: frame.container)
        frame.kind = .paragraph
        try children(element, style, depth: depth)
        flush()
        frame = saved
    }

    private func preformatted(_ element: Element, _ style: Style, depth: Int) throws {
        guard inlineOnly == 0 else {
            var code = style
            code.intent.insert(.code)
            return try block(element, code, depth: depth, kind: nil)
        }
        flush()
        let saved = frame
        let code = element.children().first { $0.tagNameNormal() == "code" }
        frame.language = code.flatMap { Self.language((try? $0.className()) ?? "") }
        frame.kind = .codeBlock(languageHint: frame.language)
        preDepth += 1
        try children(element, style, depth: depth)
        flush()
        preDepth -= 1
        frame = saved
    }

    private func list(_ element: Element, _ style: Style, depth: Int, ordered: Bool) throws {
        guard inlineOnly == 0 else { return try block(element, style, depth: depth, kind: nil) }
        flush()
        let saved = frame
        let savedDepth = listDepth
        if listDepth < MatrixHTML.maxListDepth {
            frame.container = PresentationIntent(ordered ? .orderedList : .unorderedList,
                                                 identity: nextIdentity(), parent: frame.container)
            listDepth += 1
        }
        frame.kind = .paragraph
        let listFrame = frame
        var ordinal = ordered ? min(999_999, max(0, Int((try? element.attr("start")) ?? "") ?? 1)) : 1
        for child in element.getChildNodes() {
            if let item = child as? Element, item.tagNameNormal() == "li" {
                elements += 1
                guard elements <= limits.maxElements, depth + 1 <= limits.maxDepth else { throw BoundsExceeded() }
                flush()
                frame.container = PresentationIntent(.listItem(ordinal: ordinal), identity: nextIdentity(),
                                                     parent: listFrame.container)
                try children(item, style, depth: depth + 1)
                flush()
                frame = listFrame
                ordinal += 1
            } else {
                try walk(child, style, depth: depth + 1)
            }
        }
        flush()
        frame = saved
        listDepth = savedDepth
    }

    private func table(_ element: Element, _ style: Style, depth: Int) throws {
        guard inlineOnly == 0 else { return try block(element, style, depth: depth, kind: nil) }
        flush()
        var caption: Element?
        var rows: [(row: Element, header: Bool)] = []
        func rowsOf(_ section: Element, header: Bool) {
            for row in section.children() where row.tagNameNormal() == "tr" { rows.append((row, header)) }
        }
        for child in element.children() {
            switch child.tagNameNormal() {
            case "caption": if caption == nil { caption = child }
            case "thead": rowsOf(child, header: true)
            case "tbody", "tfoot": rowsOf(child, header: false)
            case "tr": rows.append((child, false))
            default: break
            }
        }
        func cells(_ row: Element) -> [Element] {
            row.children().filter { ["td", "th"].contains($0.tagNameNormal()) }
        }
        // A table without a `thead` takes a first row of `th` as its header.
        if let first = rows.first, !first.header, !rows.contains(where: { $0.header }) {
            let firstCells = cells(first.row)
            if !firstCells.isEmpty, firstCells.allSatisfy({ $0.tagNameNormal() == "th" }) { rows[0].header = true }
        }
        elements += rows.count
        guard elements <= limits.maxElements, depth + 2 <= limits.maxDepth else { throw BoundsExceeded() }
        let saved = frame
        if let caption {
            frame.role = .caption
            inlineOnly += 1
            try children(caption, style, depth: depth + 1)
            inlineOnly -= 1
            flush()
            frame = saved
        }
        let columns = min(MatrixHTML.maxTableColumns, rows.map { cells($0.row).count }.max() ?? 0)
        guard columns > 0 else { return }
        let tableIntent = PresentationIntent(
            .table(columns: Array(repeating: .init(alignment: .left), count: columns)),
            identity: nextIdentity(), parent: frame.container)
        var bodyRow = 1
        for (row, header) in rows {
            let rowIntent = PresentationIntent(header ? .tableHeaderRow : .tableRow(rowIndex: bodyRow),
                                               identity: nextIdentity(), parent: tableIntent)
            if !header { bodyRow += 1 }
            let rowCells = cells(row)
            elements += rowCells.count
            guard elements <= limits.maxElements else { throw BoundsExceeded() }
            for (index, cell) in rowCells.enumerated() {
                let column = min(index, columns - 1)
                if index >= columns { separator() }
                inlineOnly += 1
                try children(cell, style, depth: depth + 3)
                inlineOnly -= 1
                if index < columns - 1 || index == rowCells.count - 1 {
                    frame.container = rowIntent
                    frame.kind = .tableCell(columnIndex: column)
                    flush()
                    frame = saved
                }
            }
        }
    }

    private func collapsible(_ element: Element, _ style: Style, depth: Int) throws {
        guard inlineOnly == 0 else { return try block(element, style, depth: depth, kind: nil) }
        flush()
        let summary = element.children().first { $0.tagNameNormal() == "summary" }
        let label = (try? summary?.text()) ?? ""
        // Without a summary there is nothing to tap: the content shows open.
        guard let summary, !label.isEmpty else { return try children(element, style, depth: depth) }
        let id = nextIdentity()
        let saved = frame
        frame.role = .summary(id)
        elements += 1
        try children(summary, style, depth: depth + 1)
        flush()
        frame = saved
        details.append(id)
        for child in element.getChildNodes() where child !== summary { try walk(child, style, depth: depth + 1) }
        flush()
        details.removeLast()
    }

    // MARK: Text

    private static let whitespace: Set<Character> = [" ", "\t", "\n", "\r", "\r\n", "\u{0C}"]

    private var pendingEndsInSpace: Bool {
        guard let last = pending.characters.last else { return true }
        return last == " " || last == "\n"
    }

    /// HTML text: collapsed whitespace outside `pre` (people keep newlines).
    private func appendText(_ raw: String, _ style: Style) {
        if preDepth > 0 {
            appendRun(raw, style)
            if !raw.isEmpty { afterBreak = false }
            return
        }
        var result = ""
        var space = false
        func endsInSpace() -> Bool {
            guard let last = result.last else { return pendingEndsInSpace }
            return last == " " || last == "\n"
        }
        for character in raw {
            if limits.preservesNewlines, character == "\n" || character == "\r\n" || character == "\r" {
                space = false
                while result.last == " " { result.removeLast() }
                // A newline opening a block, or right after a `<br>`, is layout.
                if result.isEmpty && (pending.characters.isEmpty || afterBreak) { continue }
                if result.isEmpty, pending.characters.last == " " { trimPendingTrailingSpaces() }
                result.append("\n")
            } else if Self.whitespace.contains(character) {
                space = true
            } else {
                if space, !endsInSpace() { result.append(" ") }
                space = false
                result.append(character)
                afterBreak = false
            }
        }
        if space, !endsInSpace() { result.append(" ") }
        appendRun(result, style)
    }

    private func separator() {
        if !pendingEndsInSpace { appendRun(" ", Style()) }
    }

    private func appendRun(_ text: String, _ style: Style) {
        guard !text.isEmpty else { return }
        var fragment = AttributedString(text)
        if !style.intent.isEmpty { fragment.inlinePresentationIntent = style.intent }
        if let link = style.link { fragment.link = link }
        if style.underline { fragment[MatrixRichAttributes.Underline.self] = true }
        if let script = style.script { fragment[MatrixRichAttributes.Script.self] = script }
        if let color = style.color { fragment[MatrixRichAttributes.TextColor.self] = color }
        if let color = style.background { fragment[MatrixRichAttributes.BackgroundColor.self] = color }
        if style.spoiler { fragment[MatrixRichAttributes.Spoiler.self] = true }
        pending.append(fragment)
    }

    private func trimPendingTrailingSpaces() {
        while let last = pending.characters.last, last == " " {
            pending.removeSubrange(pending.characters.index(before: pending.endIndex)..<pending.endIndex)
        }
    }

    private func appendRule() {
        var rule = AttributedString("\n")
        rule.presentationIntent = PresentationIntent(.thematicBreak, identity: nextIdentity(),
                                                     parent: frame.container)
        if !details.isEmpty { rule[MatrixRichAttributes.Details.self] = details }
        out.append(rule)
    }

    /// Ends the pending inline text as one block of the current frame.
    func flush() {
        defer {
            pending = AttributedString()
            afterBreak = false
        }
        let isCode = preDepth > 0
        while let last = pending.characters.last, isCode ? last.isNewline : Self.whitespace.contains(last) {
            pending.removeSubrange(pending.characters.index(before: pending.endIndex)..<pending.endIndex)
        }
        guard isCode ? !pending.characters.isEmpty : pending.characters.contains(where: { !$0.isWhitespace })
        else { return }
        var block = pending
        block.presentationIntent = PresentationIntent(frame.kind, identity: nextIdentity(), parent: frame.container)
        if let role = frame.role { block[MatrixRichAttributes.BlockRole.self] = role }
        if !details.isEmpty { block[MatrixRichAttributes.Details.self] = details }
        if isCode, let language = frame.language { block[MatrixRichAttributes.CodeLanguage.self] = language }
        out.append(block)
    }

    // MARK: Attributes

    static func safeLink(_ value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf16.count <= 4_096, let url = URL(string: trimmed),
              MessageMarkup.canOpen(url), url.user == nil, url.password == nil else { return nil }
        return url
    }

    /// `language-swift` → `swift`; letters, digits and `+#._-`, 1…32.
    static func language(_ classes: String) -> String? {
        for name in classes.split(separator: " ") where name.hasPrefix("language-") {
            let value = name.dropFirst("language-".count)
            guard (1...32).contains(value.count),
                  value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+#._-".contains($0)) })
            else { return nil }
            return String(value)
        }
        return nil
    }
}

// MARK: - Pre-scan

/// A cheap bound before the tree parser: the number of tags and how deep
/// non-void, non-auto-closing elements nest, so a pathological input
/// (thousands of nested `<b>`) costs a regex pass instead of a full parse
/// and walk. Markup inside comments does not count; the walk's own element
/// and depth limits still apply.
enum TagScan {
    // NSRegularExpression is immutable and documented thread-safe.
    nonisolated(unsafe) private static let tag = try! NSRegularExpression(pattern: "<(/?)([A-Za-z][A-Za-z0-9-]*)[^>]*?(/?)>")
    nonisolated(unsafe) private static let comment = try! NSRegularExpression(pattern: "<!--[\\s\\S]*?(?:-->|$)")
    /// Elements that never nest: void, or closed implicitly by a sibling.
    private static let flat: Set<String> = [
        "br", "hr", "img", "wbr", "input", "meta", "link", "area", "base", "col", "embed", "source", "track",
        "param", "p", "li", "dt", "dd", "tr", "td", "th", "thead", "tbody", "tfoot", "option", "caption",
    ]

    static func fits(_ html: String, maxTags: Int, maxDepth: Int) -> Bool {
        let html = html.contains("<!--")
            ? comment.stringByReplacingMatches(in: html, range: NSRange(html.startIndex..., in: html), withTemplate: "")
            : html
        let range = NSRange(html.startIndex..., in: html)
        var count = 0
        var depth = 0
        var fits = true
        tag.enumerateMatches(in: html, range: range) { match, _, stop in
            guard let match, let nameRange = Range(match.range(at: 2), in: html) else { return }
            count += 1
            let name = html[nameRange].lowercased()
            let closing = match.range(at: 1).length > 0
            let selfClosing = match.range(at: 3).length > 0
            if !flat.contains(name), !selfClosing {
                depth = closing ? max(0, depth - 1) : depth + 1
            }
            if count > maxTags || depth > maxDepth {
                fits = false
                stop.pointee = true
            }
        }
        return fits
    }
}
