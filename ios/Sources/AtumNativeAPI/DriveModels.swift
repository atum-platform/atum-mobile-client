import CryptoKit
import Foundation

public enum DriveContract {
    public static let id = "atum.mobile-drive/1"
    public static let digest = "1b7a3a2d4bc41efe361449327874c38c594393a7828861b2f2811e256a54139e"
    public static let discoveryURL = URL(
        string: "https://auth.atumplatform.com/.well-known/openid-configuration"
    )!
    public static let accountURL = URL(
        string: "https://api.atumplatform.com/api/matrix/v1/drive/account"
    )!
    static let forbiddenProviderFields: Set<String> = [
        "clientSecret", "client_secret", "accessToken", "refreshToken",
        "subject", "principal", "owner", "opencloudUserId", "personalSpaceId",
        "rawError", "stderr",
    ]
    /// Raw LibreGraph metadata legitimately contains `owner`, user IDs and
    /// parent references. Reject only credential-bearing keys at this
    /// boundary; typed decoders ignore every other unknown metadata field.
    static let forbiddenRawGraphFields: Set<String> = [
        "accessToken", "access_token", "refreshToken", "refresh_token",
        "clientSecret", "client_secret", "token", "Token", "credential", "Credential",
        "password", "Password", "secret", "authorization", "Authorization",
    ]
}

public enum DriveAccountState: String, Codable, CaseIterable, Sendable {
    case provisioning, active, suspended, deleting, deleted
}

public struct DriveClientRegistration: Equatable, Sendable {
    public let clientID: String

    public static func decode(_ data: Data) throws -> Self {
        do {
            let value = try NativeAPI.decode(
                Payload.self,
                from: data,
                forbidden: DriveContract.forbiddenProviderFields
            )
            return DriveClientRegistration(clientID: value.clientID)
        } catch {
            throw DriveFailure.invalidResponse
        }
    }

    private struct Payload: Decodable {
        let clientID: String

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed([
                "client_id", "client_name", "client_auth_method", "redirect_uris",
                "scopes", "pkce_method", "state", "nonce", "dynamic_registration",
            ])
            clientID = try c.string(
                "client_id", minimum: 26, maximum: 26,
                pattern: "[0-9A-HJKMNP-TV-Z]{26}"
            )
            guard clientID == MASPublicClients.drive,
                  try c.value("client_name", as: String.self) == "Atum for iPhone (Drive)",
                  try c.value("client_auth_method", as: String.self) == "none",
                  try c.value("redirect_uris", as: [String].self)
                    == [MASPublicClients.callback.absoluteString],
                  try c.value("scopes", as: [String].self) == ["openid"],
                  try c.value("pkce_method", as: String.self) == "S256",
                  try c.value("state", as: Bool.self),
                  try c.value("nonce", as: Bool.self),
                  try !c.value("dynamic_registration", as: Bool.self) else {
                throw ContractViolation.invariant
            }
        }
    }
}

public struct DriveAdmission: Equatable, Sendable {
    public let clientID: String

    public static func decode(_ data: Data) throws -> Self {
        do {
            let value = try NativeAPI.decode(
                Payload.self,
                from: data,
                forbidden: DriveContract.forbiddenProviderFields
            )
            return DriveAdmission(clientID: value.clientID)
        } catch {
            throw DriveFailure.invalidResponse
        }
    }

    private struct Payload: Decodable {
        let clientID: String

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["active", "tokenType", "clientId", "scope"])
            guard try c.value("active", as: Bool.self),
                  try c.value("tokenType", as: String.self) == "access_token",
                  try c.value("scope", as: String.self) == "openid" else {
                throw ContractViolation.invariant
            }
            clientID = try c.string(
                "clientId", minimum: 26, maximum: 26,
                pattern: "[0-9A-HJKMNP-TV-Z]{26}"
            )
            guard [MASPublicClients.drive, "01JDRVCMPNXQ7R8S9T0V2W3X4Y"].contains(clientID) else {
                throw ContractViolation.invariant
            }
        }
    }
}

