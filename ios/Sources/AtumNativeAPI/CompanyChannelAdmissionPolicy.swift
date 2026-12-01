import Foundation

// Team Space wave 1 (phone): who may do what on one admitted channel, and the
// one way a channel command is sent. Desktop references (atum-desktop
// `apps/desktop/src/matrix/team-space/abilities.ts` `channelAbilities`,
// `commands.ts` `freshChannelGenerations` / `runChannelCommand`,
// `channel-members-dialog.tsx`). Behaviour references (Mattermost mobile,
// `app/screens/channel_info`, `app/screens/manage_channel_members`,
// `app/screens/browse_channels`). Nothing here does I/O except through the
// one client protocol below; nothing turns a missing answer into a permission.

// MARK: The one client seam

/// Every Team Space channel server call the phone makes. `NativeDomainClient`
/// is the production implementation (`NativeDomainClient+ChannelAdmission.swift`);
/// tests use a fake. Routes are the modern Shell routes the desktop uses for
/// the same operations.
public protocol CompanyChannelAdmissionAPI: AnyObject, Sendable {
    /// `GET /companies/{id}/channels`, wire 1.4.
    func companyAdmittedChannels(companyID: NativeID) async throws -> CompanyAdmittedChannelDirectory
    /// `GET /companies/{id}/channels/{channelId}`, wire 1.4.
    func companyAdmittedChannel(companyID: NativeID, channelID: NativeID) async throws
        -> CompanyAdmittedChannelSnapshot
    /// `GET /companies/{id}/channels/browse`, wire 1.6.
    func companyPublicChannels(companyID: NativeID) async throws -> CompanyPublicChannelBrowse
    /// `GET /companies/{id}/channels/{channelId}/members`, wire 1.4.
    func companyChannelMembers(companyID: NativeID, channelID: NativeID) async throws -> CompanyChannelMembers
    /// `POST /companies/{id}/channels` (create) or `/channels/{channelId}/{segment}`, wire 1.4
    /// (plus `Atum-Company-Channel-Command: 1.1` for a create with people and a direct add).
    func companyChannelCommand(companyID: NativeID, channelID: NativeID?, requestID: NativeID,
                               command: CompanyChannelCommand) async throws -> CompanyChannelCommandAnswer
    /// `POST /companies/{id}/channels/{channelId}/set-visibility`, wire 1.4, is a
    /// `companyChannelCommand(.setVisibility)`.
    /// `POST /companies/{id}/email-invitations`, wire 1.9.
    func createCompanyEmailInvitation(companyID: NativeID,
                                      request: CompanyEmailInvitationCreateRequest) async throws
        -> CompanyEmailInvitationAnswer
}

// MARK: Abilities (desktop `channelAbilities`)

public struct CompanyChannelAbilities: Equatable, Sendable {
    public var leave = false
    public var archive = false
    public var restore = false
    /// Rename, purpose and header.
    public var edit = false
    public var addPeople = false
    public var removeMembers = false
    /// Every active member reads the member list (platform `company_channel_read_v14`
    /// `members` checks `company_channel_audience`; Mattermost lets members read it too).
    public var seeMembers = false
    /// Convert to private: the channel's creator or a company owner/admin
    /// (team-space-authority v1 "Visibility conversion").
    public var convertToPrivate = false
    /// Convert to public: a company owner/admin only, after the history warning.
    public var convertToPublic = false

    public init() {}

    public static let none = CompanyChannelAbilities()

