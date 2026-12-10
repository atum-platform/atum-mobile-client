import AtumChat
import Foundation
import Security

/// Tri-state result of inspecting a bundled copy export's `<slug>TermsURL`
/// across all shipped locales.
/// - `absent`: no locale declares `<slug>TermsURL`, so non-first-party apps may
///   use a valid `https://` catalog legal URL.
/// - `valid(URL)`: every shipped locale declares a valid `https://`
///   `<slug>TermsURL` (holding the active locale's validated URL).
/// - `invalid`: `<slug>TermsURL` is present in at least one locale or contract
///   entry, incomplete across locales, or fails `AppOnboardingPolicy.validLegalURL`.
///   Always fails closed even when the catalog supplies a valid legal URL.
public enum AppCopyTermsState: Equatable, Sendable {
    case absent
    case valid(URL)
    case invalid
}

/// Typed consumer of the frozen `atum.mobile-native-api/1.3`,
/// `atum.app-bots/1.1`, and `atum.claims/2.1` phone surface.
public enum AppOnboardingPolicy {
    public static let callbackOrigin = "https://api.atumplatform.com"
    public static let callbackPathPrefix = "/atum/app-link/"

    /// The disclosure version the phone's one generic consent text covers. A
    /// catalog app on any other version keeps the continue-on-computer handoff
    /// until the phone ships a reader for it.
    public static let genericDisclosureVersion: Int64 = 1

    /// First-party catalog apps whose legal pages ship in the app's own copy export.
    public static let firstPartySlugs: Set<String> = ["moon", "andy"]

    public static func isFirstParty(_ slug: String) -> Bool {
        firstPartySlugs.contains(slug)
    }

