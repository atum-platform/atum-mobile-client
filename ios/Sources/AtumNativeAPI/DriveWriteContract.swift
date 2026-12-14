import CryptoKit
import Foundation

/// Frozen `atum.drive-write/1` wire contract constants, strict fail-closed decoders,
/// and operation lifecycle state machine (`spec/drive-write/v1`).
public enum DriveWriteContract {
    public static let id = "atum.drive-write/1"
    public static let digest = "177b45eae86ad7e2e2d85901d14635d111028d763adcd86b1638900caad063a2"
    public static let routePrefix = "/atum/drive-write/v1"
    public static let capabilityPath = "/atum/drive-write/v1/capability"
    public static let operationsPath = "/atum/drive-write/v1/operations"

    public static let maxUploadBytes: Int64 = 1_073_741_824
    public static let maxAllowedUploadLimitBytes: Int64 = 1_099_511_627_776
    public static let maxChunkBytes: Int = 16_777_216
    public static let maxNameBytes: Int = 255
    public static let maxLiveOperations: Int = 64
    public static let maxUnclaimedIntents: Int = 128
    public static let maxKeepBothSuffix: Int = 50

    public static let documentTemplate = FrozenTemplate(
        extensionName: "md",
        version: "md-empty/1",
        bytes: Data([0x0a]),
        hex: "0a",
        sha1: "adc83b19e793491b1c6ea0fd8b46cd9f32e592fc",
        checksum: "sha1 adc83b19e793491b1c6ea0fd8b46cd9f32e592fc",
        mediaType: "text/markdown"
    )

    public static let spreadsheetTemplate = FrozenTemplate(
        extensionName: "csv",
        version: "csv-empty/1",
        bytes: Data([0x0d, 0x0a]),
        hex: "0d0a",
        sha1: "ba8ab5a0280b953aa97435ff8946cbcbb2755a27",
        checksum: "sha1 ba8ab5a0280b953aa97435ff8946cbcbb2755a27",
        mediaType: "text/csv"
    )

    public struct FrozenTemplate: Equatable, Sendable {
        public let extensionName: String
        public let version: String
        public let bytes: Data
        public let hex: String
        public let sha1: String
        public let checksum: String
        public let mediaType: String

        public var byteLength: Int64 { Int64(bytes.count) }
    }

    public static func template(for kind: DriveNewFileKind) -> FrozenTemplate {
        switch kind {
        case .document: documentTemplate
        case .spreadsheet: spreadsheetTemplate
        }
    }

    static let uuidPattern = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
    static let spaceIDPattern = uuidPattern + "[$]" + uuidPattern
    static let nodeIDPattern = spaceIDPattern + "!" + uuidPattern
    static let isoTimestampPattern = "[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:[.][0-9]{1,6})?Z"
    static let sha1ChecksumPattern = "sha1 [0-9a-f]{40}"
    static let leafNamePattern = "[^/\\\\\\u0000-\\u001f\\u007f<>:\"|?*]+"
    static let mediaTypePattern = "[A-Za-z0-9!#$&^_.+-]{1,64}/[A-Za-z0-9!#$&^_.+-]{1,63}"
    static let reasonPattern = "[a-z0-9_]+"
    static let refusalErrorPattern = "drive_write_[45][0-9]{2}"

    static let forbiddenIngressFields: Set<String> = [
        "subject", "principal", "owner", "opencloudUserId", "personalSpaceId",
        "transferUrl", "providerSessionId", "clientSecret", "client_secret",
        "accessToken", "refreshToken", "rawError", "stderr", "relocated",
    ]

    static let forbiddenClientFields: Set<String> = [
        "subject", "principal", "owner", "opencloudUserId", "personalSpaceId",
        "transferUrl", "providerSessionId", "templateVersion", "suffixN",
        "sealed", "receipt", "current", "clientSecret", "client_secret",
        "accessToken", "refreshToken",
    ]

    public static func isUUID(_ value: String) -> Bool {
        (try? checkedString(value, minimum: 36, maximum: 36, pattern: uuidPattern)) != nil
    }

    public static func isSpaceID(_ value: String) -> Bool {
        (try? checkedString(value, minimum: 3, maximum: 512, pattern: spaceIDPattern)) != nil
    }

    public static func isNodeID(_ value: String) -> Bool {
        (try? checkedString(value, minimum: 5, maximum: 1_024, pattern: nodeIDPattern)) != nil
    }

    public static func isSHA1Checksum(_ value: String) -> Bool {
        (try? checkedString(value, minimum: 45, maximum: 45, pattern: sha1ChecksumPattern)) != nil
    }

    public static func isMediaType(_ value: String) -> Bool {
        (try? checkedString(value, minimum: 3, maximum: 128, pattern: mediaTypePattern)) != nil
    }

    /// Derives the personal space root node ID (`<storage>$<space>!<space>`) from a
    /// valid compound personal space ID (`<storage>$<space>`).
    public static func personalRootID(from spaceID: String) -> String? {
        guard isSpaceID(spaceID) else { return nil }
        let parts = spaceID.split(separator: "$", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let candidate = "\(spaceID)!\(parts[1])"
        return isNodeID(candidate) ? candidate : nil
    }

    /// Returns `true` iff `nodeID` is a valid compound node ID inside `spaceID`.
    public static func isPersonalNodeID(_ nodeID: String, inSpace spaceID: String) -> Bool {
        guard isSpaceID(spaceID), isNodeID(nodeID) else { return false }
        return nodeID.hasPrefix(spaceID + "!")
    }

    /// Streams SHA-1 digest of a local file in 64 KiB chunks and returns `"sha1 <40-hex>"`.
    public static func sha1Checksum(ofFileAt url: URL) throws -> String {
        guard url.isFileURL else { throw DriveWriteFailure.fileUnreadable }
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw DriveWriteFailure.fileUnreadable
        }
        defer { try? handle.close() }
        var hasher = Insecure.SHA1()
        while true {
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: 65_536)
            } catch {
                throw DriveWriteFailure.fileUnreadable
            }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return "sha1 \(hex)"
    }

    /// Streams SHA-1 digest of a local file off the caller's actor in 64 KiB chunks,
    /// checking task cancellation between reads so large files never stall `@MainActor`.
    public static func computeSHA1Checksum(ofFileAt url: URL) async throws -> String {
        do {
            return try await Task.detached(priority: .utility) {
                guard url.isFileURL else { throw DriveWriteFailure.fileUnreadable }
                let handle: FileHandle
                do {
                    handle = try FileHandle(forReadingFrom: url)
                } catch {
                    throw DriveWriteFailure.fileUnreadable
                }
                defer { try? handle.close() }
                var hasher = Insecure.SHA1()
                while true {
                    try Task.checkCancellation()
                    let chunk: Data?
                    do {
                        chunk = try handle.read(upToCount: 65_536)
                    } catch {
                        throw DriveWriteFailure.fileUnreadable
                    }
                    guard let chunk, !chunk.isEmpty else { break }
                    hasher.update(data: chunk)
                }
                try Task.checkCancellation()
                let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                return "sha1 \(hex)"
            }.value
        } catch is CancellationError {
            throw DriveWriteFailure.cancelled
        }
    }

    public static func sha1Checksum(of data: Data) -> String {
        let hex = Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return "sha1 \(hex)"
    }
}

