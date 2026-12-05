import AtumChat
import Foundation

/// The active app registration opts in through the authenticated catalog.
/// Provider messages and form responses never supply destinations.
public enum ProviderDirectIntake {
    public static let profile = "atum.app-intake-direct/1"
    static let negotiationHeader = "Atum-App-Intake-Profile"
    static let path = "/api/atum/native-intake/v1"

    static func hasProfile(_ c: KeyedDecodingContainer<Field>) throws {
        guard try c.value("profile", as: String.self) == profile else {
            throw ContractViolation.invalidValue
        }
    }

    static func opaque(_ c: KeyedDecodingContainer<Field>, _ name: String) throws -> String {
        try c.string(name, minimum: 43, maximum: 43, pattern: "[A-Za-z0-9_-]{42}[AEIMQUYcgkosw048]")
    }

    /// The signed-launch origin grammar without its optional trailing slash.
    static func origin(_ raw: String) throws -> URL {
        let value = try checkedString(raw, minimum: 9, maximum: 2_048, pattern:
            "https://(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)*[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?(?::[1-9][0-9]{0,4})?")
        guard let url = URL(string: value), url.absoluteString == value,
              url.port.map({ (1...65_535).contains($0) && $0 != 443 }) ?? true else {
            throw ContractViolation.invalidValue
        }
        return url
    }

    struct Binding: Codable, Equatable, Sendable {
        let appVersionID: NativeID
        let initiationID: NativeID
        let linkEpoch: Int64
        let sessionID: NativeID

        enum CodingKeys: String, CodingKey {
            case appVersionID = "app_version_id", initiationID = "initiation_id"
            case linkEpoch = "link_epoch", sessionID = "session_id"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["app_version_id", "initiation_id", "link_epoch", "session_id"])
            appVersionID = try c.value("app_version_id")
            initiationID = try c.value("initiation_id")
            linkEpoch = try c.integer("link_epoch", minimum: 1)
            sessionID = try c.value("session_id")
            guard linkEpoch <= 2_147_483_647 else { throw ContractViolation.invalidValue }
        }
    }

    struct AuthorityRequest: Encodable {
        let profile = ProviderDirectIntake.profile
        let appVersionID: String
        let initiationID: NativeID
        let locale: AppBotConsentLocale

        enum CodingKeys: String, CodingKey {
            case profile, appVersionID = "app_version_id", initiationID = "initiation_id", locale
        }
    }

    struct Authority: Decodable, Sendable, CustomDebugStringConvertible {
        let binding: Binding
        let origin: URL
        let token: String
        let issuedAt: Date
        let expiresAt: Date

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["profile", "binding", "origin", "token", "issued_at", "expires_at"])
            try hasProfile(c)
            binding = try c.value("binding")
            origin = try ProviderDirectIntake.origin(c.value("origin"))
            token = try opaque(c, "token")
            let issued: NativeTimestamp = try c.value("issued_at")
            let expires: NativeTimestamp = try c.value("expires_at")
            guard let issuedAt = issued.date, let expiresAt = expires.date,
                  expiresAt > issuedAt, expiresAt.timeIntervalSince(issuedAt) <= 300 else {
                throw ContractViolation.invalidValue
            }
            self.issuedAt = issuedAt
            self.expiresAt = expiresAt
        }

        var debugDescription: String { "ProviderDirectIntake.Authority" }
    }

    struct Submission: Encodable {
        let profile = ProviderDirectIntake.profile
        let schemaRevision: String
        let values: [String: String]

        enum CodingKeys: String, CodingKey {
            case profile, schemaRevision = "schema_revision", values
        }
    }

    struct CompletionRequest: Encodable {
        let profile = ProviderDirectIntake.profile
        let binding: Binding
        let receipt: String
    }

    struct Completion: Decodable {
        let binding: Binding
        let roomID: MatrixRoomID

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["profile", "binding", "room_id"])
            try hasProfile(c)
            binding = try c.value("binding")
            roomID = try c.value("room_id")
        }
    }

    struct CompletionPending: Decodable {
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["error"])
            guard try c.value("error", as: String.self) == "room_pending" else {
                throw ContractViolation.invalidValue
            }
        }
    }
}

public enum ProviderIntakeSetup: Equatable, Sendable {
    case connect
    case waiting
    case ready(NativeID)
}

struct ProviderIntakeSetupResponse: Decodable {
    let appVersionID: NativeID
    let state: ProviderIntakeSetup

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try ProviderDirectIntake.hasProfile(c)
        appVersionID = try c.value("app_version_id")
        let value: String = try c.value("state")
        switch value {
        case "connect", "waiting":
            try c.closed(["profile", "app_version_id", "state"])
            state = value == "connect" ? .connect : .waiting
        case "ready":
            try c.closed(["profile", "app_version_id", "state", "initiation_id"])
            state = .ready(try c.value("initiation_id"))
        default:
            throw ContractViolation.invalidValue
        }
    }
}

public enum ProviderIntakeCompletion: Equatable, Sendable {
    case roomPending
    case ready(MatrixRoomID)
}

public struct ProviderIntakeLinkProgress: Sendable {
    public enum Next: Equatable, Sendable {
        case connect, retryConnect, waiting, intake(NativeID), linkChanged
    }

    private var confirming: NativeID?
    public private(set) var readyID: NativeID?

    public init() {}

    public mutating func beganConfirming(_ initiation: NativeID) { confirming = initiation }

