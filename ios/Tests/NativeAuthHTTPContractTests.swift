import Foundation
import XCTest
@testable import AtumNativeAPI

struct NativeAuthHTTPFixture: Decodable {
    private struct Pack: Decodable {
        let schemaVersion: Int
        let responses: [NativeAuthHTTPFixture]
    }

    let name: String
    let status: Int
    let headers: [String: String]
    let body: String
    var data: Data { Data(body.utf8) }
    var reply: MASProtocol.Reply { .init(status: status, headers: headers, chunks: [data]) }

    static func all() throws -> [Self] {
        let directory = try XCTUnwrap(Bundle.module.url(forResource: "native-auth-http-v1", withExtension: nil))
        let pack = try JSONDecoder().decode(Pack.self, from: Data(contentsOf: directory.appendingPathComponent("responses.json")))
        XCTAssertEqual(pack.schemaVersion, 1)
        XCTAssertEqual(Set(pack.responses.map(\.name)).count, pack.responses.count)
        return pack.responses
    }

    static func named(_ name: String) throws -> Self {
        try XCTUnwrap(all().first { $0.name == name }, name)
    }
}

final class NativeAuthHTTPContractTests: XCTestCase {
    /// Models the incident-era client's exact /me allowlist so a newer
    /// tolerant decoder cannot mask a producer regression for installed builds.
    private struct ClosedMeV16: Decodable {
        let identity: OIDCMe

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Field.self)
            try fields.closed(["issuer", "subject", "principal", "betaFeatures"])
            identity = try OIDCMe(from: decoder)
        }
    }

    func testEveryGeneratedResponseDecodesOnItsVersionedPath() throws {
        for fixture in try NativeAuthHTTPFixture.all() {
            XCTAssertEqual(fixture.headers["Content-Type"], "application/json", fixture.name)
            switch (fixture.status, fixture.name.contains("-me-")) {
            case (200, true):
                let me = try NativeAPI.decode(OIDCMe.self, from: fixture.data)
                XCTAssertEqual(me.issuer, MASProduction.issuer)
                XCTAssertEqual(me.betaFeatures, fixture.name == "native-me-handled")
                XCTAssertEqual(try NativeAPI.decode(ClosedMeV16.self, from: fixture.data).identity, me)
            case (200, false):
                XCTAssertEqual(try DriveAccount.decode(fixture.data).state, .active)
            default:
                let failure = try NativeHTTPFailure(status: fixture.status, headers: fixture.headers, body: fixture.data)
                XCTAssertEqual(failure.response.error.status, fixture.status)
                XCTAssertEqual(failure.retryAfterSeconds, fixture.status == 429 ? 12 : nil)
                XCTAssertThrowsError(try NativeAPI.decode(OIDCMe.self, from: fixture.data), fixture.name)
            }
        }
    }

    func testGeneratedMeAllowsMetadataButRequiresTypedIdentity() throws {
        let fixture = try NativeAuthHTTPFixture.named("native-me-handled")
        let expected = try NativeAPI.decode(OIDCMe.self, from: fixture.data)
        let extended = Data(#"{"presentation":{"v":2},"betaFeatures":true,"principal":"\#(expected.principal.rawValue)","subject":"\#(expected.subject)","issuer":"\#(expected.issuer)"}"#.utf8)
        XCTAssertEqual(try NativeAPI.decode(OIDCMe.self, from: extended), expected)
        XCTAssertThrowsError(try NativeAPI.decode(ClosedMeV16.self, from: extended))
        for (key, value) in [("subject", nil), ("subject", 7), ("issuer", "http://bad.invalid/"),
                             ("principal", "invalid"), ("betaFeatures", "true")] as [(String, Any?)] {
            var body = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture.data) as? [String: Any])
            body[key] = value
            XCTAssertThrowsError(try NativeAPI.decode(OIDCMe.self, from: JSONSerialization.data(withJSONObject: body)), key)
        }
    }

    func testNativeErrorExtensionsPreserveStatusRetryAndCredentialChecks() throws {
        let body = Data(#"{"error":"matrix_429","details":{"reason":"busy","future":{"version":2}},"newMetadata":true}"#.utf8)
        let headers = ["Retry-After": "12"]
        let failure = try NativeHTTPFailure(status: 429, headers: headers, body: body)
        XCTAssertEqual(failure.response.details?.reason, "busy")
        XCTAssertEqual(failure.retryAfterSeconds, 12)
        XCTAssertThrowsError(try NativeHTTPFailure(status: 429, headers: [:], body: body))
        XCTAssertThrowsError(try NativeHTTPFailure(status: 503, headers: headers, body: body))
        let forbidden = Data(#"{"error":"matrix_429","future":[{"access_token":"fixture-only"}]}"#.utf8)
        XCTAssertThrowsError(try NativeHTTPFailure(status: 429, headers: headers, body: forbidden)) {
            XCTAssertEqual($0 as? ContractViolation, .forbiddenField)
        }
    }
}
