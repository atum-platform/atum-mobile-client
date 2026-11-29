import AtumChat
@testable import AtumNativeAPI
import XCTest

@available(macOS 14.0, *)
@MainActor
final class AgentScreenEngineTests: XCTestCase {
    func testWatchToControlRequiresFrameAndConfirmedRevision() async throws {
        let fixture = Fixture()
        await fixture.engine.watch()
        XCTAssertEqual(fixture.engine.phase, .connecting)
        XCTAssertFalse(fixture.engine.sendInput(.key(keysym: 97, down: true)))
        fixture.watch.push(.success(Fixture.frame))
        await until { fixture.engine.phase == .watching }
        XCTAssertFalse(fixture.engine.sendInput(.pointer(x: 0, y: 0, buttons: 1)))

        await fixture.engine.takeControl()
        XCTAssertEqual(fixture.engine.phase, .connecting)
        XCTAssertEqual(fixture.watch.closes, [false])
        XCTAssertFalse(fixture.engine.inputEnabled)
        fixture.control.push(.success(Fixture.frame))
        await until { fixture.engine.phase == .controlling }
        XCTAssertTrue(fixture.engine.inputEnabled)
        XCTAssertFalse(fixture.engine.sendInput(.pointer(x: 1, y: 0, buttons: 1)))
        XCTAssertTrue(fixture.engine.sendInput(.key(keysym: 97, down: true)))

        fixture.transport.currentStatus = Fixture.agent(0)
        await fixture.engine.discover(follow: true)
        XCTAssertTrue(fixture.engine.inputEnabled, "Ignore a stale poll reply")
        fixture.transport.currentStatus = Fixture.other(2)
        await fixture.engine.discover(follow: true)
        XCTAssertFalse(fixture.engine.inputEnabled)
        XCTAssertTrue(fixture.engine.controlHeldElsewhere)
        XCTAssertEqual(fixture.engine.problem, .controlMoved)
        XCTAssertEqual(fixture.control.closes, [false])
        XCTAssertEqual(fixture.transport.opens.prefix(2), [.watch(session: nil), .control(session: Fixture.session, revision: 0)])
        fixture.engine.stop()
    }

    func testEvictionReconnectsInWatchWithASecondTicketAndBackoff() async {
        let clock = WaitFixture()
        let fixture = Fixture(wait: clock.wait)
        await connectControl(fixture)
        await until { clock.delays.contains(12) }
        fixture.transport.currentStatus = Fixture.other(2)
        fixture.control.push(.failure(AgentScreenDisconnected(code: 4000)))
        await until { fixture.engine.problem == .evicted && clock.delays.last == 24 }
        XCTAssertTrue(fixture.engine.controlHeldElsewhere)
        XCTAssertFalse(fixture.engine.inputEnabled)

        clock.advance()
        await until { fixture.transport.opens.count == 3 }
        XCTAssertEqual(fixture.transport.opens.last, .watch(session: Fixture.session))
        XCTAssertEqual(Set(fixture.transport.redeemed).count, 3)
        XCTAssertFalse(fixture.engine.inputEnabled)
        fixture.engine.stop()
    }

    func testInterruptedControlReusesConfirmedLeaseButNeverTheTicket() async {
        let clock = WaitFixture()
        let fixture = Fixture(wait: clock.wait)
        await connectControl(fixture)
        fixture.control.push(.failure(AgentScreenDisconnected(code: 1006)))
        await until { fixture.engine.problem == .streamLost && clock.delays.last == 24 }
        XCTAssertFalse(fixture.engine.inputEnabled)

        fixture.transport.currentStatus = Fixture.controlled(1)
        clock.advance()
        await until { fixture.transport.redeemed.count == 3 }
        XCTAssertEqual(fixture.transport.opens.last, .control(session: Fixture.session, revision: 1))
        XCTAssertEqual(Set(fixture.transport.redeemed).count, 3)
        fixture.engine.stop()
    }

