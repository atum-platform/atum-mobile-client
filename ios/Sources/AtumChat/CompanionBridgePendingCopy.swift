import Foundation

/// Words for the iPhone's Mac companion bridges (`REQ-NF4B-COMPANION-BRIDGES-01`,
/// Decision B4): the model picker card and connect sheet, the routines card,
/// the Mac-action card in chat and the calm post-first-win card.
///
/// PENDING-COPY: none of these keys is in the pinned design export yet. Each
/// key is the proposed export key; the app reads the export first
/// (`CompanionBridgeText`), so the next re-pin replaces a value with no
/// wording change. Sources (copy locked by Neon, 2026-12-08,
/// `copy-nf4b-mobile-companion-bridges-20261208.md` §3):
/// - en and vi: locked, verbatim.
/// - ja, zh and zh-Hant: Neon's provisional translations, verbatim, pending
///   desktop's translation.
/// Not now and Copied stay the export's (`mobilePhoneCopy.notNow`,
/// `desktop.common.copied`). `%1$@` is the plan's product name.
public enum CompanionBridgePendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        case sendMacLink
        case copyLink
        case copiedToast
        case shareSubject
        case shareMessage
        case a11ySendMacLinkLabel
        case a11ySendMacLinkHint
        case a11yCopyLinkLabel
        case modelPickerTitle
        case modelPickerBody
        /// The connect sheet's line: "Connect {Plan} in Atum on your Mac…".
        case modelPickerPlanBody
        case routinesTitle
        case routinesBody
        case workActionTitle
        case workActionBody
        case firstWinTitle
        case firstWinBody

        public static let namespace = "src.matrix.mobile-copy.mobilePhoneCopy.companionBridge."
        public var exportKey: String { Self.namespace + rawValue }

        /// Keys that name the plan.
        public var takesPlan: Bool { self == .modelPickerPlanBody }
    }

    /// Where the Mac app is downloaded; never localized.
    public static let downloadURL = URL(string: "https://atumplatform.com/download")!

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    /// The value in `locale` (English for a locale without a table), with
    /// `plan` in place of `%1$@`.
    public static func text(_ key: Key, locale: String, plan: String? = nil) -> String {
        let template = tables[PhoneApprovalPendingCopy.normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
        return fill(template, plan: plan)
    }

    /// `%1$@` replaced by `plan`, for a pinned export value too.
    public static func fill(_ template: String, plan: String?) -> String {
        guard let plan else { return template }
        return template.replacingOccurrences(of: "%1$@", with: plan)
    }

    static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "CompanionBridgePendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()
}
