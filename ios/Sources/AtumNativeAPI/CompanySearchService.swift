import Foundation

// Home search's company fan-out (desktop `searchCompanies`) with everything it
// touches injected: the rooms each company lists, the current eligibility, the
// `from:` member reads and the `/search` transport. The app supplies the live
// ones; tests supply fakes. No authority lives here: every room is checked
// against the caller's current eligibility when the job is queued, when it gets
// its slot, after its member reads, and when its answer arrives.

/// Where one `/search` goes: the session's own homeserver with its bearer.
/// `stillCurrent` throws once the session it came from is gone.
public struct CompanySearchEndpoint: Sendable {
    public let url: URL
    public let authorize: @MainActor @Sendable (MatrixBearerRejection?) async throws -> String
    public let stillCurrent: @Sendable @MainActor () throws -> Void

    public init(url: URL, authorize: @escaping @MainActor @Sendable (MatrixBearerRejection?) async throws -> String,
                stillCurrent: @escaping @Sendable @MainActor () throws -> Void) {
        self.url = url
        self.authorize = authorize
        self.stillCurrent = stillCurrent
    }
}

/// Sends one `POST /_matrix/client/v3/search`. One instance (one URL session)
/// serves every Home search request.
@MainActor
public protocol CompanySearchTransport: AnyObject {
    func search(body: Data, endpoint: CompanySearchEndpoint, nextBatch: String?) async throws -> Data
}

/// `from:@name` over a room's members, every membership (desktop
/// `room.getMembers()`: a former member still wrote their old messages). It
/// reads the whole member list in bounded chunks and matches as it goes; only
/// the number of matches is capped, never the number of members read.
public enum CompanySearchMemberReader {
    public static let chunkSize: UInt32 = 200
    /// More matches than this for one name is no longer a name.
    public static let maximumMatches = 500

    /// `next` hands out the next chunk; nil or empty ends the list.
    public static func senders(from: String, next: () -> [CompanySearchMember]?) -> [String] {
        var matches = Set<String>()
        while matches.count < maximumMatches, !Task.isCancelled, let chunk = next(), !chunk.isEmpty {
            for member in chunk where CompanyMessageSearch.memberMatches(userID: member.userID,
                                                                         names: member.names, from: from) {
                matches.insert(member.userID)
                if matches.count == maximumMatches { break }
            }
        }
        return matches.filter(CompanyMessageSearch.isUserID).sorted()
    }
}

public struct CompanySearchBatch: Sendable {
    public let results: [CompanySearchResult]
    public let searchedRoomsByCompany: [String: Set<String>]
    public let failedCompanyIDs: Set<String>

    public init(results: [CompanySearchResult] = [], searchedRoomsByCompany: [String: Set<String>] = [:],
                failedCompanyIDs: Set<String> = []) {
        self.results = results
        self.searchedRoomsByCompany = searchedRoomsByCompany
        self.failedCompanyIDs = failedCompanyIDs
    }

    public var searchedRoomIDs: Set<String> { Set(searchedRoomsByCompany.values.joined()) }
}

@MainActor
public final class CompanySearchService {
    private typealias PageResult = (page: CompanySearchPage, searchedRooms: Set<String>)

    /// What one search reads from the live session, at the moment it reads it.
    public struct Environment {
        /// Each company's directory-listed rooms.
        public var targets: @MainActor () -> [String: [CompanySearchTarget]]
        /// The rooms that may be read and shown now.
        public var eligibility: @MainActor () -> CompanySearchEligibility
        public var ownUserID: @MainActor () -> String?
        /// `from:@name`'s matches among one room's members (any membership).
        public var senders: @MainActor (_ roomID: String, _ from: String) async -> [String]
        public var endpoint: @MainActor () throws -> CompanySearchEndpoint

        public init(targets: @escaping @MainActor () -> [String: [CompanySearchTarget]],
                    eligibility: @escaping @MainActor () -> CompanySearchEligibility,
                    ownUserID: @escaping @MainActor () -> String?,
                    senders: @escaping @MainActor (_ roomID: String, _ from: String) async -> [String],
                    endpoint: @escaping @MainActor () throws -> CompanySearchEndpoint) {
            self.targets = targets
            self.eligibility = eligibility
            self.ownUserID = ownUserID
            self.senders = senders
            self.endpoint = endpoint
        }
    }

    /// Shared by both tabs: at most `limit` company searches at once.
    public let limiter: CompanySearchLimiter
    /// Shared by both tabs: one session for every request.
    public let transport: CompanySearchTransport

    public init(makeLimiter: () -> CompanySearchLimiter, makeTransport: () -> CompanySearchTransport) {
        limiter = makeLimiter()
        transport = makeTransport()
    }

    public func search(_ term: String, tab: CompanySearchTab, environment: Environment) async -> [CompanySearchResult] {
        await searchBatch(term, tab: tab, environment: environment).results
    }