    /// Strict `https://` validation for Terms/Privacy URLs using `Foundation.URL`.
    /// Rejects empty values, whitespace/control characters, non-`https` schemes,
    /// missing hosts, embedded credentials, and URL fragments.
    public static func validLegalURL(_ raw: String) -> URL? {
        guard (1...2_048).contains(raw.count),
              !raw.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0)
                      || CharacterSet.controlCharacters.contains($0)
              }),
              let url = URL(string: raw),
              url.absoluteString == raw,
              url.scheme == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil,
              url.password == nil,
              url.fragment == nil else {
            return nil
        }
        return url
    }

    /// Resolves the effective `https://` legal URL for an app using the same
    /// precedence as `AppOnboardingCopy`: validated copy-export `<slug>TermsURL`
    /// first, else catalog `legalURL` (`terms_url` then `privacy_url`).
    /// Any malformed catalog legal URL or `.invalid` copy state fails closed (`nil`).
    public static func resolvedLegalURL(for app: AppDescriptor, copyTerms: AppCopyTermsState = .absent) -> URL? {
        guard !app.hasMalformedLegalURL else { return nil }
        switch copyTerms {
        case .invalid:
            return nil
        case .valid(let url):
            return validLegalURL(url.absoluteString)
        case .absent:
            return app.legalURL.flatMap { validLegalURL($0.absoluteString) }
        }
    }

    /// Non-first-party catalog apps must declare a valid `https://` Terms or
    /// Privacy URL via the copy export (`<slug>TermsURL`) or authenticated catalog
    /// (with no malformed legal URL) before onboarding can start.
    /// First-party apps (Moon, Andy) preserve their pinned copy-export legal pages,
    /// while still failing closed if any catalog legal URL is malformed or if the
    /// copy export's `<slug>TermsURL` is `.invalid`.
    public static func hasRequiredLegalURL(for app: AppDescriptor, copyTerms: AppCopyTermsState = .absent) -> Bool {
        guard !app.hasMalformedLegalURL else { return false }
        switch copyTerms {
        case .invalid:
            return false
        case .valid(let url):
            return validLegalURL(url.absoluteString) != nil
        case .absent:
            return isFirstParty(app.app) || resolvedLegalURL(for: app, copyTerms: .absent) != nil
        }
    }

    /// Verifies that a live catalog entry still matches a pinned onboarding
    /// attempt across version, intake profile, bot identity, disclosure version,
    /// and legal URLs. A refresh that withdraws, mutates, or invalidates a legal
    /// URL invalidates the attempt.
    public static func catalogEntryMatchesAttempt(
        live: AppDescriptor,
        pinned: AppDescriptor,
        pinnedLegalURL: URL? = nil,
        copyTerms: AppCopyTermsState = .absent
    ) -> Bool {
        guard live.appID == pinned.appID,
              live.app == pinned.app,
              live.appVersionID == pinned.appVersionID,
              live.intakeProfile == pinned.intakeProfile,
              live.bot?.userID == pinned.bot?.userID,
              live.bot?.disclosureVersion == pinned.bot?.disclosureVersion,
              !live.hasMalformedLegalURL,
              !pinned.hasMalformedLegalURL,
              live.termsURL == pinned.termsURL,
              live.privacyURL == pinned.privacyURL,
              live.legalURL == pinned.legalURL,
              hasRequiredLegalURL(for: live, copyTerms: copyTerms) else {
            return false
        }
        if let pinnedLegalURL {
            guard resolvedLegalURL(for: live, copyTerms: copyTerms) == pinnedLegalURL else {
                return false
            }
        }
        return true
    }

    /// Whether a direct-intake onboarding attempt may skip the disclosure screen
    /// when the server reports the current disclosure version as already accepted.
    /// A post-409 cutover restart (`requiresExplicitDisclosure == true`) always
    /// stays on `.consent` until the user explicitly presses Start.
    public static func shouldResumeAcceptedConsent(
        isDirectIntake: Bool,
        requiresExplicitDisclosure: Bool,
        consentState: AppBotSetupStatus.Consent.State
    ) -> Bool {
        isDirectIntake && !requiresExplicitDisclosure && consentState == .accepted
    }

    /// Pure retry transition for a failed onboarding attempt.
    public enum OnboardingRetryDecision: Equatable, Sendable {
        /// Resume an already-started provider direct intake link from status.
        case resumeProviderIntake
        /// Restart the pinned attempt (continuing automatically only when the
        /// person already pressed Start on a non-refused legacy flow).
        case retryPinned(automaticallyContinue: Bool)
        /// Start a clean onboarding attempt from disclosure (`automaticallyContinue: false`)
        /// using the refreshed live catalog descriptor.
        case restartFromDisclosure(AppDescriptor)
        /// Keep the onboarding sheet in `.failed` without restarting legacy intake;
        /// refresh the catalog when requested.
        case stayFailed(refreshCatalog: Bool)
    }

    /// Decides how `retryAppOnboarding` proceeds after a failure.
    /// Once the server refuses legacy intake with `HTTP 409 direct_intake_required`,
    /// legacy retries are terminal: onboarding may only restart cleanly from
    /// disclosure once a fresh catalog confirms `ProviderDirectIntake.profile`.
    public static func retryDecision(
        pinned: AppDescriptor,
        pinnedLegalURL: URL? = nil,
        legacyIntakeRefused: Bool,
        providerIntakeStarted: Bool,
        consentStarted: Bool,
        catalogIsFresh: Bool,
        live: AppDescriptor?,
        copyTerms: AppCopyTermsState = .absent
    ) -> OnboardingRetryDecision {
        if legacyIntakeRefused {
            guard catalogIsFresh,
                  let live,
                  live.appID == pinned.appID,
                  live.app == pinned.app,
                  live.intakeProfile == ProviderDirectIntake.profile,
                  AppStartPolicy.action(for: live, existingRoomID: nil, copyTerms: copyTerms) == .startChat else {
                return .stayFailed(refreshCatalog: true)
            }
            return .restartFromDisclosure(live)
        }
        guard let live,
              catalogEntryMatchesAttempt(
                  live: live,
                  pinned: pinned,
                  pinnedLegalURL: pinnedLegalURL,
                  copyTerms: copyTerms
              ) else {
            if let live,
               live.appID == pinned.appID,
               live.app == pinned.app,
               let bot = live.bot,
               live.intakeProfile == nil
                   || AppStartPolicy.action(for: live, existingRoomID: nil, copyTerms: copyTerms) == .startChat,
               supports(disclosureVersion: bot.disclosureVersion, for: live.app),
               hasRequiredLegalURL(for: live, copyTerms: copyTerms) {
                return .restartFromDisclosure(live)
            }
            return .stayFailed(refreshCatalog: !catalogIsFresh)
        }
        if providerIntakeStarted {
            return .resumeProviderIntake
        }
        return .retryPinned(automaticallyContinue: pinned.intakeProfile == nil && consentStarted)
    }

    /// Moon and Andy ship a contained first-contact reader at their own
    /// version (atum.app-bots/1.1); every other catalog app is read at the
    /// generic version. An old or newer version is deliberately unsupported
    /// here so it keeps the P0 handoff.
    public static func supports(disclosureVersion: Int64, for slug: String) -> Bool {
        switch slug {
        case "moon": disclosureVersion == 3
        case "andy": disclosureVersion == 2
        default: disclosureVersion == genericDisclosureVersion
        }
    }

    /// Pages that sell or price digital goods stay off the phone: App Store
    /// guideline 3.1.1 routes those through In-App Purchase (Protons, Store).
    /// One list for every gate (REL-B4): `LinkPolicy.commerceRouteIDs`.
    static var commerceRouteIDs: Set<String> { LinkPolicy.commerceRouteIDs }

    /// Any page the app declares opens, as on desktop (owner decision 11 Nov),
    /// except commerce pages. The platform stays authoritative: its launch
    /// refuses a route the app version doesn't declare (`app_launch_route_unknown`).
    public static func allowsLaunch(slug: String, routeID: String) -> Bool {
        !slug.isEmpty && !routeID.isEmpty && !LinkPolicy.isCommerceRoute(routeID)
    }

    /// Whether the intake the provider reports may be shown or accepted. Moon
    /// and Andy pin the exact schema their copy was written for; any other app
    /// takes the schema the provider declares, which `AppIntakeStatus` has
    /// already validated field by field.
    public static func acceptsIntake(_ intake: AppIntakeStatus, for slug: String) -> Bool {
        switch slug {
        case "moon":
            let required: [String: AppIntakeStatus.FieldSpec.Kind] = [
                "preferred_name": .text, "dob": .date, "birth_time": .time,
                "birth_city": .text, "gender": .select,
            ]
            guard intake.fields.count == required.count,
                  intake.fields.allSatisfy({ required[$0.name] == $0.kind }),
                  Set(intake.fields.map(\.name)) == Set(required.keys),
                  let gender = intake.fields.first(where: { $0.name == "gender" }) else { return false }
            return Set(gender.options?.map(\.value) ?? []) == Set(["male", "female"])
        case "andy":
            return intake.complete && intake.fields.isEmpty && intake.missing.isEmpty
        default:
            return true
        }
    }
}

