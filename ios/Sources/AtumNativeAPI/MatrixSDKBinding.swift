import Foundation

public enum MatrixSDKBindingFailure: Error, Equatable {
    case malformed, mismatch
    case refused(Int)
}

/// The static-client OAuth session returned by the SDK. A session alone is
/// insufficient to establish the MAS subject or the access token's expiry.
public struct MatrixSDKGrant: Sendable, CustomDebugStringConvertible {
    let accessToken, refreshToken, userID, deviceID, homeserver, clientID: String

    public init(accessToken: String, refreshToken: String, userID: String, deviceID: String,
                homeserver: String, clientID: String) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.userID = userID
        self.deviceID = deviceID
        self.homeserver = homeserver
        self.clientID = clientID
    }

    public var debugDescription: String { "MatrixSDKGrant(<credentials and identity redacted>)" }
}

/// The closed native-auth HTTP v1 binding response. Only the pinned transport
/// and custody path can turn these facts into an admitted session.
struct MatrixSDKBinding: Decodable {
    let issuer, subject, clientID, deviceID: String
    let expiresAt, notBefore: Int64

    private static let fields: Set<String> = [
        "issuer", "subject", "clientId", "deviceId", "expiresAt", "notBefore", "scopeFamily"
    ]
    // Match JSON string tokens, capturing the delimiter only for object keys.
    // Foundation's keyed decoder collapses duplicate members.
    private static let strings = try! NSRegularExpression(pattern: #""(?:[^"\\]|\\.)*"([ \t\r\n]*:)?"#)

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        guard Set(c.allKeys.map(\.stringValue)) == Self.fields else { throw MatrixSDKBindingFailure.malformed }
        issuer = try c.string("issuer", minimum: 9, maximum: 2048)
        subject = try c.string("subject", minimum: 1, maximum: 1024)
        clientID = try c.string("clientId", minimum: 1, maximum: 256)
        deviceID = try c.string("deviceId", minimum: 1, maximum: 255)
        expiresAt = try c.integer("expiresAt")
        notBefore = try c.integer("notBefore")
        guard try c.value("scopeFamily", as: String.self) == "matrix", expiresAt > notBefore else {
            throw MatrixSDKBindingFailure.malformed
        }
    }

    static func decode(_ data: Data) throws -> Self {
        do {
            guard data.count <= 8192, let json = String(data: data, encoding: .utf8),
                  strings.matches(in: json, range: NSRange(json.startIndex..., in: json))
                    .filter({ $0.range(at: 1).location != NSNotFound }).count == fields.count else {
                throw MatrixSDKBindingFailure.malformed
            }
            return try NativeAPI.decode(Self.self, from: data)
        } catch { throw MatrixSDKBindingFailure.malformed }
    }

    func expiry(issuer: String, subject: String, clientID: String, deviceID: String, now: Date) throws -> Date {
        let epoch = now.timeIntervalSince1970
        guard self.issuer == issuer, self.subject == subject, self.clientID == clientID,
              self.deviceID == deviceID, Double(expiresAt) > epoch, Double(notBefore) <= epoch + 5 else {
            throw MatrixSDKBindingFailure.mismatch
        }
        return Date(timeIntervalSince1970: Double(expiresAt))
    }

    static func refusal(status: Int, body: Data?) -> MatrixSDKBindingFailure {
        guard [400, 401, 403, 404, 503].contains(status), let body, body.count <= 128,
              let json = String(data: body, encoding: .utf8),
              strings.matches(in: json, range: NSRange(json.startIndex..., in: json))
                .filter({ $0.range(at: 1).location != NSNotFound }).count == 1,
              let object = try? JSONDecoder().decode([String: String].self, from: body),
              object == ["error": "matrix_\(status)"] else { return .malformed }
        return .refused(status)
    }
}