    /// - Parameters:
    ///   - viewerIsAdmin: the company snapshot's own row is an admin (the
    ///     owner of a C1 company is an admin on the 1.1 projection).
    ///   - viewerRef: the viewer's own member ref, from the company snapshot.
    ///   - visibilityConversion: the install advertised `set-visibility` (the
    ///     `Atum-Channel-Publish-Exposes-Prior-History` header on `GET H`).
    public static func resolve(profile: CompanyTeamSpaceProfile, viewerIsAdmin: Bool, viewerRef: String?,
                               snapshot: CompanyAdmittedChannelSnapshot,
                               visibilityConversion: Bool = false) -> CompanyChannelAbilities {
        guard profile.channels, snapshot.selfAdmission.state == .active else { return .none }
        let can = { (action: CompanyChannelAction) in snapshot.actions.contains(action) }
        let archived = snapshot.channel.state == .archived
        let protectedDefault = snapshot.channel.isDefault
        let ownsChannel = viewerRef != nil && viewerRef == snapshot.channel.ownerMemberRef
        var abilities = CompanyChannelAbilities()
        abilities.leave = can(.leave) && !protectedDefault && !archived
        abilities.archive = can(.archive) && !protectedDefault && !archived
        abilities.restore = can(.restore) && archived
        abilities.edit = can(.updateMetadata) && !archived
        // Mattermost adds members to public and private channels alike; the
        // desktop offers it on private ones only. The platform's `invite`
        // action is the permission either way.
        abilities.addPeople = can(.invite) && !archived && profile.rooms
        abilities.removeMembers = can(.remove) && !protectedDefault && !archived
        abilities.seeMembers = true
        // `#general` (and the onboarding channel, refused by the platform) stay public.
        let converts = visibilityConversion && !protectedDefault && !archived && profile.rooms
        abilities.convertToPrivate = converts && snapshot.channel.visibility == .public && (ownsChannel || viewerIsAdmin)
        abilities.convertToPublic = converts && snapshot.channel.visibility == .private && viewerIsAdmin
        return abilities
    }

    /// Whether one row of the member list offers Remove: an active member who is
    /// not yourself (that is Leave) and not the channel's creator. A pending
    /// invitation is not removed by member ref: withdrawing it is `cancel` by its
    /// exact invitation ID, which the roster does not carry, so the row only
    /// says "Invited" (the inviter's client withdraws it).
    public func mayRemove(_ admission: CompanyChannelAdmission, viewerRef: String?,
                          snapshot: CompanyAdmittedChannelSnapshot) -> Bool {
        removeMembers && admission.memberRef != viewerRef
            && admission.memberRef != snapshot.channel.ownerMemberRef
            && admission.state == .active
    }
}

// MARK: The command runner (desktop `runChannelCommand`)

/// How one channel command ended, for the screen's one status line.
public enum CompanyChannelCommandOutcome: Equatable, Sendable {
    case done(CompanyChannelCommandAnswer)
    /// The platform refused. `reason` is its typed reason (`admission_generation_conflict`,
    /// `channel_archived`, `default_channel_protected`, `channel_name_conflict`, …).
    case refused(CompanyRefusal, reason: String?)
    /// The fresh read before the command failed: nothing was sent.
    case notStarted
    /// Transport or an unreadable answer: the command may or may not have
    /// landed. The same request id replays it; it is never re-sent under a new one.
    case uncertain(requestID: NativeID)

    public var isDone: Bool { if case .done = self { true } else { false } }

    /// A stale generation: someone changed the channel first. Read again and decide again.
    public var isStale: Bool {
        if case let .refused(.conflict, reason) = self { return reason == "admission_generation_conflict" }
        return false
    }
}

public enum CompanyChannelCommandRunner {
    /// Reads the channel's generations now, builds the command from them and
    /// sends it once. A read that fails is a command that does not start.
    ///
    /// - Parameter replay: a request id whose answer was lost: the same command
    ///   is sent again under it, without a fresh read (the platform replays).
    @MainActor
    public static func run(api: CompanyChannelAdmissionAPI, companyID: NativeID, channelID: NativeID,
                           replay: (requestID: NativeID, command: CompanyChannelCommand)? = nil,
                           newRequestID: () -> NativeID,
                           build: (CompanyAdmittedChannelSnapshot) -> CompanyChannelCommand?) async
        -> CompanyChannelCommandOutcome {
        let requestID: NativeID
        let command: CompanyChannelCommand
        if let replay {
            requestID = replay.requestID
            command = replay.command
        } else {
            guard let snapshot = try? await api.companyAdmittedChannel(companyID: companyID, channelID: channelID),
                  snapshot.channel.id == channelID, snapshot.channel.companyId == companyID,
                  let built = build(snapshot) else { return .notStarted }
            requestID = newRequestID()
            command = built
        }
        return await send(api: api, companyID: companyID, channelID: channelID, requestID: requestID,
                          command: command)
    }

