import AtumChat
import AtumNativeAPI
import Foundation

// The rows wave 2's Team Space views show, read through the live Matrix
// session and fenced to the platform's company directory. The extension adds
// reads only; `LiveAppModel` itself is not changed.

struct CompanyActivityRow: Identifiable, Equatable {
    let item: CompanyActivityItem
    let roomName: String
    let senderName: String?
    var id: String { item.id }
}

struct CompanySavedRow: Identifiable, Equatable {
    let pointer: CompanySavedMessagePointer
    /// Nil when the message is gone, out of reach, or not in a company room.
    let summary: CompanyEventSummary?
    let roomName: String?
    let companyName: String?
    let isOwn: Bool
    var id: String { pointer.id }
}

struct CompanyPinnedRow: Identifiable, Equatable {
    let eventID: String
    let summary: CompanyEventSummary?
    let isOwn: Bool
    var id: String { eventID }
}

/// The intro and details facts of one company channel.
struct CompanyChannelFacts: Equatable {
    /// The room's `m.room.create` time.
    let createdAt: Date?
    let pinnedCount: Int?
}

extension LiveAppModel {
    /// The open company's Activity inbox, newest first. Nil when it cannot be read.
    func companyActivity(companyID: String) async -> [CompanyActivityRow]? {
        guard let liveMatrix, companyWorkspace.activeCompanyID == companyID,
              let own = try? liveMatrix.companyOwnUserID(),
              let data = try? await liveMatrix.companyNotificationsJSON() else { return nil }
        let rooms = companyWorkspace.teamSpaceRoomIDs(companyID: companyID)
        guard let items = CompanyActivityFeed.parse(notificationsJSON: data, ownUserID: own, roomIDs: rooms)
        else { return nil }
        var names = [String: String]()
        var rows = [CompanyActivityRow]()
        for item in items {
            guard let label = companyWorkspace.teamSpaceRoomLabel(roomID: item.roomID),
                  label.companyID == companyID else { continue }
            let key = item.roomID + "\u{0}" + item.senderID
            if names[key] == nil {
                names[key] = await liveMatrix.companyMemberName(roomID: item.roomID, userID: item.senderID)
            }
            rows.append(CompanyActivityRow(item: item, roomName: label.name, senderName: names[key]))
        }
        return rows
    }

    /// The account's Saved pointers (shared with the desktop). Nil when unreadable.
    func companySavedPointers() async -> [CompanySavedMessagePointer]? {
        guard let liveMatrix else { return nil }
        let json: String?
        do {
            json = try await liveMatrix.freshGlobalAccountData(eventType: CompanySavedMessages.accountDataType)
        } catch {
            return nil
        }
        // Never written is an empty list; a record the phone cannot read is nil.
        return CompanySavedMessages.parse(json)
    }

    /// Saved rows with their message text; a message outside the company directory stays unavailable.
    func companySavedRows(_ pointers: [CompanySavedMessagePointer]) async -> [CompanySavedRow] {
        let own = try? liveMatrix?.companyOwnUserID()
        var rows = [CompanySavedRow]()
        for pointer in pointers {
            let label = companyWorkspace.teamSpaceRoomLabel(roomID: pointer.roomID)
            var summary: CompanyEventSummary?
            if label != nil {
                summary = await liveMatrix?.companyEventSummary(roomID: pointer.roomID, eventID: pointer.eventID)
            }
            rows.append(CompanySavedRow(
                pointer: pointer, summary: summary, roomName: label?.name,
                companyName: label.flatMap { companyWorkspace.companyName($0.companyID) },
                isOwn: summary.map { $0.senderID == own } ?? false))
        }
        return rows
    }

    /// A company channel's pinned messages, in the room's order.
    func companyPinnedRows(roomID: String) async -> [CompanyPinnedRow]? {
        guard companyWorkspace.teamSpaceRoomLabel(roomID: roomID) != nil, let liveMatrix,
              let ids = await liveMatrix.companyPinnedEventIDs(roomID: roomID) else { return nil }
        let own = try? liveMatrix.companyOwnUserID()
        var rows = [CompanyPinnedRow]()
        for eventID in ids {
            let summary = await liveMatrix.companyEventSummary(roomID: roomID, eventID: eventID)
            rows.append(CompanyPinnedRow(eventID: eventID, summary: summary,
                                         isOwn: summary.map { $0.senderID == own } ?? false))
        }
        return rows
    }

    /// When a channel's room was made, and how many messages are pinned in it.
    func companyChannelFacts(roomID: String) async -> CompanyChannelFacts? {
        guard companyWorkspace.claim(roomID: roomID) != nil, let liveMatrix else { return nil }
        let create = await liveMatrix.notesSelfCreateFacts(roomID: roomID)
        let pinned = await liveMatrix.companyPinnedEventIDs(roomID: roomID)
        return CompanyChannelFacts(
            createdAt: create?.timestamp.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) },
            pinnedCount: pinned?.count)
    }
}

// MARK: Home search: Channels, Messages and Files (desktop roster global search)

