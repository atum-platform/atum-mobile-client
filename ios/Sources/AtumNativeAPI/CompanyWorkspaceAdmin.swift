import Foundation

// Team Space › Workspace settings (REQ-TEAMSPACE-WORKSPACE-LOGO-POLICY-01):
// the company logo and who can create channels, at contract parity with
// Production and Desktop `0.20.87` (`company-avatar-settings.tsx`,
// `policy-control.tsx`).
//
//   GET  /api/matrix/v1/companies/{companyId}/administration  Atum-Company-Wire: 1.3
//   POST /api/matrix/v1/companies/{companyId}/policy          Atum-Company-Wire: 1.3
//   POST /api/matrix/v1/companies/{companyId}/set-avatar      Atum-Company-Wire: 1.8
//
// Team Space › People (REQ-TEAMSPACE-ADMIN-ROLES-OWNERSHIP-01): the owner's
// member admin toggle and the atomic ownership transfer.
//
//   POST /api/matrix/v1/companies/{companyId}/role-change         Atum-Company-Wire: 1.3
//   POST /api/matrix/v1/companies/{companyId}/ownership/transfer  Atum-Company-Wire: 1.3
//
// Platform `CompanyRoleChange13Request/ResponseSchema` and
// `CompanyOwnershipTransfer13Request/ResponseSchema` (schemaVersion 4).
//
// Platform `packages/protocol/src/company-workspace.ts`:
// `CompanyAdminSnapshot13ResponseSchema`, `CompanyPolicyUpdate13Request/ResponseSchema`
// (schemaVersion 4, `COMPANY_WORKSPACE_13_SCHEMA_VERSION`) and
// `CompanyAvatarSet17Request/ResponseSchema` (schemaVersion 8,
// `COMPANY_WORKSPACE_17_SCHEMA_VERSION`; the Shell takes it under 1.7 or 1.8).
// Every object is closed; anything unexpected fails the whole answer. The phone
// uploads the logo to its own Matrix media first; this wire carries only the
// opaque `mxc://` URI.

public enum CompanyWorkspaceAdminContract {
    /// `COMPANY_WORKSPACE_13_SCHEMA_VERSION`: the administration read and the policy update.
    public static let administrationSchemaVersion: Int64 = 4
    /// `COMPANY_WORKSPACE_17_SCHEMA_VERSION`: the logo write.
    public static let avatarSchemaVersion: Int64 = 8
    public static let administrationWire = CompanyWire.v1_3
    public static let avatarWire = CompanyWire.v1_8
    /// At most 100 members and 100 invitations (the snapshot's own bounds).
    public static let maximumAdministrationResponseBodyBytes = 262_144
    public static let maximumMutationResponseBodyBytes = 4_096
    /// A request id, a policy or a 520-byte URI fit well under this.
    public static let maximumRequestBodyBytes = 2_048
    public static let maximumMembers = 100
    public static let maximumInvitations = 100

    /// Platform `CompanyAvatarUriSchema`:
    /// `^mxc://[A-Za-z0-9._-]{1,255}/[A-Za-z0-9_-]{1,255}$`, checked byte by byte.
    public static func isValidAvatarURI(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        let scheme = Array("mxc://".utf8)
        guard bytes.count > scheme.count, Array(bytes[..<scheme.count]) == scheme else { return false }
        let rest = bytes[scheme.count...]
        guard let slash = rest.firstIndex(of: UInt8(ascii: "/")) else { return false }
        let server = rest[rest.startIndex..<slash]
        let media = rest[rest.index(after: slash)...]
        func plain(_ byte: UInt8) -> Bool {
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "-")
        }
        return (1...255).contains(server.count) && server.allSatisfy { plain($0) || $0 == UInt8(ascii: ".") }
            && (1...255).contains(media.count) && media.allSatisfy(plain)
    }

    /// A fresh lowercase UUID, the only request id shape the Platform takes.
    public static func newRequestID() -> String { UUID().uuidString.lowercased() }
}

