import Foundation

/// Words for the one-tap Work consent card, the fallback line's Allow and the
/// Settings › Connections master switch (`REQ-WORK-CONSENT-UX-01` Slice 3B,
/// blueprint §2.3 Flow 2 and Flow 3).
///
/// PENDING-COPY: none of these keys is in the pinned design export yet. Each
/// key is the proposed export key; the app reads the export first, so the
/// next re-pin replaces a value with no wording change. Sources:
/// - en: the blueprint's copy, verbatim.
/// - vi, ja, zh and zh-Hant: written on the phone with the export's own terms
///   ("Gói AI", "việc định kỳ", "定期タスク", "定时任务", "排程任務"), pending
///   desktop's translation. Where the English "Allow once" means "one tap and
///   it is done", the translations say "Allow" so it never reads as a one-off.
/// Not now and Try again stay the export's (`mobilePhoneCopy.notNow`,
/// `connections.progress.tryAgain`). `%1$@` is the plan's product name.
public enum WorkConsentPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        /// scope `all`.
        case titleAll
        /// scope `scheduled`.
        case titleScheduled
        /// scope `plan_paused`: "Use {Plan} with your assistants again?"
        case titlePlanPaused
        /// trigger `routine`.
        case bodyRoutine
        /// trigger `chat`.
        case bodyChat
        case allowAndContinue
        /// VoiceOver's value while the write is in flight.
        case allowing
        case allowed
        case allowFailed
        /// The fallback line's inline action.
        case allowOnce
        /// The fallback line's brief confirmation.
        case allowedShort
        case settingsTitle
        case settingsSubtitle
        case settingsReadFailed
        /// A plan the owner paused while the master switch is on.
        case resume

        public static let namespace = "src.matrix.work-consent-copy.COPY."
        public var exportKey: String { Self.namespace + rawValue }

        /// Keys that name the plan.
        public var takesPlan: Bool {
            self == .titlePlanPaused || self == .bodyRoutine || self == .bodyChat
        }
    }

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

    /// The card's question for a prompt's scope.
    public static func titleKey(_ prompt: WorkConsentPrompt) -> Key {
        switch prompt.scope {
        case .all: .titleAll
        case .scheduled: .titleScheduled
        case .planPaused: .titlePlanPaused
        }
    }

    /// The card's line for what tried to use the plan.
    public static func bodyKey(_ prompt: WorkConsentPrompt) -> Key {
        switch prompt.trigger {
        case .routine: .bodyRoutine
        case .chat: .bodyChat
        }
    }

    static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "WorkConsentPendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()
}

/// One Allow write's progress, shared by the card and the fallback line's
/// Allow: a tap starts a write only from idle or after a failure, so a double
/// tap or a tap during the confirmation never sends a second write; a failure
/// stays actionable and is never shown as success.
public enum WorkConsentAllowPhase: Equatable, Sendable {
    case idle, saving, allowed, failed

    /// How long the confirmation stays before the card leaves (blueprint: 1.6 s).
    public static let confirmationBeat: Duration = .milliseconds(1_600)

    public var acceptsTap: Bool { self == .idle || self == .failed }

    /// Starts a write; false when one is in flight or already confirmed.
    public mutating func begin() -> Bool {
        guard acceptsTap else { return false }
        self = .saving
        return true
    }

    /// The server's answer to the write in flight; ignored otherwise.
    public mutating func finish(allowed: Bool) {
        guard self == .saving else { return }
        self = allowed ? .allowed : .failed
    }
}
