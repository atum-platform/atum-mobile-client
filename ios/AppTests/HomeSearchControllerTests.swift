@testable import AtumMobile
import AtumChat
import AtumNativeAPI
import MatrixRustSDK
import XCTest

/// ML3 S1/S2/S16 Home search controller and filter rows (mockup M1).
@MainActor
final class HomeSearchControllerTests: XCTestCase {
    private func hit(_ room: String, _ event: String, _ at: Int64, thread: String? = nil) -> GlobalChatSearchHit {
        GlobalChatSearchHit(target: ChatSearchEventTarget(roomID: room, eventID: event, threadRootID: thread),
                            roomName: room, senderID: "@linh:atum.test", snippet: "invoice 1042", timestamp: at)
    }

    private func company(_ room: String, _ event: String, _ at: Int64) -> CompanySearchResult {
        CompanySearchResult(companyID: "studio", channelID: "finance", roomID: room, channelName: "finance",
                            eventID: event, sender: "@thao:atum.test", snippet: "invoices paid", at: at)
    }

    private func settle(_ controller: HomeSearchController, until done: () -> Bool) async {
        for _ in 0..<200 where !done() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Plain scope merges personal and company hits into one card per chat,
    /// newest first, labels only company chats, and measures coverage.
    func testPlainResultsGroupByChatWithCompanyOnlyLabels() async {
        var sources = HomeSearchSources()
        sources.personal = { _, _ in
            PersonalMessageSearch.Page(
                results: [self.hit("!linh", "$a", 50), self.hit("!design", "$b", 40), self.hit("!design", "$c", 10)],
                coverage: .init(eligibleRooms: 43, searchedRooms: 40, encryptedRooms: 3, truncated: false))
        }
        sources.personalRetained = { $0 }
        sources.company = { _, tab in
            CompanySearchBatch(results: tab == .messages ? [self.company("!finance", "$f", 45)] : [],
                               searchedRoomsByCompany: ["studio": ["!finance", "!other"]])
        }
        sources.companyLabel = { room, company in company == nil ? nil : "Atum Studio \(room)" }
        let controller = HomeSearchController(sources: sources, debounce: .zero)
        controller.text.wrappedValue = "invoice"
        await settle(controller) { controller.shown.coverage != nil }

        let groups = controller.shown.messages
        XCTAssertEqual(groups.map(\.roomID), ["!linh", "!finance", "!design"])
        XCTAssertEqual(groups[2].hits.map(\.target.eventID), ["$b", "$c"])
        XCTAssertNil(groups[0].hits[0].companyLabel)
        XCTAssertEqual(groups[1].hits[0].companyLabel, "Atum Studio !finance")
        XCTAssertFalse(groups.flatMap(\.hits).contains(where: \.isPrivate))
        XCTAssertEqual(controller.shown.coverage, .plain(searched: 42, privateSkipped: 3, partial: false))
    }

    /// A private term reaches only the device closure, never People, company
    /// or personal server search; its hits carry the lock and device coverage.
    func testDeviceScopeTermReachesOnlyTheLocalIndex() async {
        var remote = [String]()
        var local = [String]()
        var backfill = [String]()
        var sources = HomeSearchSources()
        sources.people = { remote.append("people \($0)"); return [] }
        sources.company = { term, _ in
            remote.append("company \(term)")
            return CompanySearchBatch()
        }
        sources.personal = { term, _ in
            remote.append("personal \(term)")
            return PersonalMessageSearch.Page(results: [], coverage: .init(eligibleRooms: 0, searchedRooms: 0,
                                                                           encryptedRooms: 0, truncated: false))
        }
        sources.device = HomeSearchSources.Device(
            search: { term, _ in
                local.append(term)
                return LocalSearchSource.Page(results: [self.hit("!hoa", "$p", 7)], eligibleRooms: 3,
                                              roomsWithMatches: 1, oldestMatchTimestamp: 7, truncated: false)
            },
            retained: { $0 },
            startBackfill: { backfill.append("start") },
            stopBackfill: { backfill.append("stop") },
            observeRedactions: { _, _ in },
            stopObservingRedactions: {})
        let controller = HomeSearchController(sources: sources, debounce: .zero)
        XCTAssertTrue(controller.offersDeviceScope)
        // A binding made in the plain scope is dead after the scope changes.
        let stale = controller.text
        controller.select(.deviceOnly)
        XCTAssertEqual(backfill, ["start"])
        stale.wrappedValue = "canary-plain"
        XCTAssertEqual(controller.query, "")
        controller.text.wrappedValue = "canary"
        await settle(controller) { controller.shown.coverage != nil }

        XCTAssertEqual(local, ["canary"])
        XCTAssertEqual(remote, [])
        XCTAssertEqual(controller.shown.messages.first?.hits.first?.isPrivate, true)
        XCTAssertEqual(controller.shown.coverage, .device(privateChats: 3, earliestMatch: 7, partial: false))
        controller.dismiss()
        XCTAssertEqual(backfill, ["start", "stop"])
        XCTAssertEqual(controller.scope, .plain)
        XCTAssertEqual(controller.query, "")
    }

    /// A failed device index is "unavailable", not an empty success; a failed
    /// plain source keeps what answered and says some chats were not searched.
    func testFailuresAreDistinctFromEmptyResults() async {
        var sources = HomeSearchSources()
        sources.personal = { _, _ in throw URLError(.timedOut) }
        sources.company = { _, _ in
            CompanySearchBatch(searchedRoomsByCompany: ["studio": ["!one", "!two", "!three", "!four"]])
        }
        sources.device = HomeSearchSources.Device(
            search: { _, _ in throw URLError(.cannotOpenFile) }, retained: { $0 }, startBackfill: {},
            stopBackfill: {}, observeRedactions: { _, _ in }, stopObservingRedactions: {})
        let controller = HomeSearchController(sources: sources, debounce: .zero)
        controller.text.wrappedValue = "invoice"
        await settle(controller) { controller.shown.coverage != nil }
        XCTAssertEqual(controller.shown.coverage, .plainFailed(searched: 4))

        controller.select(.deviceOnly)
        XCTAssertNil(controller.shown.coverage)
        controller.text.wrappedValue = "invoice"
        await settle(controller) { controller.shown.coverage != nil }
        XCTAssertEqual(controller.shown.coverage, .deviceUnavailable)
    }

    /// Revalidation drops a hit whose room left the personal gate, without
    /// asking the server again.
    func testRevalidateDropsHitsWhoseRoomLeft() async {
        var allowed: Set<String> = ["!linh", "!design"]
        var asked = 0
        var sources = HomeSearchSources()
        sources.personal = { _, _ in
            asked += 1
            return PersonalMessageSearch.Page(results: [self.hit("!linh", "$a", 5), self.hit("!design", "$b", 4)],
                                              coverage: .init(eligibleRooms: 2, searchedRooms: 2, encryptedRooms: 0,
                                                              truncated: false))
        }
        sources.personalRetained = { hits in hits.filter { allowed.contains($0.id.roomID) } }
        let controller = HomeSearchController(sources: sources, debounce: .zero)
        controller.text.wrappedValue = "invoice"
        await settle(controller) { controller.shown.coverage != nil }
        XCTAssertEqual(controller.shown.messages.map(\.roomID), ["!linh", "!design"])
        allowed.remove("!design")
        controller.revalidate()
        XCTAssertEqual(controller.shown.messages.map(\.roomID), ["!linh"])
        XCTAssertEqual(asked, 1)
    }

    func testCompanyEligibilityChangeDropsSettledMessagesAndFilesWithoutSearchingAgain() async {
        let kept = company("!finance", "$kept", 5)
        let left = company("!other", "$left", 4)
        var asked = [CompanySearchTab]()
        var sources = HomeSearchSources()
        sources.company = { _, tab in
            asked.append(tab)
            return CompanySearchBatch(results: [kept, left],
                                      searchedRoomsByCompany: ["studio": [kept.roomID, left.roomID]])
        }
        let controller = HomeSearchController(
            sources: sources,
            companyEligibility: CompanySearchEligibility(bindings: ["studio": [
                "!finance": "finance", "!other": "finance",
            ]]),
            debounce: .zero)
        controller.text.wrappedValue = "invoice"
        await settle(controller) { controller.shown.coverage != nil }
        XCTAssertEqual(controller.shown.messages.map(\.roomID), ["!finance", "!other"])
        XCTAssertEqual(controller.shown.files, [kept, left])

        controller.updateCompanyEligibility(CompanySearchEligibility(bindings: ["studio": ["!finance": "finance"]]))

        XCTAssertEqual(controller.shown.messages.map(\.roomID), ["!finance"])
        XCTAssertEqual(controller.shown.files, [kept])
        XCTAssertEqual(asked.count, 2)
        XCTAssertEqual(controller.query, "invoice")
        XCTAssertEqual(controller.shown.coverage, .plain(searched: 2, privateSkipped: 0, partial: false))
    }

    func testSDKLeaveInvalidatesSettledHitsAndOpenBeforeRosterPublication() async {
        let hit = company("!finance", "$reply", 5)
        let target = CompanySearchTarget(channelID: hit.channelID, roomID: hit.roomID, channelName: "finance")
        let roster = CompanySearchEligibility(bindings: [hit.companyID: [hit.roomID: hit.channelID]])
        var membership = Membership.joined
        var encryption: EncryptionState? = .encrypted
        func eligibility() -> CompanySearchEligibility {
            LiveMatrixSession.companySearchEligibility(targets: [hit.companyID: [target]],
                                                       membership: { _ in membership }, encryption: { _ in encryption })
        }
        XCTAssertFalse(eligibility().allows(hit))
        encryption = nil
        XCTAssertFalse(eligibility().allows(hit))
        encryption = .notEncrypted
        var membershipChanged: (@MainActor @Sendable () -> Void)?
        var sources = HomeSearchSources()
        sources.company = { _, _ in CompanySearchBatch(results: [hit]) }
        sources.companyRetained = { eligibility().retained($0) }
        sources.observeCompanyMembership = { roomIDs, onChange in
            guard roomIDs.contains(hit.roomID) else { return nil }
            membershipChanged = onChange
            return CompanySearchMembershipObservation {}
        }
        let controller = HomeSearchController(sources: sources, companyEligibility: roster, debounce: .zero)
        controller.text.wrappedValue = "invoice"
        await settle(controller) { controller.shown.messages.count == 1 }
        XCTAssertEqual(controller.shown.files, [hit])

        let opened = await CompanyMessageSearch.confirmOpen(hit, eligibility: eligibility, read: {
            membership = .left
            membershipChanged?()
            return (hit.sender, hit.threadRootID)
        })
        XCTAssertFalse(opened)
        XCTAssertTrue(roster.allows(hit), "the roster still advertises the room")
        XCTAssertTrue(controller.shown.messages.isEmpty)
        XCTAssertTrue(controller.shown.files.isEmpty)
    }

    func testPrivateGroupSearchReplyWaitsForItsChatAndOpensAtTheExactReply() {
        let coordinator = GroupThreadsCoordinator()
        let roomID = "!private-group:example.org"
        let target = ChatSearchEventTarget(roomID: roomID, eventID: "$reply", threadRootID: "$root")
        let session = ObjectIdentifier(coordinator)
        coordinator.routeSearchReply(target, session: session)
        XCTAssertNil(coordinator.destination, "the group chat has not attached yet")

        let key = GroupRoomLive.Key(roomID: roomID, session: session, scope: .peopleGroup)
        coordinator.ensure(key) { GroupRoomLive(key: key, list: nil, pins: nil) }
        XCTAssertEqual(coordinator.destination, .thread(roomID: roomID, rootID: "$root", focusEventID: "$reply"))
    }

    func testFailedCompanyRoomDoesNotCountTowardCoverage() async {
        var sources = HomeSearchSources()
        sources.company = { _, tab in
            let results = [self.company("!finance", "$hit", 1)]
            if tab == .messages {
                return CompanySearchBatch(results: results,
                                          searchedRoomsByCompany: ["studio": ["!finance"], "other": ["!other"]])
            }
            return CompanySearchBatch(searchedRoomsByCompany: ["studio": ["!finance"]], failedCompanyIDs: ["other"])
        }
        let controller = HomeSearchController(sources: sources, debounce: .zero)
        controller.text.wrappedValue = "invoice"
        await settle(controller) { controller.shown.coverage != nil }
        XCTAssertEqual(controller.shown.coverage, .plainFailed(searched: 1))
        XCTAssertEqual(controller.shown.messages.map(\.roomID), ["!finance"])
    }

    /// Sender names come from the member cache after the page lands.
    func testSenderNamesFillInAfterThePageLands() async {
        var sources = HomeSearchSources()
        sources.personal = { _, _ in
            PersonalMessageSearch.Page(results: [self.hit("!linh", "$a", 5)],
                                       coverage: .init(eligibleRooms: 1, searchedRooms: 1, encryptedRooms: 0,
                                                       truncated: false))
        }
        sources.personalRetained = { $0 }
        sources.senderName = { _, user in user == "@linh:atum.test" ? "Linh" : nil }
        let controller = HomeSearchController(sources: sources, debounce: .zero)
        controller.text.wrappedValue = "invoice"
        await settle(controller) { controller.shown.messages.first?.hits.first?.senderName != nil }
        XCTAssertEqual(controller.shown.messages.first?.hits.first?.senderName, "Linh")
    }

    /// S16 reads a row's real room, badge and favourite tag; placeholders and
    /// invitations never match Unread or Favourites.
    func testFilterRowsUseRealRoomsBadgesAndFavourites() {
        let unread = HomeRow(id: "!a", kind: .person, name: "Linh", badgeInput: .init(isMarkedUnread: true))
        let favourite = HomeRow(id: "!b", kind: .group, name: "Design", isPinned: true)
        let invite = HomeRow(id: "!c", kind: .invitation, name: "Hoa", badgeInput: .init(isMarkedUnread: true),
                             isPinned: true)
        let waiting = HomeRow(id: "!d", kind: .assistant, name: "Lan", badgeInput: .init(isMarkedUnread: true),
                              isWaitingForRoom: true)
        XCTAssertTrue(ChatRoomListFilter.unread.includes(unread.filterRow))
        XCTAssertFalse(ChatRoomListFilter.unread.includes(favourite.filterRow))
        XCTAssertTrue(ChatRoomListFilter.favourites.includes(favourite.filterRow))
        XCTAssertFalse(ChatRoomListFilter.unread.includes(invite.filterRow))
        XCTAssertFalse(ChatRoomListFilter.favourites.includes(invite.filterRow))
        XCTAssertFalse(ChatRoomListFilter.unread.includes(waiting.filterRow))
        XCTAssertEqual(ChatRoomListFilter.available(in: [invite, waiting].map(\.filterRow)), [.all])
    }

    func testRowVisibilityAnchorIsTheFirstVisibleRowInListOrder() {
        let visibility = HomeRowVisibility()
        visibility.visible = ["c", "b"]
        XCTAssertEqual(visibility.first(in: ["a", "b", "c"]), "b")
        visibility.visible = []
        XCTAssertNil(visibility.first(in: ["a"]))
    }

    /// Desktop #190: "Search in", Plain chats and Private · This device are
    /// pinned in all five locales, and the funnel speaks what is chosen after
    /// its exported "Filter" name, the filter first, then the private scope.
    func testRosterFilterMenuWordsArePinnedAndSpokenInDesktopOrder() throws {
        let design = try LiveDesign()
        let words = HomeSearchWords(design: design)
        let expected: [String: (searchIn: String, plain: String, device: String)] = [
            "en": ("Search in", "Plain chats", "Private · This device"),
            "vi": ("Tìm trong", "Trò chuyện thường", "Riêng tư · Thiết bị này"),
            "ja": ("検索対象", "通常のチャット", "プライベート · この端末"),
            "zh": ("搜索范围", "普通聊天", "私密 · 此设备"),
            "zh-Hant": ("搜尋範圍", "一般聊天", "私密 · 此裝置"),
        ]
        for (locale, value) in expected {
            XCTAssertEqual(try design.copy.text(ChatSearchCopyKey.searchIn.rawValue, locale: locale), value.searchIn)
            XCTAssertEqual(try design.copy.text(ChatSearchCopyKey.plain.rawValue, locale: locale), value.plain)
            XCTAssertEqual(try design.copy.text(ChatSearchCopyKey.device.rawValue, locale: locale), value.device)
        }
        let menu = ChatRoomListFilterMenu(selection: .favourites, available: ChatRoomListFilter.allCases,
                                          offersListFilter: true, searchScope: .deviceOnly)
        XCTAssertEqual(menu.chosen(filter: words.filter, device: words.text(.device)),
                       [words.filter(.favourites), words.text(.device)])
        XCTAssertNotNil(PhosphorSymbols.aliases[AtumGlyph.funnel.rawValue])
        XCTAssertNotNil(PhosphorSymbols.aliases[AtumGlyph.funnelFilled.rawValue])
    }
}

