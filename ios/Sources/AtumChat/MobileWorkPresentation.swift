import Foundation

/// Pure, `Sendable` presentation tokens and time helpers for personal Work on iPhone
/// (`WorkT3WebGraftView`, `WorkT3NativeGraftView`, `WorkMacPriorityView`, and `RootTabs`).
///
/// `AtumChat` sits below `AtumNativeAPI` in the package graph, so this file only holds
/// copy tokens, tone semantics, and pure timestamp formatting. Every user-facing word
/// is either a surviving `WorkPendingCopy` key or one of the 12 pinned export keys
/// (`PinnedKey`) the app resolves through `LiveDesign`.
public enum MobileWorkPresentation {

    // MARK: - Copy tokens

    /// The pinned design-export keys the personal Work surfaces reuse verbatim.
    public enum PinnedKey: String, CaseIterable, Sendable {
        case work = "src.matrix.settings-index-copy.copies.sections.work"
        case offline = "desktop.atum.awareness.states.offline"
        case search = "src.matrix.mobile-device-copy.mobileDeviceCopy.uiSearch"
        case refresh = "desktop.common.refresh"
        case loading = "desktop.common.loading"
        case cancel = "desktop.common.cancel"
        case dismiss = "src.matrix.chat-copy.copies.dismiss"
        case tryAgain = "src.matrix.drive-copy.matrixDriveCopy.retry"
        case rateLimited = "desktop.atum.appView.rateLimited"
        // REQ-T3-MOBILE-LITERAL-GRAFT-01 (P1-E): reused pinned exports for the graft's native states.
        case reconnect = "src.matrix.launch-copy.copies.reconnect"
        case signOutPendingTitle = "src.matrix.sign-in-copy.copies.signOutPendingTitle"
        case linkHeld = "src.matrix.mobile-copy.mobileChatCopy.linkHeld"
    }

    /// One argument of a copy token.
    public enum Argument: Equatable, Sendable {
        case text(String)
    }

    /// One piece of user-facing copy, resolved by the app (`WorkCopyResolver`).
    public enum Text: Equatable, Sendable {
        case pending(WorkPendingCopy.Key, Argument? = nil)
        case pinned(PinnedKey, Argument? = nil)

        /// The string for a token made only of net-new keys; nil for a pinned key,
        /// which only the app's `LiveDesign` can resolve.
        public func pendingString(locale: String) -> String? {
            switch self {
            case let .pending(key, argument):
                return MobileWorkPresentation.fill(WorkPendingCopy.template(key, locale: locale), argument)
            case .pinned:
                return nil
            }
        }
    }

    /// Fills a template's first positional string argument (`%1$@`).
    public static func fill(_ template: String, _ argument: Argument?) -> String {
        switch argument {
        case nil: return template
        case let .text(value): return template.replacingOccurrences(of: "%1$@", with: value)
        }
    }

    /// How a status reads: the tone the app paints its dot or icon with.
    public enum Tone: Equatable, Sendable {
        case neutral, attention, active, success, danger
    }

    // MARK: - Locale & time

    /// The `Locale` identifier for an app language (`zh` is Simplified Chinese).
    public static func localeIdentifier(_ language: String) -> String {
        switch WorkPendingCopy.normalized(language) {
        case "zh": return "zh-Hans"
        case "zh-Hant": return "zh-Hant"
        case let other: return other
        }
    }

    /// Parses an RFC 3339 wire timestamp, with or without fractional seconds.
    public static func parseTimestamp(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }

    /// A locale-formatted relative phrase ("5 min ago"); never in the future.
    public static func relativePhrase(for date: Date, now: Date, language: String) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: localeIdentifier(language))
        formatter.unitsStyle = .short
        formatter.dateTimeStyle = .named
        let interval = min(0, date.timeIntervalSince(now))
        return formatter.localizedString(fromTimeInterval: interval)
    }

    /// A Mac's "Last seen {time}" (offline and asleep Macs show only name and this).
    public static func lastSeen(_ timestamp: String?, now: Date, language: String) -> Text? {
        guard let date = parseTimestamp(timestamp) else { return nil }
        return .pending(.hostLastSeen, .text(relativePhrase(for: date, now: now, language: language)))
    }
}