/// The fixed routes, each with its one method and wire. Raw values are the
/// path under `companies/{companyId}/` (the transfer route has two segments).
public enum CompanyWorkspaceAdminRoute: String, Sendable, CaseIterable {
    case administration
    case policy
    case setAvatar = "set-avatar"
    case roleChange = "role-change"
    case ownershipTransfer = "ownership/transfer"

    public var method: String { self == .administration ? "GET" : "POST" }

    public var wire: CompanyWire {
        self == .setAvatar ? CompanyWorkspaceAdminContract.avatarWire : CompanyWorkspaceAdminContract.administrationWire
    }

    public var maximumResponseBodyBytes: Int {
        self == .administration ? CompanyWorkspaceAdminContract.maximumAdministrationResponseBodyBytes
            : CompanyWorkspaceAdminContract.maximumMutationResponseBodyBytes
    }
}

// MARK: - Policy

/// Platform `CompanyChannelCreationPolicy13Schema`.
public enum CompanyChannelCreationPolicy: String, Equatable, Sendable, Codable, CaseIterable {
    case members
    case adminsOnly = "admins_only"
}

/// Platform `CompanyPolicy13Schema`: closed, exactly `channelCreation`.
public struct CompanyWorkspacePolicy: Equatable, Sendable, Codable {
    public let channelCreation: CompanyChannelCreationPolicy

    public init(channelCreation: CompanyChannelCreationPolicy) {
        self.channelCreation = channelCreation
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.openFields()
        try fields.closed(["channelCreation"])
        channelCreation = try fields.value("channelCreation")
    }

    private enum CodingKeys: String, CodingKey { case channelCreation }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(channelCreation, forKey: .channelCreation)
    }
}

/// Platform `CompanyRole13Schema`.
public enum CompanyWorkspaceRole: String, Equatable, Sendable, Decodable {
    case owner, admin, member

    /// Owners and admins change workspace settings.
    public var canManage: Bool { self != .member }
}

/// Platform `CompanyAssignableRole13Schema`: the roles an owner can give a member.
public enum CompanyAssignableRole: String, Equatable, Sendable, Codable, CaseIterable {
    case admin, member

    public var workspaceRole: CompanyWorkspaceRole {
        switch self {
        case .admin: .admin
        case .member: .member
        }
    }
}

// MARK: - Administration read

/// One `CompanyMember13Schema` row.
public struct CompanyWorkspaceAdminMember: Equatable, Sendable, Decodable {
    public enum State: String, Equatable, Sendable, Decodable { case active, revoking, removed }

    public let memberRef: String
    public let role: CompanyWorkspaceRole
    public let state: State
    public let admissionEpoch: Int64

    public init(memberRef: String, role: CompanyWorkspaceRole, state: State, admissionEpoch: Int64) {
        self.memberRef = memberRef
        self.role = role
        self.state = state
        self.admissionEpoch = admissionEpoch
    }

    /// The same row with another role.
    public func with(role: CompanyWorkspaceRole) -> Self {
        Self(memberRef: memberRef, role: role, state: state, admissionEpoch: admissionEpoch)
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.openFields()
        try fields.closed(["memberRef", "role", "state", "admissionEpoch"])
        memberRef = try CompanyMemberRef.checked(fields.value("memberRef"))
        role = try fields.value("role")
        state = try fields.value("state")
        admissionEpoch = try fields.integer("admissionEpoch", minimum: 1)
    }
}

/// One `CompanyInvitation13Schema` row, checked for shape and its invariants.
public struct CompanyWorkspaceAdminInvitation: Equatable, Sendable, Decodable {
    public enum State: String, Equatable, Sendable, Decodable {
        case pending, accepted, declined, cancelled, expired, superseded
    }

    public let id: NativeID
    public let companyId: NativeID
    public let targetHandle: String
    public let role: CompanyWorkspaceRole
    public let state: State
    public let createdAt: Int64
    public let expiresAt: Int64
    public let supersededByInvitationId: NativeID?

