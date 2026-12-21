import Foundation

/// The way in the person chose on the native Welcome screen
/// (REQ-AUTH-UNIFIED-WELCOME-01). It travels to MAS as Atum's `atum_entry`
/// extension parameter on `/authorize`: MAS keeps every raw parameter on the
/// grant, and Atum's login template sends `apple`/`google` straight to that
/// provider and shows `email` as the email-only form. A MAS without that
/// template ignores it and shows its usual chooser. Re-authentication sends none.
public enum SignInEntry: String, Equatable, Sendable, CaseIterable {
    case apple, google, email
}

/// Public static clients deployed by the provider, 2026-10-07.
/// No credentials. Composition must still discover/verify MAS metadata and
/// bind both grant subjects to /me before publishing an account.
public enum MASProduction {
    public static let issuer = "https://auth.atumplatform.com/"
    public static let discoveryURL = URL(string: issuer + ".well-known/openid-configuration")!
    package static let matrixClientID = "01M4AFFPZ5299GNAEJFKC5HAF8"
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

    /// Check the SDK's combined authorization URL before opening the browser.
    /// Preserve the SDK's state, nonce and PKCE challenge.
    public static func checkedCombinedAuthorizationURL(_ raw: String, deviceID: String,
                                                       endpoint: URL) throws -> (url: URL, state: String, nonce: String) {
        let parameterNames: Set<String> = ["client_id", "redirect_uri", "response_type", "code_challenge_method",
                                           "code_challenge", "state", "nonce", "prompt", "scope"]
        guard deviceID.range(of: "\\A[A-Za-z0-9._-]{10,255}\\z", options: .regularExpression) != nil,
              var parts = URLComponents(string: raw),
              let items = parts.queryItems, items.count == parameterNames.count,
              var encoded = parts.percentEncodedQueryItems,
              Set(encoded.map(\.name)) == parameterNames,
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
              let challenge = fields["code_challenge"], Data(base64URL: challenge)?.count == 32,
              let state = fields["state"], isCombinedAuthorizationSecret(state),
              let nonce = fields["nonce"], isCombinedAuthorizationSecret(nonce),
              Set([state, nonce, challenge]).count == 3,
              fields["prompt"] == combinedAccountPrompt,
              scopes.count == expectedScopes.count, Set(scopes) == Set(expectedScopes) else {
            throw OIDCFailure.invalidConfiguration
        }
        var canonical = URLComponents()
        canonical.queryItems = [URLQueryItem(name: "scope", value: expected)]
        guard let scope = canonical.percentEncodedQueryItems?.first else { throw OIDCFailure.invalidConfiguration }
        encoded[scopeIndex] = scope
        parts.percentEncodedQueryItems = encoded
        guard let checked = parts.url else { throw OIDCFailure.invalidConfiguration }
        return (checked, state, nonce)
    }

    /// The Atum extension parameter that carries a `SignInEntry` to MAS.
    public static let entryParameter = "atum_entry"

    /// Adds exactly one `atum_entry` to an authorization URL that has already
    /// been checked (`checkedCombinedAuthorizationURL` stays strict on the SDK's
    /// own output). Every other item keeps its exact percent-encoding and order,
    /// so `state`, `nonce` and `code_challenge` are untouched; any `atum_entry`
    /// already present is replaced rather than repeated.
    public static func withEntry(_ url: URL, _ entry: SignInEntry) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var items = (parts.percentEncodedQueryItems ?? []).filter { $0.name != entryParameter }
        items.append(URLQueryItem(name: entryParameter, value: entry.rawValue))
        parts.percentEncodedQueryItems = items
        return parts.url ?? url
    }

    package static func isCombinedAuthorizationSecret(_ value: String) -> Bool {
        guard (22...86).contains(value.utf8.count), let bytes = Data(base64URL: value) else { return false }
        return (16...64).contains(bytes.count)
    }

    public static func metadata(using transport: MASHTTP = MASHTTP()) async throws -> MASMetadata {
        try await transport.discovery(at: discoveryURL, expectedIssuer: issuer)
    }
}
