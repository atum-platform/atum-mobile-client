import Foundation

// REQ-CONTACT-MANAGEMENT-01 Slice 3B: the pure, testable half of Team Space
// People & roles. It turns `CompanyPeopleRolesStore` state, the open
// company's existing member roster and its channel directory into what the
// phone draws, so `swift test` covers every surface without SwiftUI.
//
// Rules it holds:
// - Fail closed, default off: until the service has answered this company
//   (`hasConfirmedAvailability`) or while it says "off" (`404`), the surface
//   is `.fallbackToLegacy` and Team Space keeps its existing People list.
// - A `403` read (the viewer is no longer a member) is `.denied`: no rows and
//   no edit controls.
// - A failed refresh over a loaded roster keeps the roster with the stale
//   line; a failed first read is an error with Retry, never an empty list.
// - Membership role (owner, admin, member) and channel lead come only from
//   the server's answer and are never editable here. Job title and reporting
//   line are descriptive only.
// - Nothing shown is ever a raw `memberRef` or channel ID: names come from the
//   roster and the channel directory, else the app's "someone" word, else the
//   line is left out.

// MARK: - Inputs

/// One member of the open company as the existing Team Space roster knows
/// them (`CompanyMemberRow`): display decoration keyed by `memberRef`.
public struct CompanyPeopleRolesRosterMember: Equatable, Hashable, Sendable {
    public let memberRef: String
    public let name: String
    public let handle: String?
    public let avatarURI: String?
    public let isSelf: Bool
    /// An active member (not invited, revoking or removed).
    public let isActive: Bool

    public init(memberRef: String, name: String, handle: String? = nil, avatarURI: String? = nil,
                isSelf: Bool = false, isActive: Bool = true) {
        self.memberRef = memberRef
        self.name = name
        self.handle = handle
        self.avatarURI = avatarURI
        self.isSelf = isSelf
        self.isActive = isActive
    }
}

/// The parts of `CompanyPeopleRolesStore` the projection reads, copied so the
/// projection stays a pure function.
@available(macOS 14.0, *)
public struct CompanyPeopleRolesStoreSnapshot: Equatable, Sendable {
    public var state: CompanyPeopleRolesStore.State
    public var activeCompanyID: NativeID?
    public var hasConfirmedAvailability: Bool
    public var hasCompleteSnapshot: Bool
    public var isStale: Bool
    public var lastError: CompanyPeopleRolesFailure?
    public var viewer: CompanyPeopleRolesViewer?
    public var people: [CompanyPersonRoleEntry]
    /// A save was refused with `403` since the last complete snapshot.
    public var writePermissionRevoked: Bool
    /// A full GET returned `403 denied` for this company and no newer `200`
    /// has restored membership yet (stays true through retry `.loading` and
    /// transient errors).
    public var membershipDenied: Bool

    public init(state: CompanyPeopleRolesStore.State, activeCompanyID: NativeID?,
                hasConfirmedAvailability: Bool, hasCompleteSnapshot: Bool, isStale: Bool,
                lastError: CompanyPeopleRolesFailure?, viewer: CompanyPeopleRolesViewer?,
                people: [CompanyPersonRoleEntry], writePermissionRevoked: Bool = false,
                membershipDenied: Bool = false) {
        self.state = state
        self.activeCompanyID = activeCompanyID
        self.hasConfirmedAvailability = hasConfirmedAvailability
        self.hasCompleteSnapshot = hasCompleteSnapshot
        self.isStale = isStale
        self.lastError = lastError
        self.viewer = viewer
        self.people = people
        self.writePermissionRevoked = writePermissionRevoked
        self.membershipDenied = membershipDenied
    }

    @MainActor
    public init(store: CompanyPeopleRolesStore) {
        self.init(state: store.state, activeCompanyID: store.activeCompanyID,
                  hasConfirmedAvailability: store.hasConfirmedAvailability,
                  hasCompleteSnapshot: store.hasCompleteSnapshot, isStale: store.isStale,
                  lastError: store.lastError, viewer: store.viewer, people: store.people,
                  writePermissionRevoked: store.writePermissionRevoked,
                  membershipDenied: store.membershipDenied)
    }

    /// True iff a complete snapshot is loaded, the viewer is an owner or admin,
    /// and no save has been refused since (the store's `viewerCanEditDescriptions`).
    public var viewerCanEditDescriptions: Bool {
        guard hasCompleteSnapshot, !writePermissionRevoked, let viewer else { return false }
        return viewer.role.canEditDescriptions
    }
}

// MARK: - Output

