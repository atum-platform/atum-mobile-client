import Foundation

// Team Space wave 1 (phone): channel admission. The same frozen platform
// contract the desktop speaks (atum-desktop `apps/desktop/shared/matrix-company-team-space.ts`
// §1.4 and §1.6, `electron/matrix/company-team-space.ts` `teamSpaceRoute` /
// `parseTeamSpaceResponse`): wire 1.4 (message schema 5) for the admitted
// directory, one admitted channel, its members and every channel command; wire
// 1.6 (schema 7) for the joinable public browse; and company channel command
// 1.1 (schema 6, header `Atum-Company-Channel-Command: 1.1`) for a create with
// its first people and a direct add.
//
// Everything here is a display-safe value, a request body or a refusal: no
// transport, no persistence and no authority. Shapes are closed. An answer is
// believed only when every id it names is the one the request named (a channel
// for another company, an admission for another person, is a refusal, not data).
//
// Privacy: a private channel exists on this phone only as an admitted snapshot
// (the platform lists one only to its active members). The public browse
// carries `visibility: public` and nothing else, so an outsider is never handed
// a private name, topic, purpose or room.

// MARK: Vocabulary

public enum CompanyChannelVisibility: String, Codable, Equatable, Sendable, CaseIterable {
    case `public`
    case `private`
}

public enum CompanyChannelAdmissionState: String, Decodable, Equatable, Sendable {
    case invited, active, revoking, left, removed
}

/// What the platform says this admitted person may do on one channel.
public enum CompanyChannelAction: String, Decodable, Equatable, Hashable, Sendable, CaseIterable {
    case join, leave, invite, accept, decline, cancel, remove
    case updateMetadata = "update_metadata"
    case archive, restore
}

/// The topic (the channel's header) and purpose the platform accepts: at most
/// 250 and 500 Unicode scalars, no control characters except a newline in the
/// purpose. Trimmed; empty is a valid value (it clears the field).
public enum CompanyChannelText {
    public static let topicMaximum = 250
    public static let purposeMaximum = 500

    public static func topic(_ typed: String) -> String? {
        normalized(typed, maximum: topicMaximum, allowsNewlines: false)
    }

    public static func purpose(_ typed: String) -> String? {
        normalized(typed, maximum: purposeMaximum, allowsNewlines: true)
    }

    private static func normalized(_ typed: String, maximum: Int, allowsNewlines: Bool) -> String? {
        let value = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.unicodeScalars.count <= maximum else { return nil }
        let forbidden = value.unicodeScalars.contains { scalar in
            CharacterSet.controlCharacters.contains(scalar) && !(allowsNewlines && scalar == "\n")
        }
        return forbidden ? nil : value
    }
}

// MARK: Admitted channels (wire 1.4, schema 5)

public struct CompanyChannelAdmission: Decodable, Equatable, Sendable {
    public let memberRef: String
    public let state: CompanyChannelAdmissionState
    public let admissionEpoch: Int64
    public let admissionGeneration: Int64

    public init(memberRef: String, state: CompanyChannelAdmissionState, admissionEpoch: Int64,
                admissionGeneration: Int64) {
        self.memberRef = memberRef
        self.state = state
        self.admissionEpoch = admissionEpoch
        self.admissionGeneration = admissionGeneration
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["memberRef", "state", "admissionEpoch", "admissionGeneration"])
        memberRef = try CompanyMemberRef.checked(try c.value("memberRef", as: String.self))
        state = try c.value("state")
        admissionEpoch = try c.integer("admissionEpoch", minimum: 1)
        admissionGeneration = try c.integer("admissionGeneration", minimum: 1)
    }
}

/// One channel as its admitted members see it (`CompanyChannel14`).
public struct CompanyAdmittedChannel: Decodable, Equatable, Sendable {
    public let id: NativeID
    public let companyId: NativeID
    public let displayName: String
    public let visibility: CompanyChannelVisibility
    /// The channel's header (Mattermost "Header").
    public let topic: String
    /// What the channel is for (Mattermost "Purpose"), shown in browse.
    public let purpose: String
    public let state: CompanyChannelState
    /// The channel's immutable creator.
    public let ownerMemberRef: String
    public let systemKey: String?
    public let authorityGeneration: Int64
    public let channelGeneration: Int64
    public let metadataRevision: Int64