public enum AppBotConsentLocale: String, Codable, CaseIterable, Sendable {
    case vietnamese = "vi"
    case english = "en"
    case japanese = "ja"
    case chineseSimplified = "zh"
    case chineseTraditional = "zh-hant"

    public init?(designLocale: String) {
        switch designLocale.lowercased() {
        case "vi": self = .vietnamese
        case "en": self = .english
        case "ja": self = .japanese
        case "zh", "zh-hans": self = .chineseSimplified
        case "zh-hant": self = .chineseTraditional
        default: return nil
        }
    }
}

public struct AppBotConsentRequest: Encodable, Equatable, Sendable {
    public let disclosureVersion: Int64
    public let locale: AppBotConsentLocale

    public init(disclosureVersion: Int64, locale: AppBotConsentLocale) throws {
        guard (1...2_147_483_647).contains(disclosureVersion) else {
            throw ContractViolation.invalidValue
        }
        self.disclosureVersion = disclosureVersion
        self.locale = locale
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(disclosureVersion, forKey: Field("disclosure_version"))
        try c.encode(locale, forKey: Field("locale"))
    }
}

public struct AppBotSetupStatus: Decodable, Equatable, Sendable {
    public static let profile = "atum.app-bot-status/1"

    public struct Consent: Decodable, Equatable, Sendable {
        public enum State: String, Decodable, Sendable { case required, revoked, accepted }
        public let state: State
        public let disclosureVersion: Int64
        public let locale: AppBotConsentLocale?
        public let acceptedAt: NativeTimestamp?

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["state", "disclosure_version", "locale", "accepted_at"])
            state = try c.value("state")
            disclosureVersion = try c.integer("disclosure_version", minimum: 1)
            locale = try c.nullable("locale")
            acceptedAt = try c.nullable("accepted_at")
            guard disclosureVersion <= 2_147_483_647,
                  (state == .accepted) == (locale != nil && acceptedAt != nil) else {
                throw ContractViolation.invariant
            }
        }
    }

    public struct Link: Decodable, Equatable, Sendable {
        public enum State: String, Decodable, Sendable { case neverLinked = "never_linked", linked, unlinked }
        public let state: State
        public let ready: Bool
        public let available: Bool

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["state", "ready", "available"])
            state = try c.value("state")
            ready = try c.value("ready")
            available = try c.value("available")
            guard !ready || (state == .linked && available) else { throw ContractViolation.invariant }
        }
    }

    /// The additive guest projection (atum.app-bots guest contract). Absent
    /// on an older platform and for a linked-only bot.
    public struct Guest: Decodable, Equatable, Sendable {
        public enum State: String, Decodable, Sendable {
            case unsupported
            case startRequired = "start_required"
            case ready, linked, unavailable
        }
        public let enabled: Bool
        public let state: State

        public init(from decoder: Decoder) throws {
            // Additive fields are ignored; the two this phone acts on are exact.
            let c = try decoder.container(keyedBy: Field.self)
            enabled = try c.value("enabled")
            state = try c.value("state")
            // A guest-disabled bot is exactly the unsupported state.
            guard enabled != (state == .unsupported) else { throw ContractViolation.invariant }
        }
    }

    public let bot: AppBotDescriptor?
    public let consent: Consent
    public let link: Link
    public let roomID: MatrixRoomID?
    public let guest: Guest?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        // A newer platform may add fields to this status. The recognized
        // authority-bearing fields below stay exact; unknown ones are ignored.
        guard try c.value("profile", as: String.self) == Self.profile else {
            throw ContractViolation.invalidValue
        }
        bot = try c.nullable("bot")
        consent = try c.value("consent")
        link = try c.value("link")
        roomID = try c.nullable("room_id")
        guest = try c.optional("guest")
        if let guest {
            // A linked guest state needs a ready linked account; a guest-enabled
            // bot with a linked account is only linked or unavailable.
            guard guest.state != .linked || (link.state == .linked && link.ready && link.available),
                  !(guest.enabled && link.state == .linked
                    && guest.state != .linked && guest.state != .unavailable) else {
                throw ContractViolation.invariant
            }
        }
    }
}