    public init(from decoder: Decoder) throws {
        let fields = try decoder.openFields()
        try fields.closed(["id", "companyId", "targetHandle", "role", "state", "createdAt", "expiresAt",
                           "inviter", "supersededByInvitationId"])
        id = try fields.value("id")
        companyId = try fields.value("companyId")
        targetHandle = try fields.string("targetHandle", minimum: 3, maximum: 32, pattern: "[a-z][a-z0-9_]{2,31}")
        role = try fields.value("role")
        state = try fields.value("state")
        createdAt = try fields.integer("createdAt")
        expiresAt = try fields.integer("expiresAt")
        let inviter = try fields.nestedContainer(keyedBy: Field.self, forKey: Field("inviter"))
        try inviter.closed(["handle", "displayName"])
        if let handle = try inviter.nullable("handle", as: String.self) {
            _ = try checkedString(handle, minimum: 3, maximum: 32, pattern: "[a-z][a-z0-9_]{2,31}")
        }
        if let name = try inviter.nullable("displayName", as: String.self) {
            guard (1...120).contains(name.utf16.count) else { throw ContractViolation.invalidValue }
        }
        supersededByInvitationId = try fields.optional("supersededByInvitationId")
        guard role != .owner, createdAt < expiresAt,
              (state == .superseded) == (supersededByInvitationId != nil),
              supersededByInvitationId != id
        else { throw ContractViolation.invariant }
    }
}

/// `GET /companies/{companyId}/administration` (wire 1.3, schemaVersion 4).
public struct CompanyWorkspaceAdminSnapshot: Equatable, Sendable, Decodable {
    public let companyId: NativeID
    public let displayName: String
    /// The viewer's own role.
    public let role: CompanyWorkspaceRole
    public let ownerMemberRef: String
    public let authorityGeneration: Int64
    public let policy: CompanyWorkspacePolicy
    public let members: [CompanyWorkspaceAdminMember]
    public let invitations: [CompanyWorkspaceAdminInvitation]

    public init(from decoder: Decoder) throws {
        let fields = try decoder.openFields()
        try fields.closed(["schemaVersion", "company", "members", "invitations"])
        guard try fields.integer("schemaVersion") == CompanyWorkspaceAdminContract.administrationSchemaVersion else {
            throw ContractViolation.invalidValue
        }
        let company = try fields.nestedContainer(keyedBy: Field.self, forKey: Field("company"))
        try company.closed(["id", "displayName", "role", "ownerMemberRef", "authorityGeneration", "policy"])
        companyId = try company.value("id")
        displayName = try company.value("displayName")
        guard (1...120).contains(displayName.utf16.count) else { throw ContractViolation.invalidValue }
        role = try company.value("role")
        ownerMemberRef = try CompanyMemberRef.checked(company.value("ownerMemberRef"))
        authorityGeneration = try company.integer("authorityGeneration", minimum: 1)
        policy = try company.value("policy")
        members = try fields.value("members")
        invitations = try fields.value("invitations")
        guard (1...CompanyWorkspaceAdminContract.maximumMembers).contains(members.count),
              invitations.count <= CompanyWorkspaceAdminContract.maximumInvitations
        else { throw ContractViolation.invalidValue }
        // The Platform's `superRefine`: one active owner, named by `ownerMemberRef`; unique refs and ids.
        let owners = members.filter { $0.role == .owner && $0.state == .active }
        guard owners.count == 1, owners[0].memberRef == ownerMemberRef,
              Set(members.map(\.memberRef)).count == members.count,
              Set(invitations.map(\.id)).count == invitations.count
        else { throw ContractViolation.invariant }
    }

    public static func decode(_ data: Data) throws -> Self {
        try NativeAPI.decode(Self.self, from: data)
    }
}

// MARK: - Policy update

/// `POST /companies/{companyId}/policy` body: exactly `CompanyPolicyUpdate13RequestSchema`.
public struct CompanyPolicyUpdateRequest: Equatable, Sendable, Encodable {
    public let requestId: NativeID
    public let policy: CompanyWorkspacePolicy
    public let expectedAuthorityGeneration: Int64

