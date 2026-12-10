import Observation
import XCTest
@testable import AtumChat

/// The v1.0.14 transcript loop's guard: the framework's write-back of a
/// scroll position must never invalidate a reader, and each of the app's own
/// scroll commands invalidates exactly once.
@available(macOS 14.0, iOS 17.0, *)
@MainActor
final class ScrollCommandSlotTests: XCTestCase {
    /// A stand-in for SwiftUI's `ScrollPosition`: a pending request plus
    /// whether the person moved the scroll.
    private struct Position: Equatable {
        var target: Double?
        var byUser = false
    }

    private final class Flag: @unchecked Sendable {
        var fired = 0
    }

    /// Reads what the transcript's position modifier reads (`commands` and
    /// `position`) under tracking, and counts invalidations.
    private func track(_ slot: ScrollCommandSlot<Position>) -> Flag {
        let flag = Flag()
        withObservationTracking {
            _ = slot.commands
            _ = slot.position
        } onChange: {
            flag.fired += 1
        }
        return flag
    }

    func testFrameworkWriteBackInvalidatesNothing() {
        let slot = ScrollCommandSlot(Position(target: 0))
        let flag = track(slot)
        // What `ScrollToScrollStateRequest` does through the binding, again
        // and again, with equal and with different values.
        for index in 0..<1_000 {
            slot.position = Position(target: index.isMultiple(of: 2) ? nil : 0, byUser: index.isMultiple(of: 3))
        }
        XCTAssertEqual(flag.fired, 0)
        XCTAssertEqual(slot.commands, 0)
    }

    func testCommandInvalidatesOnceAndCarriesThePosition() {
        let slot = ScrollCommandSlot(Position(target: nil))
        let flag = track(slot)
        slot.command { $0.target = 120 }
        XCTAssertEqual(flag.fired, 1)
        XCTAssertEqual(slot.commands, 1)
        XCTAssertEqual(slot.position, Position(target: 120))
    }

    func testEveryCommandIsANewRequestEvenToTheSameTarget() {
        let slot = ScrollCommandSlot(Position(target: 0))
        slot.command { $0.target = 0 }
        let flag = track(slot)
        slot.command { $0.target = 0 }
        XCTAssertEqual(flag.fired, 1, "a repeated scroll-to-bottom must still reach the scroll view")
        XCTAssertEqual(slot.commands, 2)
    }

    func testWriteBackAfterACommandKeepsTheFrameworksValueWithoutAnotherRequest() {
        let slot = ScrollCommandSlot(Position(target: nil))
        slot.command { $0.target = 40 }
        let flag = track(slot)
        slot.position = Position(target: nil, byUser: false)
        XCTAssertEqual(flag.fired, 0)
        XCTAssertEqual(slot.commands, 1)
        XCTAssertEqual(slot.position, Position(target: nil))
    }
}