    func testDiscoveryProbesOnceThenFollowsAnActiveExchangeWithBoundedBackoff() async {
        let clock = WaitFixture()
        let fixture = Fixture(wait: clock.wait)
        fixture.transport.currentStatus = AgentScreenStatus(running: false, holder: .agent, controlRevision: 0,
                                                            viewerHasControl: false)
        await fixture.engine.discover(follow: false)
        XCTAssertEqual(fixture.transport.statusSessions, [nil])
        XCTAssertTrue(clock.delays.isEmpty)
        await fixture.engine.discover(follow: true)
        await until { clock.delays == [12] }
        fixture.transport.statusError = AgentScreenFailure.unavailable
        for delay in [24, 48, 60, 60] {
            let count = clock.delays.count
            clock.advance()
            await until { clock.delays.count > count }
            XCTAssertEqual(clock.delays.last, delay)
        }
        fixture.transport.statusError = nil
        fixture.transport.currentStatus = Fixture.agent(0)
        clock.advance()
        await until { fixture.engine.status?.running == true }
        XCTAssertTrue(fixture.transport.opens.isEmpty)
        fixture.engine.stop()
    }

    func testLostHandbackReplyAndLostMatrixAckReplayExactlyOnce() async {
        let fixture = Fixture()
        await connectControl(fixture)
        fixture.transport.releaseErrorOnce = AgentScreenFailure.unavailable
        fixture.sendFailsAfterDelivery = true

        await fixture.engine.handBackAndContinue()
        XCTAssertTrue(fixture.engine.canContinue)
        XCTAssertFalse(fixture.engine.inputEnabled)
        XCTAssertTrue(fixture.sendAttempts.isEmpty)
        XCTAssertEqual(fixture.engine.problem, .continuationPending)

        // The status can already say "released", while the journal retry
        // still needs the original session, revision and ask.
        fixture.transport.currentStatus = Fixture.agent(2)
        await fixture.engine.discover(follow: true)
        await fixture.engine.handBackAndContinue()
        XCTAssertEqual(fixture.transport.releases, [
            .handback(session: Fixture.session, revision: 1, ask: "$login"),
            .handback(session: Fixture.session, revision: 1, ask: "$login"),
        ])
        XCTAssertEqual(fixture.sendAttempts, [Fixture.transaction])
        XCTAssertEqual(fixture.delivered.count, 1)
        XCTAssertTrue(fixture.engine.canContinue)

        fixture.locale = "ja"
        await fixture.engine.handBackAndContinue()
        await fixture.engine.handBackAndContinue()
        XCTAssertEqual(fixture.transport.releases.count, 2, "A confirmed receipt survives the Matrix retry")
        XCTAssertEqual(fixture.sendAttempts, [Fixture.transaction, Fixture.transaction])
        XCTAssertEqual(fixture.bodies, ["Xong rồi, bạn làm tiếp nhé.", "Xong rồi, bạn làm tiếp nhé."])
        XCTAssertEqual(fixture.delivered.count, 1)
        XCTAssertFalse(fixture.engine.canContinue)
        fixture.engine.stop()
    }

    func testWrongReceiptAndChangedAskCannotSend() async {
        let wrong = Fixture()
        await connectControl(wrong)
        wrong.transport.receiptRoom = "!other:example.test"
        await wrong.engine.handBackAndContinue()
        XCTAssertTrue(wrong.sendAttempts.isEmpty)
        XCTAssertEqual(wrong.engine.problem, .ownerOnly)
        wrong.engine.stop()

        let changed = Fixture()
        await connectControl(changed)
        changed.transport.afterRelease = { [weak changed] in changed?.ask = "$later" }
        await changed.engine.handBackAndContinue()
        XCTAssertTrue(changed.sendAttempts.isEmpty)
        XCTAssertFalse(changed.engine.canContinue)
        changed.engine.stop()
    }