/// Exported copy keys for Team Space People & roles (the directory, a person's
/// details and the owner/admin editor), pinned in `AtumDesign`
/// (`src.matrix.company-people-roles.copy.copies.*`, `atum-desktop@44097055`).
/// Every key resolves in all five export locales (`en`, `vi`, `ja`, `zh`, `zh-Hant`).
public enum CompanyPeopleRolesCopyKey: String, CaseIterable, Sendable {
    case title
    case subtitle
    case roleOwner
    case roleAdmin
    case roleMember
    case channelLeadBadge
    case leadsChannel
    case leadsChannelsCount
    case leadsChannelsCountOne
    case reportsToLine
    case noTitleSet
    case noManagerSet
    case searchPlaceholder
    case filterAll
    case filterAdmins
    case filterChannelLeads
    case count
    case countOne
    case filteredCount
    case refreshAction
    case editRoleDetailsAction
    case editAction
    case youBadge
    case editorTitle
    case membershipRoleLabel
    case membershipRoleReadOnlyNote
    case descriptiveOnlyHint
    case titleLabel
    case titlePlaceholder
    case titleHelper
    case reportsToLabel
    case reportsToPickerTitle
    case reportsToPickerSearchPlaceholder
    case reportsToNoneOption
    case reportsToHelper
    case reportsToSelectAction
    case reportsToChangeAction
    case saveAction
    case savingAction
    case cancelAction
    case clearFieldAction
    case removeManagerAction
    case staleBanner
    case loading
    case loadFailedTitle
    case loadFailedBody
    case retryAction
    case searchEmptyTitle
    case searchEmptyBody
    case filterEmptyTitle
    case filterEmptyBody
    case emptyTitle
    case emptyBody
    case readOnlyHint
    case featureUnavailableTitle
    case featureUnavailableBody
    case deniedTitle
    case deniedBody
    case errorTitleTooLong
    case errorInvalidCharacters
    case errorNoChanges
    case errorSelfReporting
    case errorInvalidManager
    case errorMemberNotFound
    case errorDenied
    case errorConflictUpdated
    case conflictKeepMyChangesAction
    case conflictUseLatestAction
    case errorRateLimited
    case errorUnavailable
    case errorReauth
    case errorSaveFailed

    public static let namespace = "src.matrix.company-people-roles.copy.copies."
    public var exportKey: String { Self.namespace + rawValue }

    /// Typed parameter kinds matching `copy-contract.json` in positional order.
    public enum ArgumentKind: String, Equatable, Sendable {
        case string
        case number
    }

    public var argumentKinds: [ArgumentKind] {
        switch self {
        case .leadsChannel, .reportsToLine: [.string]
        case .leadsChannelsCount, .count: [.number]
        case .filteredCount: [.number, .number]
        default: []
        }
    }
}

/// The copy key for a server-authorized membership role.
public extension CompanyPersonRole {
    var copyKey: CompanyPeopleRolesCopyKey {
        switch self {
        case .owner: .roleOwner
        case .admin: .roleAdmin
        case .member: .roleMember
        }
    }

    /// Owners, then admins, then members.
    var rank: Int {
        switch self {
        case .owner: 0
        case .admin: 1
        case .member: 2
        }
    }
}

/// One person in the People & roles directory, ready to draw.
public struct CompanyPeopleRolesRow: Equatable, Hashable, Sendable, Identifiable {
    /// The opaque `memberRef`: an identity key only, never drawn.
    public let id: String
    public let name: String
    public let handle: String?
    public let avatarURI: String?
    public let isSelf: Bool
    /// The server-authorized Team Space role (read only).
    public let role: CompanyPersonRole
    public let title: String?
    /// The manager's name, when a manager is set and can be named.
    public let reportsToName: String?
    /// The manager's `memberRef` (identity for the editor's picker; never drawn).
    public let reportsToMemberRef: String?
    /// Names of the channels this person leads that the viewer's channel directory names.
    public let leadChannelNames: [String]
    /// Every channel this person leads, named or not.
    public let leadChannelCount: Int

    public var isChannelLead: Bool { leadChannelCount > 0 }
    public var isOwnerOrAdmin: Bool { role == .owner || role == .admin }
    public var memberRef: String { id }

    /// Structured compact lead summary: a named single channel, an unnamed
    /// single channel, or a count of multiple channels.
    public enum LeadSummaryKind: Equatable, Hashable, Sendable {
        case namedChannel(String)
        case oneChannel
        case channels(Int)
    }

    /// The compact lead line's structured kind; nil for no lead.
    public var leadSummaryKind: LeadSummaryKind? {
        guard leadChannelCount > 0 else { return nil }
        if leadChannelCount == 1, let name = leadChannelNames.first {
            return .namedChannel(name)
        }
        return leadChannelCount == 1 ? .oneChannel : .channels(leadChannelCount)
    }
}

