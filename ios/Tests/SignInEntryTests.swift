import XCTest
import Foundation
@testable import AtumNativeAPI

/// REQ-AUTH-UNIFIED-WELCOME-01: the Welcome screen's way in reaches MAS as
/// exactly one `atum_entry`, added after the strict combined-URL check and
/// never touching the PKCE, state or nonce bindings.
final class SignInEntryTests: XCTestCase {
    private let endpoint = URL(string: "https://auth.example/authorize")!
    private let challenge = Data(repeating: 3, count: 32).base64URL
    private let sdkState = Data(repeating: 1, count: 16).base64URL
    private let sdkNonce = Data(repeating: 2, count: 16).base64URL

    /// The SDK's combined URL, as `OIDCSignInTests` builds it.
    private var sdkURL: String {
        endpoint.absoluteString + "?client_id=" + MASProduction.combinedMatrixClientID
            + "&redirect_uri=https%3A%2F%2Fapi.atumplatform.com%2Foauth%2Fios%2Fcallback"
            + "&response_type=code&code_challenge_method=S256&code_challenge=" + challenge
            + "&state=" + sdkState + "&nonce=" + sdkNonce + "&prompt=select_account"
            + "&scope=urn%3Amatrix%3Aclient%3Aapi%3A%2A+urn%3Amatrix%3Aclient%3Adevice%3AFIXTUREDEVICE+openid+urn%3Aatum%3Aaccount"
    }

    private func checked() throws -> URL {
        try MASProduction.checkedCombinedAuthorizationURL(sdkURL, deviceID: "FIXTUREDEVICE", endpoint: endpoint).url
    }

    func testTheContractValuesAreTheThreeWaysIn() {
        XCTAssertEqual(SignInEntry.allCases.map(\.rawValue), ["apple", "google", "email"])
        XCTAssertEqual(MASProduction.entryParameter, "atum_entry")
    }

    func testWithEntryAppendsExactlyOneItemAndKeepsEveryOtherByteAndOrder() throws {
        let base = try checked()
        let baseItems = try XCTUnwrap(URLComponents(url: base, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems)
        for entry in SignInEntry.allCases {
            let url = MASProduction.withEntry(base, entry)
            let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            let items = try XCTUnwrap(parts.percentEncodedQueryItems)
            XCTAssertEqual(items.count, baseItems.count + 1, "\(entry)")
            XCTAssertEqual(Array(items.dropLast()), baseItems, "\(entry): the checked items must not change")
            XCTAssertEqual(items.last, URLQueryItem(name: "atum_entry", value: entry.rawValue))
            XCTAssertEqual(items.filter { $0.name == "atum_entry" }.count, 1)
            XCTAssertEqual(parts.scheme, "https")
            XCTAssertEqual(parts.host, "auth.example")
            XCTAssertEqual(parts.path, "/authorize")
            let decoded = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(decoded["state"], sdkState)
            XCTAssertEqual(decoded["nonce"], sdkNonce)
            XCTAssertEqual(decoded["code_challenge"], challenge)
            XCTAssertEqual(decoded["prompt"], "select_account")
            XCTAssertEqual(decoded["scope"], MASProduction.combinedScopes(deviceID: "FIXTUREDEVICE"))
            XCTAssertEqual(url.absoluteString, base.absoluteString + "&atum_entry=" + entry.rawValue)
        }
    }

    func testWithEntryReplacesAnExistingEntryInsteadOfRepeatingIt() throws {
        let base = try checked()
        let once = MASProduction.withEntry(base, .google)
        let twice = MASProduction.withEntry(once, .apple)
        XCTAssertEqual(twice.absoluteString, base.absoluteString + "&atum_entry=apple")
        let duplicated = try XCTUnwrap(URL(string: base.absoluteString + "&atum_entry=google&atum_entry=email"))
        XCTAssertEqual(MASProduction.withEntry(duplicated, .email).absoluteString,
                       base.absoluteString + "&atum_entry=email")
        let bare = try XCTUnwrap(URL(string: "https://auth.example/authorize"))
        XCTAssertEqual(MASProduction.withEntry(bare, .apple).absoluteString,
                       "https://auth.example/authorize?atum_entry=apple")
    }

    /// The SDK's own output stays under the strict nine-parameter check: an
    /// `atum_entry` arriving from the SDK is still refused.
    func testTheStrictCheckerStillRefusesAnEntryFromTheSDK() throws {
        XCTAssertNoThrow(try checked())
        for entry in SignInEntry.allCases {
            XCTAssertThrowsError(try MASProduction.checkedCombinedAuthorizationURL(
                sdkURL + "&atum_entry=" + entry.rawValue, deviceID: "FIXTUREDEVICE", endpoint: endpoint))
        }
        let withEntry = MASProduction.withEntry(try checked(), .apple)
        XCTAssertThrowsError(try MASProduction.checkedCombinedAuthorizationURL(
            withEntry.absoluteString, deviceID: "FIXTUREDEVICE", endpoint: endpoint))
    }

    @MainActor func testLegacyFlowCarriesTheEntryOnlyWhenGiven() throws {
        let metadata = try MASMetadata.decode(JSONSerialization.data(withJSONObject: [
            "issuer": "https://auth.atum.test/", "authorization_endpoint": "https://auth.atum.test/oauth2/authorize",
            "token_endpoint": "https://auth.atum.test/oauth2/token", "jwks_uri": "https://auth.atum.test/oauth2/keys",
            "revocation_endpoint": "https://auth.atum.test/oauth2/revoke", "id_token_signing_alg_values_supported": ["ES256"],
            "code_challenge_methods_supported": ["S256"]]), expectedIssuer: "https://auth.atum.test/")
        let clients = try MASPublicClients(matrix: "01JPHNMXPQ7R8S9T0V2W3X4Y5Z", domain: "01JPHNDXPQ7R8S9T0V2W3X4Y5Z")
        let flows = OIDCFlows()
        func items(_ flow: OIDCFlow) -> [URLQueryItem] {
            URLComponents(url: flow.authorizationURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        }

        let plain = try flows.begin(.matrix(deviceID: "P2-DEVICE"), clients: clients, metadata: metadata)
        XCTAssertFalse(items(plain).contains { $0.name == "atum_entry" })
        XCTAssertEqual(items(plain).count, 8)

        for entry in SignInEntry.allCases {
            let flow = try flows.begin(.matrix(deviceID: "P2-DEVICE"), clients: clients, metadata: metadata, entry: entry)
            let query = items(flow)
            XCTAssertEqual(query.count, 9, "\(entry)")
            XCTAssertEqual(query.filter { $0.name == "atum_entry" }, [URLQueryItem(name: "atum_entry", value: entry.rawValue)])
            let fields = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(fields["state"], flow.state)
            XCTAssertEqual(fields["nonce"], flow.nonce)
            XCTAssertEqual(fields["code_challenge"], OIDCFlows.challenge(flow.verifier))
            XCTAssertNil(fields["prompt"])
        }
        // Re-authentication never sends one.
        let reauth = try flows.beginReauthentication(clientID: "01JPHNMXPQ7R8S9T0V2W3X4Y5Z",
                                                     nonce: String(repeating: "A", count: 43), metadata: metadata)
        XCTAssertFalse(items(reauth).contains { $0.name == "atum_entry" })
        flows.cancelAll()
    }
}
