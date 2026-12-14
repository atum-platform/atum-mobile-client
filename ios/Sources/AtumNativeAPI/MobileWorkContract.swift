import AtumChat
import Foundation

/// Frozen contract constants and capability evaluation for RD-7 Mobile Work v1
/// (`atum.work-phone/1`, `atum.mobile-native-api/1.6`, `atum.work-route/1.7`).
public enum MobileWorkContract {
    public static let workPhoneID = "atum.work-phone/1"
    public static let workPhoneHeader = "x-atum-work-phone-contract"
    public static let workPhoneHeaderValue = "1"
    public static let capabilitiesHeader = "x-atum-capabilities"
    public static let capabilitiesHeaderValue = "1"
    public static let authScheme = "AtumWorkPhone"
    public static let assertionType = "atum-work-phone+jwt"
    public static let doorPrefix = "/atum/phone/v1"

    public static let maxActivePhonesPerOwner = 8
    public static let doorRequestMaxBytes = 65_536
    public static let doorResponseMaxBytes = 262_144
    public static let replyTextMaxUTF8Bytes = 16_384
    public static let listPageSize = 30
    public static let eventsWaitMaxSeconds = 25
    public static let eventsReplayMaxEvents = 128
    public static let eventsReplayMaxBytes = 1_048_576
    public static let assertionLifetimeMaxSeconds: Int64 = 60
    public static let clockSkewToleranceSeconds: Int64 = 30
    public static let challengeTTLSeconds: Int64 = 120
    public static let hostStatementMinTTLMs: Int64 = 1
    public static let hostStatementMaxTTLMs: Int64 = 900_000
    public static let phoneViewMaxAgeSeconds: TimeInterval = 90
    public static let pairingCodeDigits = 6
    public static let pairingCodeModulus: UInt32 = 1_000_000

    /// Exact frozen SHA-256 digests pinned against `atum-platform@a8c17e4e6c0ee32bcd8ee4a6dd539803846487d2`.
    public static let workPhonePackSHA256 =
        "d7ff6fe32498c238c5065bfb44c9dc7631a5ef53ef8326a699080718816e1729"
    public static let mobileNativeAPIV16PackSHA256 =
        "6bf637bf63763509eccbd5decc713bdfdf4ede5523e7c517c172dbaf8b297e59"
    public static let workRouteV17PackSHA256 =
        "ce5866d6ba8145e6a477fc775cfb07bac7a67a75f1256c1c063e30aaefc6e849"

    /// Default allowlisted suffixes for Platform-returned managed tunnel endpoints (Plan §14.3, D-7).
    public static let defaultAllowedEndpointSuffixes: [String] = [
        ".work-tunnel.atum.test",
        ".work-tunnel.atumplatform.com",
        ".atumplatform.com",
    ]
}

// MARK: - mobile-native-api/1.6 `/me` Capabilities & B-3 Gate

public struct MobileWorkRelayCapability: Decodable, Equatable, Sendable {
    public let contract: String
    public let entitled: Bool

    public init(contract: String = MobileWorkContract.workPhoneID, entitled: Bool) {
        self.contract = contract
        self.entitled = entitled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["contract", "entitled"])
        let contractValue = try c.string("contract", minimum: 1, maximum: 64)
        guard contractValue == MobileWorkContract.workPhoneID else {
            throw ContractViolation.invalidValue
        }
        contract = contractValue
        entitled = try c.value("entitled")
    }
}

public struct MobileWorkAccountCapabilities: Decodable, Equatable, Sendable {
    public let workRelay: MobileWorkRelayCapability?

    public init(workRelay: MobileWorkRelayCapability? = nil) {
        self.workRelay = workRelay
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        guard !c.contains(Field("company_work")) else {
            throw ContractViolation.forbiddenField
        }
        try c.closed(["work_relay"])
        workRelay = try c.optional("work_relay")
    }
}

public struct MobileWorkMeCapabilities: Decodable, Equatable, Sendable {
    public let revision: String
    public let account: MobileWorkAccountCapabilities

    public init(revision: String, account: MobileWorkAccountCapabilities) {
        self.revision = revision
        self.account = account
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["revision", "account", "companies"])
        revision = try c.string("revision", minimum: 1, maximum: 128, pattern: "[A-Za-z0-9._:-]{1,128}")
        account = try c.value("account")
        let companies = try c.nestedContainer(keyedBy: Field.self, forKey: Field("companies"))
        try companies.closed([])
    }
}

/// Strict `me.native.response` decoder for `atum.mobile-native-api/1.6`.
public struct MobileWorkNativeMeResponse: Decodable, Equatable, Sendable {
    private static let forbiddenFields: Set<String> = [
        "company_work", "pairwise_subject", "installation_id", "link_epoch",
        "accessToken", "access_token", "refreshToken", "refresh_token", "idToken", "id_token",
        "clientSecret", "client_secret", "token", "credential", "password", "leaseToken", "recoveryKey",
    ]