/// Frozen `atum.mobile-drive/2` thin profile contract constants (`spec/mobile-drive/v2`).
public enum MobileDriveV2Contract {
    public static let id = "atum.mobile-drive/2"
    public static let readProfile = "atum.mobile-drive/1"
    public static let writeContract = DriveWriteContract.id
    public static let digest = "4217c2912a0d263ef48a515efea9ebada698ad72f503ea92e0418ff1bc470465"

    static let forbiddenIngressFields: Set<String> = [
        "subject", "principal", "owner", "opencloudUserId", "personalSpaceId",
        "transferUrl", "providerSessionId", "accessToken", "refreshToken",
        "clientSecret", "relocated",
    ]

    static let forbiddenEvaluationFields: Set<String> = [
        "subject", "principal", "accessToken", "refreshToken", "transferUrl",
    ]
}

// MARK: - Strict Capability Document (`GET /atum/drive-write/v1/capability`)

public enum DriveWriteRollout: String, Codable, Equatable, Sendable {
    case on
    case off
}

public enum DriveWriteQuotaState: String, Codable, Equatable, Sendable {
    case finite
    case unlimited
    case unknown
}

public struct DriveWriteLimits: Equatable, Sendable {
    public let maxUploadBytes: Int64
    public let maxChunkBytes: Int
    public let maxNameBytes: Int
    public let maxLiveOperations: Int

    public init(
        maxUploadBytes: Int64 = DriveWriteContract.maxUploadBytes,
        maxChunkBytes: Int = DriveWriteContract.maxChunkBytes,
        maxNameBytes: Int = DriveWriteContract.maxNameBytes,
        maxLiveOperations: Int = DriveWriteContract.maxLiveOperations
    ) {
        self.maxUploadBytes = maxUploadBytes
        self.maxChunkBytes = maxChunkBytes
        self.maxNameBytes = maxNameBytes
        self.maxLiveOperations = maxLiveOperations
    }
}

public struct DriveWriteQuota: Equatable, Sendable {
    public let state: DriveWriteQuotaState
    public let remainingBytes: Int64?

    public init(state: DriveWriteQuotaState, remainingBytes: Int64?) {
        self.state = state
        self.remainingBytes = remainingBytes
    }
}

public struct DriveWriteCapabilitySpace: Equatable, Sendable {
    public let kind: String
    public let eligible: Bool
    public let id: String
    public let rootID: String

    public init(kind: String, eligible: Bool, id: String, rootID: String) {
        self.kind = kind
        self.eligible = eligible
        self.id = id
        self.rootID = rootID
    }
}

public struct DriveWriteTemplatesSummary: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let extensionName: String
        public let version: String
    }

    public let document: Entry
    public let spreadsheet: Entry
}

/// Strict full wire representation of `GET /atum/drive-write/v1/capability`
/// (`drive_write.capability.response` in `spec/drive-write/v1/contract.json`).
public struct DriveWriteCapabilityDocument: Equatable, Sendable {
    public let schemaVersion: Int
    public let contract: String
    public let profiles: [String]
    public let rollout: DriveWriteRollout
    public let space: DriveWriteCapabilitySpace
    public let grants: [DriveWriteGrant]
    public let templates: DriveWriteTemplatesSummary
    public let limits: DriveWriteLimits
    public let quota: DriveWriteQuota
    public let teamSpaceGrants: [DriveWriteGrant]

    public static func decode(_ data: Data) throws -> Self {
        try NativeAPI.decode(
            Payload.self,
            from: data,
            forbidden: DriveWriteContract.forbiddenIngressFields
        ).value
    }

    public func toCapability() -> DriveWriteCapability {
        guard rollout == .on,
              space.kind == "personal",
              space.eligible,
              profiles.contains(MobileDriveV2Contract.id),
              teamSpaceGrants.isEmpty else {
            return .disabled
        }
        return DriveWriteCapability(
            isSupported: true,
            grants: Set(grants),
            spaceID: space.id,
            spaceRootID: space.rootID,
            limits: limits,
            quota: quota
        )
    }

    private struct Payload: Decodable {
        let value: DriveWriteCapabilityDocument

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed([
                "schemaVersion", "contract", "profiles", "rollout", "space",
                "grants", "templates", "limits", "quota", "teamSpace",
            ])
            let schemaVersion = try c.integer("schemaVersion", minimum: 1)
            guard schemaVersion == 1 else { throw ContractViolation.invalidValue }
            let contract = try c.value("contract", as: String.self)
            guard contract == DriveWriteContract.id else { throw ContractViolation.invalidValue }
            let profiles = try c.value("profiles", as: [String].self)
            guard profiles == [MobileDriveV2Contract.id] else { throw ContractViolation.invalidValue }
            let rollout = try c.value("rollout", as: DriveWriteRollout.self)
            let space = try c.value("space", as: SpacePayload.self).value