/// What the People section shows for the open company.
public enum CompanyPeopleRolesSurface: Equatable, Sendable {
    /// The service is off or has not answered this company yet: draw the
    /// existing Team Space People list, untouched.
    case fallbackToLegacy
    /// Waiting for the first answer after the service has been confirmed.
    case loading
    /// The viewer is no longer a member (`403`): no rows, no edit controls.
    case denied
    /// The first read failed: an error with Retry (never an empty list).
    case failed(CompanyPeopleRolesNotice)
    /// The roster.
    case directory(CompanyPeopleRolesDirectory)

    public var directory: CompanyPeopleRolesDirectory? {
        if case let .directory(directory) = self { return directory }
        return nil
    }

    /// The People & roles directory replaces the legacy list.
    public var replacesLegacy: Bool { self != .fallbackToLegacy }

    /// Title and body for a surface drawn as a full-screen state (`.denied`,
    /// `.failed`, `.loading`); nil for the directory and the legacy list.
    public var stateCopy: (title: CompanyPeopleRolesCopyKey, body: CompanyPeopleRolesCopyKey?)? {
        switch self {
        case .fallbackToLegacy, .directory: nil
        case .loading: (.loading, nil)
        case .denied: (.deniedTitle, .deniedBody)
        case let .failed(notice): (.loadFailedTitle, notice == .unavailable ? .loadFailedBody : notice.copyKey)
        }
    }
}

/// The loaded directory.
public struct CompanyPeopleRolesDirectory: Equatable, Sendable {
    public let companyID: NativeID
    public let viewerMemberRef: String
    public let viewerRole: CompanyPersonRole
    public let viewerCanEditDescriptions: Bool
    /// Showing a roster read earlier; the last refresh failed.
    public let isStale: Bool
    /// What the last failed refresh was, for the stale line (nil when fresh).
    public let staleNotice: CompanyPeopleRolesNotice?
    public let rows: [CompanyPeopleRolesRow]

    public func row(memberRef: String) -> CompanyPeopleRolesRow? {
        rows.first { $0.id == memberRef }
    }

    /// Whom `memberRef` may report to: every other person in the directory.
    public func managerCandidates(for memberRef: String) -> [CompanyPeopleRolesRow] {
        rows.filter { $0.id != memberRef }
    }
}

public enum CompanyPeopleRolesFilter: String, CaseIterable, Sendable {
    case all
    case admins
    case channelLeads

    public var copyKey: CompanyPeopleRolesCopyKey {
        switch self {
        case .all: .filterAll
        case .admins: .filterAdmins
        case .channelLeads: .filterChannelLeads
        }
    }
}

/// How the roster list is drawn after search and filter.
public enum CompanyPeopleRolesListPhase: Equatable, Sendable {
    case list
    case empty
    case searchEmpty
    case filterEmpty
}

// MARK: - Projection

public enum CompanyPeopleRolesProjection {
    /// The surface for the open company. `companyID` is the company the view
    /// is drawing; a store bound to any other company falls back to legacy.
    /// `unnamed` is the app's word for a member the roster cannot name.
    @available(macOS 14.0, *)
    public static func surface(store: CompanyPeopleRolesStoreSnapshot,
                               companyID: NativeID?,
                               roster: [CompanyPeopleRolesRosterMember],
                               channelNames: [NativeID: String],
                               unnamed: String,
                               locale: Locale = .current) -> CompanyPeopleRolesSurface {
        guard let companyID, store.activeCompanyID == companyID else { return .fallbackToLegacy }
        if store.state == .unavailable || !store.hasConfirmedAvailability { return .fallbackToLegacy }
        if store.membershipDenied || store.state == .failed(.denied) { return .denied }
        if store.hasCompleteSnapshot, let viewer = store.viewer {
            let rows = self.rows(people: store.people, viewer: viewer, roster: roster,
                                 channelNames: channelNames, unnamed: unnamed, locale: locale)
            return .directory(CompanyPeopleRolesDirectory(
                companyID: companyID,
                viewerMemberRef: viewer.memberRef,
                viewerRole: viewer.role,
                viewerCanEditDescriptions: store.viewerCanEditDescriptions,
                isStale: store.isStale,
                staleNotice: store.isStale ? store.lastError.flatMap(CompanyPeopleRolesNotice.loadNotice) : nil,
                rows: rows))
        }
        if case let .failed(failure) = store.state {
            return .failed(CompanyPeopleRolesNotice.loadNotice(failure) ?? .unavailable)
        }
        return .loading
    }