    public var isDefault: Bool { systemKey == "default" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["id", "companyId", "displayName", "visibility", "topic", "purpose", "state",
                      "ownerMemberRef", "systemKey", "authorityGeneration", "channelGeneration",
                      "metadataRevision"])
        id = try c.value("id")
        companyId = try c.value("companyId")
        displayName = try c.string("displayName", minimum: 1, maximum: 80)
        visibility = try c.value("visibility")
        topic = try c.string("topic", maximum: CompanyChannelText.topicMaximum)
        purpose = try c.string("purpose", maximum: CompanyChannelText.purposeMaximum)
        state = try c.value("state")
        ownerMemberRef = try CompanyMemberRef.checked(try c.value("ownerMemberRef", as: String.self))
        systemKey = try c.optional("systemKey", as: String.self)
        if let systemKey, systemKey != "default" { throw ContractViolation.invalidValue }
        authorityGeneration = try c.integer("authorityGeneration", minimum: 1)
        channelGeneration = try c.integer("channelGeneration", minimum: 1)
        metadataRevision = try c.integer("metadataRevision", minimum: 1)
    }
}

/// `GET /companies/{id}/channels/{channelId}` (wire 1.4): the channel, the
/// viewer's own admission, the room binding and what the viewer may do.
public struct CompanyAdmittedChannelSnapshot: Decodable, Equatable, Sendable {
    public static let schemaVersion: Int64 = 5

    public let channel: CompanyAdmittedChannel
    public let selfAdmission: CompanyChannelAdmission
    public let memberCount: Int
    public let room: CompanyChannelRoom
    public let actions: Set<CompanyChannelAction>
    /// `GET H` carried `Atum-Channel-Publish-Exposes-Prior-History: true`: this
    /// install converts visibility (`set-visibility`), and making a private
    /// channel public needs the history warning first. Set by the transport from
    /// the single-channel read's header; the directory never sets it.
    public internal(set) var publishExposesPriorHistory = false

    public static let publishWarningHeader = "Atum-Channel-Publish-Exposes-Prior-History"

    public var readyRoomID: String? { room.state == "ready" ? room.roomId : nil }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "channel", "selfAdmission", "memberCount", "room", "actions"])
        guard try c.integer("schemaVersion", minimum: 1) == Self.schemaVersion else {
            throw ContractViolation.invalidValue
        }
        channel = try c.value("channel")
        selfAdmission = try c.value("selfAdmission")
        let count = try c.integer("memberCount", minimum: 1)
        guard count <= 100 else { throw ContractViolation.invalidValue }
        memberCount = Int(count)
        room = try c.value("room")
        let list = try c.value("actions", as: [CompanyChannelAction].self)
        guard list.count <= 10, Set(list).count == list.count else { throw ContractViolation.invariant }
        actions = Set(list)
        // Only an active admission receives a ready room binding; the default channel is public.
        if selfAdmission.state != .active, room.state == "ready" { throw ContractViolation.invariant }
        if channel.isDefault, channel.visibility != .public { throw ContractViolation.invariant }
    }
}

/// `GET /companies/{id}/channels` (wire 1.4): every channel the viewer is an
/// active member of, private ones included. Nothing else.
public struct CompanyAdmittedChannelDirectory: Decodable, Equatable, Sendable {
    public let channels: [CompanyAdmittedChannelSnapshot]

    private init(channels: [CompanyAdmittedChannelSnapshot]) { self.channels = channels }

    /// What a definitive refusal of the directory means: no channel is admitted.
    public static let empty = CompanyAdmittedChannelDirectory(channels: [])

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "channels"])
        guard try c.integer("schemaVersion", minimum: 1) == CompanyAdmittedChannelSnapshot.schemaVersion else {
            throw ContractViolation.invalidValue
        }
        let list = try c.value("channels", as: [CompanyAdmittedChannelSnapshot].self)
        guard list.count <= 100, Set(list.map(\.channel.id)).count == list.count else {
            throw ContractViolation.invariant
        }
        channels = list
    }
}

/// `GET /companies/{id}/channels/{channelId}/members` (wire 1.4).
public struct CompanyChannelMembers: Decodable, Equatable, Sendable {
    public let channelId: NativeID
    public let channelGeneration: Int64
    public let members: [CompanyChannelAdmission]