public struct DriveAccount: Equatable, Sendable {
    public let state: DriveAccountState
    public let serverURL: URL

    public static func decode(_ data: Data) throws -> Self {
        do {
            return try NativeAPI.decode(
                Payload.self,
                from: data,
                forbidden: DriveContract.forbiddenProviderFields
            ).value
        } catch {
            throw DriveFailure.invalidResponse
        }
    }

    private struct Payload: Decodable {
        let value: DriveAccount

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["state", "serverUrl"])
            let state = try c.value("state", as: DriveAccountState.self)
            let raw = try c.string("serverUrl", minimum: 9, maximum: 2_048)
            guard let url = URL(string: raw), url.absoluteString == raw,
                  url.scheme == "https", url.host?.isEmpty == false,
                  url.port == nil, url.user == nil, url.password == nil,
                  url.path == "", url.query == nil, url.fragment == nil else {
                throw ContractViolation.invalidValue
            }
            value = DriveAccount(state: state, serverURL: url)
        }
    }
}

public enum DriveItemKind: String, Codable, Sendable {
    case file, folder
}

public struct DriveItem: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let kind: DriveItemKind
    public let etag: String
    public let size: Int64
    /// The file's WebDAV address. The Graph client resolves it from the
    /// space-relative path when the listing omits it. Folders use their ID.
    public let webDavURL: URL?
    public let modifiedAt: Date?
    public let mimeType: String?
    public let parentDriveID: String?
    public let parentID: String?

    public init(id: String, name: String, kind: DriveItemKind, etag: String,
                size: Int64, webDavURL: URL?, modifiedAt: Date? = nil,
                mimeType: String? = nil, parentDriveID: String? = nil,
                parentID: String? = nil) throws {
        self.id = try checkedString(id, minimum: 1, maximum: 1_024)
        self.name = try checkedString(
            name,
            minimum: 1,
            maximum: 255,
            pattern: "[^/\\\\\\u0000-\\u001f]+"
        )
        self.kind = kind
        self.etag = try checkedString(etag, minimum: 1, maximum: 1_024)
        guard (0...NativeAPI.maximumInteger).contains(size),
              kind == .folder || webDavURL != nil else {
            throw ContractViolation.invalidValue
        }
        if let webDavURL {
            guard webDavURL.scheme == "https", webDavURL.host?.isEmpty == false,
                  webDavURL.user == nil, webDavURL.password == nil,
                  webDavURL.fragment == nil,
                  webDavURL.path.hasPrefix("/dav/spaces/") else {
                throw ContractViolation.invalidValue
            }
        }
        self.size = size
        self.webDavURL = webDavURL
        self.modifiedAt = modifiedAt
        if let mimeType {
            self.mimeType = try checkedString(mimeType, minimum: 1, maximum: 255)
        } else {
            self.mimeType = nil
        }
        self.parentDriveID = try parentDriveID.map {
            try checkedString($0, minimum: 3, maximum: 512)
        }
        self.parentID = try parentID.map {
            try checkedString($0, minimum: 1, maximum: 1_024)
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, name, kind, etag, size, webDavURL = "webDavUrl", modifiedAt, mimeType
        case parentDriveID, parentID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let all = Set(c.allKeys)
        let allowed: Set<CodingKeys> = [.id, .name, .kind, .etag, .size, .webDavURL,
                                        .modifiedAt, .mimeType, .parentDriveID, .parentID]
        guard all.isSubset(of: allowed) else { throw ContractViolation.unknownField }
        try self.init(
            id: c.decode(String.self, forKey: .id),
            name: c.decode(String.self, forKey: .name),
            kind: c.decode(DriveItemKind.self, forKey: .kind),
            etag: c.decode(String.self, forKey: .etag),
            size: c.decode(Int64.self, forKey: .size),
            webDavURL: c.decodeIfPresent(URL.self, forKey: .webDavURL),
            modifiedAt: c.decodeIfPresent(Date.self, forKey: .modifiedAt),
            mimeType: c.decodeIfPresent(String.self, forKey: .mimeType),
            parentDriveID: c.decodeIfPresent(String.self, forKey: .parentDriveID),
            parentID: c.decodeIfPresent(String.self, forKey: .parentID)
        )
    }
}

