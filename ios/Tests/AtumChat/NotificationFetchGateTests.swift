import XCTest
@testable import AtumChat

final class NotificationFetchGateTests: XCTestCase {
    func testOverlappingCallsRunOneAtATimeInArrivalOrder() async throws {
        let gate = NotificationFetchGate(maxWaiters: 4)
        let probe = Probe(), latch = Latch()
        let holder = start(gate, "A", probe, until: latch)
        await eventually { await probe.order == ["A"] }
        var queued: [Task<String, any Error>] = []
        for (index, name) in ["B", "C", "D"].enumerated() {
            queued.append(start(gate, name, probe))
            await eventually { await gate.waitingCount == index + 1 }
        }
        await latch.open()
        for task in [holder] + queued { _ = try await task.value }
        let order = await probe.order, maxActive = await probe.maxActive
        XCTAssertEqual(order, ["A", "B", "C", "D"])
        XCTAssertEqual(maxActive, 1)
        let busy = await gate.isBusy
        XCTAssertFalse(busy)
    }

    func testDrainFinishesBeforeAnArrivingClientCanStart() async throws {
        let gate = NotificationFetchGate()
        let probe = Probe(), latch = Latch()
        let first = Task {
            try await gate.run(onDrain: {
                await probe.enter("pause")
                await latch.wait()
                await probe.exit()
            }) { "A" }
        }
        await eventually { await probe.order == ["pause"] }
        let second = start(gate, "B", probe)
        await eventually { await gate.waitingCount == 1 }
        await latch.open()
        _ = try await first.value
        _ = try await second.value
        let maxActive = await probe.maxActive
        XCTAssertEqual(maxActive, 1)
    }

    func testFullQueueFailsAtOnceWhileAdmittedCallsComplete() async throws {
        let gate = NotificationFetchGate(maxWaiters: 2)
        let probe = Probe(), latch = Latch()
        let holder = start(gate, "A", probe, until: latch)
        await eventually { await probe.order == ["A"] }
        let b = start(gate, "B", probe)
        await eventually { await gate.waitingCount == 1 }
        let c = start(gate, "C", probe)
        await eventually { await gate.waitingCount == 2 }
        do {
            _ = try await gate.run { "E" }
            XCTFail("expected Full")
        } catch {
            XCTAssertTrue(error is NotificationFetchGate.Full)
        }
        await latch.open()
        for task in [holder, b, c] { _ = try await task.value }
        let order = await probe.order
        XCTAssertEqual(order, ["A", "B", "C"])
    }

    func testCancelledMiddleWaiterLeavesAtOnceWithoutWedgingTheQueue() async throws {
        let gate = NotificationFetchGate(maxWaiters: 4)
        let probe = Probe(), latch = Latch()
        let holder = start(gate, "A", probe, until: latch)
        await eventually { await probe.order == ["A"] }
        let b = start(gate, "B", probe)
        await eventually { await gate.waitingCount == 1 }
        let c = start(gate, "C", probe)
        await eventually { await gate.waitingCount == 2 }
        let d = start(gate, "D", probe)
        await eventually { await gate.waitingCount == 3 }

        c.cancel()
        // C wakes while A still holds the slot.
        do { _ = try await c.value; XCTFail("expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        let waiting = await gate.waitingCount
        XCTAssertEqual(waiting, 2)

        await latch.open()
        for task in [holder, b, d] { _ = try await task.value }
        let order = await probe.order
        XCTAssertEqual(order, ["A", "B", "D"])
        let busy = await gate.isBusy
        XCTAssertFalse(busy)
    }

    func testPreCancelledTaskNeitherAcquiresNorQueues() async throws {
        let gate = NotificationFetchGate(maxWaiters: 4)
        let probe = Probe()
        let idle = Task { () throws -> String in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await gate.run { await probe.enter("idle"); await probe.exit(); return "idle" }
        }
        do { _ = try await idle.value; XCTFail("expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        var busy = await gate.isBusy
        XCTAssertFalse(busy)

        let latch = Latch()
        let holder = start(gate, "A", probe, until: latch)
        await eventually { await probe.order == ["A"] }
        let queued = Task { () throws -> String in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await gate.run { await probe.enter("queued"); await probe.exit(); return "queued" }
        }
        do { _ = try await queued.value; XCTFail("expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        let waiting = await gate.waitingCount
        XCTAssertEqual(waiting, 0)

        await latch.open()
        _ = try await holder.value
        let after = try await gate.run { "after" }
        XCTAssertEqual(after, "after")
        let order = await probe.order
        XCTAssertEqual(order, ["A"])
        busy = await gate.isBusy
        XCTAssertFalse(busy)
    }

    func testThrowingHolderStillHandsTheSlotToTheNextWaiter() async throws {
        let gate = NotificationFetchGate(maxWaiters: 4)
        let probe = Probe(), latch = Latch()
        let holder = start(gate, "A", probe, until: latch, failing: true)
        await eventually { await probe.order == ["A"] }
        let b = start(gate, "B", probe)
        await eventually { await gate.waitingCount == 1 }
        await latch.open()
        do { _ = try await holder.value; XCTFail("expected failure") }
        catch { XCTAssertTrue(error is Boom) }
        let result = try await b.value
        XCTAssertEqual(result, "B")
        let order = await probe.order
        XCTAssertEqual(order, ["A", "B"])
        let busy = await gate.isBusy
        XCTAssertFalse(busy)
    }

    func testCancelledHolderReleasesTheSlot() async throws {
        let gate = NotificationFetchGate(maxWaiters: 4)
        let probe = Probe()
        let holder = Task { () throws -> String in
            try await gate.run {
                await probe.enter("A")
                defer { Task { await probe.exit() } }
                try await Task.sleep(for: .seconds(30))
                return "A"
            }
        }
        await eventually { await probe.order == ["A"] }
        let b = start(gate, "B", probe)
        await eventually { await gate.waitingCount == 1 }
        holder.cancel()
        do { _ = try await holder.value; XCTFail("expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        let result = try await b.value
        XCTAssertEqual(result, "B")
    }

    // MARK: - Helpers

    private struct Boom: Error {}

    private func start(_ gate: NotificationFetchGate, _ name: String, _ probe: Probe,
                       until latch: Latch? = nil, failing: Bool = false) -> Task<String, any Error> {
        Task {
            try await gate.run {
                await probe.enter(name)
                if let latch { await latch.wait() }
                await probe.exit()
                if failing { throw Boom() }
                return name
            }
        }
    }

    private func eventually(_ condition: @escaping @Sendable () async -> Bool,
                            file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<2_000 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTFail("condition not met", file: file, line: line)
    }
}

private actor Probe {
    private(set) var order: [String] = []
    private(set) var maxActive = 0
    private var active = 0
    func enter(_ name: String) { order.append(name); active += 1; maxActive = max(maxActive, active) }
    func exit() { active -= 1 }
}

private actor Latch {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting.removeAll()
    }
}