    func testPlainHandbackForceAndCloseAuthorNoMessage() async {
        let plain = Fixture()
        await connectControl(plain)
        await plain.engine.handBack()
        XCTAssertEqual(plain.transport.releases, [.release(session: Fixture.session, revision: 1)])
        XCTAssertTrue(plain.sendAttempts.isEmpty)
        XCTAssertFalse(plain.engine.inputEnabled)
        plain.engine.stop()

        let force = Fixture()
        force.transport.currentStatus = Fixture.other(5)
        await force.engine.discover(follow: false)
        await force.engine.forceRelease()
        XCTAssertEqual(force.transport.releases, [.forceRelease(revision: 5)])
        XCTAssertTrue(force.sendAttempts.isEmpty)
        force.engine.stop()

        let close = Fixture()
        await connectControl(close)
        close.engine.closeViewer()
        XCTAssertEqual(close.control.closes, [true])
        XCTAssertFalse(close.engine.inputEnabled)
        XCTAssertTrue(close.sendAttempts.isEmpty)
        XCTAssertTrue(close.transport.releases.isEmpty)
        close.engine.stop()
    }

    func testWrongDeviceNeverRedeemsAndTeardownDiscardsLateOpen() async {
        let wrong = Fixture()
        wrong.transport.device = "FOREIGN-DEVICE"
        await wrong.engine.watch()
        XCTAssertEqual(wrong.engine.problem, .ownerOnly)
        XCTAssertTrue(wrong.transport.redeemed.isEmpty)
        wrong.engine.stop()

        let late = Fixture()
        late.transport.parkOpen = true
        let opening = Task { await late.engine.watch() }
        await until { late.transport.openWaiter != nil }
        late.engine.stop()
        late.transport.openWaiter?.resume()
        await opening.value
        XCTAssertTrue(late.engine.isStopped)
        XCTAssertNil(late.engine.status)
        XCTAssertNil(late.engine.frame)
        XCTAssertTrue(late.transport.redeemed.isEmpty)
    }

    func testScopeLossClosesConnectedStreamAndIgnoresStaleCallbacks() async {
        let fixture = Fixture()
        await connectControl(fixture)
        fixture.isCurrent = false
        XCTAssertFalse(fixture.engine.sendInput(.key(keysym: 97, down: true)))
        XCTAssertEqual(fixture.control.closes, [true])
        XCTAssertTrue(fixture.engine.isStopped)
        XCTAssertNil(fixture.engine.frame)
        await fixture.engine.handBackAndContinue()
        XCTAssertTrue(fixture.transport.releases.isEmpty)
    }

    func testBackgroundClosesViewerAndForegroundNeedsAnExplicitContinuationRetry() async {
        let fixture = Fixture()
        await connectControl(fixture)
        fixture.engine.suspend()
        XCTAssertEqual(fixture.control.closes, [true])
        XCTAssertTrue(fixture.engine.isSuspended)
        XCTAssertNil(fixture.engine.frame)
        XCTAssertNil(fixture.engine.status)
        XCTAssertFalse(fixture.engine.inputEnabled)
        await fixture.engine.watch()
        XCTAssertEqual(fixture.transport.opens.count, 2)
        fixture.engine.resume()
        XCTAssertEqual(fixture.transport.opens.count, 2)
        XCTAssertTrue(fixture.sendAttempts.isEmpty)
        fixture.engine.stop()

        let retry = Fixture()
        await connectControl(retry)
        retry.sendFailsAfterDelivery = true
        await retry.engine.handBackAndContinue()
        retry.engine.suspend()
        retry.engine.resume()
        XCTAssertEqual(retry.sendAttempts, [Fixture.transaction])
        await retry.engine.handBackAndContinue()
        XCTAssertEqual(retry.sendAttempts, [Fixture.transaction, Fixture.transaction])
        XCTAssertEqual(retry.transport.releases.count, 1)
        XCTAssertEqual(retry.delivered.count, 1)
        retry.engine.stop()
    }