    public init(requestId: String, policy: CompanyWorkspacePolicy, expectedAuthorityGeneration: Int64) throws {
        guard (1...NativeAPI.maximumInteger).contains(expectedAuthorityGeneration) else {
            throw ContractViolation.invalidValue
        }
        self.requestId = try NativeID(requestId)
        self.policy = policy
        self.expectedAuthorityGeneration = expectedAuthorityGeneration
    }

    private enum CodingKeys: String, CodingKey { case requestId, policy, expectedAuthorityGeneration }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(requestId, forKey: .requestId)
        try container.encode(policy, forKey: .policy)
        try container.encode(expectedAuthorityGeneration, forKey: .expectedAuthorityGeneration)
    }

    /// The JSON body, bounded by `maximumRequestBodyBytes`.
    public func encoded() throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard data.count <= CompanyWorkspaceAdminContract.maximumRequestBodyBytes else {
            throw ContractViolation.invalidValue
        }
        return data
    }
}

/// `CompanyPolicyUpdate13ResponseSchema`.
public struct CompanyPolicyUpdateResponse: Equatable, Sendable, Decodable {
    public let companyId: NativeID
    public let policy: CompanyWorkspacePolicy
    public let authorityGeneration: Int64
    public let replayed: Bool

    public init(from decoder: Decoder) throws {
        let fields = try decoder.openFields()
        try fields.closed(["schemaVersion", "companyId", "policy", "authorityGeneration", "replayed"])
        guard try fields.integer("schemaVersion") == CompanyWorkspaceAdminContract.administrationSchemaVersion else {
            throw ContractViolation.invalidValue
        }
        companyId = try fields.value("companyId")
        policy = try fields.value("policy")
        authorityGeneration = try fields.integer("authorityGeneration", minimum: 1)
        replayed = try fields.value("replayed")
    }

    public static func decode(_ data: Data) throws -> Self {
        try NativeAPI.decode(Self.self, from: data)
    }
}

// MARK: - Logo

/// `POST /companies/{companyId}/set-avatar` body: exactly `CompanyAvatarSet17RequestSchema`.
public struct CompanyAvatarSetRequest: Equatable, Sendable, Encodable {
    public static let operation = "set_avatar"

    public let requestId: NativeID
    public let avatarUri: String

    public init(requestId: String, avatarUri: String) throws {
        guard CompanyWorkspaceAdminContract.isValidAvatarURI(avatarUri) else { throw ContractViolation.invalidValue }
        self.requestId = try NativeID(requestId)
        self.avatarUri = avatarUri
    }

    private enum CodingKeys: String, CodingKey { case requestId, operation, avatarUri }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(requestId, forKey: .requestId)
        try container.encode(Self.operation, forKey: .operation)
        try container.encode(avatarUri, forKey: .avatarUri)
    }

    /// The JSON body, bounded by `maximumRequestBodyBytes`.
    public func encoded() throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard data.count <= CompanyWorkspaceAdminContract.maximumRequestBodyBytes else {
            throw ContractViolation.invalidValue
        }
        return data
    }
}

/// `CompanyAvatarSet17ResponseSchema`.
public struct CompanyAvatarSetResponse: Equatable, Sendable, Decodable {
    public let companyId: NativeID
    public let avatarUri: String
    public let avatarRevision: Int64
    public let replayed: Bool

    public init(from decoder: Decoder) throws {
        let fields = try decoder.openFields()
        try fields.closed(["schemaVersion", "operation", "companyId", "avatarUri", "avatarRevision", "replayed"])
        guard try fields.integer("schemaVersion") == CompanyWorkspaceAdminContract.avatarSchemaVersion,
              try fields.value("operation", as: String.self) == CompanyAvatarSetRequest.operation
        else { throw ContractViolation.invalidValue }
        companyId = try fields.value("companyId")
        avatarUri = try fields.value("avatarUri")
        guard CompanyWorkspaceAdminContract.isValidAvatarURI(avatarUri) else { throw ContractViolation.invalidValue }
        avatarRevision = try fields.integer("avatarRevision", minimum: 1)
        replayed = try fields.value("replayed")
    }

