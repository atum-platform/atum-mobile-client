import Foundation

public enum MatrixSDKBindingFailure: Error, Equatable {
    case malformed, mismatch
    case refused(Int)
}

/// The static-client OAuth session returned by the SDK. A session alone is
/// insufficient to establish the MAS subject or the access token's expiry.
public struct MatrixSDKGrant: Sendable, CustomDebugStringConvertible {
    package let accessToken, refreshToken, userID, deviceID, homeserver, clientID: String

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

/// The required native-auth HTTP v1 binding facts. Only the pinned transport
/// and custody path can turn these facts into an admitted session.
package struct MatrixSDKBinding: Decodable {
    package let issuer, subject, clientID, deviceID: String
    package let expiresAt, notBefore: Int64

    private static let fields: Set<String> = [
        "issuer", "subject", "clientId", "deviceId", "expiresAt", "notBefore", "scopeFamily"
    ]
    // Track nesting outside string tokens. Foundation's keyed decoder collapses
    // duplicate members, so check the keys that can contribute binding facts.
    private static let tokens = try! NSRegularExpression(pattern: #""(?:[^"\\]|\\.)*"([ \t\r\n]*:)?|[{}\[\]]"#)

    package init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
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

    package static func decode(_ data: Data) throws -> Self {
        do {
            guard data.count <= 8192, let json = String(data: data, encoding: .utf8),
                  hasUniqueFields(fields, in: json) else {
                throw MatrixSDKBindingFailure.malformed
            }
            return try NativeAPI.decode(Self.self, from: data)
        } catch { throw MatrixSDKBindingFailure.malformed }
    }

    private static func hasUniqueFields(_ fields: Set<String>, in json: String) -> Bool {
        var depth = 0
        var seen: Set<String> = []
        let decoder = JSONDecoder()
        for token in tokens.matches(in: json, range: NSRange(json.startIndex..., in: json)) {
            guard let range = Range(token.range, in: json) else { return false }
            switch json[range] {
            case "{", "[": depth += 1
            case "}", "]": depth -= 1
            default:
                guard depth == 1, let delimiter = Range(token.range(at: 1), in: json) else { continue }
                guard let key = try? decoder.decode(String.self, from: Data(json[range.lowerBound..<delimiter.lowerBound].utf8))
                else { return false }
                if fields.contains(key), !seen.insert(key).inserted { return false }
            }
        }
        return true
    }

    package func expiry(issuer: String, subject: String, clientID: String, deviceID: String, now: Date) throws -> Date {
        let epoch = now.timeIntervalSince1970
        guard self.issuer == issuer, self.subject.utf8.elementsEqual(subject.utf8), self.clientID == clientID,
              self.deviceID == deviceID, Double(expiresAt) > epoch, Double(notBefore) <= epoch + 5 else {
            throw MatrixSDKBindingFailure.mismatch
        }
        return Date(timeIntervalSince1970: Double(expiresAt))
    }

    package static func refusal(status: Int, body: Data?) -> MatrixSDKBindingFailure {
        guard [400, 401, 403, 404, 503].contains(status), let body, body.count <= 128,
              let json = String(data: body, encoding: .utf8),
              hasUniqueFields(["error"], in: json),
              let refusal = try? JSONDecoder().decode(Refusal.self, from: body),
              refusal.error == "matrix_\(status)" else { return .malformed }
        return .refused(status)
    }

    private struct Refusal: Decodable { let error: String }
}