    /// The people in the channel now (Mattermost's member list shows only these).
    public var active: [CompanyChannelAdmission] { members.filter { $0.state == .active } }
    /// Invited and not yet answered (a private channel's pending invitations).
    public var invited: [CompanyChannelAdmission] { members.filter { $0.state == .invited } }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "channelId", "channelGeneration", "members"])
        guard try c.integer("schemaVersion", minimum: 1) == CompanyAdmittedChannelSnapshot.schemaVersion else {
            throw ContractViolation.invalidValue
        }
        channelId = try c.value("channelId")
        channelGeneration = try c.integer("channelGeneration", minimum: 1)
        let list = try c.value("members", as: [CompanyChannelAdmission].self)
        guard list.count <= 100, Set(list.map(\.memberRef)).count == list.count else {
            throw ContractViolation.invariant
        }
        members = list
    }
}

// MARK: Public browse (wire 1.6, schema 7)

/// One public channel in the company's browse (Mattermost "Browse channels").
public struct CompanyPublicChannel: Decodable, Equatable, Sendable, Identifiable {
    public let id: NativeID
    public let companyId: NativeID
    public let displayName: String
    public let topic: String
    public let purpose: String
    public let state: CompanyChannelState
    public let memberCount: Int
    public let joined: Bool
    public let channelGeneration: Int64
    public let systemKey: String?

    public var isDefault: Bool { systemKey == "default" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["id", "companyId", "displayName", "visibility", "topic", "purpose", "state",
                      "memberCount", "joined", "channelGeneration", "systemKey"])
        // Browse is public by construction: anything else is not an answer.
        guard try c.string("visibility", minimum: 1, maximum: 16) == "public" else {
            throw ContractViolation.invalidValue
        }
        id = try c.value("id")
        companyId = try c.value("companyId")
        displayName = try c.string("displayName", minimum: 1, maximum: 80)
        topic = try c.string("topic", maximum: CompanyChannelText.topicMaximum)
        purpose = try c.string("purpose", maximum: CompanyChannelText.purposeMaximum)
        state = try c.value("state")
        let count = try c.integer("memberCount")
        guard count <= 100 else { throw ContractViolation.invalidValue }
        memberCount = Int(count)
        joined = try c.value("joined")
        channelGeneration = try c.integer("channelGeneration", minimum: 1)
        systemKey = try c.optional("systemKey", as: String.self)
        if let systemKey, systemKey != "default" { throw ContractViolation.invalidValue }
    }
}

public struct CompanyPublicChannelBrowse: Decodable, Equatable, Sendable {
    public static let schemaVersion: Int64 = 7

    public let channels: [CompanyPublicChannel]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "channels"])
        guard try c.integer("schemaVersion", minimum: 1) == Self.schemaVersion else {
            throw ContractViolation.invalidValue
        }
        let list = try c.value("channels", as: [CompanyPublicChannel].self)
        guard list.count <= 100, Set(list.map(\.id)).count == list.count else { throw ContractViolation.invariant }
        channels = list
    }
}

// MARK: Commands

/// One channel command. Every command but create carries the generations it
/// was decided at; a stale one is refused (409), never overwritten, so the
/// phone acts on what the platform says now (`CompanyChannelCommandRunner`).
public enum CompanyChannelCommand: Equatable, Sendable {
    /// `initialMemberRefs` nil is the frozen 1.4 create; a list (even empty) is
    /// the company channel command 1.1 create that admits those people at once.
    case create(displayName: String, visibility: CompanyChannelVisibility, topic: String?, purpose: String?,
                initialMemberRefs: [String]?)
    case join(channelGeneration: Int64)
    case leave(channelGeneration: Int64, admissionGeneration: Int64)
    /// A private channel's invitation (the person accepts).
    case invite(memberRef: String, channelGeneration: Int64)
    /// Company channel command 1.1: admits one company member at once.
    case add(memberRef: String, channelGeneration: Int64)
    case accept(channelGeneration: Int64, admissionGeneration: Int64)
    case decline(invitationID: NativeID, channelGeneration: Int64)
    case cancel(invitationID: NativeID, channelGeneration: Int64)
    case remove(memberRef: String, channelGeneration: Int64, admissionGeneration: Int64)
    /// At least one field; visibility is chosen once, at creation, and never sent here.
    case updateMetadata(channelGeneration: Int64, displayName: String?, topic: String?, purpose: String?)
    case archive(channelGeneration: Int64)
    case restore(channelGeneration: Int64)
    /// Convert to private or public (team-space-authority v1): exactly
    /// `{requestId, visibility, expectedChannelGeneration}`, no operation key,
    /// never the direct-add profile header.
    case setVisibility(visibility: CompanyChannelVisibility, channelGeneration: Int64)

    public static let profileHeader = "Atum-Company-Channel-Command"
    public static let profile = "1.1"

