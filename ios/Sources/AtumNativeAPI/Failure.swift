import Foundation

public struct NativeErrorResponse: Decodable, Equatable, Sendable {
    /// Versioned Company refusals carry a closed set of public facts.
    private static let requiresClosedFields = CodingUserInfoKey(rawValue: "AtumNativeAPI.closedError")!

    static func decode(_ data: Data, requiresClosedFields: Bool) throws -> Self {
        let userInfo: [CodingUserInfoKey: Any] = requiresClosedFields
            ? [Self.requiresClosedFields: true] : [:]
        return try NativeAPI.decode(Self.self, from: data, userInfo: userInfo)
    }

    public enum Code: String, Decodable, Sendable {
        case badRequest = "matrix_400", unauthenticated = "matrix_401", denied = "matrix_403", notFound = "matrix_404"
        case conflict = "matrix_409", rateLimited = "matrix_429", unavailable = "matrix_503"
        public var status: Int { Int(rawValue.dropFirst(7))! }
    }
    public struct Details: Decodable, Equatable, Sendable {
        public let reason, launchError: String?
        /// The seat price a `hire_required` / `hire_insufficient_protons`
        /// refusal carries (platform 0314 `hireRefusalDetails`), in whole
        /// Protons. A malformed price is absent, never a failed refusal.
        public let hirePriceProtons: Int64?
        public init(from decoder: Decoder) throws {
            let c = try decoder.openFields()
            if decoder.userInfo[NativeErrorResponse.requiresClosedFields] != nil {
                try c.closed(["reason", "launch_error", "hire"])
            }
            reason = try c.optional("reason"); launchError = try c.optional("launch_error")
            for value in [reason, launchError].compactMap({ $0 }) {
                _ = try checkedString(value, minimum: 1, maximum: 64, pattern: "[a-z][a-z0-9_]*")
            }
            hirePriceProtons = c.lossyNullable("hire", as: HirePrice.self)?.protons
        }
    }
    private struct HirePrice: Decodable {
        let protons: Int64
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            protons = try c.integer("price_protons")
        }
    }
    public let error: Code
    public let details: Details?
    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        if decoder.userInfo[Self.requiresClosedFields] != nil {
            try c.closed(["error", "details"])
        }
        error = try c.value("error"); details = try c.optional("details")
    }
}

public struct NativeHTTPFailure: Equatable, Sendable {
    public let response: NativeErrorResponse
    public let retryAfterSeconds: Int64?
    public init(status: Int, headers: [String: String], body: Data) throws {
        try self.init(status: status, headers: headers, body: body, requiresClosedFields: false)
    }

    init(status: Int, headers: [String: String], body: Data, requiresClosedFields: Bool) throws {
        response = try NativeErrorResponse.decode(body, requiresClosedFields: requiresClosedFields)
        guard status == response.error.status else { throw ContractViolation.statusMismatch }
        if response.error == .rateLimited {
            let values = headers.filter { $0.key.lowercased() == "retry-after" }.map(\.value)
            guard values.count == 1, let raw = values.first,
                  !raw.isEmpty, raw.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let seconds = Int64(raw), seconds <= NativeAPI.maximumInteger else { throw ContractViolation.retryAfterRequired }
            retryAfterSeconds = seconds
        } else { retryAfterSeconds = nil }
    }
    /// Metadata for a future transport. Does not schedule retries, refresh a
    /// grant or mutate Matrix state. Missing 503 reason means unavailable.
    public var cloudUnavailable: Bool {
        response.error == .unavailable && (response.details?.reason == nil || response.details?.reason == "unavailable")
    }
}