public struct DrivePage: Codable, Equatable, Sendable {
    /// A stable local key for the personal root. It is not sent to the server.
    public static let rootParentID = "__atum_personal_drive_root__"

    public let driveID: String
    public let parentID: String
    public let items: [DriveItem]
    public let isTruncated: Bool

    public init(driveID: String, parentID: String, items: [DriveItem],
                isTruncated: Bool = false) throws {
        self.driveID = try checkedString(
            driveID,
            minimum: 3,
            maximum: 512,
            pattern: "[!-#%-~]+[$][!-#%-~]+"
        )
        self.parentID = try checkedString(parentID, minimum: 1, maximum: 1_024)
        guard items.count <= 5_000, Set(items.map(\.id)).count == items.count else {
            throw ContractViolation.invalidValue
        }
        // Desktop parity (atum-desktop `matrix/drive.ts` listing filter): names
        // starting with "." are hidden engine, sync or system entries and never
        // appear in Drive. Filtering here covers network pages, cached pages
        // decoded from disk, and contract fixtures alike.
        self.items = items.filter { !$0.name.hasPrefix(".") }
        self.isTruncated = isTruncated
    }

    private enum CodingKeys: String, CodingKey {
        case driveID, parentID, items, isTruncated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            driveID: c.decode(String.self, forKey: .driveID),
            parentID: c.decode(String.self, forKey: .parentID),
            items: c.decode([DriveItem].self, forKey: .items),
            isTruncated: c.decodeIfPresent(Bool.self, forKey: .isTruncated) ?? false
        )
    }

    /// Decodes the frozen `ios.drive_page` fixture shape. Incomplete pages are
    /// rejected, so an error can never overwrite a last-good listing.
    public static func decodeContract(_ data: Data) throws -> Self {
        do {
            return try NativeAPI.decode(
                ContractPayload.self,
                from: data,
                forbidden: DriveContract.forbiddenProviderFields
            ).page
        } catch {
            throw DriveFailure.invalidResponse
        }
    }

    private struct ContractPayload: Decodable {
        let page: DrivePage

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["driveId", "parentId", "complete", "items", "nextCursor"])
            guard try c.value("complete", as: Bool.self) else {
                throw ContractViolation.invariant
            }
            page = try DrivePage(
                driveID: c.string("driveId", minimum: 3, maximum: 512),
                parentID: c.string("parentId", minimum: 1, maximum: 1_024),
                items: c.value("items"),
                isTruncated: false
            )
            if let cursor: String = try c.optional("nextCursor") {
                _ = try checkedString(cursor, minimum: 1, maximum: 4_096)
            }
        }
    }
}

public struct DriveSpace: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) throws {
        self.id = try checkedString(id, minimum: 3, maximum: 512)
        self.name = try checkedString(name, minimum: 1, maximum: 255)
    }
}

public struct DriveDownload: Equatable, Sendable {
    public let itemID: String
    public let etag: String
    public let size: Int64
    public let webDavURL: URL

    public static func decodeContract(_ data: Data) throws -> Self {
        do {
            return try NativeAPI.decode(
                Payload.self,
                from: data,
                forbidden: DriveContract.forbiddenProviderFields
            ).value
        } catch {
            throw DriveFailure.invalidResponse
        }
    }

    private struct Payload: Decodable {
        let value: DriveDownload

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["itemId", "etag", "size", "webDavUrl", "atomic"])
            guard try c.value("atomic", as: Bool.self) else {
                throw ContractViolation.invariant
            }
            let itemID = try c.string("itemId", minimum: 1, maximum: 1_024)
            let etag = try c.string("etag", minimum: 1, maximum: 1_024)
            let size = try c.integer("size")
            let rawURL = try c.string("webDavUrl", minimum: 30, maximum: 4_096)
            guard let url = URL(string: rawURL), url.absoluteString == rawURL,
                  url.scheme == "https", url.host?.isEmpty == false,
                  url.path.hasPrefix("/dav/spaces/") else {
                throw ContractViolation.invalidValue
            }
            value = DriveDownload(itemID: itemID, etag: etag, size: size, webDavURL: url)
        }
    }
}