    /// Display rows: the viewer first, then owners, admins and members, each by name.
    public static func rows(people: [CompanyPersonRoleEntry],
                            viewer: CompanyPeopleRolesViewer?,
                            roster: [CompanyPeopleRolesRosterMember],
                            channelNames: [NativeID: String],
                            unnamed: String,
                            locale: Locale = .current) -> [CompanyPeopleRolesRow] {
        var rosterByRef = [String: CompanyPeopleRolesRosterMember]()
        for member in roster where rosterByRef[member.memberRef] == nil {
            rosterByRef[member.memberRef] = member
        }
        let listed = Set(people.map(\.memberRef))
        func name(_ memberRef: String) -> String? {
            if let member = rosterByRef[memberRef] {
                return nonEmpty(member.name) ?? unnamed
            }
            return listed.contains(memberRef) ? unnamed : nil
        }
        let built = people.map { entry -> CompanyPeopleRolesRow in
            let member = rosterByRef[entry.memberRef]
            let leadNames = entry.channelLeadOf.compactMap { lead in
                channelNames[lead.channelId].flatMap(nonEmpty)
            }
            return CompanyPeopleRolesRow(
                id: entry.memberRef,
                name: name(entry.memberRef) ?? unnamed,
                handle: member?.handle,
                avatarURI: member?.avatarURI,
                isSelf: entry.memberRef == viewer?.memberRef,
                role: entry.role,
                title: entry.title,
                reportsToName: entry.reportsTo.flatMap(name),
                reportsToMemberRef: entry.reportsTo,
                leadChannelNames: leadNames.sorted {
                    $0.compare($1, options: [.caseInsensitive, .diacriticInsensitive], range: nil,
                               locale: locale) == .orderedAscending
                },
                leadChannelCount: entry.channelLeadOf.count)
        }
        return built.sorted { left, right in
            if left.isSelf != right.isSelf { return left.isSelf }
            if left.role.rank != right.role.rank { return left.role.rank < right.role.rank }
            let order = left.name.compare(right.name, options: [.caseInsensitive, .diacriticInsensitive],
                                          range: nil, locale: locale)
            if order != .orderedSame { return order == .orderedAscending }
            return left.id < right.id
        }
    }

    /// Rows matching `filter` and `query` (name, @handle, job title, role word
    /// and led channel names; case-, diacritic- and width-insensitive).
    public static func filter(_ rows: [CompanyPeopleRolesRow], query: String,
                              filter: CompanyPeopleRolesFilter,
                              roleWord: (CompanyPersonRole) -> String,
                              locale: Locale = .current) -> [CompanyPeopleRolesRow] {
        let needle = fold(query, locale: locale)
        return rows.filter { row in
            switch filter {
            case .all: break
            case .admins: guard row.isOwnerOrAdmin else { return false }
            case .channelLeads: guard row.isChannelLead else { return false }
            }
            guard !needle.isEmpty else { return true }
            var fields = [row.name, roleWord(row.role)] + row.leadChannelNames
            if let title = row.title { fields.append(title) }
            if let handle = row.handle { fields.append(handle); fields.append("@" + handle) }
            return fields.contains { fold($0, locale: locale).contains(needle) }
        }
    }

    public static func listPhase(total: Int, shown: Int, query: String,
                                 filter: CompanyPeopleRolesFilter) -> CompanyPeopleRolesListPhase {
        guard total > 0 else { return .empty }
        guard shown == 0 else { return .list }
        return query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && filter != .all
            ? .filterEmpty : .searchEmpty
    }

    /// The viewer's membership in `companyID` was refused (`403`): the
    /// existing roster's faces and count stay hidden across retries until a
    /// fresh authoritative `200` succeeds or the scope clears.
    @available(macOS 14.0, *)
    public static func isMembershipDenied(store: CompanyPeopleRolesStoreSnapshot, companyID: String) -> Bool {
        store.activeCompanyID?.rawValue == companyID && (store.membershipDenied || store.state == .failed(.denied))
    }

    static func fold(_ text: String, locale: Locale) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
    }

    private static func nonEmpty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Scope fencing

/// The account and company a People & roles sheet, read or save was started
/// in. A change of either retires it: the sheet closes and late answers are
/// dropped (the store also fences its own requests).
public struct CompanyPeopleRolesScope: Equatable, Hashable, Sendable {
    public let accountGeneration: UInt64
    public let companyID: NativeID

    public init(accountGeneration: UInt64, companyID: NativeID) {
        self.accountGeneration = accountGeneration
        self.companyID = companyID
    }

    /// The app's open company as People & roles sees it: none while a leave
    /// of it is in flight or acknowledged (before the list refresh drops it).
    public static func liveCompanyID(activeCompanyID: String?, leaving: Set<String>,
                                     departed: Set<String>) -> String? {
        guard let activeCompanyID, !leaving.contains(activeCompanyID),
              !departed.contains(activeCompanyID) else { return nil }
        return activeCompanyID
    }

    /// Still the same account scope, the app's open company, and the company
    /// the store is bound to.
    public func isCurrent(accountGeneration current: UInt64, activeCompanyID: String?,
                          storeCompanyID: NativeID?) -> Bool {
        accountGeneration == current
            && activeCompanyID == companyID.rawValue
            && storeCompanyID == companyID
    }
}