    public static func decode(_ data: Data) throws -> Self {
        try NativeAPI.decode(Self.self, from: data)
    }
}

// MARK: - Role change

/// `POST /companies/{companyId}/role-change` body: exactly `CompanyRoleChange13RequestSchema`.
public struct CompanyRoleChangeRequest: Equatable, Sendable, Encodable {
    public let requestId: NativeID
    public let memberRef: String
    public let role: CompanyAssignableRole
    public let expectedAuthorityGeneration: Int64

    public init(requestId: String, memberRef: String, role: CompanyAssignableRole,
                expectedAuthorityGeneration: Int64) throws {
        guard (1...NativeAPI.maximumInteger).contains(expectedAuthorityGeneration) else {
            throw ContractViolation.invalidValue
        }
        self.requestId = try NativeID(requestId)
        self.memberRef = try CompanyMemberRef.checked(memberRef)
        self.role = role
        self.expectedAuthorityGeneration = expectedAuthorityGeneration
    }

    private enum CodingKeys: String, CodingKey { case requestId, memberRef, role, expectedAuthorityGeneration }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(requestId, forKey: .requestId)
        try container.encode(memberRef, forKey: .memberRef)
        try container.encode(role, forKey: .role)
        try container.encode(expectedAuthorityGeneration, forKey: .expectedAuthorityGeneration)
    }

    /// The JSON body, bounded by `maximumRequestBodyBytes`.
    public func encoded() throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard data.count <= CompanyWorkspaceAdminContract.maximumRequestBodyBytes else {
            throw ContractViolation.invalidValue
        }
        return data
    }
}

/// `CompanyRoleChange13ResponseSchema`.
public struct CompanyRoleChangeResponse: Equatable, Sendable, Decodable {
    public let companyId: NativeID
    public let memberRef: String
    public let role: CompanyAssignableRole
    public let ownerMemberRef: String
    public let authorityGeneration: Int64
    public let replayed: Bool

    public init(from decoder: Decoder) throws {
        let fields = try decoder.openFields()
        try fields.closed(["schemaVersion", "companyId", "memberRef", "role", "ownerMemberRef",
                           "authorityGeneration", "replayed"])
        guard try fields.integer("schemaVersion") == CompanyWorkspaceAdminContract.administrationSchemaVersion else {
            throw ContractViolation.invalidValue
        }
        companyId = try fields.value("companyId")
        memberRef = try CompanyMemberRef.checked(fields.value("memberRef"))
        role = try fields.value("role")
        ownerMemberRef = try CompanyMemberRef.checked(fields.value("ownerMemberRef"))
        authorityGeneration = try fields.integer("authorityGeneration", minimum: 1)
        replayed = try fields.value("replayed")
    }

    public static func decode(_ data: Data) throws -> Self {
        try NativeAPI.decode(Self.self, from: data)
    }
}

// MARK: - Ownership transfer

/// `POST /companies/{companyId}/ownership/transfer` body: exactly
/// `CompanyOwnershipTransfer13RequestSchema`.
public struct CompanyOwnershipTransferRequest: Equatable, Sendable, Encodable {
    public let requestId: NativeID
    public let targetMemberRef: String
    public let expectedAuthorityGeneration: Int64

    public init(requestId: String, targetMemberRef: String, expectedAuthorityGeneration: Int64) throws {
        guard (1...NativeAPI.maximumInteger).contains(expectedAuthorityGeneration) else {
            throw ContractViolation.invalidValue
        }
        self.requestId = try NativeID(requestId)
        self.targetMemberRef = try CompanyMemberRef.checked(targetMemberRef)
        self.expectedAuthorityGeneration = expectedAuthorityGeneration
    }

