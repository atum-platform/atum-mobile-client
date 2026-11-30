import Foundation

/// Public static clients deployed by the provider, 2026-10-07.
/// No credentials. Composition must still discover/verify MAS metadata and
/// bind both grant subjects to /me before publishing an account.
public enum MASProduction {
    public static let issuer = "https://auth.atumplatform.com/"
    public static let discoveryURL = URL(string: issuer + ".well-known/openid-configuration")!
    static let matrixClientID = "01M4AFFPZ5299GNAEJFKC5HAF8"
    public static let combinedMatrixClientID = "01MDQW96M08CJ0D1ZS9C69PAMX"
    public static let combinedAccountScope = "urn:atum:account"
    public static let combinedAccountPrompt = "select_account"

    public static func clients(combinedMatrixGrant: Bool = false) throws -> MASPublicClients {
        try MASPublicClients(matrix: combinedMatrixGrant ? combinedMatrixClientID : matrixClientID,
                             domain: "01M4AFFPZJKYKMRFVGWZ1GP3FJ")
    }

    public static func combinedScopes(deviceID: String) -> String {
        "openid urn:matrix:client:api:* urn:matrix:client:device:\(deviceID) " + combinedAccountScope
    }

    /// Check rc2's authorization URL and present the validated scope set in
    /// contract order, preserving the SDK's state, PKCE and other parameters.
    public static func checkedCombinedAuthorizationURL(_ raw: String, deviceID: String,
                                                       endpoint: URL) throws -> (URL, String) {
        guard deviceID.range(of: "\\A[A-Za-z0-9._-]{10,255}\\z", options: .regularExpression) != nil,
              var parts = URLComponents(string: raw),
              let items = parts.queryItems, Set(items.map(\.name)).count == items.count,
              var encoded = parts.percentEncodedQueryItems,
              let scopeIndex = encoded.firstIndex(where: { $0.name == "scope" }) else {
            throw OIDCFailure.invalidConfiguration
        }
        parts.query = nil
        let fields = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        let expected = combinedScopes(deviceID: deviceID)
        let scopes = encoded[scopeIndex].value?.replacingOccurrences(of: "+", with: " ")
            .removingPercentEncoding?.split(separator: " ") ?? []
        let expectedScopes = expected.split(separator: " ")
        guard parts.url == endpoint,
              fields["client_id"] == combinedMatrixClientID,
              fields["redirect_uri"] == MASPublicClients.callback.absoluteString,
              fields["response_type"] == "code", fields["code_challenge_method"] == "S256",
              fields["code_challenge"]?.isEmpty == false, let state = fields["state"], !state.isEmpty,
              fields["prompt"] == combinedAccountPrompt, fields["login_hint"] == nil,
              scopes.count == expectedScopes.count, Set(scopes) == Set(expectedScopes) else {
            throw OIDCFailure.invalidConfiguration
        }
        var canonical = URLComponents()
        canonical.queryItems = [URLQueryItem(name: "scope", value: expected)]
        guard let scope = canonical.percentEncodedQueryItems?.first else { throw OIDCFailure.invalidConfiguration }
        encoded[scopeIndex] = scope
        parts.percentEncodedQueryItems = encoded
        guard let checked = parts.url else { throw OIDCFailure.invalidConfiguration }
        return (checked, state)
    }

    static var admitsExistingCombinedGrant: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    public static func metadata(using transport: MASHTTP = MASHTTP()) async throws -> MASMetadata {
        try await transport.discovery(at: discoveryURL, expectedIssuer: issuer)
    }
}
