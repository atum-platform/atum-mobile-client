import Foundation

// The company board's one client module on the phone. Every call is an existing
// Shell route the desktop already uses for the same operation (atum-desktop
// `apps/desktop/electron/matrix/company-board.ts` and
// `shared/matrix-company-board-negotiated.ts`), with the same
// `X-Atum-Company-Board` negotiation and the same narrow fallback to `1`, and
// every answer is checked against the request that asked for it.
//
// Routes used (base `https://api.atumplatform.com/api/matrix/v1`):
//   GET  /companies/{id}/board?due=all&includeArchived=false&limit=100[&cursor][&ownerMemberRef]
//   GET  /companies/{id}/board/cards/{cardId}
//   GET  /companies/{id}/board/cards/{cardId}/activity?limit=100[&cursor]  (1.1 only)
//   POST /companies/{id}/board/commands                                (patch status/owners, accept)
//
// Not called: create, title/description/due/priority edits, checklist and
// attachment edits, archive, undo and search (the next phone slice), and any
// agent assignment (a separate execution-assignment contract is in progress).

extension NativeDomainClient: CompanyBoardAPI {
    /// The Shell's board statuses this module reads itself; 401 stays with the
    /// shared transport, which refreshes the bearer once.
    private static let boardStatuses: Set<Int> = [200, 400, 403, 404, 406, 409, 426, 429, 503]
    /// A `1.1` call the Shell refuses with one of these is asked again in `1` (desktop `FALLBACK_STATUS`).
    private static let boardFallbackStatuses: Set<Int> = [400, 406, 426]

    public func companyBoardPage(companyID: String, cursor: String?, ownerMemberRef: String?,
                                 profile: CompanyBoardProfile) async throws -> (CompanyBoardListPage, CompanyBoardProfile) {
        let answer = try await boardCall(companyID: companyID,
                                         route: .list(cursor: cursor, ownerMemberRef: ownerMemberRef),
                                         profile: profile, body: nil)
        guard answer.status == 200 else { throw CompanyBoardFailure(status: answer.status) }
        let page = try boardDecode(CompanyBoardListPage.self, answer.body)
        guard page.companyID == companyID,
              page.cards.allSatisfy({ $0.belongs(toCompany: companyID, board: page.boardID) }),
              answer.profile == .v1_1 || page.cards.allSatisfy({ $0.priority == nil }) else {
            throw CompanyBoardFailure.invalid
        }
        return (page, answer.profile)
    }

    public func companyBoardCard(companyID: String, cardID: String,
                                 profile: CompanyBoardProfile) async throws -> CompanyBoardCard {
        let answer = try await boardCall(companyID: companyID, route: .card(cardID: try boardID(cardID)),
                                         profile: profile, body: nil)
        guard answer.status == 200 else { throw CompanyBoardFailure(status: answer.status) }
        let card = try boardDecode(CompanyBoardCard.self, answer.body)
        guard card.belongs(toCompany: companyID, card: cardID) else { throw CompanyBoardFailure.invalid }
        return card
    }

    public func companyBoardActivity(companyID: String, cardID: String,
                                     cursor: String?) async throws -> CompanyBoardActivityPage {
        // History exists only in 1.1; there is no fallback.
        let answer = try await boardCall(companyID: companyID,
                                         route: .activity(cardID: try boardID(cardID), cursor: cursor),
                                         profile: .v1_1, body: nil, fallback: false)
        guard answer.status == 200 else { throw CompanyBoardFailure(status: answer.status) }
        let page = try boardDecode(CompanyBoardActivityPage.self, answer.body)
        guard page.belongs(toCompany: companyID, card: cardID) else { throw CompanyBoardFailure.invalid }
        return page
    }

    public func companyBoardCommand(companyID: String, command: CompanyBoardCommand,
                                    profile: CompanyBoardProfile) async throws -> CompanyBoardCommandOutcome {
        _ = try boardID(command.cardID)
        _ = try boardID(command.requestID)
        let body: Data
        do { body = try JSONEncoder().encode(command) }
        catch { throw CompanyBoardFailure.invalid }
        let answer = try await boardCall(companyID: companyID, route: .command, profile: profile, body: body)
        // `1` answers a stale revision with 409 and no card; `1.1` with 409 only for a
        // request-id replay that does not match. Either way: read the card again.
        if answer.status == 409 { return .conflict(current: nil) }
        guard answer.status == 200 else { throw CompanyBoardFailure(status: answer.status) }
        let outcome = try boardDecode(CompanyBoardCommandAnswer.self, answer.body).outcome
        switch outcome {
        case let .applied(card):
            guard card.belongs(toCompany: companyID, card: command.cardID) else { throw CompanyBoardFailure.invalid }
        case let .conflict(card):
            guard answer.profile == .v1_1,
                  card.map({ $0.belongs(toCompany: companyID, card: command.cardID) }) ?? true else {
                throw CompanyBoardFailure.invalid
            }
        }
        return outcome
    }

    // MARK: Transport

    private struct BoardAnswer {
        let status: Int
        let body: Data
        let profile: CompanyBoardProfile
    }

    private func boardCall(companyID: String, route: CompanyBoardRoute, profile: CompanyBoardProfile,
                           body: Data?, fallback: Bool = true) async throws -> BoardAnswer {
        let first = try await boardSend(companyID: companyID, route: route, profile: profile, body: body)
        guard profile == .v1_1, fallback, Self.boardFallbackStatuses.contains(first.status) else { return first }
        return try await boardSend(companyID: companyID, route: route, profile: .v1, body: body)
    }

    private func boardSend(companyID: String, route: CompanyBoardRoute, profile: CompanyBoardProfile,
                           body: Data?) async throws -> BoardAnswer {
        let company = try boardID(companyID)
        let suffix = route.suffix(profile: profile)
        guard var components = URLComponents(url: try companyURL(NativeID(company), suffix: suffix.path),
                                             resolvingAgainstBaseURL: false) else {
            throw CompanyBoardFailure.invalid
        }
        components.queryItems = suffix.query.isEmpty ? nil : suffix.query
        guard let url = components.url, (route.method == "GET") == (body == nil) else {
            throw CompanyBoardFailure.invalid
        }
        let headers = profile == .v1_1 ? [CompanyBoardProfile.headerName: CompanyBoardProfile.v1_1.rawValue] : [:]
        do {
            let result = try await response(url: url, method: route.method, body: body,
                                            maximumRequestBodyBytes: 32_768,
                                            maximumResponseBodyBytes: 4_000_000,
                                            extraHeaders: headers,
                                            acceptedStatuses: Self.boardStatuses)
            return BoardAnswer(status: result.status, body: result.body, profile: profile)
        } catch let failure as NativeDomainClientFailure {
            throw CompanyBoardFailure(failure)
        }
    }

    private func boardID(_ value: String) throws -> String {
        guard let id = try? NativeID(value) else { throw CompanyBoardFailure.invalid }
        return id.rawValue
    }

    private func boardDecode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try NativeAPI.decode(type, from: data) }
        catch { throw CompanyBoardFailure.invalid }
    }
}
