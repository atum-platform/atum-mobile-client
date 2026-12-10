import XCTest
@testable import AtumChat

/// The transcript's callback-storm breadcrumb (v1.0.14 watchdog diagnosis):
/// silent for scrolling at the display's rate, one report a second for a
/// sustained loop.
final class ScrollLoopMeterTests: XCTestCase {
    /// `count` events of `event` spread evenly over `[from, from + seconds)`.
    private func feed(_ meter: inout ScrollLoopMeter, _ event: ScrollLoopMeter.Event, count: Int,
                      from: Double, seconds: Double) -> [ScrollLoopMeter.Report] {
        (0..<count).compactMap { index in
            meter.record(event, at: from + seconds * Double(index) / Double(count))
        }
    }

    func testFlingAtOneHundredTwentyHertzIsSilent() {
        var meter = ScrollLoopMeter()
        let reports = feed(&meter, .geometry, count: 120 * 5, from: 0, seconds: 5)
        XCTAssertEqual(reports, [])
    }

    func testPrependMovingEveryRowOnceIsSilent() {
        var meter = ScrollLoopMeter()
        var reports = feed(&meter, .rowMove, count: 2_000, from: 0, seconds: 0.1)
        reports += feed(&meter, .geometry, count: 10, from: 0.1, seconds: 2)
        XCTAssertEqual(reports, [])
    }

    func testSustainedGeometryStormReportsOncePerWindowWithAStreak() {
        var meter = ScrollLoopMeter()
        let reports = feed(&meter, .geometry, count: 1_000 * 3, from: 10, seconds: 3)
        XCTAssertEqual(reports.count, 2, "the third window closes only on a later event")
        XCTAssertEqual(reports.map(\.streak), [1, 2])
        XCTAssertTrue(reports.allSatisfy { $0.counts.geometry >= ScrollLoopMeter.geometryThreshold })
        XCTAssertTrue(reports.allSatisfy { $0.seconds >= ScrollLoopMeter.window })
    }

    func testAutomaticScrollCommandsAtFrameRateReport() {
        var meter = ScrollLoopMeter()
        var reports = feed(&meter, .scrollCommand, count: 90, from: 0, seconds: 1)
        reports += [meter.record(.geometry, at: 1.0)].compactMap { $0 }
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(reports.first?.counts.scrollCommand, 90)
        XCTAssertEqual(reports.first?.streak, 1)
    }

    func testIdleGapEndsTheStreak() {
        var meter = ScrollLoopMeter()
        var reports = feed(&meter, .geometry, count: 600, from: 0, seconds: 1)
        // Closes the storm window, then a quiet window, then a second storm.
        reports += [meter.record(.geometry, at: 1.0)].compactMap { $0 }
        reports += [meter.record(.geometry, at: 30)].compactMap { $0 }
        reports += feed(&meter, .geometry, count: 600, from: 31, seconds: 1)
        reports += [meter.record(.geometry, at: 32)].compactMap { $0 }
        XCTAssertEqual(reports.map(\.streak), [1, 1])
    }

    func testNonFiniteClockIsIgnored() {
        var meter = ScrollLoopMeter()
        XCTAssertNil(meter.record(.geometry, at: .nan))
        XCTAssertNil(meter.record(.geometry, at: .infinity))
        XCTAssertEqual(meter, ScrollLoopMeter())
    }
}