public struct AppLinkNonce: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let rawValue: String
    public var description: String { "AppLinkNonce([redacted])" }
    public var debugDescription: String { description }

    public init(_ value: String) throws {
        rawValue = try checkedString(value, minimum: 43, maximum: 43, pattern: "[A-Za-z0-9_-]{43}")
    }

    public init(bytes: Data) throws {
        guard bytes.count == 32 else { throw ContractViolation.invalidValue }
        try self.init(bytes.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: ""))
    }

    public static func random() throws -> AppLinkNonce {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ContractViolation.invalidValue
        }
        return try AppLinkNonce(bytes: Data(bytes))
    }

    public var redirectURL: URL {
        // The validated alphabet cannot introduce a delimiter or escaping.
        URL(string: AppOnboardingPolicy.callbackOrigin + AppOnboardingPolicy.callbackPathPrefix + rawValue)!
    }
}

public struct AppLinkConnectRequest: Encodable, Equatable, Sendable {
    public let nonce: AppLinkNonce
    public init(nonce: AppLinkNonce) { self.nonce = nonce }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(nonce.redirectURL.absoluteString, forKey: Field("redirect_uri"))
    }
}

public struct AppLinkConnectResponse: Decodable, Equatable, Sendable {
    public let authorizationURL: URL
    public let initiationID: NativeID

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["authorize_url", "initiation_id"])
        let raw = try c.string("authorize_url", minimum: 1, maximum: 2_048)
        guard let url = URL(string: raw), url.absoluteString == raw,
              url.scheme == "https", url.host != nil, url.port == nil,
              url.user == nil, url.password == nil, url.fragment == nil else {
            throw ContractViolation.invalidValue
        }
        authorizationURL = url
        initiationID = try c.value("initiation_id")
    }
}

public struct AppLinkReturnProof: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let initiationID: NativeID
    public let returnCode: String
    public var description: String { "AppLinkReturnProof([redacted])" }
    public var debugDescription: String { description }

    public static func parse(_ url: URL, nonce: AppLinkNonce,
                             initiationID expected: NativeID) throws -> AppLinkReturnProof {
        let raw = url.absoluteString
        let prefix = nonce.redirectURL.absoluteString + "?code="
        guard raw.hasPrefix(prefix), url.scheme == "https", url.host == "api.atumplatform.com",
              url.port == nil, url.user == nil, url.password == nil, url.fragment == nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.percentEncodedPath == AppOnboardingPolicy.callbackPathPrefix + nonce.rawValue,
              let query = components.percentEncodedQuery,
              !query.contains("%"),
              query.hasPrefix("code=") else { throw ContractViolation.invalidValue }
        let parts = query.split(separator: "&", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2,
              parts[0].hasPrefix("code="), parts[1].hasPrefix("initiation_id="),
              !parts[0].dropFirst(5).isEmpty, !parts[1].dropFirst(14).isEmpty else {
            throw ContractViolation.invalidValue
        }
        let code = String(parts[0].dropFirst(5))
        _ = try checkedString(code, minimum: 43, maximum: 43, pattern: "[A-Za-z0-9_-]{43}")
        let returned = try NativeID(String(parts[1].dropFirst(14)))
        guard returned.rawValue == returned.rawValue.lowercased(), returned == expected,
              raw == nonce.redirectURL.absoluteString + "?code=" + code
                + "&initiation_id=" + returned.rawValue else {
            throw ContractViolation.invalidValue
        }
        return AppLinkReturnProof(initiationID: returned, returnCode: code)
    }
}

public struct AppLinkConfirmRequest: Encodable, Equatable, Sendable {
    public let initiationID: NativeID
    public let returnCode: String
    public let disclosureVersion: Int64

