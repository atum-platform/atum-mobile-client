import AtumChat
import AtumDesign
import Foundation

// REQ-AGENT-INCOGNITO-01 C2b: the "Pause memory for this chat" words. The
// pinned export's value once `ios/Vendor/AtumDesign` carries the key, else
// Neon's locked pending table (`ChatMemoryPendingCopy`). No view in
// `ios/App/ChatMemory` holds a literal string.

@MainActor
enum ChatMemoryText {
    // PENDING-COPY:src.matrix.chat-memory-copy.copies.* (lock sections 1–6)
    static func text(_ design: LiveDesign, _ key: ChatMemoryPendingCopy.Key) -> String {
        ChatMemoryPendingCopy.text(key, locale: design.locale) { exportKey, _ in
            // Keys with arguments are read only through their own helper.
            key.argumentKinds.isEmpty && design.copy.contains(exportKey) ? design.text(exportKey) : nil
        }
    }

    /// `stateOffResumedSubtitle` with the localized resume time as `%1$@`.
    static func resumedSubtitle(_ design: LiveDesign, resumedAtMs: Int64) -> String {
        let time = resumeTime(resumedAtMs, locale: design.locale)
        return ChatMemoryPendingCopy.text(.stateOffResumedSubtitle, locale: design.locale,
                                          arguments: [.text(time)]) { exportKey, _ in
            design.copy.contains(exportKey) ? design.text(exportKey, arguments: [.text(time)]) : nil
        }
    }

    /// The status block's subtitle, filling the resume time when it has one.
    static func subtitle(_ design: LiveDesign, _ status: ChatMemoryPresentation.Status) -> String {
        if status.subtitle == .stateOffResumedSubtitle, let resumedAtMs = status.resumedAtMs {
            return resumedSubtitle(design, resumedAtMs: resumedAtMs)
        }
        return text(design, status.subtitle)
    }

    /// Display only (plan §9.1: `resumedAtMs` is never authority).
    static func resumeTime(_ resumedAtMs: Int64, locale: String) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(resumedAtMs) / 1_000)
        let style = Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Locale(identifier: locale))
        return date.formatted(style)
    }
}