    public mutating func observe(_ setup: ProviderIntakeSetup) -> Next {
        switch setup {
        case .connect:
            if readyID != nil { return .linkChanged }
            guard confirming != nil else { return .connect }
            confirming = nil
            return .retryConnect
        case .waiting:
            return .waiting
        case .ready(let initiation):
            if let expected = readyID ?? confirming, expected != initiation { return .linkChanged }
            readyID = initiation
            confirming = nil
            return .intake(initiation)
        }
    }
}

public struct ProviderIntakeSession: Sendable, CustomDebugStringConvertible {
    let slug: String
    let locale: AppBotConsentLocale
    let authority: ProviderDirectIntake.Authority

    public var debugDescription: String { "ProviderIntakeSession" }
}

public struct ProviderIntakeForm: Equatable, Sendable {
    public struct FieldSpec: Decodable, Equatable, Sendable, Identifiable {
        public let name: String
        public let kind: AppIntakeStatus.FieldSpec.Kind
        public let label: String
        public let required: Bool
        public let options: [AppIntakeStatus.FieldSpec.Option]?
        public var id: String { name }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["name", "type", "label", "required", "options"])
            name = try c.string("name", minimum: 1, maximum: 64, pattern: "[a-z][a-z0-9_]*")
            kind = try c.value("type")
            label = try c.string("label", minimum: 1, maximum: 1_000)
            required = try c.value("required")
            options = try c.contains(Field("options")) ? c.value("options") : nil
            guard !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !label.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  (kind == .select) == (options != nil) else {
                throw ContractViolation.invalidValue
            }
            if let options {
                guard (1...64).contains(options.count),
                      Set(options.map(\.value)).count == options.count,
                      options.allSatisfy({
                          !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              && !$0.label.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
                              && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              && !$0.value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
                      }) else { throw ContractViolation.invalidValue }
            }
        }

        func accepts(_ value: String) -> Bool {
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  value.unicodeScalars.count <= 512 else { return false }
            switch kind {
            case .text: return true
            case .select: return options?.contains(where: { $0.value == value }) == true
            case .time:
                return (try? checkedString(value, maximum: 5, pattern: "(?:[01][0-9]|2[0-3]):[0-5][0-9]")) != nil
            case .date:
                guard (try? checkedString(value, maximum: 10, pattern: "[0-9]{4}-[0-9]{2}-[0-9]{2}")) != nil,
                      !value.hasPrefix("0000") else { return false }
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.calendar = Calendar(identifier: .iso8601)
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "yyyy-MM-dd"
                guard let date = formatter.date(from: value) else { return false }
                return formatter.string(from: date) == value
            }
        }
    }

    let binding: ProviderDirectIntake.Binding
    let locale: AppBotConsentLocale
    let schemaRevision: String
    public let fields: [FieldSpec]

    fileprivate init(_ c: KeyedDecodingContainer<Field>, binding: ProviderDirectIntake.Binding) throws {
        self.binding = binding
        locale = try c.value("locale")
        schemaRevision = try c.string("schema_revision", minimum: 1, maximum: 128, pattern: "[A-Za-z0-9._-]+")
        fields = try c.value("fields")
        guard (1...32).contains(fields.count), Set(fields.map(\.name)).count == fields.count else {
            throw ContractViolation.invariant
        }
    }

    public func invalidFields(in values: [String: String]) -> Set<String> {
        Set(fields.compactMap { field in
            let value = values[field.name] ?? ""
            let blank = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return (blank ? field.required : !field.accepts(value)) ? field.name : nil
        })
    }

    func submission(_ values: [String: String]) throws -> ProviderDirectIntake.Submission {
        guard Set(values.keys).isSubset(of: Set(fields.map(\.name))),
              invalidFields(in: values).isEmpty else { throw ContractViolation.invalidValue }
        let nonblank = values.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return .init(schemaRevision: schemaRevision, values: nonblank)
    }
}

public struct ProviderIntakeReceipt: Sendable, CustomDebugStringConvertible {
    let binding: ProviderDirectIntake.Binding
    let value: String

    public var debugDescription: String { "ProviderIntakeReceipt" }
}

public enum ProviderIntakeState: Sendable {
    case form(ProviderIntakeForm)
    case complete(ProviderIntakeReceipt)
}

struct ProviderIntakeResponse: Decodable {
    let binding: ProviderDirectIntake.Binding
    let outcome: Outcome

    enum Outcome {
        case state(ProviderIntakeState)
        case invalid(String?)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try ProviderDirectIntake.hasProfile(c)
        binding = try c.value("binding")
        switch try c.value("state", as: String.self) {
        case "form":
            try c.closed(["profile", "binding", "state", "schema_revision", "locale", "fields"])
            outcome = .state(.form(try ProviderIntakeForm(c, binding: binding)))
        case "complete":
            try c.closed(["profile", "binding", "state", "receipt"])
            let value = try ProviderDirectIntake.opaque(c, "receipt")
            outcome = .state(.complete(ProviderIntakeReceipt(binding: binding, value: value)))
        case "invalid":
            try c.closed(["profile", "binding", "state", "field"])
            let field: String? = try c.nullable("field")
            if let field {
                _ = try checkedString(field, minimum: 1, maximum: 64, pattern: "[a-z][a-z0-9_]*")
            }
            outcome = .invalid(field)
        default:
            throw ContractViolation.invalidValue
        }
    }
}