    public var operation: String {
        switch self {
        case .create: "create"
        case .join: "join"
        case .leave: "leave"
        case .invite: "invite"
        case .add: "add"
        case .accept: "accept"
        case .decline: "decline"
        case .cancel: "cancel"
        case .remove: "remove"
        case .updateMetadata: "update_metadata"
        case .archive: "archive"
        case .restore: "restore"
        case .setVisibility: "set_visibility"
        }
    }

    /// The route under `/companies/{id}/`: `channels` for create, else
    /// `channels/{channelId}/{segment}` (desktop `CHANNEL_COMMAND_PATH`).
    public var pathSegment: String? {
        switch self {
        case .create: nil
        case .join: "join"
        case .leave: "leave"
        case .invite: "invite"
        case .add: "members"
        case .accept: "accept"
        case .decline: "decline"
        case .cancel: "cancel"
        case .remove: "remove"
        case .updateMetadata: "update-metadata"
        case .archive: "archive"
        case .restore: "restore"
        case .setVisibility: "set-visibility"
        }
    }

    /// A create with its people, and a direct add, are company channel command 1.1.
    public var usesCommandProfile: Bool {
        switch self {
        case let .create(_, _, _, _, refs): refs != nil
        case .add: true
        default: false
        }
    }

    /// The command's JSON body. Nil when the command is not well formed (an
    /// empty update, a bad name, a malformed member ref): nothing is sent.
    public func body(requestID: NativeID) -> Data? {
        var object: [String: Any] = ["requestId": requestID.rawValue, "operation": operation]
        if case let .setVisibility(visibility, channel) = self {
            object = ["requestId": requestID.rawValue, "visibility": visibility.rawValue,
                      "expectedChannelGeneration": channel]
        }
        func ref(_ value: String) -> String? { try? CompanyMemberRef.checked(value) }
        switch self {
        case let .create(displayName, visibility, topic, purpose, refs):
            guard let name = CompanyChannelName.normalized(displayName), name == displayName else { return nil }
            object["displayName"] = name
            object["visibility"] = visibility.rawValue
            if let topic {
                guard CompanyChannelText.topic(topic) == topic else { return nil }
                object["topic"] = topic
            }
            if let purpose {
                guard CompanyChannelText.purpose(purpose) == purpose else { return nil }
                object["purpose"] = purpose
            }
            if let refs {
                guard refs.count <= 100, Set(refs).count == refs.count, refs.allSatisfy({ ref($0) != nil }) else {
                    return nil
                }
                object["initialMemberRefs"] = refs
            }
        case let .join(channel), let .archive(channel), let .restore(channel):
            object["expectedChannelGeneration"] = channel
        case .setVisibility:
            break
        case let .leave(channel, admission), let .accept(channel, admission):
            object["expectedChannelGeneration"] = channel
            object["expectedAdmissionGeneration"] = admission
        case let .invite(memberRef, channel), let .add(memberRef, channel):
            guard let checked = ref(memberRef) else { return nil }
            object["memberRef"] = checked
            object["expectedChannelGeneration"] = channel
        case let .decline(invitationID, channel), let .cancel(invitationID, channel):
            object["invitationId"] = invitationID.rawValue
            object["expectedChannelGeneration"] = channel
        case let .remove(memberRef, channel, admission):
            guard let checked = ref(memberRef) else { return nil }
            object["memberRef"] = checked
            object["expectedChannelGeneration"] = channel
            object["expectedAdmissionGeneration"] = admission
        case let .updateMetadata(channel, displayName, topic, purpose):
            guard displayName != nil || topic != nil || purpose != nil else { return nil }
            object["expectedChannelGeneration"] = channel
            if let displayName {
                guard let name = CompanyChannelName.normalized(displayName), name == displayName else { return nil }
                object["displayName"] = name
            }
            if let topic {
                guard CompanyChannelText.topic(topic) == topic else { return nil }
                object["topic"] = topic
            }
            if let purpose {
                guard CompanyChannelText.purpose(purpose) == purpose else { return nil }
                object["purpose"] = purpose
            }
        }
        // Every generation must be a positive safe integer.
        for key in ["expectedChannelGeneration", "expectedAdmissionGeneration"] {
            if let value = object[key] as? Int64, !(1...NativeAPI.maximumInteger).contains(value) { return nil }
        }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}

/// The 1.4 receipt for every operation but invite, decline and cancel.
public struct CompanyChannelReceipt: Decodable, Equatable, Sendable {
    public let operation: String
    public let channelId: NativeID
    public let authorityGeneration: Int64
    public let channelGeneration: Int64
    public let admission: CompanyChannelAdmission?
    public let replayed: Bool

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "operation", "channelId", "authorityGeneration", "channelGeneration",
                      "admission", "replayed"])
        guard try c.integer("schemaVersion", minimum: 1) == CompanyAdmittedChannelSnapshot.schemaVersion else {
            throw ContractViolation.invalidValue
        }
        operation = try c.string("operation", minimum: 1, maximum: 16)
        guard ["create", "join", "leave", "invite", "accept", "decline", "cancel", "remove", "update_metadata",
               "archive", "restore"].contains(operation) else { throw ContractViolation.invalidValue }
        channelId = try c.value("channelId")
        authorityGeneration = try c.integer("authorityGeneration", minimum: 1)
        channelGeneration = try c.integer("channelGeneration", minimum: 1)
        admission = try c.nullable("admission", as: CompanyChannelAdmission.self)
        replayed = try c.value("replayed")
    }
}

