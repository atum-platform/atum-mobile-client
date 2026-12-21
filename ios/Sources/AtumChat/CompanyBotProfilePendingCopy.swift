import Foundation

/// `REQ-TEAMSPACE-SLACK-UX-NAMED-BOT-01` Wave M2a locked five-locale copy table
/// (`copy-teamspace-named-bot-20261210.md`, slots `C-01`–`C-14e` plus owner editor
/// validation and conflict notes).
///
/// - English (`en`) and Vietnamese (`vi`) strings adopt the locked copy doc verbatim.
/// - Japanese (`ja`), Simplified Chinese (`zh`), and Traditional Chinese (`zh-Hant`)
///   provide native translations using positional `%N$@` / `%N$lld` iOS placeholders,
///   Unicode NFC-normalized.
/// - Once `ios/Vendor/AtumDesign` carries an exported key, the pinned export wins
///   (`text(_:locale:arguments:exported:)`).
/// - Hard ban: NEVER renders `"Chief of Staff"`, `"CoS"`, `"Private Chief of Staff"`,
///   or `"Private"` in any upgraded Team Space surface.
public enum CompanyBotProfilePendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        // C-01 / C-01b: Computed default bot name & fallback
        case defaultBotName
        case defaultBotNameFallback
        // C-02: Workspace creation step 2
        case createStepTitle
        case createStepHelper
        // C-03 / C-04: Composer placeholder & mention action
        case composerPlaceholder
        case askBotAction
        // C-05 / C-06 / C-07: Bot DM intro card
        case introRoleLine
        case introPrompt
        case introOpenBoardAction
        case introVisibilityLine
        // C-08: Existing-owner naming nudge card
        case namingNudgeTitle
        case namingNudgeBody
        case namingNudgeAction
        // C-09: Bot DM row state lines
        case stateSettingUp
        case statePaused
        case stateUnfunded
        case stateAttention
        case stateNotProvisioned
        // C-11: Leave-company notice (upgraded clients)
        case leaveCompanyNotice
        // C-12: Workspace theme settings
        case themeSectionTitle
        case themeFromLogoOption
        case themeResetAction
        case themeNeutralFallbackNote
        // C-13: `#general` welcome body (future companies)
        case generalWelcomeBody
        // C-14a: Portrait picker labels
        case portraitPickerLabel
        case portraitUploadAction
        case portraitRemoveAction
        // C-14b: Editor read-only model line
        case editorModelLabel
        case editorModelManagedByAtum
        // C-14c / C-14d / C-14e: Handle unavailability, 30-day cooldown, generic push
        case handleUnavailableDuringCreate
        case handleRenameCooldownSingular
        case handleRenameCooldownPlural
        case legacyWelcomePushFallback
        // Owner editor status, validation & CAS conflict notes
        case conflictRevisionReloaded
        case handleSuffixRequired
        case handlePendingNote
        case handleAvailable
        case handleUnavailable
        case handleReserved
        case handleInvalid

        public static let namespace = "src.matrix.company-bot-profile-copy.copies."
        public var exportKey: String { Self.namespace + rawValue }

        /// Positional argument kinds in order (`%1$@`, `%2$@`, `%2$lld`).
        public var argumentKinds: [ArgumentKind] {
            switch self {
            case .defaultBotName, .createStepHelper, .composerPlaceholder, .askBotAction,
                 .introRoleLine, .introPrompt, .introVisibilityLine,
                 .stateSettingUp, .statePaused, .stateUnfunded, .stateAttention, .stateNotProvisioned,
                 .handleUnavailableDuringCreate, .handleRenameCooldownSingular,
                 .legacyWelcomePushFallback,
                 .handlePendingNote, .handleAvailable, .handleUnavailable, .handleReserved:
                return [.text]
            case .leaveCompanyNotice, .generalWelcomeBody:
                return [.text, .text]
            case .handleRenameCooldownPlural:
                return [.text, .number]
            case .defaultBotNameFallback, .createStepTitle, .introOpenBoardAction,
                 .namingNudgeTitle, .namingNudgeBody, .namingNudgeAction,
                 .themeSectionTitle, .themeFromLogoOption, .themeResetAction, .themeNeutralFallbackNote,
                 .portraitPickerLabel, .portraitUploadAction, .portraitRemoveAction,
                 .editorModelLabel, .editorModelManagedByAtum,
                 .conflictRevisionReloaded, .handleSuffixRequired, .handleInvalid:
                return []
            }
        }
    }

    /// `%N$@` takes text, `%N$lld` takes a 64-bit integer.
    public enum ArgumentKind: Equatable, Sendable {
        case text
        case number
    }

    public enum Argument: Equatable, Sendable {
        case text(String)
        case number(Int64)
    }

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "CompanyBotProfilePendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()

    public static func raw(_ key: Key, locale: String) -> String {
        let code = normalized(locale)
        return (tables[code]?[key] ?? tables["en"]?[key] ?? key.rawValue).precomposedStringWithCanonicalMapping
    }

    public static func text(_ key: Key, locale: String, arguments: [Argument] = []) -> String {
        format(raw(key, locale: locale), arguments: arguments)
    }

    /// Pinned-export-wins lookup: callers pass a closure backed by `AtumCopy`
    /// that returns non-empty only when the vendor bundle exports `key.exportKey`.
    public static func text(_ key: Key, locale: String, arguments: [Argument] = [],
                            exported: (_ exportKey: String, _ arguments: [Argument]) -> String?) -> String {
        if let value = exported(key.exportKey, arguments), !value.isEmpty {
            return value.precomposedStringWithCanonicalMapping
        }
        return text(key, locale: locale, arguments: arguments)
    }

    /// Locale spellings onto the five tables (`zh_TW`, `zh-Hant-HK` → `zh-Hant`;
    /// `zh-Hans`, `zh-CN` → `zh`; `vi-VN` → `vi`).
    public static func normalized(_ locale: String) -> String {
        let code = locale.lowercased().replacingOccurrences(of: "_", with: "-")
        if code.hasPrefix("zh-hant") || code.hasPrefix("zh-tw") || code.hasPrefix("zh-hk") || code.hasPrefix("zh-mo") {
            return "zh-Hant"
        }
        return String(code.prefix(2))
    }

    /// Single-pass positional formatter: `%N$@` fills text, `%N$lld` fills Int64,
    /// `%%` emits `%`. Substituted values are never re-scanned as format tokens.
    public static func format(_ template: String, arguments: [Argument]) -> String {
        guard template.contains("%") else { return template }
        let scalars = Array(template.unicodeScalars)
        var output = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            guard scalar == "%", index + 1 < scalars.count else {
                output.append(scalar)
                index += 1
                continue
            }
            if scalars[index + 1] == "%" {
                output.append("%")
                index += 2
                continue
            }
            var cursor = index + 1
            var position = 0
            while cursor < scalars.count, ("0"..."9").contains(scalars[cursor]), position < 1_000 {
                position = position * 10 + Int(scalars[cursor].value - 0x30)
                cursor += 1
            }
            guard cursor > index + 1, position >= 1, cursor < scalars.count, scalars[cursor] == "$" else {
                output.append(scalar)
                index += 1
                continue
            }
            cursor += 1
            let rest = scalars[cursor...]
            let argument = arguments.indices.contains(position - 1) ? arguments[position - 1] : nil
            if rest.starts(with: "@".unicodeScalars), case let .text(value)? = argument {
                output.append(contentsOf: value.unicodeScalars)
                index = cursor + 1
            } else if rest.starts(with: "lld".unicodeScalars), case let .number(value)? = argument {
                output.append(contentsOf: String(value).unicodeScalars)
                index = cursor + 3
            } else {
                output.append(scalar)
                index += 1
            }
        }
        return String(output)
    }

    /// Hard-banned legacy terms per `copy-teamspace-named-bot-20261210.md` and Plan §0 D2.
    public static let forbiddenTerms: [String: [String]] = [
        "en": ["chief of staff", "cos", "private chief of staff", "private"],
        "vi": ["chief of staff", "cos", "private chief of staff", "private", "trợ lý điều hành"],
        "ja": ["chief of staff", "cos", "private", "プライベート", "チーフオブスタッフ", "幕僚長"],
        "zh": ["chief of staff", "cos", "private", "幕僚长", "参谋长", "私人"],
        "zh-Hant": ["chief of staff", "cos", "private", "幕僚長", "參謀長", "私人"],
    ]

    /// Returns any hard-banned legacy terms present in `text` for `locale`.
    public static func forbiddenTerms(in text: String, locale: String) -> [String] {
        let table = normalized(locale)
        let folded = text.lowercased()
        return (forbiddenTerms[table] ?? []).filter { term in
            let isLatinWord = term.unicodeScalars.allSatisfy { $0.value < 0x0250 }
            guard isLatinWord else { return folded.contains(term) }
            var searchRange = folded.startIndex..<folded.endIndex
            while let found = folded.range(of: term, range: searchRange) {
                let before = found.lowerBound == folded.startIndex ? nil : folded[folded.index(before: found.lowerBound)]
                let after = found.upperBound == folded.endIndex ? nil : folded[found.upperBound]
                if !(before?.isLetter ?? false) && !(after?.isLetter ?? false) { return true }
                searchRange = found.upperBound..<folded.endIndex
            }
            return false
        }
    }
}