    public init(proof: AppLinkReturnProof, disclosureVersion: Int64) throws {
        guard (1...2_147_483_647).contains(disclosureVersion) else {
            throw ContractViolation.invalidValue
        }
        initiationID = proof.initiationID
        returnCode = proof.returnCode
        self.disclosureVersion = disclosureVersion
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(initiationID, forKey: Field("initiation_id"))
        try c.encode(returnCode, forKey: Field("return_code"))
        try c.encode(true, forKey: Field("confirmation"))
        try c.encode(ConsentProvenance(disclosureVersion: disclosureVersion),
                     forKey: Field("consent_provenance"))
    }

    private struct ConsentProvenance: Encodable {
        let disclosureVersion: Int64
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: Field.self)
            try c.encode(Chat(disclosureVersion: disclosureVersion), forKey: Field("chat"))
            try c.encode(ExactPair(), forKey: Field("exact_pair"))
        }
    }
    private struct Chat: Encodable {
        let disclosureVersion: Int64
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: Field.self)
            try c.encode("accepted", forKey: Field("state"))
            try c.encode(disclosureVersion, forKey: Field("disclosure_version"))
        }
    }
    private struct ExactPair: Encodable {
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: Field.self)
            try c.encode("accepted", forKey: Field("state"))
            try c.encode("provider_page", forKey: Field("source"))
        }
    }
}

public struct AppLinkConfirmResponse: Decodable, Equatable, Sendable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["status"])
        guard try c.value("status", as: String.self) == "confirmed" else {
            throw ContractViolation.invalidValue
        }
    }
}

public struct AppConnectionSnapshot: Decodable, Equatable, Sendable {
    public struct Connection: Decodable, Equatable, Sendable {
        public enum State: String, Decodable, Sendable { case neverLinked = "never_linked", linked, unlinked }
        public enum Readiness: String, Decodable, Sendable { case notLinked = "not_linked", pending, ready, unavailable }
        public enum Cleanup: String, Decodable, Sendable { case pending, complete, unconfirmed }
        public let state: State
        public let connectionRequired: Bool
        public let cleanup: Cleanup?
        public let available: Bool
        public let readiness: Readiness

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["state", "connectionRequired", "cleanup", "available", "readiness"])
            state = try c.value("state")
            connectionRequired = try c.value("connectionRequired")
            cleanup = try c.optional("cleanup")
            available = try c.value("available")
            readiness = try c.value("readiness")
            guard (state == .linked) != (readiness == .notLinked) else {
                throw ContractViolation.invariant
            }
        }
    }

    public struct Initiation: Decodable, Equatable, Sendable {
        public enum Step: String, Decodable, Sendable { case idle, inProgress = "in_progress", awaitingConfirmation = "awaiting_confirmation", consumed, incomplete }
        public let step: Step
        public let initiationID: NativeID?

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["step", "initiation_id"])
            step = try c.value("step")
            initiationID = try c.optional("initiation_id")
            guard (step == .idle) == (initiationID == nil) else { throw ContractViolation.invariant }
        }
    }

    public let connection: Connection
    public let initiation: Initiation
    public let app: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["connection", "initiation", "app"])
        connection = try c.value("connection")
        initiation = try c.value("initiation")
        let appObject: AppSlugEnvelope = try c.value("app")
        app = appObject.slug
    }

    private struct AppSlugEnvelope: Decodable {
        let slug: String
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["slug"])
            slug = try c.string("slug", minimum: 1, maximum: 64, pattern: "[a-z][a-z0-9_-]{0,63}")
        }
    }
}

public struct AppIntakeStatus: Decodable, Equatable, Sendable {
    public struct FieldSpec: Decodable, Equatable, Sendable, Identifiable {
        public enum Kind: String, Decodable, Sendable { case text, date, time, select }
        public struct Option: Decodable, Equatable, Sendable {
            public let value: String
            public let label: String
            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: Field.self)
                try c.closed(["value", "label"])
                value = try c.string("value", minimum: 1, maximum: 512)
                label = try c.string("label", minimum: 1, maximum: 1_000)
            }
        }
        public let name: String
        public let kind: Kind
        public let options: [Option]?
        public var id: String { name }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["name", "type", "options"])
            name = try c.string("name", minimum: 1, maximum: 64, pattern: "[a-z][a-z0-9_]*")
            kind = try c.value("type")
            options = try c.optional("options")
            guard (kind == .select) == (options != nil),
                  (options?.isEmpty == false || options == nil),
                  (options?.count ?? 0) <= 64,
                  Set(options?.map(\.value) ?? []).count == (options?.count ?? 0) else {
                throw ContractViolation.invariant
            }
        }
    }

    public let complete: Bool
    public let missing: [String]
    public let fields: [FieldSpec]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["complete", "missing", "fields"])
        complete = try c.value("complete")
        missing = try c.value("missing")
        fields = try c.value("fields")
        guard missing.count <= 32, fields.count <= 32,
              Set(missing).count == missing.count,
              Set(fields.map(\.name)).count == fields.count,
              missing.allSatisfy({ name in
                  (try? checkedString(name, minimum: 1, maximum: 64,
                                      pattern: "[a-z][a-z0-9_]*")) != nil
                      && fields.contains(where: { $0.name == name })
              }), !complete || missing.isEmpty else { throw ContractViolation.invariant }
    }

    /// Only missing fields are submitted. Provider-held known values are not
    /// blanked or collected again when the current provider response cannot
    /// safely return them.
    public var missingFields: [FieldSpec] {
        let names = Set(missing)
        return fields.filter { names.contains($0.name) }
    }
}