            let grants = try c.value("grants", as: [DriveWriteGrant].self)
            guard grants.count <= 4, Set(grants).count == grants.count else {
                throw ContractViolation.invalidValue
            }
            // Invariant `rollout_off_grants_empty`:
            if rollout == .off && !grants.isEmpty {
                throw ContractViolation.invariant
            }

            let templates = try c.value("templates", as: TemplatesPayload.self).value
            let limits = try c.value("limits", as: LimitsPayload.self).value
            let quota = try c.value("quota", as: QuotaPayload.self).value
            let teamSpace = try c.value("teamSpace", as: TeamSpacePayload.self)
            guard teamSpace.grants.isEmpty else {
                throw ContractViolation.invalidValue
            }

            value = DriveWriteCapabilityDocument(
                schemaVersion: Int(schemaVersion),
                contract: contract,
                profiles: profiles,
                rollout: rollout,
                space: space,
                grants: grants,
                templates: templates,
                limits: limits,
                quota: quota,
                teamSpaceGrants: teamSpace.grants
            )
        }
    }

    private struct SpacePayload: Decodable {
        let value: DriveWriteCapabilitySpace

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["kind", "eligible", "id", "rootId"])
            let kind = try c.value("kind", as: String.self)
            guard kind == "personal" else { throw ContractViolation.invalidValue }
            let eligible = try c.value("eligible", as: Bool.self)
            let id = try c.string("id", minimum: 3, maximum: 512, pattern: DriveWriteContract.spaceIDPattern)
            let rootID = try c.string("rootId", minimum: 5, maximum: 1_024, pattern: DriveWriteContract.nodeIDPattern)
            value = DriveWriteCapabilitySpace(kind: kind, eligible: eligible, id: id, rootID: rootID)
        }
    }

    private struct TemplatesPayload: Decodable {
        let value: DriveWriteTemplatesSummary

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["document", "spreadsheet"])
            let doc = try c.value("document", as: EntryPayload.self)
            let sheet = try c.value("spreadsheet", as: EntryPayload.self)
            guard doc.extensionName == DriveWriteContract.documentTemplate.extensionName,
                  doc.version == DriveWriteContract.documentTemplate.version,
                  sheet.extensionName == DriveWriteContract.spreadsheetTemplate.extensionName,
                  sheet.version == DriveWriteContract.spreadsheetTemplate.version else {
                throw ContractViolation.invalidValue
            }
            value = DriveWriteTemplatesSummary(
                document: .init(extensionName: doc.extensionName, version: doc.version),
                spreadsheet: .init(extensionName: sheet.extensionName, version: sheet.version)
            )
        }

        private struct EntryPayload: Decodable {
            let extensionName: String
            let version: String

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: Field.self)
                try c.closed(["extension", "version"])
                extensionName = try c.value("extension", as: String.self)
                version = try c.value("version", as: String.self)
            }
        }
    }

    private struct LimitsPayload: Decodable {
        let value: DriveWriteLimits

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["maxUploadBytes", "maxChunkBytes", "maxNameBytes", "maxLiveOperations"])
            let maxUploadBytes = try c.integer("maxUploadBytes", minimum: 1)
            guard maxUploadBytes <= DriveWriteContract.maxAllowedUploadLimitBytes else {
                throw ContractViolation.invalidValue
            }
            let maxChunkBytes = try c.integer("maxChunkBytes", minimum: 1)
            let maxNameBytes = try c.integer("maxNameBytes", minimum: 1)
            let maxLiveOperations = try c.integer("maxLiveOperations", minimum: 1)
            guard maxChunkBytes == Int64(DriveWriteContract.maxChunkBytes),
                  maxNameBytes == Int64(DriveWriteContract.maxNameBytes),
                  maxLiveOperations == Int64(DriveWriteContract.maxLiveOperations) else {
                throw ContractViolation.invalidValue
            }
            value = DriveWriteLimits(
                maxUploadBytes: maxUploadBytes,
                maxChunkBytes: Int(maxChunkBytes),
                maxNameBytes: Int(maxNameBytes),
                maxLiveOperations: Int(maxLiveOperations)
            )
        }
    }

    private struct QuotaPayload: Decodable {
        let value: DriveWriteQuota

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["state", "remainingBytes"])
            let state = try c.value("state", as: DriveWriteQuotaState.self)
            let remaining = try c.nullableInteger("remainingBytes", minimum: 0)
            value = DriveWriteQuota(state: state, remainingBytes: remaining)
        }
    }

    private struct TeamSpacePayload: Decodable {
        let grants: [DriveWriteGrant]

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["grants"])
            grants = try c.value("grants", as: [DriveWriteGrant].self)
        }
    }
}

// MARK: - Frozen Template Manifest (`drive_write.template_manifest`)

public struct DriveWriteTemplateManifest: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let extensionName: String
        public let version: String
        public let byteLength: Int64
        public let hex: String
        public let checksum: String
    }

    public let document: Entry
    public let spreadsheet: Entry

    public static func decode(_ data: Data) throws -> Self {
        try NativeAPI.decode(
            Payload.self,
            from: data,
            forbidden: DriveWriteContract.forbiddenIngressFields
        ).value
    }

    private struct Payload: Decodable {
        let value: DriveWriteTemplateManifest

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["document", "spreadsheet"])
            let doc = try c.value("document", as: EntryPayload.self).entry
            let sheet = try c.value("spreadsheet", as: EntryPayload.self).entry

            let expectedDoc = DriveWriteContract.documentTemplate
            let expectedSheet = DriveWriteContract.spreadsheetTemplate
            guard doc.extensionName == expectedDoc.extensionName,
                  doc.version == expectedDoc.version,
                  doc.byteLength == expectedDoc.byteLength,
                  doc.hex == expectedDoc.hex,
                  doc.checksum == expectedDoc.checksum,
                  DriveWriteContract.sha1Checksum(of: expectedDoc.bytes) == doc.checksum,
                  sheet.extensionName == expectedSheet.extensionName,
                  sheet.version == expectedSheet.version,
                  sheet.byteLength == expectedSheet.byteLength,
                  sheet.hex == expectedSheet.hex,
                  sheet.checksum == expectedSheet.checksum,
                  DriveWriteContract.sha1Checksum(of: expectedSheet.bytes) == sheet.checksum else {
                throw ContractViolation.invalidValue
            }
            value = DriveWriteTemplateManifest(document: doc, spreadsheet: sheet)
        }

        private struct EntryPayload: Decodable {
            let entry: Entry

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: Field.self)
                try c.closed(["extension", "version", "byteLength", "hex", "checksum"])
                entry = Entry(
                    extensionName: try c.value("extension", as: String.self),
                    version: try c.value("version", as: String.self),
                    byteLength: try c.integer("byteLength", minimum: 1),
                    hex: try c.value("hex", as: String.self),
                    checksum: try c.string("checksum", minimum: 45, maximum: 45, pattern: DriveWriteContract.sha1ChecksumPattern)
                )
            }
        }
    }
}

