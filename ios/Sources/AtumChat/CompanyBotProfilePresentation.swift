import Foundation

/// Pure presentation, display resolution, owner-editor validation, and preset
/// portrait helpers for `REQ-TEAMSPACE-SLACK-UX-NAMED-BOT-01` (Wave M2a).
///
/// Pure Foundation only (no SDK, SwiftUI, or UIKit dependencies).
public enum CompanyBotProfilePresentation {
    /// Frozen legacy protocol fallback token (Plan §0 D4), used ONLY when a caller
    /// explicitly enables `fallbackToChiefOfStaffWhenUnavailable` for legacy/unupgraded
    /// protocol compatibility.
    public static let legacyProtocolFallbackName = "Chief of Staff"

    // MARK: - Effective Display Resolution

    /// Resolves the effective display name to render for a Team Space company bot:
    /// 1. Server-supplied `profileDisplayName` when non-empty.
    /// 2. When unavailable and `fallbackToChiefOfStaffWhenUnavailable == true`,
    ///    returns `"Chief of Staff"` (legacy protocol fallback).
    /// 3. Otherwise computes the localized `C-01` default (`{company} Assistant` /
    ///    `Trợ lý {company}` / locale equivalent) iff it passes the 40-char personal
    ///    name rule (`AssistantNameCheck`), else `C-01b` (`Assistant` / `Trợ lý`).
    public static func effectiveName(
        profileDisplayName: String?,
        companyName: String? = nil,
        locale: String = "en",
        fallbackToChiefOfStaffWhenUnavailable: Bool = false,
        exported: (_ exportKey: String, _ arguments: [CompanyBotProfilePendingCopy.Argument]) -> String? = { _, _ in nil }
    ) -> String {
        if let profileDisplayName {
            let trimmed = profileDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed.precomposedStringWithCanonicalMapping
            }
        }
        if fallbackToChiefOfStaffWhenUnavailable {
            return legacyProtocolFallbackName
        }
        return computedDefaultName(companyName: companyName, locale: locale, exported: exported)
    }

    /// Computes `C-01` (`{company} Assistant`) when it passes the 40-char personal
    /// assistant name rule, otherwise `C-01b` (`Assistant`). Never stored on unnamed bots.
    public static func computedDefaultName(
        companyName: String?,
        locale: String = "en",
        exported: (_ exportKey: String, _ arguments: [CompanyBotProfilePendingCopy.Argument]) -> String? = { _, _ in nil }
    ) -> String {
        if let companyName {
            let trimmedCompany = AssistantNameCheck.normalized(companyName)
            if !trimmedCompany.isEmpty {
                let candidate = CompanyBotProfilePendingCopy.text(
                    .defaultBotName,
                    locale: locale,
                    arguments: [.text(trimmedCompany)],
                    exported: exported
                )
                if AssistantNameCheck.problem(candidate, others: []) == nil,
                   !candidate.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
                    return candidate.precomposedStringWithCanonicalMapping
                }
            }
        }
        return CompanyBotProfilePendingCopy.text(
            .defaultBotNameFallback,
            locale: locale,
            exported: exported
        ).precomposedStringWithCanonicalMapping
    }

    /// Normalizes a bot handle into `@<handle>` for display, or `nil` when absent/invalid.
    public static func effectiveHandle(_ rawHandle: String?) -> String? {
        guard let rawHandle else { return nil }
        switch validateHandleInput(rawHandle) {
        case let .valid(_, displayHandle):
            return displayHandle
        case .invalid:
            return nil
        }
    }

    /// Canonical mention token for the company bot: `@<handle>` when a valid
    /// `@*_bot` handle is available, otherwise `@<effectiveName>`.
    public static func mentionToken(handle: String?, effectiveName: String) -> String {
        if let displayHandle = effectiveHandle(handle) {
            return displayHandle
        }
        let cleaned = effectiveName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "@" }
        return cleaned.hasPrefix("@") ? cleaned : "@" + cleaned
    }

    // MARK: - Owner Editor Validation

    public enum DisplayNameProblem: Equatable, Sendable {
        case empty
        case tooLong
        case reserved
        case checkMark
        case controlCharacters
    }

    public enum DisplayNameValidation: Equatable, Sendable {
        case valid(normalized: String)
        case invalid(DisplayNameProblem)
    }

    /// Validates an owner-entered display name against the 40-char personal bot
    /// naming rule (`0192`, `AssistantNameCheck`).
    public static func validateDisplayName(
        _ raw: String,
        existingApps: [String] = []
    ) -> DisplayNameValidation {
        if raw.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            return .invalid(.controlCharacters)
        }
        let normalized = AssistantNameCheck.normalized(raw)
        if let problem = AssistantNameCheck.problem(normalized, others: [], apps: existingApps) {
            switch problem {
            case .empty: return .invalid(.empty)
            case .tooLong: return .invalid(.tooLong)
            case .reserved, .duplicate: return .invalid(.reserved)
            case .checkMark: return .invalid(.checkMark)
            }
        }
        return .valid(normalized: normalized)
    }

    /// Plan §4.1: if an existing legacy display name exceeds 40 chars and the owner
    /// did not change the name field (e.g., saving only an avatar or instructions),
    /// the editor omits `displayName` instead of blocking the save.
    public static func shouldOmitUnchangedLegacyName(currentDisplayName: String, draftDisplayName: String) -> Bool {
        currentDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
            == draftDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public enum HandleProblem: Equatable, Sendable {
        case empty
        case missingBotSuffix
        case tooShort
        case tooLong
        case invalidCharacters
    }

    public enum HandleValidation: Equatable, Sendable {
        case valid(normalizedHandle: String, displayHandle: String)
        case invalid(HandleProblem)
    }

    /// Strict client-side validation for `@*_bot` / `*_bot` company bot handles
    /// matching `spec/company-bot-profile/v1/contract.json` (`bot_handle_input`).
    public static func validateHandleInput(_ raw: String) -> HandleValidation {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .invalid(.empty) }

        let withoutAt: String
        if trimmed.hasPrefix("@") {
            withoutAt = String(trimmed.dropFirst())
            // Only one leading `@` is valid; `@@foo_bot` is invalid.
            if withoutAt.hasPrefix("@") { return .invalid(.invalidCharacters) }
        } else {
            withoutAt = trimmed
        }

        guard !withoutAt.isEmpty else { return .invalid(.empty) }

        // ASCII-only lowercasing so non-ASCII letters never silently fold.
        let lowered = String(String.UnicodeScalarView(withoutAt.unicodeScalars.map { scalar in
            ("A"..."Z").contains(scalar) ? Unicode.Scalar(scalar.value + 32)! : scalar
        }))

        let scalars = Array(lowered.unicodeScalars)
        guard let first = scalars.first, ("a"..."z").contains(first) else {
            return .invalid(.invalidCharacters)
        }
        guard scalars.dropFirst().allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" }) else {
            return .invalid(.invalidCharacters)
        }
        if scalars.count > 32 {
            return .invalid(.tooLong)
        }
        guard lowered.hasSuffix(AgentHandleRules.botSuffix) else {
            return .invalid(.missingBotSuffix)
        }
        if scalars.count < 5 {
            return .invalid(.tooShort)
        }
        return .valid(normalizedHandle: lowered, displayHandle: "@" + lowered)
    }

    // MARK: - 30-Day Handle Cooldown Formatting

    /// Converts `retryAfterSeconds` (`PT429 rename_too_soon`) into whole days
    /// rounded up (minimum 1 day, matching the 30-day rule).
    public static func cooldownDays(fromRetryAfterSeconds seconds: Int) -> Int {
        guard seconds > 0 else { return 1 }
        return max(1, (seconds + 86_399) / 86_400)
    }

    /// Formats `C-14d` handle rename cooldown copy for 1 day (singular) or N days (plural).
    public static func formatRenameCooldown(
        botName: String,
        retryAfterSeconds: Int,
        locale: String = "en",
        exported: (_ exportKey: String, _ arguments: [CompanyBotProfilePendingCopy.Argument]) -> String? = { _, _ in nil }
    ) -> String {
        let days = cooldownDays(fromRetryAfterSeconds: retryAfterSeconds)
        if days == 1 {
            return CompanyBotProfilePendingCopy.text(
                .handleRenameCooldownSingular,
                locale: locale,
                arguments: [.text(botName)],
                exported: exported
            )
        }
        return CompanyBotProfilePendingCopy.text(
            .handleRenameCooldownPlural,
            locale: locale,
            arguments: [.text(botName), .number(Int64(days))],
            exported: exported
        )
    }

    // MARK: - Preset Portraits (Plan §3.5)

    /// Descriptor for one of the 8 bundled illustrated portraits (`pack: 1`, fixed order).
    public struct PresetPortrait: Equatable, Hashable, Identifiable, Sendable {
        public let index: Int
        public let id: String
        public let assetName: String

        public init(index: Int, id: String, assetName: String) {
            self.index = index
            self.id = id
            self.assetName = assetName
        }
    }

    public static let presetPackVersion = 1

    /// Fixed-order manifest of the 8 default illustrated company bot portraits.
    public static let presetPortraits: [PresetPortrait] = [
        PresetPortrait(index: 0, id: "preset-01", assetName: "company-bot-portrait-01"),
        PresetPortrait(index: 1, id: "preset-02", assetName: "company-bot-portrait-02"),
        PresetPortrait(index: 2, id: "preset-03", assetName: "company-bot-portrait-03"),
        PresetPortrait(index: 3, id: "preset-04", assetName: "company-bot-portrait-04"),
        PresetPortrait(index: 4, id: "preset-05", assetName: "company-bot-portrait-05"),
        PresetPortrait(index: 5, id: "preset-06", assetName: "company-bot-portrait-06"),
        PresetPortrait(index: 6, id: "preset-07", assetName: "company-bot-portrait-07"),
        PresetPortrait(index: 7, id: "preset-08", assetName: "company-bot-portrait-08"),
    ]

    /// Deterministic default preset index per Plan §3.5:
    /// `parseInt(companyId[0..8], 16) mod 8`.
    /// Falls back to `0` if `companyID` does not begin with 8 hex digits.
    public static func defaultPresetIndex(forCompanyID companyID: String) -> Int {
        let prefix = String(companyID.prefix(8))
        guard prefix.count == 8, let value = UInt64(prefix, radix: 16) else {
            return 0
        }
        return Int(value % UInt64(presetPortraits.count))
    }

    public static func defaultPreset(forCompanyID companyID: String) -> PresetPortrait {
        presetPortraits[defaultPresetIndex(forCompanyID: companyID)]
    }
}