/// The company channel command 1.1 receipt: every admission it made, all active.
public struct CompanyChannelAdmissionsReceipt: Decodable, Equatable, Sendable {
    public let operation: String
    public let channelId: NativeID
    public let channelGeneration: Int64
    public let admissions: [CompanyChannelAdmission]
    public let replayed: Bool

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "operation", "channelId", "authorityGeneration", "channelGeneration",
                      "admissions", "replayed"])
        guard try c.integer("schemaVersion", minimum: 1) == 6 else { throw ContractViolation.invalidValue }
        operation = try c.string("operation", minimum: 1, maximum: 8)
        guard ["create", "add"].contains(operation) else { throw ContractViolation.invalidValue }
        channelId = try c.value("channelId")
        _ = try c.integer("authorityGeneration", minimum: 1)
        channelGeneration = try c.integer("channelGeneration", minimum: 1)
        let list = try c.value("admissions", as: [CompanyChannelAdmission].self)
        guard list.count <= 101, Set(list.map(\.memberRef)).count == list.count,
              list.allSatisfy({ $0.state == .active }) else { throw ContractViolation.invariant }
        admissions = list
        replayed = try c.value("replayed")
    }
}

/// Invite, decline and cancel answer with the invitation.
public struct CompanyChannelInvitationAnswer: Decodable, Equatable, Sendable {
    public enum State: String, Decodable, Sendable { case pending, accepted, declined, cancelled, expired }

    public let invitationID: NativeID
    public let channelId: NativeID
    public let memberRef: String
    public let state: State
    public let expiresAt: Int64
    public let channelGeneration: Int64
    public let replayed: Bool

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "invitation", "channelGeneration", "replayed"])
        guard try c.integer("schemaVersion", minimum: 1) == CompanyAdmittedChannelSnapshot.schemaVersion else {
            throw ContractViolation.invalidValue
        }
        let invitation = try c.nestedContainer(keyedBy: Field.self, forKey: Field("invitation"))
        try invitation.closed(["id", "channelId", "memberRef", "state", "createdAt", "expiresAt"])
        invitationID = try invitation.value("id")
        channelId = try invitation.value("channelId")
        memberRef = try CompanyMemberRef.checked(try invitation.value("memberRef", as: String.self))
        state = try invitation.value("state")
        let createdAt = try invitation.integer("createdAt")
        expiresAt = try invitation.integer("expiresAt")
        guard createdAt < expiresAt else { throw ContractViolation.invariant }
        channelGeneration = try c.integer("channelGeneration", minimum: 1)
        replayed = try c.value("replayed")
    }
}

/// The `set-visibility` receipt (team-space-authority v1, schema 1).
public struct CompanyChannelVisibilityReceipt: Decodable, Equatable, Sendable {
    public let channelId: NativeID
    public let visibility: CompanyChannelVisibility
    public let channelGeneration: Int64
    public let metadataRevision: Int64
    public let replayed: Bool

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "channelId", "visibility", "channelGeneration", "metadataRevision",
                      "replayed"])
        guard try c.integer("schemaVersion", minimum: 1) == 1 else { throw ContractViolation.invalidValue }
        channelId = try c.value("channelId")
        visibility = try c.value("visibility")
        channelGeneration = try c.integer("channelGeneration", minimum: 1)
        metadataRevision = try c.integer("metadataRevision", minimum: 1)
        replayed = try c.value("replayed")
    }
}