// MARK: - Operation Requests (`POST /atum/drive-write/v1/operations`)

public enum DriveWriteOnConflict: String, Codable, Equatable, Sendable {
    case fail
    case keepBoth = "keep_both"
}

public enum DriveWriteOperationRequest: Equatable, Sendable {
    public enum NonUploadKind: String, Codable, Equatable, Sendable {
        case document
        case spreadsheet
        case folder
    }

    case upload(parentID: String, name: String, byteLength: Int64, mediaType: String, checksum: String)
    case nonUpload(kind: NonUploadKind, parentID: String, name: String)

    public static func decode(_ data: Data) throws -> Self {
        try NativeAPI.decode(
            Payload.self,
            from: data,
            forbidden: DriveWriteContract.forbiddenClientFields
        ).value
    }

    public func encode() throws -> Data {
        switch self {
        case let .upload(parentID, name, byteLength, mediaType, checksum):
            guard DriveWriteContract.isNodeID(parentID) else { throw ContractViolation.invalidValue }
            let nfcName = try checkedLeafName(name)
            guard (1...DriveWriteContract.maxUploadBytes).contains(byteLength),
                  DriveWriteContract.isMediaType(mediaType),
                  DriveWriteContract.isSHA1Checksum(checksum) else {
                throw ContractViolation.invalidValue
            }
            let wire = UploadWire(
                kind: "upload",
                parentId: parentID,
                name: nfcName,
                byteLength: byteLength,
                mediaType: mediaType,
                onConflict: DriveWriteOnConflict.keepBoth.rawValue,
                checksum: checksum
            )
            return try JSONEncoder().encode(wire)

        case let .nonUpload(kind, parentID, name):
            guard DriveWriteContract.isNodeID(parentID) else { throw ContractViolation.invalidValue }
            let nfcName = try checkedLeafName(name)
            let wire = NonUploadWire(
                kind: kind.rawValue,
                parentId: parentID,
                name: nfcName,
                onConflict: DriveWriteOnConflict.fail.rawValue
            )
            return try JSONEncoder().encode(wire)
        }
    }

    private struct UploadWire: Encodable {
        let kind: String
        let parentId: String
        let name: String
        let byteLength: Int64
        let mediaType: String
        let onConflict: String
        let checksum: String
    }

    private struct NonUploadWire: Encodable {
        let kind: String
        let parentId: String
        let name: String
        let onConflict: String
    }

    private struct Payload: Decodable {
        let value: DriveWriteOperationRequest

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            let kind = try c.value("kind", as: DriveWriteGrant.self)
            switch kind {
            case .upload:
                try c.closed(["kind", "parentId", "name", "byteLength", "mediaType", "onConflict", "checksum"])
                let parentID = try c.string("parentId", minimum: 5, maximum: 1_024, pattern: DriveWriteContract.nodeIDPattern)
                let name = try checkedLeafName(c.value("name", as: String.self))
                let byteLength = try c.integer("byteLength", minimum: 1)
                guard byteLength <= DriveWriteContract.maxUploadBytes else {
                    throw ContractViolation.invalidValue
                }
                let mediaType = try c.string("mediaType", minimum: 3, maximum: 128, pattern: DriveWriteContract.mediaTypePattern)
                let onConflict = try c.value("onConflict", as: DriveWriteOnConflict.self)
                guard onConflict == .keepBoth else { throw ContractViolation.invalidValue }
                guard c.contains(Field("checksum")) else { throw ContractViolation.missingField }
                let checksum = try c.string("checksum", minimum: 45, maximum: 45, pattern: DriveWriteContract.sha1ChecksumPattern)
                value = .upload(
                    parentID: parentID,
                    name: name,
                    byteLength: byteLength,
                    mediaType: mediaType,
                    checksum: checksum
                )
            case .document, .spreadsheet, .folder:
                try c.closed(["kind", "parentId", "name", "onConflict"])
                let parentID = try c.string("parentId", minimum: 5, maximum: 1_024, pattern: DriveWriteContract.nodeIDPattern)
                let name = try checkedLeafName(c.value("name", as: String.self))
                let onConflict = try c.value("onConflict", as: DriveWriteOnConflict.self)
                guard onConflict == .fail else { throw ContractViolation.invalidValue }
                let nonUploadKind: NonUploadKind
                switch kind {
                case .document: nonUploadKind = .document
                case .spreadsheet: nonUploadKind = .spreadsheet
                case .folder: nonUploadKind = .folder
                case .upload: throw ContractViolation.invalidValue
                }
                value = .nonUpload(kind: nonUploadKind, parentID: parentID, name: name)
            }
        }
    }
}

// MARK: - Operation Document (`drive_write.operation.response`)

public enum DriveWriteOperationState: String, Codable, Equatable, Sendable {
    case pending
    case committed
    case conflict
    case failed
    case unknown
}

public enum DriveWriteOperationPhase: String, Codable, Equatable, Sendable {
    case opened
    case reserved
    case dispatched
    case uploading
    case finalizing
    case cancelling
    case committed
    case conflict
    case failed
    case unknown
}

public struct DriveWriteTransferState: Equatable, Sendable {
    public let offset: Int64
    public let length: Int64
    public let expiresAt: String