public struct DriveDenial: Equatable, Sendable {
    public let status: Int
    public let reason: DriveDenialReason
    public let retryAfter: Int?

    public static func decodeContract(_ data: Data) throws -> Self {
        do {
            return try NativeAPI.decode(
                Payload.self,
                from: data,
                forbidden: DriveContract.forbiddenProviderFields
            ).value
        } catch {
            throw DriveFailure.invalidResponse
        }
    }

    private struct Payload: Decodable {
        let value: DriveDenial

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["status", "reason", "retryAfter"])
            let status = Int(try c.integer("status"))
            guard [400, 401, 403, 404, 503].contains(status) else {
                throw ContractViolation.invalidValue
            }
            let reason = try c.value("reason", as: DriveDenialReason.self)
            let retry = try c.optional("retryAfter", as: WireInteger.self)?.value
            guard retry.map({ (1...300).contains($0) }) ?? true else {
                throw ContractViolation.invalidValue
            }
            value = DriveDenial(status: status, reason: reason, retryAfter: retry.map(Int.init))
        }
    }
}

/// Opaque local namespace derived from the already-verified account binding.
/// Cache paths and metadata never contain the issuer, subject or principal.
public struct DriveCacheScope: Hashable, Sendable {
    public let key: String

    public init(issuer: String, subject: String, principal: NativeID) throws {
        guard let issuerURL = URL(string: issuer), issuerURL.scheme == "https",
              !subject.isEmpty, subject.utf8.count <= 1_024 else {
            throw DriveFailure.invalidAccount
        }
        let material = Data((issuer + "\u{0}" + subject + "\u{0}" + principal.rawValue).utf8)
        key = SHA256.hash(data: material).map { String(format: "%02x", $0) }.joined()
    }

    public init(account: OIDCRestoredAccount) throws {
        try self.init(issuer: account.issuer, subject: account.subject,
                      principal: account.principal)
    }
}

public enum DriveDenialReason: String, Codable, Sendable {
    case missingToken = "missing_token"
    case inactive, expired
    case wrongClient = "wrong_client"
    case wrongScope = "wrong_scope"
    case wrongIssuer = "wrong_issuer"
    case unsupportedCredential = "unsupported_credential"
    case notAllowed = "not_allowed"
    case notProvisioned = "not_provisioned"
    case notHuman = "not_human"
    case suspended, notOwner = "not_owner"
    case routeNotAllowed = "route_not_allowed"
    case invalidPath = "invalid_path"
    case invalidDestination = "invalid_destination"
    case depthNotAllowed = "depth_not_allowed"
    case publicLinksDisabled = "public_links_disabled"
    case provisioning
    case providerUnavailable = "provider_unavailable"
    case writeDenied = "write_denied"
    case grantDisabled = "grant_disabled"
    case rolloutWithdrawn = "rollout_withdrawn"
    case quota
    case unknown

    var requiresAuthentication: Bool {
        switch self {
        case .missingToken, .inactive, .expired, .wrongClient, .wrongScope, .wrongIssuer,
             .unsupportedCredential:
            true
        default:
            false
        }
    }
}

public enum DriveFailure: Error, Equatable, Sendable {
    case invalidAccount
    case invalidRequest
    case invalidResponse
    case responseTooLarge
    case redirectRefused
    case offline
    case timedOut
    case secureConnectionFailed
    case serviceUnavailable(retryAfter: Int?)
    case rateLimited(retryAfter: Int?)
    case cancelled
    case reauthenticationRequired
    case denied(DriveDenialReason)
    case provisioning(retryAfter: Int?)
    case providerUnavailable
    case notFound
    case changed
    case serverQuota
    case lowDisk
    case storageUnavailable

    public var isTemporarilyUnavailable: Bool {
        switch self {
        case .serviceUnavailable, .rateLimited: true
        default: false
        }
    }
}

