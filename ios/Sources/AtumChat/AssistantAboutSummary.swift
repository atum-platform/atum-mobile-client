import Foundation

/// The assistant card's About text (desktop agent card revamp 2026-11-28,
/// `shared/matrix-assistant-about.ts` at `1675822c`): what the assistant
/// helps with, as a person reads it. The template's purpose field is used
/// whole; a hand-written persona or the primary's built-in instructions
/// speak through their first prose paragraph. Markdown marks, headings,
/// code and lines that are only paths go; whitespace collapses. Empty means
/// nothing to show ("Not set yet."). The raw text only appears in the editor.
public enum AssistantAboutSummary {
    /// The longest summary kept; the card clamps it to three lines on screen.
    public static let maxCharacters = 280

    public static func text(_ persona: AssistantPersona) -> String {
        text(kind: persona.kind, what: persona.what, instructions: persona.instructions)
    }

    public static func text(kind: AssistantPersona.Kind, what: String, instructions: String) -> String {
        let hasPurpose = kind != .primary && !what.isEmpty
        let found = paragraphs(kind == .custom && !hasPurpose ? instructions : what)
        let text = hasPurpose ? found.joined(separator: " ") : (found.first ?? "")
        return clamp(text)
    }

    // MARK: Desktop's line rules

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // The patterns are literals; a bad one is a programming error.
        try! NSRegularExpression(pattern: pattern)
    }

    private static let bullet = regex(#"^\s*(?:[-*+•]|\d{1,3}[.)])\s+"#)
    private static let heading = regex(#"^\s{0,3}#{1,6}(?:\s|$)"#)
    private static let rule = regex(#"^\s{0,3}(?:[-*_]\s*){3,}$"#)
    private static let fence = regex(#"^\s{0,3}(?:```|~~~)"#)
    private static let indentedCode = regex(#"^(?: {4}|\t)"#)
    private static let cjk = regex(#"[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}\x{3000}-\x{303f}\x{ff00}-\x{ffef}]"#)
    private static let sentenceEnd = regex(#"[.!?…。！？;；:：,，]$"#)

    private static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func replacing(_ pattern: String, in text: String, with template: String) -> String {
        regex(pattern).stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                withTemplate: template)
    }

    /// A line that is only a path, a command or code.
    private static func codeOnly(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces)
        return matches(regex(#"^`[^`]+`[.,;:]?$"#), text)
            || matches(regex(#"^\$\s"#), text)
            || (matches(regex(#"^[^\s]+$"#), text) && matches(regex(#"[\\/]"#), text))
            || matches(regex(#"^[{}\[\]()<>]+[,;]?$"#), text)
    }

    /// Markdown's inline marks off: links keep their words, emphasis and code ticks go.
    private static func plain(_ line: String) -> String {
        var text = line
        text = replacing(#"!\[([^\]]*)\]\([^)]*\)"#, in: text, with: "$1")
        text = replacing(#"\[([^\]]+)\]\([^)]*\)"#, in: text, with: "$1")
        text = replacing(#"`([^`]*)`"#, in: text, with: "$1")
        text = replacing(#"(\*\*|__)(.+?)\1"#, in: text, with: "$2")
        text = replacing(#"(^|[\s(])[*_]([^\s*_][^*_]*?)[*_](?=[\s).,;:!?]|$)"#, in: text, with: "$1$2")
        text = replacing(#"~~(.+?)~~"#, in: text, with: "$1")
        text = replacing(#"^\s*>\s?"#, in: text, with: "")
        return text
    }

    private struct Part { let text: String; let bullet: Bool }

    /// Lines joined as prose: a space between words, nothing between two CJK
    /// characters, a middle dot between bullet items without end punctuation.
    private static func join(_ parts: [Part]) -> String {
        var out = ""
        var previousBullet = false
        for part in parts {
            if out.isEmpty {
                out = part.text
            } else if part.bullet && previousBullet {
                out += matches(sentenceEnd, out) ? " " + part.text : " · " + part.text
            } else if let last = out.last, let first = part.text.first,
                      matches(cjk, String(last)), matches(cjk, String(first)) {
                out += part.text
            } else {
                out += " " + part.text
            }
            previousBullet = part.bullet
        }
        return replacing(#"\s+"#, in: out, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Prose paragraphs: code blocks, headings, rules and path-only lines dropped.
    private static func paragraphs(_ source: String) -> [String] {
        var out: [String] = []
        var current: [Part] = []
        var fenced = false
        func flush() {
            let text = join(current)
            if !text.isEmpty { out.append(text) }
            current = []
        }
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        for raw in normalized.components(separatedBy: "\n") {
            if matches(fence, raw) {
                fenced.toggle()
                flush()
                continue
            }
            if fenced { continue }
            if raw.trimmingCharacters(in: .whitespaces).isEmpty || matches(heading, raw) || matches(rule, raw) {
                flush()
                continue
            }
            // Four spaces in (outside a list) is a code block in Markdown.
            if matches(indentedCode, raw) && !matches(bullet, raw) { continue }
            let isBullet = matches(bullet, raw)
            let stripped = bullet.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw),
                                                           withTemplate: "")
            let text = plain(stripped).trimmingCharacters(in: .whitespaces)
            if text.isEmpty || codeOnly(text) { continue }
            current.append(Part(text: text, bullet: isBullet))
        }
        flush()
        return out
    }

    /// Cut at a word (or anywhere in CJK) before the cap, with an ellipsis.
    private static func clamp(_ text: String) -> String {
        let characters = Array(text)
        guard characters.count > maxCharacters else { return text }
        let head = String(characters.prefix(maxCharacters))
        var cut = head
        if let space = head.lastIndex(of: " "),
           head.distance(from: head.startIndex, to: space) > Int(Double(maxCharacters) * 0.6) {
            cut = String(head[..<space])
        }
        return replacing(#"[\s.,;:·]+$"#, in: cut, with: "") + "…"
    }
}