/// What a command answered, already bound to the request that asked.
public enum CompanyChannelCommandAnswer: Equatable, Sendable {
    case receipt(CompanyChannelReceipt)
    case admissions(CompanyChannelAdmissionsReceipt)
    case invitation(CompanyChannelInvitationAnswer)
    case visibility(CompanyChannelVisibilityReceipt)

    /// The channel this answer is about (a create's new channel).
    public var channelID: NativeID {
        switch self {
        case let .receipt(value): value.channelId
        case let .admissions(value): value.channelId
        case let .invitation(value): value.channelId
        case let .visibility(value): value.channelId
        }
    }

    public var replayed: Bool {
        switch self {
        case let .receipt(value): value.replayed
        case let .admissions(value): value.replayed
        case let .invitation(value): value.replayed
        case let .visibility(value): value.replayed
        }
    }
}

public enum CompanyChannelAdmissionWire {
    /// Decodes a command's answer and checks it is this request's (desktop
    /// `parseTeamSpaceResponse` `channel-command`). Throws on anything else.
    public static func decodeAnswer(_ data: Data, command: CompanyChannelCommand,
                                    channelID: NativeID?) throws -> CompanyChannelCommandAnswer {
        switch command {
        case let .invite(memberRef, _):
            let answer = try NativeAPI.decode(CompanyChannelInvitationAnswer.self, from: data)
            guard answer.channelId == channelID, answer.memberRef == memberRef else { throw ContractViolation.invariant }
            return .invitation(answer)
        case let .decline(invitationID, _), let .cancel(invitationID, _):
            let answer = try NativeAPI.decode(CompanyChannelInvitationAnswer.self, from: data)
            guard answer.channelId == channelID, answer.invitationID == invitationID else {
                throw ContractViolation.invariant
            }
            return .invitation(answer)
        case let .setVisibility(visibility, _):
            let answer = try NativeAPI.decode(CompanyChannelVisibilityReceipt.self, from: data)
            guard answer.channelId == channelID, answer.visibility == visibility else {
                throw ContractViolation.invariant
            }
            return .visibility(answer)
        case let .add(memberRef, _):
            let answer = try NativeAPI.decode(CompanyChannelAdmissionsReceipt.self, from: data)
            guard answer.operation == "add", answer.channelId == channelID, answer.admissions.count == 1,
                  answer.admissions[0].memberRef == memberRef else { throw ContractViolation.invariant }
            return .admissions(answer)
        case let .create(_, _, _, _, refs?):
            let answer = try NativeAPI.decode(CompanyChannelAdmissionsReceipt.self, from: data)
            let named = Set(refs)
            // The creator's own admission, plus only the people asked for.
            guard answer.operation == "create",
                  answer.admissions.filter({ !named.contains($0.memberRef) }).count <= 1 else {
                throw ContractViolation.invariant
            }
            return .admissions(answer)
        default:
            let answer = try NativeAPI.decode(CompanyChannelReceipt.self, from: data)
            guard answer.operation == command.operation else { throw ContractViolation.invariant }
            if case .create = command {} else if answer.channelId != channelID { throw ContractViolation.invariant }
            return .receipt(answer)
        }
    }
}

// MARK: Email invitations (wire 1.9, schema 10)

/// `POST /companies/{id}/email-invitations`: one acknowledgement for existing
/// and not-yet-existing accounts alike. It never says whether the address has
/// an account (privacy), so the sheet says "Invitation sent" either way.
public struct CompanyEmailInvitationCreateRequest: Encodable, Equatable, Sendable {
    public let requestId: NativeID
    public let email: String
    public let locale: String

    /// Nil when the address or locale is not what the platform accepts.
    public init?(requestId: NativeID, email: String, locale: String) {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CompanyInviteQuery.isEmail(trimmed), trimmed.unicodeScalars.count >= 3 else { return nil }
        self.requestId = requestId
        self.email = trimmed
        self.locale = locale.lowercased().hasPrefix("vi") ? "vi" : "en"
    }
}

public struct CompanyEmailInvitationAnswer: Decodable, Equatable, Sendable {
    public let invitationId: NativeID
    public let expiresAt: Int64
    public let replayed: Bool

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "invitationId", "state", "mailStatus", "expiresAt", "replayed"])
        guard try c.integer("schemaVersion", minimum: 1) == 10,
              try c.value("state", as: String.self) == "accepted",
              try c.value("mailStatus", as: String.self) == "accepted" else { throw ContractViolation.invalidValue }
        invitationId = try c.value("invitationId")
        expiresAt = try c.integer("expiresAt")
        replayed = try c.value("replayed")
    }
}