    public init(offset: Int64, length: Int64, expiresAt: String) {
        self.offset = offset
        self.length = length
        self.expiresAt = expiresAt
    }
}

public struct DriveWriteFileReceipt: Equatable, Sendable {
    public let id: String
    public let parentIDAtCreation: String
    public let size: Int64
    public let checksum: String
    public let publishedAt: String

    public init(id: String, parentIDAtCreation: String, size: Int64, checksum: String, publishedAt: String) {
        self.id = id
        self.parentIDAtCreation = parentIDAtCreation
        self.size = size
        self.checksum = checksum
        self.publishedAt = publishedAt
    }
}

public struct DriveWriteFolderReceipt: Equatable, Sendable {
    public let id: String
    public let parentIDAtCreation: String
    public let createdAt: String

    public init(id: String, parentIDAtCreation: String, createdAt: String) {
        self.id = id
        self.parentIDAtCreation = parentIDAtCreation
        self.createdAt = createdAt
    }
}

public enum DriveWriteOperationReceipt: Equatable, Sendable {
    case file(DriveWriteFileReceipt)
    case folder(DriveWriteFolderReceipt)

    public var id: String {
        switch self {
        case let .file(receipt): receipt.id
        case let .folder(receipt): receipt.id
        }
    }

    public var parentIDAtCreation: String {
        switch self {
        case let .file(receipt): receipt.parentIDAtCreation
        case let .folder(receipt): receipt.parentIDAtCreation
        }
    }
}

public struct DriveWriteCurrentObservation: Equatable, Sendable {
    public let present: Bool
    public let inTrash: Bool
    public let name: String
    public let parentID: String
    public let etag: String
    public let size: Int64
    public let sameContentAsReceipt: Bool?

    public init(
        present: Bool,
        inTrash: Bool,
        name: String,
        parentID: String,
        etag: String,
        size: Int64,
        sameContentAsReceipt: Bool?
    ) {
        self.present = present
        self.inTrash = inTrash
        self.name = name
        self.parentID = parentID
        self.etag = etag
        self.size = size
        self.sameContentAsReceipt = sameContentAsReceipt
    }
}

/// Strict fail-closed representation of `drive_write.operation.response`.
/// Rejects `relocated`, rejects `etag` in `receipt`, rejects `transfer.offset > transfer.length`,
/// rejects any unknown or forbidden field.
public struct DriveWriteOperationDocument: Equatable, Sendable {
    public let schemaVersion: Int
    public let operationKey: String
    public let kind: DriveWriteGrant
    public let version: Int64
    public let state: DriveWriteOperationState
    public let phase: DriveWriteOperationPhase
    public let sealed: Bool
    public let transfer: DriveWriteTransferState?
    public let receipt: DriveWriteOperationReceipt?
    public let current: DriveWriteCurrentObservation?
    public let reason: String?
    public let retryAfterSeconds: Int?
    public let resume: String?

    public init(
        schemaVersion: Int = 1,
        operationKey: String,
        kind: DriveWriteGrant,
        version: Int64,
        state: DriveWriteOperationState,
        phase: DriveWriteOperationPhase,
        sealed: Bool,
        transfer: DriveWriteTransferState? = nil,
        receipt: DriveWriteOperationReceipt? = nil,
        current: DriveWriteCurrentObservation? = nil,
        reason: String? = nil,
        retryAfterSeconds: Int? = nil,
        resume: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.operationKey = operationKey
        self.kind = kind
        self.version = version
        self.state = state
        self.phase = phase
        self.sealed = sealed
        self.transfer = transfer
        self.receipt = receipt
        self.current = current
        self.reason = reason
        self.retryAfterSeconds = retryAfterSeconds
        self.resume = resume
    }

    public static func decode(_ data: Data) throws -> Self {
        try NativeAPI.decode(
            Payload.self,
            from: data,
            forbidden: DriveWriteContract.forbiddenIngressFields
        ).value
    }

    private struct Payload: Decodable {
        let value: DriveWriteOperationDocument

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed([
                "schemaVersion", "operationKey", "kind", "version", "state", "phase",
                "sealed", "transfer", "receipt", "current", "reason", "retryAfterSeconds", "resume",
            ])
            let schemaVersion = try c.integer("schemaVersion", minimum: 1)
            guard schemaVersion == 1 else { throw ContractViolation.invalidValue }
            let operationKey = try c.string("operationKey", minimum: 36, maximum: 36, pattern: DriveWriteContract.uuidPattern)
            let kind = try c.value("kind", as: DriveWriteGrant.self)
            let version = try c.integer("version", minimum: 1)
            let state = try c.value("state", as: DriveWriteOperationState.self)
            let phase = try c.value("phase", as: DriveWriteOperationPhase.self)
            let sealed = try c.value("sealed", as: Bool.self)

            let transfer = try c.nullable("transfer", as: TransferPayload.self)?.value
            if let transfer, transfer.offset > transfer.length {
                throw ContractViolation.invariant
            }

            let receipt = try c.nullable("receipt", as: ReceiptPayload.self)?.value
            let current = try c.nullable("current", as: CurrentPayload.self)?.value

            let reason: String?
            if let rawReason = try c.nullable("reason", as: String.self) {
                reason = try checkedString(rawReason, minimum: 1, maximum: 64, pattern: DriveWriteContract.reasonPattern)
            } else {
                reason = nil
            }

            let retryAfterSeconds: Int?
            if let rawRetry = try c.nullableInteger("retryAfterSeconds", minimum: 1) {
                guard rawRetry <= 3_600 else { throw ContractViolation.invalidValue }
                retryAfterSeconds = Int(rawRetry)
            } else {
                retryAfterSeconds = nil
            }

            let resume = try c.nullable("resume", as: String.self)
            if let resume, resume != "repost" {
                throw ContractViolation.invalidValue
            }

