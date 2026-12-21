import Foundation

/// REQ-AGENT-INCOGNITO-01 (`atum.chat-memory/1`) C2b: "Pause memory for this
/// chat", Neon's locked five-locale copy (`copy-chat-memory-v1-20261213.md`,
/// 2026-12-13) verbatim: 115 keys, 575 strings, NFC. Desktop C1 exports the
/// same keys under `src.matrix.chat-memory-copy.copies.*`; once
/// `ios/Vendor/AtumDesign` carries a key, the pinned value wins
/// (`text(_:locale:exported:)`). Nothing here is hand-edited into the vendor
/// bundle.
///
/// Only `stateOffResumedSubtitle` takes an argument: `%1$@`, the localized
/// resume time. `format(_:arguments:)` fills positional `%N$@` / `%N$lld`
/// tokens in one pass, so an argument is never re-read as a token.
public enum ChatMemoryPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        // Section 1: entry point, menu actions, toggle and accessibility labels.
        case featureTitle
        case featureFullTitle
        case menuPauseAction
        case menuResumeAction
        case menuViewStatusAction
        case detailsSectionTitle
        case detailsToggleTitle
        case detailsToggleSubtitleOff
        case detailsToggleSubtitleOn
        case detailsLearnMoreAction
        case toggleAccessibilityLabel
        case toggleAccessibilityHintOff
        case toggleAccessibilityHintOn
        case badgeAccessibilityLabel
        // Section 2: active badge and all seven display states.
        case badgeActive
        case badgeTurningOn
        case badgeTurningOff
        case badgeStatusUnknown
        case badgeNotEnforced
        case stateUnknownTitle
        case stateUnknownSubtitle
        case stateOffTitle
        case stateOffSubtitle
        case stateOffResumedSubtitle
        case stateTurningOnTitle
        case stateTurningOnSubtitle
        case stateOnTitle
        case stateOnSubtitle
        case stateTurningOffTitle
        case stateTurningOffSubtitle
        case stateRefusedTitle
        case stateRefusedSubtitle
        case stateIneligibleTitle
        case stateIneligibleSubtitle
        // Section 3: knowledge-base status line.
        case kbStatusReconciling
        case kbStatusReconcilingDetail
        case kbStatusPurged
        case kbStatusPurgedDetail
        case kbStatusReconcilingAccessibility
        case kbStatusPurgedAccessibility
        // Section 4: turn-on, turn-off and how-it-works sheets.
        case turnOnTitle
        case turnOnSubtitle
        case turnOnBulletNotSaved
        case turnOnBulletExistingKnowledge
        case turnOnBulletKnowledgeBaseRemoved
        case turnOnBulletChatsAndThreads
        case turnOnBulletFilesAndTasks
        case turnOnBulletWaitForConfirmation
        case turnOnConfirmAction
        case turnOnConfirmingAction
        case turnOnCancelAction
        case turnOffTitle
        case turnOffWarning
        case turnOffBulletStartsAgain
        case turnOffBulletThreads
        case turnOffConfirmAction
        case turnOffConfirmingAction
        case turnOffCancelAction
        case infoTitle
        case infoSectionWhenOnHeading
        case infoBulletNoNewMemory
        case infoBulletStillKnows
        case infoBulletKbRemoved
        case infoSectionWhatStaysHeading
        case infoBulletTranscriptStays
        case infoBulletEarlierMemoriesStay
        case infoBulletFilesTasksSaved
        case infoSectionTimingHeading
        case infoBulletWholeChatThreads
        case infoBulletWaitOn
        case infoBulletResumeBoundary
        case infoCloseAction
        // Section 5: composer hold and send-authority guard (§9.2).
        case composerHoldTurningOn
        case composerHoldTurningOff
        case composerCheckingStatus
        case sendHeldDraftKeptNote
        case sendHeldChangedPausedAgainTitle
        case sendHeldChangedPausedAgainBody
        case sendHeldNoLongerPausedTitle
        case sendHeldNoLongerPausedBody
        case sendHeldResumingTitle
        case sendHeldResumingBody
        case sendHeldCapabilityLostTitle
        case sendHeldCapabilityLostBody
        case sendHeldUnknownTitle
        case sendHeldUnknownBody
        case sendHeldIneligibleTitle
        case sendHeldIneligibleBody
        case sendHeldActionConfirmSendPaused
        case sendHeldActionSendUnpaused
        case sendHeldActionPauseAgain
        case sendHeldActionRetryCheck
        case sendHeldActionCancel
        case sendStaleResendNotice
        // Section 6: ineligible reasons, errors and confirmations.
        case ineligibleNoVerifiedBinding
        case ineligibleCompanyCosRoom
        case ineligibleCompanyRoom
        case ineligibleNotPersonalAssistantRoom
        case ineligibleRoomTombstoned
        case ineligibleControlsRoom
        case ineligibleNotJoined
        case ineligibleFallback
        case errorInvalid
        case errorUnauthorized
        case errorNotOwnerRoom
        case errorGenerationConflict
        case errorEnforcementUnavailable
        case errorIneligible
        case errorUnavailable
        case errorNetworkUnknown
        case errorSignInAgainAction
        case errorRefreshStatusAction
        case toastPausedConfirmed
        case toastResumedConfirmed
        case toastStillApplying

        public static let namespace = "src.matrix.chat-memory-copy.copies."
        public var exportKey: String { Self.namespace + rawValue }

        /// The positional arguments the key takes, in order.
        public var argumentKinds: [ArgumentKind] {
            self == .stateOffResumedSubtitle ? [.text] : []
        }
    }

    /// `%N$@` takes text, `%N$lld` a number (AtumCopy's `.text` / `.number`).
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
        named: "ChatMemoryPendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()

    /// The pending value in `locale` (any spelling; English for a locale
    /// without a table). Arguments stay as tokens; see `format`.
    public static func template(_ key: Key, locale: String) -> String {
        tables[normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
    }

    /// The pending value with its arguments filled.
    public static func text(_ key: Key, locale: String, arguments: [Argument] = []) -> String {
        format(template(key, locale: locale), arguments: arguments)
    }

    /// The export's value when it carries the key (`exported` is asked only
    /// for the export key and should check `AtumCopy.contains`), else the
    /// pending one.
    public static func text(_ key: Key, locale: String, arguments: [Argument] = [],
                            exported: (_ exportKey: String, _ arguments: [Argument]) -> String?) -> String {
        if let value = exported(key.exportKey, arguments), !value.isEmpty { return value }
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

    /// One pass over `template`: `%N$@` takes argument N as text, `%N$lld`
    /// as a number, `%%` is a percent sign. A token without its argument, or
    /// of the wrong kind, is left as written, so a bad call is visible rather
    /// than silently empty. Filled values are never scanned again.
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

    /// §12 forbidden words per locale, from the lock's audit row (§7.4).
    /// English and Vietnamese match whole words; Japanese and Chinese match
    /// anywhere. "please" is house style for English, not §12.
    public static let forbiddenTerms: [String: [String]] = [
        "en": ["incognito", "private", "secret", "hidden", "off the record", "leaves no trace",
               "disappears", "not stored", "encrypted"],
        "vi": ["ẩn danh", "riêng tư", "bí mật", "ẩn", "dấu vết", "biến mất", "mã hóa"],
        "ja": ["シークレット", "プライベート", "秘密", "非公開", "非表示", "オフレコ", "痕跡", "消える", "暗号化"],
        "zh": ["无痕", "隐身", "隐私", "私密", "秘密", "保密", "隐藏", "痕迹", "消失", "加密"],
        "zh-Hant": ["無痕", "隱身", "隱私", "私密", "秘密", "保密", "隱藏", "痕跡", "消失", "加密"],
    ]

    /// The forbidden terms `text` contains for `locale`.
    public static func forbiddenTerms(in text: String, locale: String) -> [String] {
        let table = normalized(locale)
        let wholeWords = table == "en" || table == "vi"
        let folded = text.lowercased()
        return (forbiddenTerms[table] ?? []).filter { term in
            guard wholeWords else { return folded.contains(term) }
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
