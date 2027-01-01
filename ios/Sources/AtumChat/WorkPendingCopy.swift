import Foundation

/// Locked 5-locale pending copy for personal Work on iPhone.
///
/// Retains the 24 surviving RD-7 / shared keys (`copy-ios-redesign-rd7-work-20261213.md`)
/// used by `WorkT3WebGraftView`, `WorkT3NativeGraftView`, `WorkMacPriorityView`, and
/// `AtumCopyTableTests`, plus the 15 `graft*` keys of `locked-copy-work-mobile-graft-20261221.md`
/// (`REQ-T3-MOBILE-LITERAL-GRAFT-01` P1-E) — 39 keys × 5 locales = 195 NFC strings.
/// Export key prefix: `src.matrix.mobile-work.copy.copies.*`.
/// Positional string placeholders use `%1$@` for 1:1 iOS export parity.
public enum WorkPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        case searchPrompt
        case hostsSectionTitle
        case hostOnline
        case hostAsleep
        /// Placeholders: {time} (%1$@)
        case hostLastSeen
        case groupNeedsYou
        case executionBadgeMac
        case emptyNoMacTitle
        case emptyNoMacBody
        /// Placeholders: {host} (%1$@)
        case emptyMacOfflineTitle
        case emptyMacOfflineBody
        /// Placeholders: {host} (%1$@)
        case emptyMacAsleepTitle
        case emptyMacAsleepBody
        case actionStartTask
        /// Placeholders: {host} (%1$@)
        case hostRestrictedTitle
        case hostRestrictedBody
        /// Placeholders: {host} (%1$@)
        case errorMacUnreachableTitle
        case errorMacUnreachableBody
        case errorPhoneOfflineTitle
        case errorPhoneOfflineBody
        case errorFeatureUnavailableTitle
        case errorFeatureUnavailableBody
        case errorGenericTitle
        case errorGenericBody
        // REQ-T3-MOBILE-LITERAL-GRAFT-01 (P1-E): native host states of the literal graft.
        /// Placeholders: {host} (%1$@)
        case graftSignedOutTitle
        case graftSignedOutBody
        /// Placeholders: {host} (%1$@)
        case graftVerifyFailedTitle
        case graftVerifyFailedBody
        /// Placeholders: {code} (%1$@)
        case graftDiagnosticCode
        case graftClockSkewTitle
        case graftClockSkewBody
        case graftSignOutFinishingTitle
        case graftSignOutFinishingBody
        case graftSignOutIncompleteBody
        case graftRelaunchRequiredTitle
        case graftRelaunchRequiredBody
        case graftPreviewOnMacTitle
        case graftPreviewOnMacBody
        case graftOpenOnMac

        public var exportKey: String {
            "src.matrix.mobile-work.copy.copies." + rawValue
        }

        /// Ordered positional placeholder specifiers expected in every locale for this key.
        public var placeholders: [String] {
            switch self {
            case .hostLastSeen: return ["%1$@"]
            case .emptyMacOfflineTitle: return ["%1$@"]
            case .emptyMacAsleepTitle: return ["%1$@"]
            case .hostRestrictedTitle: return ["%1$@"]
            case .errorMacUnreachableTitle: return ["%1$@"]
            case .graftSignedOutTitle: return ["%1$@"]
            case .graftVerifyFailedTitle: return ["%1$@"]
            case .graftDiagnosticCode: return ["%1$@"]
            default: return []
            }
        }
    }

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    /// Normalizes any spelling of the app language to `en`, `vi`, `ja`, `zh`, or `zh-Hant`.
    public static func normalized(_ locale: String) -> String {
        let code = locale.lowercased().replacingOccurrences(of: "_", with: "-")
        if code.hasPrefix("zh-hant") || code.hasPrefix("zh-tw") || code.hasPrefix("zh-hk") { return "zh-Hant" }
        return String(code.prefix(2))
    }

    /// Returns the raw localized template for `key` (falling back to English).
    public static func template(_ key: Key, locale: String) -> String {
        tables[normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
    }

    /// Returns the localized string for a non-parameterized key.
    public static func text(_ key: Key, locale: String) -> String {
        template(key, locale: locale)
    }

    /// Substitutes a single positional string argument (`%1$@`).
    public static func text(_ key: Key, locale: String, string argument: String) -> String {
        template(key, locale: locale).replacingOccurrences(of: "%1$@", with: argument)
    }

    // MARK: - Typed Accessors for All 8 Parameterized Keys

    public static func hostLastSeen(time: String, locale: String) -> String {
        text(.hostLastSeen, locale: locale, string: time)
    }
    public static func emptyMacOfflineTitle(host: String, locale: String) -> String {
        text(.emptyMacOfflineTitle, locale: locale, string: host)
    }
    public static func emptyMacAsleepTitle(host: String, locale: String) -> String {
        text(.emptyMacAsleepTitle, locale: locale, string: host)
    }
    public static func hostRestrictedTitle(host: String, locale: String) -> String {
        text(.hostRestrictedTitle, locale: locale, string: host)
    }
    public static func errorMacUnreachableTitle(host: String, locale: String) -> String {
        text(.errorMacUnreachableTitle, locale: locale, string: host)
    }
    public static func graftSignedOutTitle(host: String, locale: String) -> String {
        text(.graftSignedOutTitle, locale: locale, string: host)
    }
    public static func graftVerifyFailedTitle(host: String, locale: String) -> String {
        text(.graftVerifyFailedTitle, locale: locale, string: host)
    }
    /// `code` must be a closed, non-secret diagnostic enum value (never a raw error).
    public static func graftDiagnosticCode(code: String, locale: String) -> String {
        text(.graftDiagnosticCode, locale: locale, string: code)
    }

    static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "WorkPendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()
}