            value = DriveWriteOperationDocument(
                schemaVersion: Int(schemaVersion),
                operationKey: operationKey,
                kind: kind,
                version: version,
                state: state,
                phase: phase,
                sealed: sealed,
                transfer: transfer,
                receipt: receipt,
                current: current,
                reason: reason,
                retryAfterSeconds: retryAfterSeconds,
                resume: resume
            )
        }
    }

    private struct TransferPayload: Decodable {
        let value: DriveWriteTransferState

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["offset", "length", "expiresAt"])
            let offset = try c.integer("offset", minimum: 0)
            let length = try c.integer("length", minimum: 1)
            guard offset <= DriveWriteContract.maxUploadBytes,
                  length <= DriveWriteContract.maxUploadBytes else {
                throw ContractViolation.invalidValue
            }
            let expiresAt = try c.string("expiresAt", minimum: 20, maximum: 32, pattern: DriveWriteContract.isoTimestampPattern)
            value = DriveWriteTransferState(offset: offset, length: length, expiresAt: expiresAt)
        }
    }

    private struct ReceiptPayload: Decodable {
        let value: DriveWriteOperationReceipt

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            let keys = Set(c.allKeys.map(\.stringValue))
            let fileKeys: Set<String> = ["id", "parentIdAtCreation", "size", "checksum", "publishedAt"]
            let folderKeys: Set<String> = ["id", "parentIdAtCreation", "createdAt"]

            if keys == fileKeys {
                let id = try c.string("id", minimum: 5, maximum: 1_024, pattern: DriveWriteContract.nodeIDPattern)
                let parentID = try c.string("parentIdAtCreation", minimum: 5, maximum: 1_024, pattern: DriveWriteContract.nodeIDPattern)
                let size = try c.integer("size", minimum: 1)
                guard size <= DriveWriteContract.maxUploadBytes else {
                    throw ContractViolation.invalidValue
                }
                let checksum = try c.string("checksum", minimum: 45, maximum: 45, pattern: DriveWriteContract.sha1ChecksumPattern)
                let publishedAt = try c.string("publishedAt", minimum: 20, maximum: 32, pattern: DriveWriteContract.isoTimestampPattern)
                value = .file(DriveWriteFileReceipt(
                    id: id,
                    parentIDAtCreation: parentID,
                    size: size,
                    checksum: checksum,
                    publishedAt: publishedAt
                ))
            } else if keys == folderKeys {
                let id = try c.string("id", minimum: 5, maximum: 1_024, pattern: DriveWriteContract.nodeIDPattern)
                let parentID = try c.string("parentIdAtCreation", minimum: 5, maximum: 1_024, pattern: DriveWriteContract.nodeIDPattern)
                let createdAt = try c.string("createdAt", minimum: 20, maximum: 32, pattern: DriveWriteContract.isoTimestampPattern)
                value = .folder(DriveWriteFolderReceipt(
                    id: id,
                    parentIDAtCreation: parentID,
                    createdAt: createdAt
                ))
            } else {
                // Rejects `etag` or any extra/missing field in receipt (`operation-receipt-etag-rejected`).
                throw ContractViolation.unknownField
            }
        }
    }

    private struct CurrentPayload: Decodable {
        let value: DriveWriteCurrentObservation

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["present", "inTrash", "name", "parentId", "etag", "size", "sameContentAsReceipt"])
            let present = try c.value("present", as: Bool.self)
            let inTrash = try c.value("inTrash", as: Bool.self)
            let name = try checkedLeafName(c.value("name", as: String.self))
            let parentID = try c.string("parentId", minimum: 5, maximum: 1_024, pattern: DriveWriteContract.nodeIDPattern)
            let etag = try c.string("etag", minimum: 1, maximum: 1_024)
            let size = try c.integer("size", minimum: 0)
            let sameContent = try c.nullable("sameContentAsReceipt", as: Bool.self)
            value = DriveWriteCurrentObservation(
                present: present,
                inTrash: inTrash,
                name: name,
                parentID: parentID,
                etag: etag,
                size: size,
                sameContentAsReceipt: sameContent
            )
        }
    }
}

// MARK: - Refusal Document (`drive_write.refusal.response`)

public enum DriveWriteRefusalReason: String, Codable, CaseIterable, Equatable, Sendable {
    case invalidRequest = "invalid_request"
    case invalidName = "invalid_name"
    case invalidChunk = "invalid_chunk"
    case invalidOperationKey = "invalid_operation_key"
    case lengthRequired = "length_required"
    case notOwner = "not_owner"
    case writeDenied = "write_denied"
    case grantDisabled = "grant_disabled"
    case rolloutWithdrawn = "rollout_withdrawn"
    case routeNotAllowed = "route_not_allowed"
    case operationNotFound = "operation_not_found"
    case staleParent = "stale_parent"
    case operationKeyReused = "operation_key_reused"
    case nameTaken = "name_taken"
    case tooLarge = "too_large"
    case tooManyOperations = "too_many_operations"
    case tooManyUploads = "too_many_uploads"
    case quotaExceeded = "quota_exceeded"
    case checksumMismatch = "checksum_mismatch"
    case providerUnqualified = "provider_unqualified"
    case providerUnavailable = "provider_unavailable"
    case driveWriteStarting = "drive_write_starting"
}

public struct DriveWriteRefusalDocument: Equatable, Sendable {
    public let schemaVersion: Int
    public let error: String
    public let reason: DriveWriteRefusalReason

    public static func decode(_ data: Data) throws -> Self {
        try NativeAPI.decode(
            Payload.self,
            from: data,
            forbidden: DriveWriteContract.forbiddenIngressFields
        ).value
    }

    private struct Payload: Decodable {
        let value: DriveWriteRefusalDocument

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["schemaVersion", "error", "reason"])
            let schemaVersion = try c.integer("schemaVersion", minimum: 1)
            guard schemaVersion == 1 else { throw ContractViolation.invalidValue }
            let error = try c.string("error", minimum: 15, maximum: 15, pattern: DriveWriteContract.refusalErrorPattern)
            let reason = try c.value("reason", as: DriveWriteRefusalReason.self)
            value = DriveWriteRefusalDocument(schemaVersion: Int(schemaVersion), error: error, reason: reason)
        }
    }
}

// MARK: - Operation Lifecycle State Machine (`operation_lifecycle`)

