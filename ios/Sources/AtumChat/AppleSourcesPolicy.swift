import Foundation

// Per-account, per-device Apple source switches on this iPhone (plan §2.6,
// §2.7, §7.2 P1-4/P1-5, audit F4 §3.1). Every switch starts off, for new and
// existing accounts. "Not now" on the contextual card hides that card for 30
// days; the Settings row still works and turning it on there clears the
// suppression. Only a foreground turn typed or spoken on this phone may show
// the card or the OS dialog (the Mac's prompt authority, `remote.ts:26-31`).
// Third-party AI consent (`AIProviderConsentPolicy`) is a prerequisite, not
// a replacement. The app's `AppleSourcesState` persists this value per
// account and device and calls `purge()` on sign-out and account deletion.

/// The OS authorization, projected from `EKAuthorizationStatus` and
/// `CNAuthorizationStatus` by the app.
public enum AppleSourceAuthorization: String, Codable, Hashable, Sendable {
    case notDetermined
    case fullAccess
    /// Contacts' iOS 18+ limited access: search sees only what was shared.
    case limited
    case denied
    case restricted

    /// Reads may run under this grant.
    public var permitsAccess: Bool { self == .fullAccess || self == .limited }
}

/// One Settings row's state.
public enum AppleSourceUIState: String, Codable, Hashable, Sendable {
    case off
    case on
    case needsPermission
    case limited
    case restricted

    /// The gate's answer for a request that needs this source; nil means ready.
    public var gateStatus: AppleDeviceStatus? {
        switch self {
        case .on, .limited: nil
        case .off: .sourceOff
        case .needsPermission, .restricted: .needsPermission
        }
    }
}

/// What the phone may show when a turn needs a source that is not ready.
public enum AppleContextualPrompt: Hashable, Sendable {
    /// The source is ready; nothing to ask.
    case notNeeded
    /// The contextual card (Allow / Not now); Allow turns the row on and then
    /// shows the OS dialog.
    case consentCard
    /// The row is on and iOS has not asked yet: show the OS dialog.
    case osPermission
    /// iOS denied access: the card's denied state, which opens Settings.
    case openSettings
    /// Third-party AI consent comes first.
    case aiConsentFirst
    /// Nothing may show; the platform gets the plain status.
    case none(Reason)

    public enum Reason: String, Hashable, Sendable {
        /// Not a foreground turn typed on this phone.
        case noPromptAuthority = "no_prompt_authority"
        /// "Not now" within the last 30 days.
        case notNowSuppressed = "not_now_suppressed"
        /// Screen Time or device management blocks the source.
        case restricted
    }
}

public struct AppleSourcesPolicy: Codable, Hashable, Sendable {
    public static let notNowSuppression: TimeInterval = 30 * 86_400

    public private(set) var accountID: String
    public private(set) var deviceID: String
    /// The person's switches; a missing source is off.
    public private(set) var switches: [AppleSource: Bool]
    /// Per source, the end of the "Not now" suppression.
    public private(set) var notNowUntil: [AppleSource: Date]

    public init(accountID: String, deviceID: String) {
        self.accountID = accountID
        self.deviceID = deviceID
        switches = [:]
        notNowUntil = [:]
    }

    public func isOn(_ source: AppleSource) -> Bool {
        switches[source] ?? false
    }

    /// The Settings row's switch. Turning a source on clears its "Not now".
    public mutating func setSwitch(_ source: AppleSource, on: Bool) {
        switches[source] = on
        if on { notNowUntil[source] = nil }
    }

    /// "Not now" on the contextual card: the switch stays off.
    public mutating func recordNotNow(_ source: AppleSource, now: Date) {
        notNowUntil[source] = now.addingTimeInterval(Self.notNowSuppression)
    }

    public func isSuppressed(_ source: AppleSource, now: Date) -> Bool {
        guard let until = notNowUntil[source] else { return false }
        return now < until
    }

    /// The switch combined with the OS grant. An off switch reads `off`
    /// whatever iOS says; the OS state shows once the person turns it on.
    public func uiState(_ source: AppleSource, authorization: AppleSourceAuthorization) -> AppleSourceUIState {
        guard isOn(source) else { return .off }
        switch authorization {
        case .fullAccess: return .on
        case .limited: return .limited
        case .notDetermined, .denied: return .needsPermission
        case .restricted: return .restricted
        }
    }

    /// Every source's state, for the gate's facts.
    public func uiStates(authorizations: [AppleSource: AppleSourceAuthorization]) -> [AppleSource: AppleSourceUIState] {
        Dictionary(uniqueKeysWithValues: AppleSource.allCases.map {
            ($0, uiState($0, authorization: authorizations[$0] ?? .notDetermined))
        })
    }