public struct AppIntakeSubmission: Encodable, Equatable, Sendable {
    public let values: [String: String]
    public init(values: [String: String], fields: [AppIntakeStatus.FieldSpec]) throws {
        guard !fields.isEmpty, fields.count <= 32,
              Set(fields.map(\.name)) == Set(values.keys) else { throw ContractViolation.invalidValue }
        var normalized = [String: String]()
        for field in fields {
            let value = values[field.name]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !value.isEmpty, value.unicodeScalars.count <= 512 else {
                throw ContractViolation.invalidValue
            }
            normalized[field.name] = value
        }
        self.values = normalized
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        for (key, value) in values { try c.encode(value, forKey: Field(key)) }
    }
}

public enum AppIntakeSubmissionFailure: Error, Equatable, Sendable {
    case invalid(field: String?)
    /// Server-side cutover refusal (`HTTP 409 {"error":"direct_intake_required","action":"upgrade_client"}`)
    /// returned on the legacy intake route once direct intake is active.
    case directIntakeRequired
}

struct DirectIntakeRequiredResponse: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["error", "action"])
        guard try c.value("error", as: String.self) == "direct_intake_required",
              try c.value("action", as: String.self) == "upgrade_client" else {
            throw ContractViolation.invalidValue
        }
    }
}

struct AppIntakeErrorResponse: Decodable {
    let field: String?
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["error", "field"])
        guard try c.value("error", as: String.self) == "invalid_request" else {
            throw ContractViolation.invalidValue
        }
        field = try c.optional("field")
        if let field {
            _ = try checkedString(field, minimum: 1, maximum: 64, pattern: "[a-z][a-z0-9_]*")
        }
    }
}

public struct AppWorkspaceSnapshot: Decodable, Equatable, Sendable {
    public struct Route: Decodable, Equatable, Sendable, Identifiable {
        public enum Placement: String, Decodable, Sendable { case menu, composer }
        public enum Session: String, Decodable, Sendable { case required, none }
        public let id: String
        /// The route's own name (`label.vi` / `label.en`): what the app panel's
        /// page capsule and its bar say. Data only, never a URL or authority.
        public let label: RouteLabel
        /// The manifest's glyph name (a Phosphor name or a legacy alias).
        public let icon: String
        public let placements: [Placement]
        public let session: Session
        /// The route's path on the app's `web_origin` (REL-B4, fix round
        /// r19): kept so `LinkPolicy` can recognise a commerce route's page
        /// when its link is pasted anywhere, whatever the path is called.
        /// Data only; the platform's signed launch stays the only way in.
        public let path: String?