public enum DriveWriteLifecycleMachine {
    public enum State: String, Codable, CaseIterable, Hashable, Sendable {
        case opened
        case reserved
        case dispatched
        case uploading
        case finalizing
        case cancelling
        case committed
        case conflict
        case failed
        case unknownSealed = "unknown_sealed"
    }

    public struct Transition: Hashable, Sendable {
        public let from: State
        public let to: State
        public let event: String

        public init(from: State, to: State, event: String) {
            self.from = from
            self.to = to
            self.event = event
        }
    }

    public static let initialStates: Set<State> = [.opened]
    public static let terminalStates: Set<State> = [.committed, .conflict, .failed]

    public static let allowedTransitions: Set<Transition> = [
        Transition(from: .opened, to: .reserved, event: "claim"),
        Transition(from: .opened, to: .failed, event: "abandoned"),
        Transition(from: .opened, to: .failed, event: "claim_invalidated"),
        Transition(from: .reserved, to: .dispatched, event: "dispatch_folder"),
        Transition(from: .reserved, to: .uploading, event: "bind_upload"),
        Transition(from: .reserved, to: .conflict, event: "bind_conflict"),
        Transition(from: .reserved, to: .failed, event: "provider_unqualified"),
        Transition(from: .reserved, to: .failed, event: "abandoned"),
        Transition(from: .dispatched, to: .committed, event: "folder_proof"),
        Transition(from: .dispatched, to: .conflict, event: "mkcol_exists"),
        Transition(from: .dispatched, to: .failed, event: "mkcol_seam_refusal"),
        Transition(from: .dispatched, to: .unknownSealed, event: "missing_echo_or_deadline"),
        Transition(from: .uploading, to: .finalizing, event: "advance_finalize"),
        Transition(from: .uploading, to: .cancelling, event: "advance_cancel"),
        Transition(from: .uploading, to: .failed, event: "upload_lost"),
        Transition(from: .uploading, to: .failed, event: "expired"),
        Transition(from: .cancelling, to: .failed, event: "cancel_confirmed"),
        Transition(from: .cancelling, to: .failed, event: "expired"),
        Transition(from: .finalizing, to: .committed, event: "publication_proof"),
        Transition(from: .finalizing, to: .conflict, event: "completing_exists"),
        Transition(from: .finalizing, to: .failed, event: "completing_refusal"),
        Transition(from: .finalizing, to: .unknownSealed, event: "finalize_deadline_no_proof"),
        Transition(from: .unknownSealed, to: .committed, event: "late_positive_proof"),
    ]

    public static func canTransition(from: State, to: State, event: String? = nil) -> Bool {
        guard !terminalStates.contains(from) else { return false }
        if let event {
            return allowedTransitions.contains(Transition(from: from, to: to, event: event))
        }
        return allowedTransitions.contains { $0.from == from && $0.to == to }
    }

    public static func validate(sequenceData: Data) throws -> [Transition] {
        let payload = try NativeAPI.decode(
            SequencePayload.self,
            from: sequenceData,
            forbidden: DriveWriteContract.forbiddenIngressFields
        )
        guard !payload.steps.isEmpty else { throw ContractViolation.invariant }
        guard initialStates.contains(payload.steps[0].from) else {
            throw ContractViolation.invariant
        }
        var previous: State?
        for step in payload.steps {
            if let previous, step.from != previous {
                throw ContractViolation.invariant
            }
            guard canTransition(from: step.from, to: step.to, event: step.event) else {
                throw ContractViolation.invariant
            }
            previous = step.to
        }
        return payload.steps
    }

    private struct SequencePayload: Decodable {
        let steps: [Transition]

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["steps"])
            steps = try c.value("steps", as: [StepPayload].self).map(\.transition)
        }

        private struct StepPayload: Decodable {
            let transition: Transition

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: Field.self)
                try c.closed(["from", "to", "event"])
                transition = Transition(
                    from: try c.value("from", as: State.self),
                    to: try c.value("to", as: State.self),
                    event: try c.value("event", as: String.self)
                )
            }
        }
    }
}

// MARK: - `atum.mobile-drive/2` Profile & Four-Part Activation Gate

public struct MobileDriveV2CapabilityProfile: Equatable, Sendable {
    public let schemaVersion: Int
    public let contract: String
    public let profiles: [String]
    public let rollout: DriveWriteRollout
    public let space: DriveWriteCapabilitySpace
    public let grants: [DriveWriteGrant]
    public let teamSpaceGrants: [DriveWriteGrant]

    public static func decode(_ data: Data) throws -> Self {
        try NativeAPI.decode(
            Payload.self,
            from: data,
            forbidden: MobileDriveV2Contract.forbiddenIngressFields
        ).value
    }

    public func toCapability() -> DriveWriteCapability {
        guard rollout == .on,
              space.kind == "personal",
              space.eligible,
              profiles == [MobileDriveV2Contract.id],
              teamSpaceGrants.isEmpty else {
            return .disabled
        }
        return DriveWriteCapability(
            isSupported: true,
            grants: Set(grants),
            spaceID: space.id,
            spaceRootID: space.rootID
        )
    }