    func testUnsupportedEncryptedContinuationRetainsPlainHandback() async {
        let fixture = Fixture()
        fixture.supportsContinuation = false
        await connectControl(fixture)
        XCTAssertFalse(fixture.engine.canContinue)
        await fixture.engine.handBackAndContinue()
        XCTAssertTrue(fixture.transport.releases.isEmpty)
        XCTAssertEqual(fixture.engine.problem, .continuationUnavailable)
        await fixture.engine.handBack()
        XCTAssertEqual(fixture.transport.releases, [.release(session: Fixture.session, revision: 1)])
        XCTAssertTrue(fixture.sendAttempts.isEmpty)
        fixture.engine.stop()
    }

    private func connectControl(_ fixture: Fixture) async {
        await fixture.engine.watch()
        fixture.watch.push(.success(Fixture.frame))
        await until { fixture.engine.phase == .watching }
        await fixture.engine.takeControl()
        fixture.control.push(.success(Fixture.frame))
        await until { fixture.engine.inputEnabled }
    }

    private func until(_ check: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while !check(), clock.now < deadline { await Task.yield() }
        XCTAssertTrue(check(), "Timed out waiting for state transition", file: file, line: line)
    }
}

@available(macOS 14.0, *)
@MainActor
private final class Fixture {
    static let scope = AgentScreenScope(
        ownerPrincipal: try! NativeID("11111111-1111-4111-8111-111111111111"),
        ownerUserID: "@owner:example.test", deviceID: "PHONE",
        roomID: "!private:example.test", agentPrincipal: try! NativeID("22222222-2222-4222-8222-222222222222"))
    static let session = try! NativeID("33333333-3333-4333-8333-333333333333")
    static let computer = try! NativeID("44444444-4444-4444-8444-444444444444")
    static let transaction = String(repeating: "R", count: 43)
    static let frame = AgentScreenFrame(width: 1, height: 1, pixels: Data([1, 2, 3, 0]))

    let transport = TestTransport()
    let watch = TestStream()
    let control = TestStream()
    var isCurrent = true
    var ask: String? = "$login"
    var locale = "vi"
    var supportsContinuation = true
    var sendFailsAfterDelivery = false
    var sendAttempts = [String]()
    var bodies = [String]()
    var delivered = Set<String>()
    private(set) var engine: AgentScreen!

    init(wait: @escaping @MainActor (Int) async throws -> Void = { _ in try await Task.sleep(for: .seconds(60)) }) {
        transport.streams = [watch, control, TestStream()]
        engine = AgentScreen(
            scope: Self.scope, transport: transport, isCurrent: { [weak self] in self?.isCurrent == true },
            askEventID: { [weak self] in self?.ask },
            supportsContinuation: { [weak self] in self?.supportsContinuation == true },
            continuationText: { [weak self] in AgentScreenPendingCopy.continueMessage(locale: self?.locale ?? "en") },
            sendContinuation: { [weak self] _, body, transaction in
                guard let self else { throw AgentScreenFailure.unavailable }
                self.sendAttempts.append(transaction)
                self.bodies.append(body)
                self.delivered.insert(transaction)
                if self.sendFailsAfterDelivery {
                    self.sendFailsAfterDelivery = false
                    throw AgentScreenFailure.unavailable
                }
            },
            now: { 1000 }, wait: wait)
    }

    static func agent(_ revision: UInt64) -> AgentScreenStatus {
        .init(running: true, holder: .agent, controlRevision: revision, viewerHasControl: false)
    }

    static func controlled(_ revision: UInt64) -> AgentScreenStatus {
        .init(running: true, holder: .human, controlRevision: revision, viewerHasControl: true)
    }

    static func other(_ revision: UInt64) -> AgentScreenStatus {
        .init(running: true, holder: .human, controlRevision: revision, viewerHasControl: false)
    }
}

