import XCTest
@testable import AtumChat

/// RD-4: the accessory draws at most one line, the most urgent unexpired one,
/// and never a fraction that can't be a real measurement.
final class RootAccessoryItemTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(_ id: String, _ priority: RootAccessoryItem.Priority, fraction: Double? = nil,
                      expiresAt: Date? = nil) -> RootAccessoryItem {
        RootAccessoryItem(id: id, priority: priority, glyph: "Clock", title: id, route: .recordings,
                          fraction: fraction, expiresAt: expiresAt)
    }

    func testNothingToSayChoosesNothing() {
        XCTAssertNil(RootAccessoryItem.choose([], now: now))
        XCTAssertNil(RootAccessoryItem.choose([nil, nil], now: now))
    }

    func testMostUrgentWinsAndTiesKeepProviderOrder() {
        let chosen = RootAccessoryItem.choose([item("report", .report), item("first", .attention),
                                               item("active", .active), item("second", .attention)], now: now)
        XCTAssertEqual(chosen?.id, "first")
        XCTAssertEqual(RootAccessoryItem.choose([item("a", .pending), nil, item("b", .pending)], now: now)?.id, "a")
    }

    func testExpiredItemsAreNotChosen() {
        let expired = item("old", .attention, expiresAt: now)
        let live = item("live", .report, expiresAt: now.addingTimeInterval(1))
        XCTAssertFalse(expired.isShown(at: now))
        XCTAssertEqual(RootAccessoryItem.choose([expired, live], now: now)?.id, "live")
        XCTAssertNil(RootAccessoryItem.choose([expired], now: now))
    }

    func testNextExpiryIsTheEarliestFutureOne() {
        let soon = now.addingTimeInterval(5)
        let items = [item("a", .report, expiresAt: now.addingTimeInterval(30)), item("b", .report, expiresAt: soon),
                     item("past", .report, expiresAt: now.addingTimeInterval(-1)), item("c", .pending), nil]
        XCTAssertEqual(RootAccessoryItem.nextExpiry(items, after: now), soon)
        XCTAssertNil(RootAccessoryItem.nextExpiry([item("c", .pending)], after: now))
    }

    func testOnlyARealFractionIsKept() {
        XCTAssertEqual(item("ok", .active, fraction: 0.4).fraction, 0.4)
        XCTAssertEqual(item("zero", .active, fraction: 0).fraction, 0)
        XCTAssertEqual(item("full", .active, fraction: 1).fraction, 1)
        XCTAssertNil(item("over", .active, fraction: 1.2).fraction)
        XCTAssertNil(item("under", .active, fraction: -0.1).fraction)
        XCTAssertNil(item("nan", .active, fraction: .nan).fraction)
        XCTAssertNil(item("inf", .active, fraction: .infinity).fraction)
    }

    func testPriorityOrder() {
        XCTAssertEqual(RootAccessoryItem.Priority.allCases.sorted(), [.report, .pending, .active, .attention])
    }

    func testAnotherLaneCanNameItsOwnRoute() {
        XCTAssertNotEqual(RootAccessoryItem.Route(rawValue: "tasks"), .recordings)
        XCTAssertEqual(RootAccessoryItem.Route.recordings.rawValue, "recordings")
    }
}