    private struct Payload: Decodable {
        let value: MobileDriveV2CapabilityProfile

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["schemaVersion", "contract", "profiles", "rollout", "space", "grants", "teamSpace"])
            let schemaVersion = try c.integer("schemaVersion", minimum: 1)
            guard schemaVersion == 1 else { throw ContractViolation.invalidValue }
            let contract = try c.value("contract", as: String.self)
            guard contract == MobileDriveV2Contract.writeContract else { throw ContractViolation.invalidValue }
            let profiles = try c.value("profiles", as: [String].self)
            guard profiles == [MobileDriveV2Contract.id] else { throw ContractViolation.invalidValue }
            let rollout = try c.value("rollout", as: DriveWriteRollout.self)
            let space = try c.value("space", as: SpacePayload.self).value
            let grants = try c.value("grants", as: [DriveWriteGrant].self)
            guard grants.count <= 4, Set(grants).count == grants.count else {
                throw ContractViolation.invalidValue
            }
            if rollout == .off && !grants.isEmpty {
                throw ContractViolation.invariant
            }
            let teamSpace = try c.value("teamSpace", as: TeamSpacePayload.self)
            guard teamSpace.grants.isEmpty else {
                throw ContractViolation.invalidValue
            }
            value = MobileDriveV2CapabilityProfile(
                schemaVersion: Int(schemaVersion),
                contract: contract,
                profiles: profiles,
                rollout: rollout,
                space: space,
                grants: grants,
                teamSpaceGrants: teamSpace.grants
            )
        }
    }

    private struct SpacePayload: Decodable {
        let value: DriveWriteCapabilitySpace

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["kind", "eligible", "id", "rootId"])
            let kind = try c.value("kind", as: String.self)
            guard kind == "personal" else { throw ContractViolation.invalidValue }
            let eligible = try c.value("eligible", as: Bool.self)
            let id = try c.string("id", minimum: 3, maximum: 512, pattern: DriveWriteContract.spaceIDPattern)
            let rootID = try c.string("rootId", minimum: 5, maximum: 1_024, pattern: DriveWriteContract.nodeIDPattern)
            value = DriveWriteCapabilitySpace(kind: kind, eligible: eligible, id: id, rootID: rootID)
        }
    }

    private struct TeamSpacePayload: Decodable {
        let grants: [DriveWriteGrant]

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["grants"])
            grants = try c.value("grants", as: [DriveWriteGrant].self)
        }
    }
}

public struct MobileDriveV2ActivationGate: Equatable, Sendable {
    public enum SpaceKind: String, Codable, Equatable, Sendable {
        case personal
        case team
    }

    public let readProfile: String
    public let writeContract: String
    public let clientCompiled: Bool
    public let negotiatedProfile: String?
    public let spaceKind: SpaceKind
    public let spaceEligible: Bool
    public let rollout: DriveWriteRollout
    public let activeGrants: [DriveWriteGrant]
    public let plusEnabled: Bool

    public static func evaluate(
        capability: DriveWriteCapabilityDocument?,
        clientCompiled: Bool = DriveClient.contractedWriteTransportAvailable,
        spaceKind: SpaceKind = .personal
    ) -> Self {
        let negotiated = capability?.profiles.contains(MobileDriveV2Contract.id) == true
            ? MobileDriveV2Contract.id : nil
        let rollout = capability?.rollout ?? .off
        let spaceEligible = spaceKind == .personal && (capability?.space.eligible == true)
        let active: [DriveWriteGrant]
        if clientCompiled,
           negotiated == MobileDriveV2Contract.id,
           spaceKind == .personal,
           spaceEligible,
           rollout == .on,
           let capability,
           capability.teamSpaceGrants.isEmpty {
            active = capability.grants
        } else {
            active = []
        }
        return MobileDriveV2ActivationGate(
            readProfile: MobileDriveV2Contract.readProfile,
            writeContract: MobileDriveV2Contract.writeContract,
            clientCompiled: clientCompiled,
            negotiatedProfile: negotiated,
            spaceKind: spaceKind,
            spaceEligible: spaceEligible,
            rollout: rollout,
            activeGrants: active,
            plusEnabled: !active.isEmpty
        )
    }

    public static func decode(_ data: Data) throws -> Self {
        try NativeAPI.decode(
            Payload.self,
            from: data,
            forbidden: MobileDriveV2Contract.forbiddenEvaluationFields
        ).value
    }

    private struct Payload: Decodable {
        let value: MobileDriveV2ActivationGate

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed([
                "readProfile", "writeContract", "clientCompiled", "negotiatedProfile",
                "spaceKind", "spaceEligible", "rollout", "activeGrants", "plusEnabled",
            ])
            let readProfile = try c.value("readProfile", as: String.self)
            let writeContract = try c.value("writeContract", as: String.self)
            guard readProfile == MobileDriveV2Contract.readProfile,
                  writeContract == MobileDriveV2Contract.writeContract else {
                throw ContractViolation.invalidValue
            }
            let clientCompiled = try c.value("clientCompiled", as: Bool.self)
            let negotiatedProfile = try c.nullable("negotiatedProfile", as: String.self)
            if let negotiatedProfile, negotiatedProfile != MobileDriveV2Contract.id {
                throw ContractViolation.invalidValue
            }
            let spaceKind = try c.value("spaceKind", as: SpaceKind.self)
            let spaceEligible = try c.value("spaceEligible", as: Bool.self)
            let rollout = try c.value("rollout", as: DriveWriteRollout.self)
            let activeGrants = try c.value("activeGrants", as: [DriveWriteGrant].self)
            guard activeGrants.count <= 4, Set(activeGrants).count == activeGrants.count else {
                throw ContractViolation.invalidValue
            }
            let plusEnabled = try c.value("plusEnabled", as: Bool.self)

            if plusEnabled {
                // Active variant: all four conditions MUST hold and spaceKind MUST be personal.
                guard clientCompiled,
                      negotiatedProfile == MobileDriveV2Contract.id,
                      spaceKind == .personal,
                      spaceEligible,
                      rollout == .on,
                      !activeGrants.isEmpty else {
                    throw ContractViolation.invariant
                }
            } else {
                // Inactive variant: activeGrants MUST be empty.
                guard activeGrants.isEmpty else {
                    throw ContractViolation.invariant
                }
            }

            value = MobileDriveV2ActivationGate(
                readProfile: readProfile,
                writeContract: writeContract,
                clientCompiled: clientCompiled,
                negotiatedProfile: negotiatedProfile,
                spaceKind: spaceKind,
                spaceEligible: spaceEligible,
                rollout: rollout,
                activeGrants: activeGrants,
                plusEnabled: plusEnabled
            )
        }
    }
}

private func checkedLeafName(_ raw: String) throws -> String {
    guard raw == raw.precomposedStringWithCanonicalMapping else {
        throw ContractViolation.invalidValue
    }
    let checked = try checkedString(raw, minimum: 1, maximum: 255, pattern: DriveWriteContract.leafNamePattern)
    guard checked.utf8.count <= DriveWriteContract.maxNameBytes else {
        throw ContractViolation.invalidValue
    }
    return checked
}
