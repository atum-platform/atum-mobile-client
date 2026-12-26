import Foundation

/// Export key identifiers for assistant routine status copy (`assistantCardCopies`).
/// All keys (and `routineCount`) are pinned in `ios/Vendor/AtumDesign/Localizable.xcstrings`.
public enum AssistantRoutinePendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        case routineLoading
        case routineLoadFailed
        case routineLegacyMoving
        case routinePreparing
        case routineReadOnly

        /// The export key carried in the pinned design catalog.
        public var exportKey: String {
            "src.matrix.assistant-card.copy.assistantCardCopies." + rawValue
        }
    }
}

/// A skill's name as people read it, desktop's `skillLabel`
/// (`apps/desktop/src/matrix/assistant-card/skills-popover.tsx`):
/// "google-calendar" → "Google calendar".
public enum AssistantSkillLabel {
    public static func label(_ name: String) -> String {
        let spaced = name.replacingOccurrences(of: "[-_]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard let first = spaced.first else { return name }
        return first.uppercased() + spaced.dropFirst()
    }
}
