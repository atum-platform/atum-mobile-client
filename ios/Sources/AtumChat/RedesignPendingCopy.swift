import Foundation

/// The redesign train T2's net-new words (`RD-1b`, `RD-3`, `RD-4`, `RD-5`),
/// locked by the Neon copy authority on 13 Dec 2026 under
/// `src.matrix.mobile-redesign.copy.copies.*` in all five locales the pin
/// supports. The pinned export does not carry these keys yet: the app asks
/// the export first (`RedesignCopy.text`) and these answer only until the
/// next `export:mobile` pin carries them, with no wording change
/// (PENDING-COPY). Words the export or `CaptureCopy` already has (Settings,
/// Personal, Member, Admin, Record now, Default, …) are reused there and are
/// never duplicated here.
///
/// REQ-SPACE-SWITCHER-ENTITY-UX-01 (14 Dec 2026) adds the entity picker's
/// three Neon-locked keys (`spaceCreateNewTeam`, `spaceRowOpenSettingsLabel`,
/// `spaceCompanyOpenSettingsLabel`) under the same PENDING-COPY rule.
///
/// Placeholders are named (`{count}`, `{sent}`, …) and filled in one pass,
/// so a value that itself contains braces is never re-substituted. Every
/// value is NFC-normalized, as locked.
public enum RedesignPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        case screenPreferences
        case screenPreferencesNamed
        case voiceMarkMenuTitle
        case voiceMarkChooseDestinationAction
        case voiceMarkHint
        case voiceMarkHintSingle
        case voiceMarkDestinationSelected
        case captureAccessorySendingOne
        case captureAccessorySendingCount
        case captureAccessoryByteProgress
        case captureAccessoryOfflineWaitingOne
        case captureAccessoryOfflineWaitingCount
        case captureAccessoryOfflineWaitingShort
        case captureAccessoryHeldOne
        case captureAccessoryHeldCount
        case captureAccessorySentTo
        case captureAccessoryResultInChat
        case captureAccessoryOpenRecordingsHint
        case captureTrackUpload
        case captureTrackProcessing
        case captureProcessingNotStarted
        case captureProcessingNotReported
        case captureUploadNextTryInSeconds
        case spaceSwitcherTitle
        case spacePersonalSubtitle
        case spacePersonalSubtitleWithWork
        case spaceTeamSpacesHeading
        case spaceRoleEmployee
        case spaceConfirmedCompaniesFootnote
        case spaceSwitchedToCompany
        case spacePersonalChatsHidden
        case spaceBackInPersonal
        case spaceAvatarSwitchLabel
        case spaceAppSettingsRowTitle
        case spaceSettingsRowSubtitle
        case spaceMembershipRevokedNotice
        case spaceMembershipRevokedFallback
        case spaceCreateNewTeam
        case spaceRowOpenSettingsLabel
        case spaceCompanyOpenSettingsLabel
        case captureHardwarePersonalDestination
        case captureHardwarePersonalOnly
        case captureHardwareControlDescription

        public var exportKey: String { "src.matrix.mobile-redesign.copy.copies." + rawValue }

        /// The named placeholders, in the export's positional order
        /// (`%1$…`, `%2$…`).
        public var placeholders: [String] {
            switch self {
            case .screenPreferencesNamed: ["screen"]
            case .voiceMarkDestinationSelected, .captureAccessorySentTo, .captureHardwarePersonalDestination: ["destination"]
            case .captureAccessorySendingCount, .captureAccessoryOfflineWaitingCount, .captureAccessoryHeldCount: ["count"]
            case .captureAccessoryByteProgress: ["sent", "total"]
            case .captureUploadNextTryInSeconds: ["seconds"]
            case .spaceSwitchedToCompany, .spaceMembershipRevokedNotice, .spaceCompanyOpenSettingsLabel: ["company"]
            case .spaceAvatarSwitchLabel: ["name"]
            default: []
            }
        }
    }

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    /// FNV-1a 64 of the locked table (key, locale, value in spec order), so a
    /// test proves the table still matches the lock byte for byte.
    static let lockDigest: UInt64 = 0xd0e988bab9c8212b

    /// The value in `locale` (English for a locale without a table), with each
    /// `{name}` replaced by `values[name]` in a single pass.
    public static func text(_ key: Key, locale: String, values: [String: String] = [:]) -> String {
        let template = tables[normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
        return interpolate(template, values: values)
    }

    /// en, vi, ja, zh or zh-Hant from any spelling of the app language.
    public static func normalized(_ locale: String) -> String {
        let code = locale.lowercased().replacingOccurrences(of: "_", with: "-")
        if code.hasPrefix("zh-hant") || code.hasPrefix("zh-tw") || code.hasPrefix("zh-hk") { return "zh-Hant" }
        return String(code.prefix(2))
    }

    /// Single-pass `{name}` substitution: the template is read once, left to
    /// right; a value is copied as is and never scanned again. An unknown or
    /// unclosed `{…}` is kept verbatim.
    public static func interpolate(_ template: String, values: [String: String]) -> String {
        guard !values.isEmpty, template.contains("{") else { return template }
        var result = ""
        var index = template.startIndex
        while index < template.endIndex {
            let character = template[index]
            if character == "{", let close = template[index...].firstIndex(of: "}") {
                let name = String(template[template.index(after: index)..<close])
                if let value = values[name] {
                    result += value
                    index = template.index(after: close)
                    continue
                }
            }
            result.append(character)
            index = template.index(after: index)
        }
        return result
    }

    static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "RedesignPendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()
}