    /// Create names no channel yet, so it has no fresh read.
    @MainActor
    public static func create(api: CompanyChannelAdmissionAPI, companyID: NativeID, requestID: NativeID,
                              command: CompanyChannelCommand) async -> CompanyChannelCommandOutcome {
        guard case .create = command else { return .notStarted }
        return await send(api: api, companyID: companyID, channelID: nil, requestID: requestID, command: command)
    }

    @MainActor
    private static func send(api: CompanyChannelAdmissionAPI, companyID: NativeID, channelID: NativeID?,
                             requestID: NativeID, command: CompanyChannelCommand) async
        -> CompanyChannelCommandOutcome {
        do {
            let answer = try await api.companyChannelCommand(companyID: companyID, channelID: channelID,
                                                             requestID: requestID, command: command)
            return .done(answer)
        } catch let error as CompanyAPIError {
            switch error {
            case let .refused(refusal, reason, _): return .refused(refusal, reason: reason)
            case .unavailable, .transport, .invalid: return .uncertain(requestID: requestID)
            }
        } catch {
            return .uncertain(requestID: requestID)
        }
    }
}

// MARK: Reconnect (a removed device loses access)

/// What one authoritative admitted-directory read changes on this phone
/// (Mattermost: a removed member's channel leaves the sidebar and its open
/// screen closes; `app/actions/remote/channel.ts` `handleKickFromChannel`).
public struct CompanyChannelAccessChange: Equatable, Sendable {
    /// Rooms this phone held for the company that the platform no longer admits it to.
    public let revokedRoomIDs: Set<String>
    /// Rooms newly admitted (a join, an add, an accepted invitation).
    public let admittedRoomIDs: Set<String>

    public static func between(previous: Set<String>, current directory: CompanyAdmittedChannelDirectory)
        -> CompanyChannelAccessChange {
        let now = Set(directory.channels.compactMap { snapshot in
            snapshot.selfAdmission.state == .active ? snapshot.readyRoomID : nil
        })
        return CompanyChannelAccessChange(revokedRoomIDs: previous.subtracting(now),
                                          admittedRoomIDs: now.subtracting(previous))
    }
}

// MARK: Browse (Mattermost `browse_channels`)

public enum CompanyChannelBrowseFilter: String, CaseIterable, Sendable {
    /// Public channels the viewer has not joined (Mattermost's default list).
    case notJoined
    /// Every public channel, joined or not.
    case all
    /// Archived public channels (Mattermost "Archived channels").
    case archived
}

public enum CompanyChannelBrowse {
    /// The rows Browse shows for one filter and search, sorted by name.
    public static func rows(_ browse: CompanyPublicChannelBrowse, filter: CompanyChannelBrowseFilter,
                            query: String, locale: Locale) -> [CompanyPublicChannel] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return browse.channels
            .filter { channel in
                switch filter {
                case .notJoined: !channel.joined && channel.state == .active
                case .all: channel.state != .archived
                case .archived: channel.state == .archived
                }
            }
            .filter { channel in
                needle.isEmpty
                    || channel.displayName.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive],
                                                 locale: locale) != nil
                    || channel.purpose.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive],
                                             locale: locale) != nil
            }
            .sorted { left, right in
                let order = left.displayName.compare(right.displayName,
                                                     options: [.caseInsensitive, .diacriticInsensitive],
                                                     range: nil, locale: locale)
                if order != .orderedSame { return order == .orderedAscending }
                return left.id.rawValue < right.id.rawValue
            }
    }
}