// MARK: - RD-9 Drive Writes & `atum.drive-write/1` Operation Models

/// Supported blank/starter file kinds created via `atum.drive-write/1` `/operations`.
public enum DriveNewFileKind: String, Codable, CaseIterable, Sendable {
    case document
    case spreadsheet

    /// Safe lowercase extension without a leading dot.
    public var fileExtension: String {
        switch self {
        case .document: "md"
        case .spreadsheet: "csv"
        }
    }

    /// MIME type of the frozen template written server-side.
    public var contentType: String {
        switch self {
        case .document: "text/markdown"
        case .spreadsheet: "text/csv"
        }
    }

    /// Frozen template version (`md-empty/1` / `csv-empty/1`).
    public var templateVersion: String {
        DriveWriteContract.template(for: self).version
    }

    /// Frozen template bytes (`\n` for document, `\r\n` for spreadsheet).
    public var starterData: Data {
        DriveWriteContract.template(for: self).bytes
    }

    /// Ensures the validated base name ends with the safe extension for this kind.
    public func normalizedFileName(from name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = "." + fileExtension
        if trimmed.lowercased().hasSuffix(suffix) {
            return trimmed
        }
        return trimmed + suffix
    }
}

/// One kind of write the server grants under `atum.drive-write/1` (§4.2).
public enum DriveWriteGrant: String, Codable, Sendable, Hashable, CaseIterable {
    case folder
    case document
    case spreadsheet
    case upload
}

/// The server's `GET /atum/drive-write/v1/capability` answer, reduced to what
/// the phone may offer. Anything missing, unknown, stale or undecodable is
/// off (`disabled`): `+` and every New-menu row show only for granted kinds.
public struct DriveWriteCapability: Sendable, Equatable {
    public static let contract = DriveWriteContract.id
    public static let mobileProfile = MobileDriveV2Contract.id
    public static let disabled = DriveWriteCapability(isSupported: false, grants: [])

    public let isSupported: Bool
    public let grants: Set<DriveWriteGrant>
    public let spaceID: String?
    public let spaceRootID: String?
    public let limits: DriveWriteLimits?
    public let quota: DriveWriteQuota?

    public init(
        isSupported: Bool,
        grants: Set<DriveWriteGrant>,
        spaceID: String? = nil,
        spaceRootID: String? = nil,
        limits: DriveWriteLimits? = nil,
        quota: DriveWriteQuota? = nil
    ) {
        self.isSupported = isSupported
        self.grants = isSupported ? grants : []
        self.spaceID = isSupported ? spaceID : nil
        self.spaceRootID = isSupported ? spaceRootID : nil
        self.limits = isSupported ? limits : nil
        self.quota = isSupported ? quota : nil
    }

    public var canWrite: Bool { isSupported && !grants.isEmpty }

    public func allows(_ grant: DriveWriteGrant) -> Bool {
        isSupported && grants.contains(grant)
    }

    /// Strictly decodes `GET /atum/drive-write/v1/capability` against the frozen
    /// `spec/drive-write/v1` schema and invariants. Any unknown field, forbidden
    /// field (such as `subject`), `rollout: "off"` with non-empty grants,
    /// non-empty `teamSpace.grants`, wrong profile/contract, or malformed field
    /// fails closed to `.disabled`.
    public static func decode(_ data: Data) -> DriveWriteCapability {
        guard let document = try? DriveWriteCapabilityDocument.decode(data) else {
            return .disabled
        }
        return document.toCapability()
    }
}

/// Typed failures for Drive creation (`MKCOL`, `PUT`) and nested TUS 1.0.0 uploads.
public enum DriveWriteFailure: Error, Codable, Equatable, Sendable {
    case emptyName
    case invalidName
    case invalidRequest
    case alreadyExists
    case storageFull
    case fileTooLarge(limitBytes: Int64?)
    case denied(DriveDenialReason)
    case unauthenticated
    case parentNotFound
    case uploadNotFound
    case publicationUnconfirmed
    case settlementPending(retryAfter: Int?)
    case operationFailed(reason: String?)
    case rateLimited(retryAfter: Int?)
    case offline
    case timedOut
    case secureConnectionFailed
    case redirectRefused
    case serviceUnavailable(retryAfter: Int?)
    case fileUnreadable
    case lowDisk
    case cancelled
    case invalidResponse

