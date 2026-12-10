import Foundation

/// What a Matrix-HTML message (`AtumRichText.MatrixHTML`) carries beyond
/// Foundation's presentation intents. The converter writes them, the
/// blocks (`MarkdownBlocks`) read the block ones, and the chat's text view
/// draws the inline ones. Markdown never sets any of them, so a Markdown
/// message lays out exactly as before. Pure values: no UI framework.
public enum MatrixRichAttributes {
    /// `<u>`: underlined (Foundation's inline intents have no underline).
    public enum Underline: AttributedStringKey {
        public typealias Value = Bool
        public static let name = "atum.matrix.underline"
    }

    /// `<sup>` / `<sub>`.
    public enum Script: AttributedStringKey {
        public typealias Value = ScriptPosition
        public static let name = "atum.matrix.script"
    }

    /// `data-mx-color`: a validated `#RRGGBB`. The view draws it only when it
    /// reads on the surface (`MatrixRichColor`).
    public enum TextColor: AttributedStringKey {
        public typealias Value = String
        public static let name = "atum.matrix.color"
    }

    /// `data-mx-bg-color`: a validated `#RRGGBB`, drawn only when the text
    /// reads on it.
    public enum BackgroundColor: AttributedStringKey {
        public typealias Value = String
        public static let name = "atum.matrix.background"
    }

    /// `<span data-mx-spoiler>`: hidden until the reader taps the block.
    public enum Spoiler: AttributedStringKey {
        public typealias Value = Bool
        public static let name = "atum.matrix.spoiler"
    }

    /// A code block's language from `<code class="language-…">`, on the
    /// block's text (sanitised: letters, digits and `+#._-`, at most 32).
    public enum CodeLanguage: AttributedStringKey {
        public typealias Value = String
        public static let name = "atum.matrix.code-language"
    }

    /// A block that is not a Foundation intent: a table caption, or the
    /// summary line of a `<details>`.
    public enum BlockRole: AttributedStringKey {
        public typealias Value = MatrixBlockRole
        public static let name = "atum.matrix.block-role"
    }

    /// The `<details>` elements around a block, outermost first; the block
    /// shows only while every one of them is open.
    public enum Details: AttributedStringKey {
        public typealias Value = [Int]
        public static let name = "atum.matrix.details"
    }
}

public enum ScriptPosition: Hashable, Sendable {
    case superscript
    case `subscript`
}

public enum MatrixBlockRole: Hashable, Sendable {
    case caption
    /// The summary of the `<details>` element with this identity.
    case summary(Int)
}

/// The colour rule for `data-mx-color` / `data-mx-bg-color`: only
/// `#RRGGBB`, and only where the text keeps at least 3:1 (WCAG non-text
/// minimum, `LookColorComponents.contrast`) against what it is drawn on. A
/// colour that fails is ignored and the text keeps the bubble's ink, in
/// either appearance.
public enum MatrixRichColor {
    public static let minimumContrast = 3.0

    /// `#RRGGBB` in upper case, or nil for anything else (names, `rgb()`,
    /// short or alpha forms).
    public static func validated(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard trimmed.count == 7, trimmed.first == "#",
              trimmed.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
        return trimmed.uppercased()
    }

    /// Whether `foreground` reads on `background` (3:1).
    public static func reads(_ foreground: LookColorComponents, on background: LookColorComponents) -> Bool {
        LookColorComponents.contrast(foreground, background) >= minimumContrast
    }
}
