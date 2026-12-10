import Foundation

/// Prevent a decrypted message from triggering unauthenticated URL image loads.
public enum MessageMarkup {
    public static func parse(_ input: String) -> AttributedString {
        var value = (try? AttributedString(markdown: input, options: .init(interpretedSyntax: .full))) ?? AttributedString(input)
        sanitize(&value)
        return value
    }

    /// Bot API without `parse_mode` is literal text, not phone-inferred
    /// Markdown. Safe bare web addresses retain the ordinary chat behavior.
    public static func parsePlain(_ input: String) -> AttributedString {
        var value = AttributedString(input)
        sanitize(&value)
        return value
    }

    /// The privacy pass every parse ends with (Markdown, plain text and the
    /// Matrix-HTML converter, `AtumRichText.MatrixHTML`): no image loads,
    /// only web links, and bare web addresses linked.
    public static func sanitize(_ value: inout AttributedString) {
        for run in Array(value.runs) {
            if run.imageURL != nil { value[run.range].imageURL = nil }
            if let link = run.link, !canOpen(link) { value[run.range].link = nil }
        }
        linkBareWebAddresses(in: &value)
    }
    public static func canOpen(_ url: URL) -> Bool {
        ["https", "http"].contains(url.scheme?.lowercased() ?? "") && url.host != nil
    }

    /// Bare web addresses in the text ("xem tại https://atumplatform.com")
    /// become links, as in every messaging app; the chat's `LinkPolicy`
    /// decides what a tap does. Only http(s) addresses outside code and
    /// outside existing links; e-mail addresses and phone numbers stay text
    /// (data detectors are deferred, plan §6.2).
    private static func linkBareWebAddresses(in value: inout AttributedString) {
        let text = String(value.characters)
        guard text.contains("://") || text.contains("www."),
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        else { return }
        // One block (paragraph, list item, code block) at a time: Foundation
        // joins blocks without a separator, so two addresses in adjacent
        // blocks must not read as one.
        var targets: [(Range<AttributedString.Index>, URL)] = []
        for (intent, blockRange) in value.runs[\.presentationIntent] {
            if intent?.components.contains(where: { isCodeBlock($0.kind) }) == true { continue }
            let block = value[blockRange]
            let plain = String(block.characters)
            for match in detector.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
                guard let url = match.url, canOpen(url),
                      Range(match.range, in: plain) != nil,
                      let target = Range<AttributedString.Index>(match.range, in: block) else { continue }
                let isCodeOrLinked = value[target].runs.contains { run in
                    run.link != nil || run.inlinePresentationIntent?.contains(.code) == true
                }
                if !isCodeOrLinked { targets.append((target, url)) }
            }
        }
        for (target, url) in targets { value[target].link = url }
    }

    private static func isCodeBlock(_ kind: PresentationIntent.Kind) -> Bool {
        if case .codeBlock = kind { return true }
        return false
    }
}