    public var isRetryable: Bool {
        switch self {
        case .offline, .timedOut, .serviceUnavailable, .rateLimited, .settlementPending:
            true
        default:
            false
        }
    }

    public var isDenial: Bool {
        switch self {
        case .denied:
            true
        case let .operationFailed(reason):
            ["rollout_withdrawn", "grant_disabled", "write_denied", "not_owner"].contains(reason ?? "")
        default:
            false
        }
    }
}

/// Strict path-segment validation and collision-suffixing helpers shared by
/// `DriveClient` and `DriveFeatureModel`.
public enum DrivePathValidation {
    public static let maxSegmentUTF8Bytes = 255
    public static let maxPathDepth = 128

    private static let excludedSegments: Set<String> = [
        ".hermes", ".atum", ".git", ".ssh", ".gnupg", ".aws", ".kube", ".docker",
        "node_modules", "__pycache__", ".venv", "venv", ".tox", ".cache",
        ".pytest_cache", ".mypy_cache", ".trash", ".trashes", ".fseventsd",
        ".spotlight-v100", ".temporaryitems", ".documentrevisions-v100",
    ]

    private static let forbiddenLeafChars = CharacterSet(charactersIn: "/\\<>:\"|?*")
    private static let windowsDevicePattern = "^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\\.|$)"
    private static let excludedLeafPatterns: [String] = [
        "^\\.env",
        "^\\.(?:netrc|npmrc|pypirc|git-credentials)$",
        "^id_(?:rsa|dsa|ecdsa|ed25519)",
        "\\.(?:pem|key|p12|pfx|jks|keystore|kdbx)$",
        "\\.(?:db|sqlite|sqlite3)$",
        "\\.(?:db|sqlite|sqlite3)-",
        "-(?:wal|shm|journal)$",
        "^\\.ds_store$",
        "^\\._",
        "^~\\$",
        "^\\.~lock\\.",
        "\\.(?:part|filepart|crdownload|sock|socket)$",
        "~$",
        "^\\..*\\.sw[a-p]$",
        "^\\.atum-drive",
        "^\\._?sync_.*\\.db",
        "^\\.csync_journal\\.db",
        "^\\.owncloudsync\\.log",
        "^\\.sync-exclude\\.lst$",
    ]