    private enum CodingKeys: String, CodingKey { case requestId, targetMemberRef, expectedAuthorityGeneration }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(requestId, forKey: .requestId)
        try container.encode(targetMemberRef, forKey: .targetMemberRef)
        try container.encode(expectedAuthorityGeneration, forKey: .expectedAuthorityGeneration)
    }

    /// The JSON body, bounded by `maximumRequestBodyBytes`.
    public func encoded() throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard data.count <= CompanyWorkspaceAdminContract.maximumRequestBodyBytes else {
            throw ContractViolation.invalidValue
        }
        return data
    }
}

/// `CompanyOwnershipTransfer13ResponseSchema`: the previous owner always stays
/// on as an admin, and the Platform's `refine` keeps the two refs distinct.
public struct CompanyOwnershipTransferResponse: Equatable, Sendable, Decodable {
    public static let previousOwnerRole = CompanyAssignableRole.admin

    public let companyId: NativeID
    public let previousOwnerMemberRef: String
    public let ownerMemberRef: String
    public let previousOwnerRole: CompanyAssignableRole
    public let authorityGeneration: Int64
    public let replayed: Bool

    public init(from decoder: Decoder) throws {
        let fields = try decoder.openFields()
        try fields.closed(["schemaVersion", "companyId", "previousOwnerMemberRef", "ownerMemberRef",
                           "previousOwnerRole", "authorityGeneration", "replayed"])
        guard try fields.integer("schemaVersion") == CompanyWorkspaceAdminContract.administrationSchemaVersion else {
            throw ContractViolation.invalidValue
        }
        companyId = try fields.value("companyId")
        previousOwnerMemberRef = try CompanyMemberRef.checked(fields.value("previousOwnerMemberRef"))
        ownerMemberRef = try CompanyMemberRef.checked(fields.value("ownerMemberRef"))
        guard try fields.value("previousOwnerRole", as: String.self) == Self.previousOwnerRole.rawValue else {
            throw ContractViolation.invalidValue
        }
        previousOwnerRole = Self.previousOwnerRole
        authorityGeneration = try fields.integer("authorityGeneration", minimum: 1)
        replayed = try fields.value("replayed")
        guard previousOwnerMemberRef != ownerMemberRef else { throw ContractViolation.invariant }
    }

    public static func decode(_ data: Data) throws -> Self {
        try NativeAPI.decode(Self.self, from: data)
    }
}

// MARK: - Client

/// What one administration call came to. `403` is `.forbidden`, `409` is
/// `.conflict` and `404` (an older server or the route off) is `.unavailable`;
/// every other answer throws `.invalidResponse`.
public enum CompanyWorkspaceAdminResult<Value: Equatable & Sendable>: Equatable, Sendable {
    case success(Value)
    case forbidden
    case conflict
    case unavailable
}