extension LiveAppModel {
    /// Desktop `globalChannels`' source: the joined Team Space rooms, channels
    /// and conversations, named as the room list names them (`room.name`), in
    /// the room list's order. "You" and the Chief of Staff are left out, as
    /// desktop leaves out `isCompanyPrivateCosClaim` rooms.
    func homeSearchChannels() -> [HomeSearchChannel] {
        // REL-B1: Team Space is hidden without beta features, so its rooms
        // never surface through Chats search either.
        guard !TeamSpaceBetaGate(betaFeatures: betaFeatures).isHidden, let liveMatrix else { return [] }
        return liveMatrix.rooms.compactMap { row in
            guard companyWorkspace.channelContentAllowed(row.roomID)
                || companyWorkspace.conversations.claim(roomID: row.roomID) != nil else { return nil }
            return HomeSearchChannel(roomID: row.roomID, name: row.displayName)
        }
    }

    /// Directory targets only. The service asks companies with at least one
    /// eligible room using current SDK membership and encryption.
    func homeSearchTargets() -> [String: [CompanySearchTarget]] {
        // REL-B1: no company messages, files or device-index rooms without beta features.
        guard !TeamSpaceBetaGate(betaFeatures: betaFeatures).isHidden, liveMatrix != nil else { return [:] }
        // Channel admission on: channel targets come only from the admitted directory
        // (private channels included, revoked ones gone), and only while it is current.
        let admission = companyWorkspace.channelAdmission
        let channelCompanies = admission.isOn ? Set(admission.directories.keys)
            : Set(companyWorkspace.channelsByCompany.keys)
        let companies = channelCompanies.union(companyWorkspace.conversations.directories.keys)
        var result = [String: [CompanySearchTarget]]()
        for company in companies {
            let targets = admission.isOn
                ? CompanySearchTarget.targets(
                    admitted: admission.isVerified(companyID: company) ? admission.directory(companyID: company) : nil,
                    conversations: companyWorkspace.conversations.directories[company])
                : CompanySearchTarget.targets(
                    channels: companyWorkspace.channelsByCompany[company],
                    conversations: companyWorkspace.conversations.directories[company])
            if !targets.isEmpty { result[company] = targets }
        }
        return result
    }

    /// Home search's company rooms that may be read and shown right now:
    /// directory-listed (exact binding), joined, and known unencrypted.
    func homeSearchEligibility() -> CompanySearchEligibility {
        guard let liveMatrix else { return CompanySearchEligibility() }
        return liveMatrix.companySearchEligibility(targets: homeSearchTargets())
    }

    /// Messages and Files share this one service: one queue (at most four
    /// company searches at a time across both tabs, each with its `from:`
    /// member reads) and one URL session.
    static let homeCompanySearchService = CompanySearchService(
        makeLimiter: { CompanySearchLimiter(limit: 4) },
        makeTransport: { LiveCompanySearchTransport() })

    /// Desktop `searchCompanies` (see `CompanySearchService`): every room is
    /// checked against the live eligibility when queued, when it gets its
    /// slot, after its member reads, and when its answer arrives.
    func homeCompanySearch(_ term: String, tab: CompanySearchTab) async -> CompanySearchBatch {
        guard let liveMatrix else { return CompanySearchBatch() }
        return await Self.homeCompanySearchService.searchBatch(term, tab: tab,
                                                               environment: companySearchEnvironment(liveMatrix))
    }

    /// Team Space header search (W4-E7, desktop #114): the same service and rules as
    /// Home search, asked of the open company only and its Messages tab.
    func teamSpaceCompanySearch(companyID: String, term: String,
                                continuation: CompanySearchCursor?) async -> CompanySearchPage? {
        guard let liveMatrix, companyWorkspace.activeCompanyID == companyID else { return nil }
        return await Self.homeCompanySearchService.searchCompanyMessages(
            companyID: companyID, term: term, continuation: continuation,
            environment: companySearchEnvironment(liveMatrix))
    }

    private func companySearchEnvironment(_ liveMatrix: LiveMatrixSession) -> CompanySearchService.Environment {
        CompanySearchService.Environment(
            targets: { [weak self] in
                guard let self, self.liveMatrix === liveMatrix else { return [:] }
                return self.homeSearchTargets()
            },
            eligibility: { [weak self] in
                guard let self, self.liveMatrix === liveMatrix else { return CompanySearchEligibility() }
                return self.homeSearchEligibility()
            },
            ownUserID: { try? liveMatrix.companyOwnUserID() },
            senders: { roomID, from in await liveMatrix.companySearchSenders(roomID: roomID, from: from) },
            endpoint: { try liveMatrix.companySearchEndpoint() })
    }

    /// Desktop `openGlobalEvent` → `openCompanyMessage`: the room is still
    /// joined, unencrypted and bound to the same company and channel before
    /// and after the event is read, and it is the same message in the same
    /// thread. Home then routes to the room; any failure is the generic error.
    func openHomeSearchResult(_ result: CompanySearchResult) async -> Bool {
        guard let liveMatrix else { return false }
        return await CompanyMessageSearch.confirmOpen(
            result, eligibility: {
                self.liveMatrix === liveMatrix ? homeSearchEligibility() : CompanySearchEligibility()
            },
            read: {
                await liveMatrix.companyEventSummary(roomID: result.roomID, eventID: result.eventID)
                    .map { (sender: $0.senderID, threadRootID: $0.threadRootID) }
            })
    }
}