    /// Validates a single Drive file or folder leaf name per `atum.drive-write/1` §4.9:
    /// NFC-normalized, 1–255 UTF-8 bytes, no `/`, `\`, NUL, control characters,
    /// `< > : " | ? *`, not `.` or `..`, no leading dot, no trailing dot or space,
    /// no Windows device names, and not excluded by workspace-rules.
    public static func validateSegment(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DriveWriteFailure.emptyName
        }
        let nfc = trimmed.precomposedStringWithCanonicalMapping
        guard nfc != ".", nfc != "..",
              !nfc.hasPrefix("."),
              !nfc.hasSuffix("."),
              !nfc.hasSuffix(" "),
              !raw.unicodeScalars.contains(where: { $0.value == 0 || $0.value == 0x7f || CharacterSet.controlCharacters.contains($0) }),
              !nfc.unicodeScalars.contains(where: { $0.value == 0 || $0.value == 0x7f || CharacterSet.controlCharacters.contains($0) || forbiddenLeafChars.contains($0) }),
              nfc.utf8.count <= maxSegmentUTF8Bytes else {
            throw DriveWriteFailure.invalidName
        }
        let lowered = nfc.lowercased()
        if lowered.range(of: windowsDevicePattern, options: .regularExpression) != nil {
            throw DriveWriteFailure.invalidName
        }
        if excludedSegments.contains(lowered) || excludedLeafPatterns.contains(where: {
            lowered.range(of: $0, options: .regularExpression) != nil
        }) {
            throw DriveWriteFailure.invalidName
        }
        return nfc
    }

    /// Validates every segment of a space-relative parent path.
    public static func validatePath(_ segments: [String]) throws -> [String] {
        guard segments.count <= maxPathDepth else {
            throw DriveWriteFailure.invalidName
        }
        return try segments.map { segment in
            guard !segment.isEmpty, segment != ".", segment != "..",
                  !segment.contains("/"), !segment.contains("\\"),
                  !segment.unicodeScalars.contains(where: { $0.value == 0 || CharacterSet.controlCharacters.contains($0) }),
                  segment.utf8.count <= maxSegmentUTF8Bytes else {
                throw DriveWriteFailure.invalidName
            }
            return segment
        }
    }

    /// Strict URL validation for contracted `atum.drive-write/1` scoped TUS transfer handles:
    /// ONLY accepts HTTPS URLs whose exact path is
    /// `/atum/drive-write/v1/operations/<lowercase-uuid>/transfer`, with no credentials,
    /// query, fragment, or dot segments. Never accepts `/data/...` or `/dav/spaces/...`.
    public static func isVerifiedOperationTransferURL(_ url: URL, matchingOrigin origin: URL? = nil) -> Bool {
        guard url.scheme == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else {
            return false
        }
        if let origin {
            guard let originHost = origin.host, !originHost.isEmpty,
                  url.scheme?.lowercased() == origin.scheme?.lowercased(),
                  host.lowercased() == originHost.lowercased(),
                  effectivePort(of: url) == effectivePort(of: origin) else {
                return false
            }
        }
        let decodedPath = url.path
        let encodedPath = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? decodedPath
        guard !hasDotSegment(in: decodedPath),
              !hasDotSegment(in: encodedPath),
              decodedPath == encodedPath,
              url.standardized.path == decodedPath else {
            return false
        }
        let prefix = DriveWriteContract.operationsPath + "/"
        let suffix = "/transfer"
        guard decodedPath.hasPrefix(prefix), decodedPath.hasSuffix(suffix) else {
            return false
        }
        let keyStart = decodedPath.index(decodedPath.startIndex, offsetBy: prefix.count)
        let keyEnd = decodedPath.index(decodedPath.endIndex, offsetBy: -suffix.count)
        guard keyStart < keyEnd else { return false }
        let operationKey = String(decodedPath[keyStart..<keyEnd])
        return DriveWriteContract.isUUID(operationKey)
    }

    /// Alias retaining API compatibility; strictly requires a contracted
    /// `/atum/drive-write/v1/operations/<uuid>/transfer` URL (never `/data/...`).
    public static func isVerifiedTUSTransferURL(_ url: URL, matchingOrigin origin: URL? = nil) -> Bool {
        isVerifiedOperationTransferURL(url, matchingOrigin: origin)
    }

    private static func effectivePort(of url: URL) -> Int {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return -1
        }
    }

    public static func hasDotSegment(in path: String) -> Bool {
        path.split(separator: "/", omittingEmptySubsequences: false).contains {
            $0 == "." || $0 == ".."
        }
    }

    /// Generates a collision-free folder name (`Untitled folder`, `Untitled folder 2`, ...).
    public static func uniqueFolderName(base: String, existingNames: Set<String>) -> String {
        let cleaned = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = cleaned.isEmpty ? "Untitled folder" : cleaned
        let occupied = Set(existingNames.map { $0.precomposedStringWithCanonicalMapping.lowercased() })
        if !occupied.contains(root.precomposedStringWithCanonicalMapping.lowercased()) {
            return root
        }
        var counter = 2
        while true {
            let candidate = "\(root) \(counter)"
            if !occupied.contains(candidate.precomposedStringWithCanonicalMapping.lowercased()) {
                return candidate
            }
            counter += 1
        }
    }

    /// Generates a collision-free file name preserving its extension
    /// (`Untitled document.md`, `Untitled document 2.md`, or `photo.jpg`, `photo 2.jpg`).
    public static func uniqueFileName(
        base: String,
        fileExtension: String? = nil,
        existingNames: Set<String>
    ) -> String {
        let cleaned = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let occupied = Set(existingNames.map { $0.precomposedStringWithCanonicalMapping.lowercased() })

        let stem: String
        let extWithDot: String
        if let explicitExt = fileExtension?.trimmingCharacters(in: CharacterSet(charactersIn: ".")),
           !explicitExt.isEmpty {
            let suffix = "." + explicitExt
            if cleaned.lowercased().hasSuffix(suffix.lowercased()), cleaned.count > suffix.count {
                stem = String(cleaned.dropLast(suffix.count))
                extWithDot = String(cleaned.suffix(suffix.count))
            } else {
                stem = cleaned
                extWithDot = suffix
            }
        } else if let dot = cleaned.lastIndex(of: "."), dot > cleaned.startIndex,
                  cleaned.index(after: dot) < cleaned.endIndex {
            stem = String(cleaned[..<dot])
            extWithDot = String(cleaned[dot...])
        } else {
            stem = cleaned
            extWithDot = ""
        }

        let first = stem + extWithDot
        if !occupied.contains(first.precomposedStringWithCanonicalMapping.lowercased()) {
            return first
        }
        var counter = 2
        while true {
            let candidate = "\(stem) \(counter)\(extWithDot)"
            if !occupied.contains(candidate.precomposedStringWithCanonicalMapping.lowercased()) {
                return candidate
            }
            counter += 1
        }
    }
}