@MainActor public protocol CompanyWorkspaceAdminAPI: AnyObject {
    func companyWorkspaceAdministration(companyID: NativeID, isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyWorkspaceAdminResult<CompanyWorkspaceAdminSnapshot>
    /// `200` must name this company and the requested policy at or past the expected generation.
    func updateCompanyWorkspacePolicy(companyID: NativeID, request: CompanyPolicyUpdateRequest,
                                      isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyWorkspaceAdminResult<CompanyPolicyUpdateResponse>
    /// `200` must name this company and the requested URI.
    func setCompanyAvatar(companyID: NativeID, request: CompanyAvatarSetRequest,
                          isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyWorkspaceAdminResult<CompanyAvatarSetResponse>
    /// Owner only. `200` must name this company, the member and the requested role.
    func changeCompanyMemberRole(companyID: NativeID, request: CompanyRoleChangeRequest,
                                 isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyWorkspaceAdminResult<CompanyRoleChangeResponse>
    /// Owner only. `200` must name this company and the requested new owner.
    func transferCompanyOwnership(companyID: NativeID, request: CompanyOwnershipTransferRequest,
                                  isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyWorkspaceAdminResult<CompanyOwnershipTransferResponse>
}

extension NativeDomainClient: CompanyWorkspaceAdminAPI {
    public func companyWorkspaceAdministration(companyID: NativeID, isCurrent: @escaping NativeDispatchGate)
        async throws -> CompanyWorkspaceAdminResult<CompanyWorkspaceAdminSnapshot> {
        let result = try await companyWorkspaceAdminHTTP(companyID: companyID, route: .administration, body: nil,
                                                         isCurrent: isCurrent)
        return try Self.adminResult(result.status) {
            guard let snapshot = try? CompanyWorkspaceAdminSnapshot.decode(result.body),
                  snapshot.companyId == companyID else { return nil }
            return snapshot
        }
    }

    public func updateCompanyWorkspacePolicy(companyID: NativeID, request: CompanyPolicyUpdateRequest,
                                             isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyWorkspaceAdminResult<CompanyPolicyUpdateResponse> {
        let body: Data
        do { body = try request.encoded() } catch { throw NativeDomainClientFailure.invalidRequest }
        let result = try await companyWorkspaceAdminHTTP(companyID: companyID, route: .policy, body: body,
                                                         isCurrent: isCurrent)
        return try Self.adminResult(result.status) {
            guard let answer = try? CompanyPolicyUpdateResponse.decode(result.body), answer.companyId == companyID,
                  answer.policy == request.policy,
                  answer.authorityGeneration >= request.expectedAuthorityGeneration else { return nil }
            return answer
        }
    }

    public func setCompanyAvatar(companyID: NativeID, request: CompanyAvatarSetRequest,
                                 isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyWorkspaceAdminResult<CompanyAvatarSetResponse> {
        let body: Data
        do { body = try request.encoded() } catch { throw NativeDomainClientFailure.invalidRequest }
        let result = try await companyWorkspaceAdminHTTP(companyID: companyID, route: .setAvatar, body: body,
                                                         isCurrent: isCurrent)
        return try Self.adminResult(result.status) {
            guard let answer = try? CompanyAvatarSetResponse.decode(result.body), answer.companyId == companyID,
                  answer.avatarUri == request.avatarUri else { return nil }
            return answer
        }
    }

    public func changeCompanyMemberRole(companyID: NativeID, request: CompanyRoleChangeRequest,
                                        isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyWorkspaceAdminResult<CompanyRoleChangeResponse> {
        let body: Data
        do { body = try request.encoded() } catch { throw NativeDomainClientFailure.invalidRequest }
        let result = try await companyWorkspaceAdminHTTP(companyID: companyID, route: .roleChange, body: body,
                                                         isCurrent: isCurrent)
        return try Self.adminResult(result.status) {
            guard let answer = try? CompanyRoleChangeResponse.decode(result.body), answer.companyId == companyID,
                  answer.memberRef == request.memberRef, answer.role == request.role,
                  answer.authorityGeneration >= request.expectedAuthorityGeneration else { return nil }
            return answer
        }
    }

    public func transferCompanyOwnership(companyID: NativeID, request: CompanyOwnershipTransferRequest,
                                         isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyWorkspaceAdminResult<CompanyOwnershipTransferResponse> {
        let body: Data
        do { body = try request.encoded() } catch { throw NativeDomainClientFailure.invalidRequest }
        let result = try await companyWorkspaceAdminHTTP(companyID: companyID, route: .ownershipTransfer, body: body,
                                                         isCurrent: isCurrent)
        return try Self.adminResult(result.status) {
            guard let answer = try? CompanyOwnershipTransferResponse.decode(result.body),
                  answer.companyId == companyID, answer.ownerMemberRef == request.targetMemberRef,
                  answer.authorityGeneration >= request.expectedAuthorityGeneration else { return nil }
            return answer
        }
    }

    private static func adminResult<Value>(_ status: Int, success: () -> Value?) throws
        -> CompanyWorkspaceAdminResult<Value> {
        switch status {
        case 200:
            guard let value = success() else { throw NativeDomainClientFailure.invalidResponse }
            return .success(value)
        case 403: return .forbidden
        case 409: return .conflict
        case 404: return .unavailable
        default:
            // 400, 401 after the one refresh, 503 (administration off) and every other answer.
            throw NativeDomainClientFailure.invalidResponse
        }
    }
}
