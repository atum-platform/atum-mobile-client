import CryptoKit
import Foundation

/// The four service origins form one build-time selection. The app and its
/// extensions read the same settings from their signed Info.plists.
public struct MobileRealm: Sendable {
    static let production = Self(
        masHost: "auth.atumplatform.com", matrixHost: "chat.atumplatform.com",
        shellHost: "api.atumplatform.com", driveHost: "drive.atumplatform.com", custodySuffix: ""
    )

    public static let current: Self = {
        do { return try Self(info: Bundle.main.infoDictionary ?? [:]) }
        catch { preconditionFailure("Invalid disposable realm build configuration") }
    }()

    let masHost, matrixHost, shellHost, driveHost: String
    private let custodySuffix: String
    public var isProof: Bool { !custodySuffix.isEmpty }
    var issuer: String { "https://\(masHost)/" }
    var homeserver: String { "https://\(matrixHost)/" }
    var shellOrigin: String { "https://\(shellHost)" }
    var discoveryURL: URL { URL(string: issuer + ".well-known/openid-configuration")! }

    private init(masHost: String, matrixHost: String, shellHost: String, driveHost: String, custodySuffix: String) {
        self.masHost = masHost
        self.matrixHost = matrixHost
        self.shellHost = shellHost
        self.driveHost = driveHost
        self.custodySuffix = custodySuffix
    }

    init(info: [String: Any]) throws {
        guard info["AtumRealmProof"] as? String == "YES" else {
            self = .production
            return
        }
        let keys = ["AtumRealmMASHost", "AtumRealmMatrixHost", "AtumRealmShellHost", "AtumRealmDriveHost"]
        let production = Self.production
        let productionHosts = [production.masHost, production.matrixHost, production.shellHost, production.driveHost]
        let hosts = try keys.map { key in
            guard let host = info[key] as? String, host.utf8.count <= 253,
                  host.range(of: #"\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?\z"#,
                             options: .regularExpression) != nil,
                  !productionHosts.contains(host) else { throw OIDCFailure.invalidConfiguration }
            return host
        }
        let digest = SHA256.hash(data: Data(hosts.joined(separator: "\n").utf8))
        self.init(masHost: hosts[0], matrixHost: hosts[1], shellHost: hosts[2], driveHost: hosts[3],
                  custodySuffix: ".proof." + digest.map { String(format: "%02x", $0) }.joined())
    }

    /// Keep existing on-device names byte-for-byte for ordinary builds.
    public func custodyName(_ name: String) -> String { name + custodySuffix }

    /// Root for the Home snapshot and catalog avatar bytes. Keep the shipped
    /// locations at the top level and give each proof realm its own subtree.
    public func chatCacheDirectory(base: URL? = nil) -> URL {
        let base = base
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return isProof ? base.appendingPathComponent(custodyName("AtumChat"), isDirectory: true) : base
    }

    /// A leading prefix keeps the shipped resolved-model cleanup disjoint
    /// from proof keys, even when a sign-out has no account to target.
    public var modelNameCachePrefix: String {
        isProof ? custodyName("AtumModelNames") + "." : ""
    }

    public func metadata(using transport: MASHTTP) async throws -> MASMetadata {
        let metadata = try await transport.discovery(at: discoveryURL, expectedIssuer: issuer)
        if isProof {
            guard [metadata.authorizationEndpoint, metadata.tokenEndpoint, metadata.jwksURI, metadata.revocationEndpoint]
                .allSatisfy({ $0.host == masHost && $0.port == nil }) else { throw OIDCFailure.invalidConfiguration }
        }
        return metadata
    }

    /// Rebase the native client's already-validated Shell route, preserving
    /// its exact path and query. The associated OAuth callback is independent.
    func shellURL(_ route: URL) -> URL {
        guard isProof else { return route }
        var parts = URLComponents(url: route, resolvingAgainstBaseURL: false)!
        parts.host = shellHost
        return parts.url!
    }

    func acceptsDriveHost(_ host: String?, permitsTestHost: Bool) -> Bool {
        host == driveHost || (permitsTestHost && !isProof && host == "drive.atum.test")
    }
}
