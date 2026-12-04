import Foundation
import XCTest
@testable import AtumNativeAPI

enum MobileRealmFixture {
    static let proofInfo = [
        "AtumRealmProof": "YES",
        "AtumRealmMASHost": "auth.atum.test",
        "AtumRealmMatrixHost": "matrix.example.test",
        "AtumRealmShellHost": "shell.example.test",
        "AtumRealmDriveHost": "drive.example.test",
    ]
}

final class MobileRealmTests: XCTestCase {
    private let info = MobileRealmFixture.proofInfo

    func testProductionIgnoresProofHostSettingsWhenDisabled() throws {
        var disabled = info
        disabled["AtumRealmProof"] = "NO"
        for settings in [[:], disabled] {
            let realm = try MobileRealm(info: settings)
            XCTAssertFalse(realm.isProof)
            XCTAssertEqual(realm.issuer, "https://auth.atumplatform.com/")
            XCTAssertEqual(realm.discoveryURL, MASProduction.discoveryURL)
            XCTAssertEqual(realm.homeserver, "https://chat.atumplatform.com/")
            XCTAssertEqual(realm.shellURL(MASHTTP.domainMeURL), MASHTTP.domainMeURL)
            XCTAssertTrue(realm.acceptsDriveHost("drive.atumplatform.com", permitsTestHost: false))
            XCTAssertFalse(realm.acceptsDriveHost("drive.example.test", permitsTestHost: false))
            XCTAssertEqual(realm.custodyName("active"), "active")
        }
    }

    func testProofSelectsAllFourServicesAndSeparatesCustody() throws {
        let realm = try MobileRealm(info: info)
        XCTAssertTrue(realm.isProof)
        XCTAssertEqual(realm.discoveryURL.absoluteString, "https://auth.atum.test/.well-known/openid-configuration")
        XCTAssertEqual(realm.homeserver, "https://matrix.example.test/")
        XCTAssertEqual(realm.shellURL(MASHTTP.domainMeURL).absoluteString, "https://shell.example.test/api/matrix/v1/me")
        XCTAssertEqual(realm.shellURL(MASHTTP.matrixBindingURL).host, "shell.example.test")
        let driveRoute = realm.shellURL(DriveContract.accountURL)
        XCTAssertEqual(driveRoute.absoluteString, "https://shell.example.test/api/matrix/v1/drive/account")
        XCTAssertTrue(realm.acceptsDriveHost("drive.example.test", permitsTestHost: false))
        XCTAssertFalse(realm.acceptsDriveHost("drive.atumplatform.com", permitsTestHost: false))
        XCTAssertFalse(realm.acceptsDriveHost("drive.atum.test", permitsTestHost: true))
        XCTAssertEqual(MASPublicClients.callback.absoluteString, "https://api.atumplatform.com/oauth/ios/callback")
        XCTAssertNotEqual(realm.custodyName("active"), "active")
        XCTAssertEqual(realm.custodyName("active"), try MobileRealm(info: info).custodyName("active"))
        var another = info
        another["AtumRealmDriveHost"] = "drive-two.example.test"
        XCTAssertNotEqual(realm.custodyName("active"), try MobileRealm(info: another).custodyName("active"))
    }

    func testProofRejectsMissingMalformedAndProductionHosts() {
        for value in [nil, "", "https://matrix.example.test", "matrix.example.test:443", "matrix.example.test/path",
                      "matrix.example.test?flag", "matrix.example.test.", "chat.atumplatform.com", "api.atumplatform.com"] {
            var invalid = info
            invalid["AtumRealmMatrixHost"] = value
            XCTAssertThrowsError(try MobileRealm(info: invalid)) { error in
                XCTAssertEqual(error as? OIDCFailure, .invalidConfiguration)
            }
        }
    }

    func testProofMetadataRejectsEndpointsOutsideItsIssuer() async throws {
        let realm = try MobileRealm(info: info)
        let transport = MASHTTP(protocols: [MASProtocol.self])
        defer { MASProtocol.state.reset() }
        func reply(jwksHost: String) -> MASProtocol.Reply {
            .json(Data("""
            {"issuer":"\(realm.issuer)","authorization_endpoint":"\(realm.issuer)authorize",
             "token_endpoint":"\(realm.issuer)token","jwks_uri":"https://\(jwksHost)/keys",
             "revocation_endpoint":"\(realm.issuer)revoke","id_token_signing_alg_values_supported":["RS256"],
             "code_challenge_methods_supported":["S256"]}
            """.utf8))
        }
        MASProtocol.state.handler = { _ in reply(jwksHost: "auth.atum.test") }
        let metadata = try await realm.metadata(using: transport)
        XCTAssertEqual(metadata.issuer, realm.issuer)
        MASProtocol.state.handler = { _ in reply(jwksHost: "foreign.test") }
        do {
            _ = try await realm.metadata(using: transport)
            XCTFail("Expected foreign MAS endpoint to be refused")
        } catch OIDCFailure.invalidConfiguration {}
        XCTAssertEqual(MASProtocol.state.requests.map(\.url), [realm.discoveryURL, realm.discoveryURL])
    }
}