/// Receipt returned after an `atum.drive-write/1` folder, document, or spreadsheet operation commits.
public struct DriveCreatedItem: Codable, Equatable, Sendable {
    public let id: String?
    public let operationKey: String?
    public let driveID: String
    public let parentIDAtCreation: String?
    public let parentPath: [String]
    public let name: String
    public let kind: DriveItemKind
    public let webDavURL: URL?
    public let etag: String?
    public let contentType: String?
    public let size: Int64
    public let checksum: String?
    public let publishedAt: String?

    public init(
        id: String? = nil,
        operationKey: String? = nil,
        driveID: String,
        parentIDAtCreation: String? = nil,
        parentPath: [String],
        name: String,
        kind: DriveItemKind,
        webDavURL: URL? = nil,
        etag: String? = nil,
        contentType: String? = nil,
        size: Int64 = 0,
        checksum: String? = nil,
        publishedAt: String? = nil
    ) {
        self.id = id
        self.operationKey = operationKey
        self.driveID = driveID
        self.parentIDAtCreation = parentIDAtCreation
        self.parentPath = parentPath
        self.name = name
        self.kind = kind
        self.webDavURL = webDavURL
        self.etag = etag
        self.contentType = contentType
        self.size = size
        self.checksum = checksum
        self.publishedAt = publishedAt
    }
}

/// Durable publication receipt returned after an `atum.drive-write/1` upload operation commits.
public struct DriveUploadReceipt: Codable, Equatable, Sendable {
    public let operationKey: String?
    public let driveID: String
    public let parentIDAtCreation: String?
    public let parentPath: [String]
    public let fileName: String
    public let contentType: String
    public let bytesUploaded: Int64
    public let uploadLocation: URL?
    public let etag: String?
    public let provisionalFileID: String?
    public let checksum: String?
    public let publishedAt: String?

    public init(
        operationKey: String? = nil,
        driveID: String,
        parentIDAtCreation: String? = nil,
        parentPath: [String],
        fileName: String,
        contentType: String,
        bytesUploaded: Int64,
        uploadLocation: URL? = nil,
        etag: String? = nil,
        provisionalFileID: String? = nil,
        checksum: String? = nil,
        publishedAt: String? = nil
    ) {
        self.operationKey = operationKey
        self.driveID = driveID
        self.parentIDAtCreation = parentIDAtCreation
        self.parentPath = parentPath
        self.fileName = fileName
        self.contentType = contentType
        self.bytesUploaded = bytesUploaded
        self.uploadLocation = uploadLocation
        self.etag = etag
        self.provisionalFileID = provisionalFileID
        self.checksum = checksum
        self.publishedAt = publishedAt
    }
}