@available(macOS 14.0, *)
@MainActor
private final class TestTransport: AgentScreenTransport {
    var currentStatus = Fixture.agent(0)
    var statusError: Error?
    var statusSessions = [NativeID?]()
    var opens = [AgentScreenRequest]()
    var redeemed = [String]()
    var releases = [AgentScreenRequest]()
    var streams = [TestStream]()
    var device = Fixture.scope.deviceID
    var parkOpen = false
    var openWaiter: CheckedContinuation<Void, Never>?
    var receiptRoom = Fixture.scope.roomID
    var releaseErrorOnce: Error?
    var afterRelease: (() -> Void)?

    func status(session: NativeID?) async throws -> AgentScreenStatus {
        statusSessions.append(session)
        if let statusError { throw statusError }
        return currentStatus
    }

    func open(_ request: AgentScreenRequest) async throws -> AgentScreenOpenReply {
        opens.append(request)
        if parkOpen { await withCheckedContinuation { openWaiter = $0 } }
        let mode: AgentScreenMode
        switch request {
        case .watch: mode = .watch
        case let .control(_, revision):
            mode = .control
            currentStatus = Fixture.controlled(revision == 0 ? 1 : revision)
        default: throw AgentScreenFailure.invalidRequest
        }
        let grant = AgentScreenGrant(
            ticket: String(repeating: ["A", "B", "C", "D"][min(3, opens.count - 1)], count: 43),
            sessionId: Fixture.session, mode: mode,
            binding: .init(ownerUserId: Fixture.scope.ownerUserID, agentPrincipal: Fixture.scope.agentPrincipal,
                           computerId: Fixture.computer),
            viewerDeviceId: device, issuedAt: 900, expiresAt: 30_900)
        return AgentScreenOpenReply(viewer: grant, status: currentStatus)
    }

    func release(_ request: AgentScreenRequest) async throws -> AgentScreenReleaseReply {
        releases.append(request)
        if let releaseErrorOnce {
            self.releaseErrorOnce = nil
            throw releaseErrorOnce
        }
        let revision: UInt64
        var receipt: AgentScreenReleaseReply.Continuation?
        switch request {
        case let .handback(_, epoch, ask):
            revision = epoch
            receipt = .init(askEventId: ask, roomId: receiptRoom, transactionId: Fixture.transaction)
        case let .release(_, epoch), let .forceRelease(epoch):
            revision = epoch
        default: throw AgentScreenFailure.invalidRequest
        }
        currentStatus = Fixture.agent(revision + 1)
        afterRelease?()
        return AgentScreenReleaseReply(released: true, status: currentStatus, continuation: receipt)
    }

    func redeem(_ grant: AgentScreenGrant) async throws -> any AgentScreenStream {
        redeemed.append(grant.ticket)
        return streams.removeFirst()
    }
}

@MainActor
private final class TestStream: AgentScreenStream {
    var closes = [Bool]()
    var delivered = [AgentScreenInput]()
    private var events = [Result<AgentScreenFrame, Error>]()
    private var waiter: CheckedContinuation<AgentScreenFrame, Error>?

    func nextFrame() async throws -> AgentScreenFrame {
        if !events.isEmpty { return try events.removeFirst().get() }
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }

    func send(_ input: AgentScreenInput) throws { delivered.append(input) }

    func close(clean: Bool) {
        closes.append(clean)
        push(.failure(CancellationError()))
    }

    func push(_ event: Result<AgentScreenFrame, Error>) {
        if let waiter {
            self.waiter = nil
            waiter.resume(with: event)
        } else {
            events.append(event)
        }
    }
}

@MainActor
private final class WaitFixture {
    var delays = [Int]()
    private var waiters = [UUID: CheckedContinuation<Void, Error>]()
    private var latest: UUID?

    func wait(_ seconds: Int) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation {
                delays.append(seconds)
                waiters[id] = $0
                latest = id
            }
        } onCancel: {
            Task { @MainActor in self.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError()) }
        }
    }

    func advance() {
        guard let latest else { return }
        waiters.removeValue(forKey: latest)?.resume()
    }
}