    /// Desktop `searchCompanies`: ten of one tab from every company, companies
    /// in id order. Keep failed companies distinct from successful empty pages
    /// so Home can describe its coverage. Nothing new is scheduled once the
    /// search is cancelled, and a waiting job never starts after cancellation.
    public func searchBatch(_ term: String, tab: CompanySearchTab, environment: Environment) async -> CompanySearchBatch {
        guard let query = CompanyMessageSearch.query(term) else { return CompanySearchBatch() }
        let eligibility = environment.eligibility()
        var tasks = [(String, Task<PageResult?, Never>)]()
        for (company, targets) in environment.targets().sorted(by: { $0.key < $1.key }) {
            if Task.isCancelled { break }
            let admitted = CompanyMessageSearch.admitted(targets, query: query, companyID: company,
                                                         eligibility: eligibility)
            guard !admitted.isEmpty else { continue }
            tasks.append((company, Task { @MainActor in
                await self.limiter.run {
                    await self.page(companyID: company, admitted: admitted, query: query, tab: tab,
                                    limit: CompanyMessageSearch.limit, continuation: nil,
                                    environment: environment)
                } ?? nil
            }))
        }
        var pages = [String: [CompanySearchResult]]()
        var searchedRooms = [String: Set<String>]()
        var failed = Set<String>()
        await withTaskCancellationHandler {
            for (company, task) in tasks {
                if let answer = await task.value {
                    pages[company] = answer.page.results
                    searchedRooms[company] = answer.searchedRooms
                } else {
                    failed.insert(company)
                }
            }
        } onCancel: {
            for entry in tasks { entry.1.cancel() }
        }
        // A faster company's page may have settled before the last company's
        // transport returned. Check the whole response again at admission.
        let current = environment.eligibility()
        return CompanySearchBatch(results: current.retained(CompanyMessageSearch.merged(pages)),
                                  searchedRoomsByCompany: searchedRooms, failedCompanyIDs: failed)
    }

    /// Team Space asks for 25 messages in the selected company. A nil page means the
    /// request failed. An empty successful page can still have a continuation.
    public func searchCompanyMessages(companyID: String, term: String, continuation: CompanySearchCursor?,
                                      environment: Environment) async -> CompanySearchPage? {
        guard let query = CompanyMessageSearch.query(term) else { return nil }
        let answer = await limiter.run {
            let admitted = CompanyMessageSearch.admitted(environment.targets()[companyID] ?? [],
                                                         query: query, companyID: companyID,
                                                         eligibility: environment.eligibility())
            return await page(companyID: companyID, admitted: admitted, query: query, tab: .messages,
                              limit: 25, continuation: continuation, environment: environment)
        } ?? nil
        return answer?.page
    }

    private func page(companyID: String, admitted: [CompanySearchTarget], query: CompanySearchQuery,
                      tab: CompanySearchTab, limit: Int, continuation: CompanySearchCursor?,
                      environment: Environment) async -> PageResult? {
        let empty = CompanySearchPage(results: [], continuation: nil,
                                      replacesPreviousResults: continuation != nil)
        // An operator-only query (`from:me`) is answered from the loaded
        // timeline on desktop; the phone has no such read yet.
        guard !query.needsLoadedHistory else { return (empty, []) }
        // The queue may have held this job while a room was left or encrypted.
        var rooms = Self.stillEligible(admitted, companyID: companyID, environment.eligibility())
        guard !rooms.isEmpty else { return (empty, []) }
        var senders: [String]?
        if let from = query.from {
            if from == "me" {
                senders = environment.ownUserID().map { [$0] } ?? []
            } else {
                var matchesByRoom = [String: [String]]()
                for room in rooms {
                    if Task.isCancelled { return nil }
                    matchesByRoom[room.roomID] = await environment.senders(room.roomID, from)
                }
                // Member reads await the SDK. Only rooms still eligible
                // contribute to the final sender filter.
                rooms = Self.stillEligible(rooms, companyID: companyID, environment.eligibility())
                let found = Set(rooms.flatMap { matchesByRoom[$0.roomID] ?? [] })
                senders = found.filter(CompanyMessageSearch.isUserID).sorted()
            }
        }
        guard senders?.isEmpty != true, !rooms.isEmpty else { return (empty, []) }
        let channelsByRoom = Dictionary(rooms.map { ($0.roomID, $0.channelID) }, uniquingKeysWith: { first, _ in first })
        let nextBatch = continuation.flatMap { cursor in
            cursor.companyID == companyID && cursor.query == query
                && cursor.channelsByRoom == channelsByRoom && cursor.senders == senders ? cursor.token : nil
        }
        guard !Task.isCancelled,
              let body = try? CompanyMessageSearch.requestBody(query: query, tab: tab,
                                                                roomIDs: rooms.map(\.roomID), senders: senders,
                                                                limit: limit),
              let endpoint = try? environment.endpoint(),
              let data = try? await transport.search(body: body, endpoint: endpoint, nextBatch: nextBatch),
              !Task.isCancelled,
              let found = CompanyMessageSearch.page(responseJSON: data, companyID: companyID, tab: tab,
                                                    query: query, targets: rooms, limit: limit) else { return nil }
        // The token has advanced past results we may no longer show. Reusing
        // it could skip those results if a requested room becomes eligible again.
        let eligibility = environment.eligibility()
        let allRoomsStillEligible = Self.stillEligible(rooms, companyID: companyID, eligibility).count == rooms.count
        let cursor = found.nextBatch.flatMap { token -> CompanySearchCursor? in
            guard token != nextBatch, allRoomsStillEligible else { return nil }
            return CompanySearchCursor(token: token, companyID: companyID, query: query,
                                channelsByRoom: channelsByRoom, senders: senders)
        }
        // Asked for the rooms eligible then; shown only for the rooms eligible now.
        let page = CompanySearchPage(results: eligibility.retained(found.results), continuation: cursor,
                                     replacesPreviousResults: continuation != nil && nextBatch == nil)
        return (page, Set(rooms.map(\.roomID)))
    }

    private static func stillEligible(_ rooms: [CompanySearchTarget], companyID: String,
                                      _ eligibility: CompanySearchEligibility) -> [CompanySearchTarget] {
        rooms.filter { eligibility.allows(companyID: companyID, channelID: $0.channelID, roomID: $0.roomID) }
    }
}