    /// The `apple` list of the origin hint: sources that are on and
    /// authorized, in canonical order. Empty when every source is off, and
    /// always empty while third-party AI consent is off, whatever the
    /// switches say; the hint is still sent (`apple_capable: true, apple: []`,
    /// P1-4) so the phone can show the consent prerequisite.
    public func capableSources(authorizations: [AppleSource: AppleSourceAuthorization],
                               aiConsentGranted: Bool) -> [AppleSource] {
        guard aiConsentGranted else { return [] }
        return AppleSource.allCases.filter { isOn($0) && (authorizations[$0] ?? .notDetermined).permitsAccess }
    }

    /// The origin hint for one owner turn sent from this phone.
    public func originHint(roomID: String, eventID: String, nonce: String,
                           authorizations: [AppleSource: AppleSourceAuthorization], aiConsentGranted: Bool,
                           foreground: Bool = true) -> AppleOriginHint {
        AppleOriginHint(roomID: roomID, eventID: eventID, deviceID: deviceID, nonce: nonce,
                        sources: capableSources(authorizations: authorizations, aiConsentGranted: aiConsentGranted),
                        foreground: foreground)
    }

    /// Whether the card or the OS dialog may show for this turn.
    /// `turnTypedOnThisPhone` comes from `OwnSendLog.contains`. A source is
    /// `notNeeded` only when it is ready *and* third-party AI consent is on:
    /// an enabled, authorized source never reads as ready while consent is
    /// off or withdrawn.
    public func contextualPrompt(for source: AppleSource, authorization: AppleSourceAuthorization,
                                 turnTypedOnThisPhone: Bool, sceneIsActive: Bool, aiConsentGranted: Bool,
                                 now: Date) -> AppleContextualPrompt {
        if aiConsentGranted, uiState(source, authorization: authorization).gateStatus == nil { return .notNeeded }
        guard turnTypedOnThisPhone, sceneIsActive else { return .none(.noPromptAuthority) }
        if authorization == .restricted { return .none(.restricted) }
        guard aiConsentGranted else { return .aiConsentFirst }
        guard isOn(source) else {
            return isSuppressed(source, now: now) ? .none(.notNowSuppressed) : .consentCard
        }
        return authorization == .notDetermined ? .osPermission : .openSettings
    }

    /// Sign-out or account deletion: back to every switch off, no "Not now".
    public mutating func purge() {
        switches.removeAll()
        notNowUntil.removeAll()
    }
}

/// Runtime enablement gate for Apple Calendar/Reminders/Contacts on iPhone.
/// - In Debug builds, `-AtumAppleSourcesBridge YES` enables the bridge directly
///   for F4 live proof and UI tests.
/// - In Release builds, strictly `false` by default (frozen App Store and public
///   builds stay untouched); enabled only when BOTH the archive-only Info.plist
///   flag `AtumAppleSourcesInternal == YES` AND live account `betaFeatures == true`.
public enum AppleSourcesGatePolicy {
    public static func isEnabled(
        isDebugBuild: Bool,
        debugLaunchEnabled: Bool,
        internalBuildFlag: Bool,
        betaFeaturesEnabled: Bool
    ) -> Bool {
        if isDebugBuild && debugLaunchEnabled { return true }
        return internalBuildFlag && betaFeaturesEnabled
    }

    /// Parses Info.plist `AtumAppleSourcesInternal` (`$(ATUM_IOS_APPLE_SOURCES_INTERNAL)`).
    /// Only explicit YES, true or 1 opts in; unset, empty, `"NO"`,
    /// or unresolved Xcode variable strings evaluate to `false`.
    public static func parseInternalBuildFlag(_ rawValue: Any?) -> Bool {
        if let number = rawValue as? NSNumber { return number == 1 }
        if let string = rawValue as? String {
            return ["YES", "TRUE", "1"].contains(string.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
        }
        return false
    }
}

/// Foreground Matrix token-renewal deferral while an Apple prompt sheet or
/// in-flight Apple bridge request is active (P0 #2). Defers renewal up to a
/// hard safety floor before actual token expiry so auth never expires silently.
public enum AppleSessionRenewalPolicy {
    /// Minimum margin before token expiry where renewal can no longer be deferred.
    public static let hardSafetyFloorSeconds: TimeInterval = 10
    /// Re-check cadence while deferring renewal for active Apple UI/requests.
    public static let deferralPollSeconds: TimeInterval = 2

    public static func deferralWaitSeconds(
        hasActiveAppleWork: Bool,
        sessionInvalid: Bool,
        expiresAt: Date,
        now: Date
    ) -> TimeInterval? {
        guard hasActiveAppleWork, !sessionInvalid else { return nil }
        let remaining = expiresAt.timeIntervalSince(now)
        guard remaining.isFinite, remaining > hardSafetyFloorSeconds else { return nil }
        return min(deferralPollSeconds, remaining - hardSafetyFloorSeconds)
    }
}