    public let issuer: String
    public let subject: String
    public let principal: NativeID
    public let betaFeatures: Bool
    public let capabilities: MobileWorkMeCapabilities?

    public init(issuer: String, subject: String, principal: NativeID,
                betaFeatures: Bool, capabilities: MobileWorkMeCapabilities?) {
        self.issuer = issuer
        self.subject = subject
        self.principal = principal
        self.betaFeatures = betaFeatures
        self.capabilities = capabilities
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["issuer", "subject", "principal", "betaFeatures", "capabilities"])
        issuer = try c.string("issuer", minimum: 1, maximum: 512)
        subject = try c.string("subject", minimum: 1, maximum: 256)
        principal = try c.value("principal")
        betaFeatures = try c.value("betaFeatures")
        capabilities = try c.optional("capabilities")
    }

    public static func decode(_ data: Data) throws -> MobileWorkNativeMeResponse {
        try NativeAPI.decode(MobileWorkNativeMeResponse.self, from: data, forbidden: forbiddenFields)
    }
}

/// Strict `me.browser.response` decoder for `atum.mobile-native-api/1.6` (`B-3` byte identity).
public struct MobileWorkBrowserMeResponse: Decodable, Equatable, Sendable {
    private static let forbiddenFields: Set<String> = [
        "capabilities", "betaFeatures", "company_work",
        "accessToken", "access_token", "refreshToken", "refresh_token", "idToken", "id_token",
        "clientSecret", "client_secret", "token", "credential", "password", "leaseToken", "recoveryKey",
    ]

    public let issuer: String
    public let subject: String
    public let principal: NativeID

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["issuer", "subject", "principal"])
        issuer = try c.string("issuer", minimum: 1, maximum: 512)
        subject = try c.string("subject", minimum: 1, maximum: 256)
        principal = try c.value("principal")
    }

    public static func decode(_ data: Data) throws -> MobileWorkBrowserMeResponse {
        try NativeAPI.decode(MobileWorkBrowserMeResponse.self, from: data, forbidden: forbiddenFields)
    }
}

/// Fail-closed evaluator for RD-7 Work availability across all `/me` capability,
/// entitlement, account, space, and compiled-in build gates.
public enum MobileWorkCapabilityGate {
    public enum OffReason: Equatable, Sendable {
        case notInThisBuild
        case contractUnsupported
        case accountUnavailable
        case spaceDisallowed
        case notEntitled
        case capabilityAbsent
    }

    public enum Decision: Equatable, Sendable {
        case enabled(revision: String)
        case off(OffReason)

        public var isEnabled: Bool {
            if case .enabled = self { return true }
            return false
        }
    }

    /// Evaluates whether Work may turn ON for the current session.
    ///
    /// Defaults to `RedesignGate.releaseFeatures`, which keeps `.work` OFF in
    /// `7a` builds until `7b` UI + staging/production gates are flipped.
    public static func evaluate(
        me: MobileWorkNativeMeResponse?,
        accountSignedIn: Bool,
        space: RedesignSpace?,
        compiledIn: Set<RedesignFeature> = RedesignGate.releaseFeatures,
        supportedContracts: Set<String> = [MobileWorkContract.workPhoneID]
    ) -> Decision {
        guard compiledIn.contains(.work) else { return .off(.notInThisBuild) }
        guard accountSignedIn, let me else { return .off(.accountUnavailable) }
        guard space == .personal else { return .off(.spaceDisallowed) }
        guard let capabilities = me.capabilities,
              let workRelay = capabilities.account.workRelay else {
            return .off(.capabilityAbsent)
        }
        guard supportedContracts.contains(workRelay.contract) else {
            return .off(.contractUnsupported)
        }
        guard workRelay.entitled else { return .off(.notEntitled) }
        return .enabled(revision: capabilities.revision)
    }

    /// Bridges `/me` capability negotiation into `RedesignGate` without ever
    /// overriding `RedesignFeature.work`'s compiled-in or server-contract gate.
    public static func redesignGate(
        me: MobileWorkNativeMeResponse?,
        accountSignedIn: Bool,
        compiledIn: Set<RedesignFeature> = RedesignGate.releaseFeatures
    ) -> RedesignGate {
        let negotiated: Int? = me?.capabilities?.account.workRelay?.contract == MobileWorkContract.workPhoneID ? 1 : nil
        let entitled: RedesignFact
        if let relay = me?.capabilities?.account.workRelay {
            entitled = relay.entitled ? .yes : .no
        } else if me != nil {
            entitled = .no
        } else {
            entitled = .unknown
        }
        return RedesignGate(
            entitlement: entitled,
            account: accountSignedIn && me != nil ? .yes : .unknown,
            negotiatedContract: negotiated,
            compiledIn: compiledIn
        )
    }
}