        public init(id: String, label: RouteLabel, icon: String,
                    placements: [Placement], session: Session, path: String? = nil) {
            self.id = id
            self.label = label
            self.icon = icon
            self.placements = placements
            self.session = session
            self.path = path
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["id", "label", "icon", "path", "placements", "session"])
            id = try c.string("id", minimum: 1, maximum: 64, pattern: "[a-z][a-z0-9_-]{0,63}")
            label = try c.value("label", as: RouteLabel.self)
            icon = try c.string("icon", minimum: 1, maximum: 64, pattern: "[a-z][a-z0-9-]{0,63}")
            path = try c.string("path", minimum: 1, maximum: 512)
            placements = try c.value("placements")
            session = try c.value("session")
            guard !placements.isEmpty, placements.count <= 2,
                  Set(placements.map(\.rawValue)).count == placements.count else {
                throw ContractViolation.invariant
            }
        }
    }

    public let slug: String
    public let appVersionID: AppCatalogID
    public let intakeProfile: String?
    public let routes: [Route]
    public let supportsLaunch: Bool
    /// The optional `atum.app-panel/1` sibling: the app's declared panel pages.
    /// Present only when the read negotiated it; an invalid declaration is
    /// dropped (nil) and never invalidates the manifest (desktop
    /// `shared/app-panel.ts` `decodeAppPanel`).
    public let panel: AppPanelDeclaration?
    /// Whether the producer answered the look negotiation. An explicit null
    /// withdraws a pack; an older manifest omits the field altogether.
    public let hasLookProjection: Bool
    public let look: LookPack?
    /// The app's declared `web_origin` (REL-B4, fix round r19), when it is an
    /// http(s) origin with a host. Kept so links to the app's commerce pages
    /// are held in every room (`LinkPolicy.isAppCommerceLink`); a malformed
    /// value is dropped and never invalidates the manifest.
    public let webOrigin: URL?
    /// Bot API 1.3 `starter_chips` (present only for the
    /// `Atum-App-Chips-Profile` negotiation). An invalid list is dropped
    /// (empty) and never invalidates the manifest; absent is empty.
    public let starterChips: [AppStarterChip]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["profile", "descriptor", "manifest", "web_origin", "network_origins", "app_panel"])
        guard try c.value("profile", as: String.self) == "atum.app-workspace/1" else {
            throw ContractViolation.invalidValue
        }
        let descriptor: WorkspaceDescriptor = try c.value("descriptor")
        let manifest: WorkspaceManifest = try c.value("manifest")
        guard descriptor.slug == manifest.slug,
              descriptor.appVersionID == manifest.appVersionID else { throw ContractViolation.invariant }
        slug = descriptor.slug
        appVersionID = descriptor.appVersionID
        intakeProfile = manifest.intakeProfile
        hasLookProjection = descriptor.hasLookProjection
        look = descriptor.look
        routes = manifest.routes
        supportsLaunch = manifest.supportsLaunch
        starterChips = manifest.starterChips
        guard routes.count <= 32, Set(routes.map(\.id)).count == routes.count,
              supportsLaunch || routes.allSatisfy({ $0.session == .none }) else {
            throw ContractViolation.invariant
        }
        // The open route is checked where the catalog's bot is known
        // (`AppPanelPagesPolicy`); here only the manifest's own routes.
        let rawPanel = c.lossyNullable("app_panel", as: RawAppPanel.self)
        panel = rawPanel.flatMap { AppPanelDeclaration(raw: $0, routes: manifest.routes) }
        webOrigin = c.lossyNullable("web_origin", as: String.self).flatMap(Self.origin)
    }

    /// For tests and scripted hosts: a workspace built from typed parts.
    public init(slug: String, appVersionID: AppCatalogID, routes: [Route],
                supportsLaunch: Bool, panel: AppPanelDeclaration? = nil, webOrigin: URL? = nil,
                starterChips: [AppStarterChip] = []) {
        self.slug = slug
        self.starterChips = starterChips
        self.appVersionID = appVersionID
        self.routes = routes
        self.supportsLaunch = supportsLaunch
        self.panel = panel
        self.webOrigin = webOrigin
        intakeProfile = nil
        hasLookProjection = false
        look = nil
    }

    private static func origin(_ text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// The paths of the routes that sell or price digital goods: any commerce
    /// route ID (`LinkPolicy.commerceRouteIDs`) and the catalog's
    /// `purchase_route_id`.
    public func commerceRoutePaths(purchaseRouteID: String?) -> [String] {
        routes.compactMap { route in
            guard let path = route.path,
                  LinkPolicy.holdsAppRoute(route.id, purchaseRouteID: purchaseRouteID) else { return nil }
            return path
        }
    }

    /// The reviewed paths of this app on iOS: the paths of every route iOS
    /// does not hold (`LinkPolicy.holdsAppRoute`). With the
    /// `Atum-App-Route-Review` header the platform lists only reviewed
    /// routes plus hold-only ones (the purchase route, commerce ids), and
    /// guarantees reviewed and other paths are disjoint, so a page is a
    /// reviewed page exactly when its path is, or sits under, one of these.
    public func reviewedRoutePaths(purchaseRouteID: String?) -> [String] {
        routes.compactMap { route in
            guard let path = route.path,
                  !LinkPolicy.holdsAppRoute(route.id, purchaseRouteID: purchaseRouteID) else { return nil }
            return path
        }
    }

    /// Record this app's origin, commerce route paths and reviewed route
    /// paths with `LinkPolicy`, so its checkout pages are held in every room
    /// (REL-B4, fix round r19), every link to its origin is held, and its
    /// browser keeps to reviewed paths (iOS reviewed-route allow-list).
    public func recordCommerceOrigin(purchaseRouteID: String?) {
        guard let webOrigin else { return }
        LinkPolicy.appOrigins.record(origin: webOrigin,
                                     commerceRoutePaths: commerceRoutePaths(purchaseRouteID: purchaseRouteID),
                                     reviewedRoutePaths: reviewedRoutePaths(purchaseRouteID: purchaseRouteID))
    }

    private struct WorkspaceDescriptor: Decodable {
        let slug: String
        let appVersionID: AppCatalogID
        let hasLookProjection: Bool
        let look: LookPack?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            slug = try c.string("app", minimum: 1, maximum: 64, pattern: "[a-z][a-z0-9_-]{0,63}")
            appVersionID = try c.value("app_version_id")
            hasLookProjection = c.contains(Field("look"))
            look = c.lossyNullable("look")
        }
    }

    private struct WorkspaceManifest: Decodable {
        let slug: String
        let appVersionID: AppCatalogID
        let routes: [Route]
        let supportsLaunch: Bool
        let intakeProfile: String?
        let starterChips: [AppStarterChip]
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            guard try c.value("profile", as: String.self) == "atum.remote-app-manifest/1" else {
                throw ContractViolation.invalidValue
            }
            let app: ManifestApp = try c.value("app")
            slug = app.slug
            appVersionID = app.appVersionID
            routes = try c.value("routes")
            supportsLaunch = !(try c.decodeNil(forKey: Field("launch")))
            intakeProfile = try c.optional("intake_profile")
            starterChips = c.lossyNullable("starter_chips", as: AppStarterChipList.self)?.chips ?? []
        }
    }

    private struct ManifestApp: Decodable {
        let slug: String
        let appVersionID: AppCatalogID
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            slug = try c.string("slug", minimum: 1, maximum: 64, pattern: "[a-z][a-z0-9_-]{0,63}")
            appVersionID = try c.value("app_version_id")
        }
    }

    /// A route's localized names (open BCP-47 locale map, 1–16 locales).
    /// Resolves through `LocalizedCopyResolver` with backwards-compatible `.vi` / `.en` accessors.
    public struct RouteLabel: Decodable, Equatable, Sendable {
        public let values: [String: String]

        public var vi: String { localized(locale: "vi") }
        public var en: String { localized(locale: "en") }

        public init(values: [String: String]) {
            self.values = values
        }

        public init(vi: String, en: String) {
            self.values = ["vi": vi, "en": en]
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            guard (1...LocalizedCopyResolver.maximumLocaleCount).contains(c.allKeys.count) else {
                throw ContractViolation.invalidValue
            }
            var copy: [String: String] = [:]
            for key in c.allKeys {
                let locale = try checkedString(
                    key.stringValue,
                    minimum: LocalizedCopyResolver.minimumKeyLength,
                    maximum: LocalizedCopyResolver.maximumKeyLength,
                    pattern: LocalizedCopyResolver.bcp47KeyPattern
                )
                let phrase = try c.decode(String.self, forKey: key)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !phrase.isEmpty, phrase.utf16.count <= 120 else {
                    throw ContractViolation.invalidValue
                }
                copy[locale] = phrase
            }
            guard !copy.isEmpty else { throw ContractViolation.invalidValue }
            values = copy
        }

        public func localized(locale: String, fallback: String = "") -> String {
            LocalizedCopyResolver.resolve(values, locale: locale, fallback: fallback)
        }
    }
}

