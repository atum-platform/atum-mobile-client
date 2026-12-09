import XCTest
@testable import AtumChat

/// Holds every caller until the test lets it go, and counts who is inside.
private actor ReadGate {
    private var waiters = [CheckedContinuation<Void, Never>]()
    private(set) var entered = 0

    var waiting: Int { waiters.count }

    func enter() async {
        entered += 1
        await withCheckedContinuation { waiters.append($0) }
    }

    func releaseAll() {
        let held = waiters
        waiters = []
        for waiter in held { waiter.resume() }
    }
}

final class BoundedConcurrencyTests: XCTestCase {
    func testResultsKeepInputOrderWhenLaterInputsFinishFirst() async {
        let inputs = Array(0..<24)
        // The first inputs take longest, so they finish last.
        let outputs = await BoundedConcurrency.map(inputs, limit: 6) { input -> String in
            try? await Task.sleep(for: .milliseconds(UInt64(inputs.count - input)))
            return "row-\(input)"
        }
        XCTAssertEqual(outputs, inputs.map { "row-\($0)" })
    }

    func testNeverRunsMoreThanTheLimit() async throws {
        let limit = 4
        let inputs = Array(0..<11)
        let gate = ReadGate()
        let work = Task {
            await BoundedConcurrency.map(inputs, limit: limit) { input -> Int in
                await gate.enter()
                return input * 2
            }
        }

        var released = 0
        while released < inputs.count {
            let expected = min(limit, inputs.count - released)
            for _ in 0..<2_000 {
                if await gate.waiting == expected { break }
                try await Task.sleep(for: .milliseconds(1))
            }
            // Time for an extra read to start, if the limit did not hold.
            try await Task.sleep(for: .milliseconds(20))
            let waiting = await gate.waiting
            let entered = await gate.entered
            XCTAssertEqual(waiting, expected)
            XCTAssertEqual(entered, released + expected, "a read started beyond the limit")
            released += waiting
            await gate.releaseAll()
        }

        let outputs = await work.value
        XCTAssertEqual(outputs, inputs.map { $0 * 2 })
    }

    func testOptionalResultsStayInTheirSlots() async {
        let outputs = await BoundedConcurrency.map(["a", "", "c", "", "e"], limit: 3) { input -> String? in
            try? await Task.sleep(for: .milliseconds(input.isEmpty ? 1 : 5))
            return input.isEmpty ? nil : input.uppercased()
        }
        XCTAssertEqual(outputs, ["A", nil, "C", nil, "E"])
    }

    func testSmallInputsAndALimitOfOneRunInOrder() async {
        let order = ReadOrder()
        let empty = await BoundedConcurrency.map([Int](), limit: 4) { $0 }
        XCTAssertEqual(empty, [])
        let one = await BoundedConcurrency.map([7], limit: 4) { $0 + 1 }
        XCTAssertEqual(one, [8])
        let serial = await BoundedConcurrency.map([3, 1, 2], limit: 1) { input -> Int in
            await order.note(input)
            return input
        }
        XCTAssertEqual(serial, [3, 1, 2])
        let noted = await order.values
        XCTAssertEqual(noted, [3, 1, 2])
    }
}

private actor ReadOrder {
    private(set) var values = [Int]()
    func note(_ value: Int) { values.append(value) }
}
