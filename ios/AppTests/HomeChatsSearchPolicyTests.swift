@testable import AtumMobile
import AtumChat
import XCTest

/// SRCH1's full-screen Chats search: what the faces row, Recent chats, the
/// result tabs and "See all" show. The views only draw these values.
@MainActor
final class HomeChatsSearchPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(_ id: String, _ kind: HomeRow.Kind = .person, name: String? = nil, minutesAgo: Double? = nil,
                     pinned: Bool = false, canOpen: Bool = true, awaitsStart: Bool = false) -> HomeRow {
        HomeRow(id: id, kind: kind, name: name ?? id,
                latestEventAt: minutesAgo.map { now.addingTimeInterval(-$0 * 60) },
                isPinned: pinned, canOpen: canOpen, awaitsStart: awaitsStart)
    }

    func testFacesPutFavouritesFirstInRosterOrderThenRecentActivity() {
        let rows = [row("!old", minutesAgo: 600), row("!fav2", minutesAgo: 900, pinned: true),
                    row("!new", minutesAgo: 1), row("!fav1", minutesAgo: 5, pinned: true),
                    row("!quiet"), row("!mid", minutesAgo: 60)]
        XCTAssertEqual(HomeChatsSearchPolicy.faces(rows, limit: 5).map(\.id),
                       ["!fav2", "!fav1", "!new", "!mid", "!old"])
    }

    func testFacesAndRecentsLeaveOutRoomsThatCannotOpen() {
        let rows = [row("!invite", .invitation, minutesAgo: 1, pinned: true),
                    row("!catalog", .app, minutesAgo: 2, awaitsStart: true),
                    row("!closed", minutesAgo: 3, canOpen: false),
                    row("!real", minutesAgo: 4)]
        XCTAssertEqual(HomeChatsSearchPolicy.faces(rows).map(\.id), ["!real"])
        XCTAssertEqual(HomeChatsSearchPolicy.recents(rows, opened: ["!invite"], excluding: []).map(\.id), ["!real"])
    }

    func testRecentsStartWithChatsOpenedFromSearchAndSkipTheFaces() {
        let rows = [row("!a", minutesAgo: 1), row("!b", minutesAgo: 2), row("!c", minutesAgo: 3),
                    row("!d", minutesAgo: 4)]
        let recents = HomeChatsSearchPolicy.recents(rows, opened: ["!d", "!gone", "!a"], excluding: ["!a"], limit: 3)
        XCTAssertEqual(recents.map(\.id), ["!d", "!b", "!c"])
    }

    func testRecordOpenedMovesTheRoomToTheFrontAndCaps() {
        XCTAssertEqual(HomeChatsSearchPolicy.recordOpened("!b", in: ["!a", "!b", "!c"]), ["!b", "!a", "!c"])
        XCTAssertEqual(HomeChatsSearchPolicy.recordOpened("!z", in: ["!a", "!b"], limit: 2), ["!z", "!a"])
    }

    func testMatchesFoldMarksAndListAssistantsFirst() {
        let rows = [row("!lan", .person, name: "Lan Nguyễn"), row("!luna", .assistant, name: "Lân"),
                    row("!minh", .group, name: "Minh")]
        let locale = Locale(identifier: "vi")
        XCTAssertEqual(HomeChatsSearchPolicy.matches(rows, query: "lan", locale: locale).map(\.id), ["!luna", "!lan"])
        XCTAssertEqual(HomeChatsSearchPolicy.matches(rows, query: "  ", locale: locale), [])
    }

    func testTabsListTheirOwnKinds() {
        let rows = [row("!atum", .atum), row("!luna", .assistant), row("!moon", .app),
                    row("!andy", .app, awaitsStart: true), row("!lan"), row("!team", .group)]
        XCTAssertEqual(HomeChatsSearchPolicy.rows(rows, in: .chats).count, rows.count)
        XCTAssertEqual(HomeChatsSearchPolicy.rows(rows, in: .assistants).map(\.id), ["!atum", "!luna"])
        XCTAssertEqual(HomeChatsSearchPolicy.rows(rows, in: .apps).map(\.id), ["!moon", "!andy"],
                       "an app not started yet can be started from Apps")
        XCTAssertEqual(HomeChatsSearchPolicy.rows(rows, in: .messages), [])
    }

    func testSeeAllOnlyWhenTheTabHasMoreThanOneSection() {
        let items = Array(1...5)
        XCTAssertFalse(HomeChatsSearchPolicy.collapses(sectionCount: 1))
        XCTAssertTrue(HomeChatsSearchPolicy.collapses(sectionCount: 2))
        let collapsed = HomeChatsSearchPolicy.visible(items, collapses: true, expanded: false)
        XCTAssertEqual(collapsed.shown, [1, 2, 3])
        XCTAssertTrue(collapsed.seeAll)
        let expanded = HomeChatsSearchPolicy.visible(items, collapses: true, expanded: true)
        XCTAssertEqual(expanded.shown, items)
        XCTAssertFalse(expanded.seeAll)
        XCTAssertEqual(HomeChatsSearchPolicy.visible(items, collapses: false, expanded: false).shown, items)
        XCTAssertFalse(HomeChatsSearchPolicy.visible([1, 2, 3], collapses: true, expanded: false).seeAll)
    }

    func testSeeAllIsRememberedPerTabAndSection() {
        XCTAssertNotEqual(HomeChatsSearchSection.files.key(in: .messages),
                          HomeChatsSearchSection.files.key(in: .chats))
        XCTAssertNotEqual(HomeChatsSearchSection.people.key(in: .chats),
                          HomeChatsSearchSection.channels.key(in: .chats))
    }

    func testLeavingMessagesEndsOnlyThePrivateScope() {
        XCTAssertEqual(HomeChatsSearchPolicy.scopeAfterLeaving(.messages, to: .chats, scope: .deviceOnly), .plain)
        XCTAssertNil(HomeChatsSearchPolicy.scopeAfterLeaving(.messages, to: .apps, scope: .plain))
        XCTAssertNil(HomeChatsSearchPolicy.scopeAfterLeaving(.chats, to: .messages, scope: .deviceOnly))
        XCTAssertNil(HomeChatsSearchPolicy.scopeAfterLeaving(.messages, to: .messages, scope: .deviceOnly))
    }

    // MARK: SMALL1 quick chips (Unread, Favourites)

    private func unreadRow(_ id: String, _ kind: HomeRow.Kind = .person, notifications: Int = 1,
                           pinned: Bool = false, canOpen: Bool = true) -> HomeRow {
        HomeRow(id: id, kind: kind, name: id,
                badgeInput: .init(notifications: notifications, hasUnreadActivity: notifications > 0),
                isPinned: pinned, canOpen: canOpen)
    }

    /// REQ-AGENT-GRAY-DOT-REMOVE-01: an agent row with only routine activity
    /// is read (no dot, regular name, not in Unread); a person keeps its dot.
    func testAgentRowRoutineActivityDrawsNoQuietDotAndIsNotUnread() {
        let quiet = Badge.Input(hasUnreadActivity: true)
        let agent = HomeRow(id: "!luna", kind: .assistant, name: "Luna", badgeInput: quiet)
        let atum = HomeRow(id: "!atum", kind: .atum, name: "Atum", badgeInput: quiet)
        let person = HomeRow(id: "!lan", kind: .person, name: "Lan", badgeInput: quiet)
        XCTAssertEqual(agent.badge, .none)
        XCTAssertEqual(atum.badge, .none)
        XCTAssertEqual(person.badge, .quietDot)
        XCTAssertEqual(HomeChatsSearchPolicy.quickFiltered([agent, atum, person], by: .unread).map(\.id), ["!lan"])
        XCTAssertEqual(HomeRow(id: "!m", kind: .assistant, name: "M",
                               badgeInput: .init(notifications: 2, hasUnreadActivity: true)).badge, .count(2))
        XCTAssertEqual(HomeRow(id: "!u", kind: .assistant, name: "U",
                               badgeInput: .init(isMarkedUnread: true)).badge, .dot)
    }

    func testQuickChipsFilterUnreadAndFavouritesInRosterOrderAssistantsFirst() {
        let rows = [unreadRow("!lan", pinned: true), unreadRow("!read", notifications: 0),
                    unreadRow("!luna", .assistant), unreadRow("!fav", notifications: 0, pinned: true),
                    unreadRow("!closed", canOpen: false)]
        XCTAssertEqual(HomeChatsSearchPolicy.quickFiltered(rows, by: .unread).map(\.id), ["!luna", "!lan"])
        XCTAssertEqual(HomeChatsSearchPolicy.quickFiltered(rows, by: .favourites).map(\.id), ["!lan", "!fav"])
        XCTAssertEqual(HomeChatsSearchPolicy.quickFilterChips(rows, selected: nil), [.unread, .favourites])
    }

    func testAChipShowsOnlyWithSomethingToListUnlessItIsChosen() {
        let read = [unreadRow("!read", notifications: 0)]
        XCTAssertEqual(HomeChatsSearchPolicy.quickFilterChips(read, selected: nil), [])
        XCTAssertEqual(HomeChatsSearchPolicy.quickFilterChips(read, selected: .unread), [.unread],
                       "the chosen chip stays so a tap can clear it")
        XCTAssertFalse(HomeChatsSearchPolicy.quickFilters.contains(.all), "All is the chips being off")
    }

    func testATapChoosesAChipAndASecondTapClearsIt() {
        XCTAssertEqual(HomeChatsSearchPolicy.toggled(nil, tapping: .unread), .unread)
        XCTAssertNil(HomeChatsSearchPolicy.toggled(.unread, tapping: .unread))
        XCTAssertEqual(HomeChatsSearchPolicy.toggled(.unread, tapping: .favourites), .favourites)
    }

    func testQuickChipWordsArePinnedInAllLocales() throws {
        let design = try LiveDesign()
        for locale in ["en", "vi", "ja", "zh", "zh-Hant"] {
            for key in [ChatSearchCopyKey.filterUnread, .filterFavourites] {
                XCTAssertFalse(try design.copy.text(key.rawValue, locale: locale).isEmpty, "\(key) in \(locale)")
            }
        }
        XCTAssertEqual(try design.copy.text(ChatSearchCopyKey.filterUnread.rawValue, locale: "en"), "Unread")
    }

    /// Every tab, section and control word resolves from the pinned export
    /// in all five locales (no invented wording).
    func testSearchWordsArePinnedInAllLocales() throws {
        let design = try LiveDesign()
        let keys = ["desktop.atum.roster.title", "desktop.atum.roster.assistants", "desktop.atum.roster.apps",
                    "desktop.atum.roster.messages", "src.matrix.group-picker-copy.copies.recent",
                    "src.matrix.person-info-copy.copy.seeAll", "src.matrix.chat-search-copy.copies.close"]
        for locale in ["en", "vi", "ja", "zh", "zh-Hant"] {
            for key in keys {
                XCTAssertFalse(try design.copy.text(key, locale: locale).isEmpty, "\(key) in \(locale)")
            }
        }
        XCTAssertEqual(try design.copy.text("src.matrix.chat-search-copy.copies.close", locale: "en"), "Close search")
    }
}