/// The iOS reviewed-route allow-list (App Store 3.1). Sent on every app
/// manifest read and every signed route launch: with it the platform's
/// manifest lists only the routes reviewed for iOS, and its launch endpoint
/// refuses every other route id. Compiled in; never configurable, derived
/// from server data or influenced by the user.
public enum AppRouteReviewContract {
    public static let header = "Atum-App-Route-Review"
    public static let value = "ios-non-commerce/1"
}

public struct AppLaunchRequest: Encodable, Equatable, Sendable {
    public let appVersionID: AppCatalogID
    public let routeID: String

    public init(appVersionID: AppCatalogID, routeID: String) throws {
        _ = try checkedString(routeID, minimum: 1, maximum: 64, pattern: "[a-z][a-z0-9_-]{0,63}")
        self.appVersionID = appVersionID
        self.routeID = routeID
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(appVersionID.rawValue, forKey: Field("app_version_id"))
        try c.encode(routeID, forKey: Field("route_id"))
    }
}

public struct AppLaunchResponse: Decodable, Equatable, Sendable {
    public let launchURL: URL
    public let expiresAt: NativeTimestamp

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["launch_url", "expires_at"])
        let raw = try c.string("launch_url", minimum: 1, maximum: 2_048)
        guard let url = URL(string: raw), url.absoluteString == raw,
              url.scheme == "https", url.host != nil, url.port == nil,
              url.user == nil, url.password == nil, url.fragment == nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems, items.count == 1,
              items[0].name == "code", let code = items[0].value,
              (try? checkedString(code, minimum: 43, maximum: 43,
                                  pattern: "[A-Za-z0-9_-]{43}")) != nil else {
            throw ContractViolation.invalidValue
        }
        launchURL = url
        expiresAt = try c.value("expires_at")
    }
}
