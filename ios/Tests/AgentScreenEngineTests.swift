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

    func testExplicitTakeoverFromAnotherViewerUsesObservedRevision() async {
        let fixture = Fixture()
        fixture.transport.currentStatus = Fixture.other(5)
        await connectWatch(fixture)
        XCTAssertTrue(fixture.engine.controlHeldElsewhere)

        fixture.transport.currentStatus = Fixture.other(6)
        await fixture.engine.takeControl()
        XCTAssertEqual(fixture.transport.opens.last, .control(session: Fixture.session, revision: 5))
        XCTAssertEqual(fixture.engine.problem, .controlMoved)
        XCTAssertEqual(fixture.transport.redeemed.count, 1)
        XCTAssertTrue(fixture.transport.releases.isEmpty)

        await fixture.engine.discover(follow: true)
        XCTAssertEqual(fixture.transport.opens.last, .watch(session: Fixture.session))
        fixture.control.push(.success(Fixture.frame))
        await until { fixture.engine.phase == .watching }
        await fixture.engine.takeControl()
        XCTAssertEqual(fixture.transport.opens.last, .control(session: Fixture.session, revision: 6))
        fixture.reconnectedWatch.push(.success(Fixture.frame))
        await until { fixture.engine.inputEnabled }
        XCTAssertEqual(fixture.engine.status, Fixture.controlled(7))
        fixture.engine.stop()
    }

    func testCloseDuringAcquireReconcilesLostReplyBeforeReusingSession() async {
        let fixture = Fixture()
        await connectWatch(fixture)
        fixture.transport.parkOpen = true
        fixture.transport.openErrorOnce = AgentScreenFailure.unavailable
        let takeover = Task { await fixture.engine.takeControl() }
        await until { fixture.transport.openWaiter != nil }
        XCTAssertEqual(fixture.transport.currentStatus, Fixture.controlled(1))

        fixture.engine.closeViewer()
        let reopening = Task { await fixture.engine.watch() }
        fixture.transport.parkOpen = false
        fixture.transport.openWaiter?.resume()
        await takeover.value
        await reopening.value

        XCTAssertEqual(fixture.transport.releases, [.release(session: Fixture.session, revision: 1)])
        XCTAssertEqual(fixture.transport.statusSessions, [nil, Fixture.session, Fixture.session])
        XCTAssertEqual(fixture.transport.opens, [.watch(session: nil), .control(session: Fixture.session, revision: 0),
                                                .watch(session: Fixture.session)])
        XCTAssertEqual(fixture.transport.redeemed.count, 2)
        XCTAssertEqual(fixture.engine.status, Fixture.agent(2))
        XCTAssertFalse(fixture.engine.inputEnabled)
        fixture.engine.stop()
    }

    func testBackgroundDuringRedemptionRollsBackAfterCustodyEnds() async {
        let fixture = Fixture()
        await connectWatch(fixture)
        fixture.transport.parkRedeem = true
        let takeover = Task { await fixture.engine.takeControl() }
        await until { fixture.transport.redeemWaiter != nil }
        XCTAssertEqual(fixture.transport.currentStatus, Fixture.controlled(1))

        fixture.isCurrent = false
        let cleanup = fixture.engine.suspend()
        XCTAssertNotNil(cleanup)
        XCTAssertNil(fixture.engine.frame)
        XCTAssertNil(fixture.engine.status)
        XCTAssertFalse(fixture.engine.inputEnabled)
        fixture.transport.redeemWaiter?.resume()
        await cleanup?.value
        await takeover.value

        XCTAssertEqual(fixture.transport.statusSessions, [nil, Fixture.session])
        XCTAssertEqual(fixture.transport.releases, [.release(session: Fixture.session, revision: 1)])
        XCTAssertEqual(fixture.transport.currentStatus, Fixture.agent(2))
        fixture.engine.stop()
    }

    func testInterruptedTakeoverCannotReleaseNewerRevisionForSameViewer() async {
        let fixture = Fixture()
        await connectWatch(fixture)
        fixture.transport.parkRedeem = true
        let takeover = Task { await fixture.engine.takeControl() }
        await until { fixture.transport.redeemWaiter != nil }
        fixture.engine.closeViewer()
        fixture.transport.currentStatus = Fixture.controlled(3)
        fixture.transport.redeemWaiter?.resume()
        await takeover.value

        XCTAssertEqual(fixture.transport.statusSessions, [nil, Fixture.session])
        XCTAssertTrue(fixture.transport.releases.isEmpty)
        XCTAssertEqual(fixture.transport.currentStatus, Fixture.controlled(3))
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
        fixture.transport.statusError = AgentScreenFailure.unavailable
        await fixture.engine.handBackAndContinue()
        XCTAssertEqual(fixture.sendAttempts, [Fixture.transaction])
        XCTAssertTrue(fixture.engine.canContinue)
        fixture.transport.statusError = nil
        await fixture.engine.handBackAndContinue()
        await fixture.engine.handBackAndContinue()
        XCTAssertEqual(fixture.transport.releases, Array(
            repeating: .handback(session: Fixture.session, revision: 1, ask: "$login"), count: 4))
        XCTAssertEqual(fixture.sendAttempts, [Fixture.transaction, Fixture.transaction])
        XCTAssertEqual(fixture.bodies, ["Xong rồi, bạn làm tiếp nhé.", "Xong rồi, bạn làm tiếp nhé."])
        XCTAssertEqual(fixture.delivered.count, 1)
        XCTAssertFalse(fixture.engine.canContinue)
        fixture.engine.stop()
    }

    func testContinuationRetryRejectsAReceiptAfterTheLeaseMoves() async {
        let fixture = Fixture()
        await connectControl(fixture)
        fixture.sendFailsAfterDelivery = true
        await fixture.engine.handBackAndContinue()
        XCTAssertEqual(fixture.engine.status, Fixture.agent(2))
        fixture.transport.currentStatus = Fixture.agent(4)

        await fixture.engine.handBackAndContinue()

        XCTAssertEqual(fixture.transport.releases.count, 2)
        XCTAssertEqual(fixture.transport.statusSessions, [nil, Fixture.session])
        XCTAssertEqual(fixture.sendAttempts, [Fixture.transaction])
        XCTAssertEqual(fixture.engine.status, Fixture.agent(4))
        XCTAssertEqual(fixture.engine.problem, .controlMoved)
        XCTAssertFalse(fixture.engine.canContinue)
        fixture.engine.stop()
    }

    func testHandbackAndContinueKeepsThePaneWatching() async {
        let fixture = Fixture()
        await connectControl(fixture)

        await fixture.engine.handBackAndContinue()
        fixture.reconnectedWatch.push(.success(Fixture.frame))
        await until { fixture.engine.phase == .watching }

        XCTAssertEqual(fixture.transport.opens.last, .watch(session: Fixture.session))
        XCTAssertEqual(fixture.sendAttempts, [Fixture.transaction])
        XCTAssertFalse(fixture.engine.inputEnabled)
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
        XCTAssertEqual(plain.transport.opens.last, .watch(session: Fixture.session))
        plain.reconnectedWatch.push(.success(Fixture.frame))
        await until { plain.engine.phase == .watching }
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
        XCTAssertEqual(retry.transport.releases.count, 2)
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

    // MARK: W4-AG2 page glue

    func testReconnectKeepsAConfirmedLeaseAndResumesControl() async {
        let fixture = Fixture()
        await connectControl(fixture)
        await fixture.engine.reconnect()
        XCTAssertEqual(fixture.control.closes, [false], "Reconnect never closes cleanly: that would hand back")
        XCTAssertEqual(fixture.transport.opens.last, .control(session: Fixture.session, revision: 1))
        XCTAssertTrue(fixture.transport.releases.isEmpty)
        fixture.reconnectedWatch.push(.success(Fixture.frame))
        await until { fixture.engine.inputEnabled }
        XCTAssertEqual(fixture.engine.phase, .controlling)
        fixture.engine.closeViewer()
        XCTAssertEqual(fixture.reconnectedWatch.closes, [true])
        XCTAssertTrue(fixture.transport.releases.isEmpty, "the replacement stream now owns clean close")
    }

    func testCloseDuringReconnectStatusReleasesBeforeTheReadReturns() async {
        let fixture = Fixture()
        await connectControl(fixture)
        fixture.transport.parkNextStatus = true
        let reconnect = Task { await fixture.engine.reconnect() }
        await until { fixture.transport.statusWaiter != nil }
        XCTAssertEqual(fixture.control.closes, [false])

        fixture.engine.closeViewer()
        await until { fixture.transport.currentStatus == Fixture.agent(2) }
        fixture.transport.statusWaiter?.resume()
        await reconnect.value

        XCTAssertEqual(fixture.transport.releases, [.release(session: Fixture.session, revision: 1)])
        XCTAssertEqual(fixture.transport.opens.count, 2)
        XCTAssertTrue(fixture.sendAttempts.isEmpty)
    }

    func testSuspendDuringReconnectStatusUsesTheOriginalViewerAfterCustodyEnds() async {
        let fixture = Fixture()
        await connectControl(fixture)
        fixture.transport.parkNextStatus = true
        let reconnect = Task { await fixture.engine.reconnect() }
        await until { fixture.transport.statusWaiter != nil }

        fixture.isCurrent = false
        let cleanup = fixture.engine.suspend()
        XCTAssertNotNil(cleanup)
        await cleanup?.value
        fixture.transport.statusWaiter?.resume()
        await reconnect.value

        XCTAssertEqual(fixture.transport.releases, [.release(session: Fixture.session, revision: 1)])
        XCTAssertEqual(fixture.transport.currentStatus, Fixture.agent(2))
        XCTAssertNil(fixture.engine.status)
        XCTAssertFalse(fixture.engine.inputEnabled)
        XCTAssertTrue(fixture.sendAttempts.isEmpty)
    }

    func testStoppingDuringReconnectCannotReleaseANewerRevision() async {
        let fixture = Fixture()
        await connectControl(fixture)
        fixture.transport.parkNextStatus = true
        let reconnect = Task { await fixture.engine.reconnect() }
        await until { fixture.transport.statusWaiter != nil }

        fixture.transport.currentStatus = Fixture.controlled(3)
        fixture.engine.stop()
        await until { !fixture.transport.releases.isEmpty }
        fixture.transport.statusWaiter?.resume()
        await reconnect.value

        XCTAssertEqual(fixture.transport.releases, [.release(session: Fixture.session, revision: 1)])
        XCTAssertEqual(fixture.transport.currentStatus, Fixture.controlled(3))
        XCTAssertTrue(fixture.sendAttempts.isEmpty)
    }

    func testReconnectFallsBackToWatchWhenControlMovesBeforeOpening() async {
        let fixture = Fixture()
        await connectControl(fixture)
        fixture.transport.afterStatus = { fixture.transport.currentStatus = Fixture.other(2) }
        await fixture.engine.reconnect()

        XCTAssertEqual(fixture.transport.opens.suffix(2),
                       [.control(session: Fixture.session, revision: 1), .watch(session: Fixture.session)])
        XCTAssertEqual(fixture.transport.currentStatus, Fixture.other(2))
        XCTAssertEqual(fixture.engine.problem, .controlMoved)
        fixture.reconnectedWatch.push(.success(Fixture.frame))
        await until { fixture.engine.phase == .watching }
        XCTAssertFalse(fixture.engine.inputEnabled)
        fixture.engine.stop()
    }

    func testReconnectStatusFailureReleasesTheDetachedLease() async {
        let fixture = Fixture()
        await connectControl(fixture)
        fixture.transport.statusError = AgentScreenFailure.unavailable
        await fixture.engine.reconnect()

        await until { fixture.transport.currentStatus == Fixture.agent(2) }
        XCTAssertEqual(fixture.transport.releases, [.release(session: Fixture.session, revision: 1)])
        XCTAssertFalse(fixture.engine.inputEnabled)
        XCTAssertTrue(fixture.sendAttempts.isEmpty)
        fixture.engine.stop()
    }

    func testReconnectUsesWatchWhenTheDetachedLeaseExpiresOrMoves() async {
        for latest in [Fixture.agent(2), Fixture.other(2), Fixture.controlled(3)] {
            let fixture = Fixture()
            await connectControl(fixture)
            fixture.transport.parkNextStatus = true
            let reconnect = Task { await fixture.engine.reconnect() }
            await until { fixture.transport.statusWaiter != nil }
            fixture.transport.currentStatus = latest
            fixture.transport.statusWaiter?.resume()
            await reconnect.value

            XCTAssertEqual(fixture.transport.opens.last, .watch(session: Fixture.session))
            XCTAssertTrue(fixture.transport.releases.isEmpty)
            fixture.reconnectedWatch.push(.success(Fixture.frame))
            await until { fixture.engine.phase == .watching }
            XCTAssertFalse(fixture.engine.inputEnabled)
            XCTAssertFalse(fixture.engine.snapshot.viewerHasControl)
            fixture.engine.stop()
        }
    }

    func testReconnectWhileWatchingDialsAFreshWatchTicket() async {
        let fixture = Fixture()
        await connectWatch(fixture)
        await fixture.engine.reconnect()
        XCTAssertEqual(fixture.watch.closes, [false])
        XCTAssertEqual(fixture.transport.opens.last, .watch(session: Fixture.session))
        XCTAssertEqual(fixture.engine.phase, .connecting)
        XCTAssertEqual(AgentScreenPresentation(fixture.engine.snapshot).overlay, .connecting)
        fixture.engine.stop()
    }

    func testSnapshotDrivesTheDesktopPaneStates() async {
        let fixture = Fixture()
        XCTAssertEqual(AgentScreenPresentation(fixture.engine.snapshot).line, nil, "No line before status")
        await connectWatch(fixture)
        var page = AgentScreenPresentation(fixture.engine.snapshot)
        XCTAssertNil(page.card)
        XCTAssertEqual(page.chip, .agentUsing)
        XCTAssertEqual(page.primary, .takeOver)
        XCTAssertTrue(page.primaryEnabled)
        XCTAssertEqual(page.line, .watch)
        XCTAssertNil(page.overlay)
        XCTAssertFalse(page.inControl)

        await fixture.engine.takeControl()
        fixture.control.push(.success(Fixture.frame))
        await until { fixture.engine.inputEnabled }
        page = AgentScreenPresentation(fixture.engine.snapshot)
        XCTAssertEqual(page.chip, .youControl)
        XCTAssertEqual(page.primary, .handBackContinue)
        XCTAssertEqual(page.line, .control)
        XCTAssertTrue(page.inControl)
        XCTAssertTrue(page.keyboard)

        fixture.ask = nil
        XCTAssertEqual(AgentScreenPresentation(fixture.engine.snapshot).primary, .handBack, "No ask: plain hand back")
        fixture.engine.stop()
    }

    func testLegacyEncryptedRoomOffersPlainHandBackAndSaysHowToContinue() async {
        let fixture = Fixture()
        fixture.supportsContinuation = false
        await connectControl(fixture)
        let snapshot = fixture.engine.snapshot
        XCTAssertFalse(snapshot.continuationSupported)
        XCTAssertTrue(snapshot.hasAsk)
        let page = AgentScreenPresentation(snapshot)
        XCTAssertEqual(page.primary, .handBack)
        XCTAssertEqual(page.line, .continueInChat)
        fixture.engine.stop()
    }

    func testOwnerRefusalIsTheOwnerOnlyCard() async {
        let fixture = Fixture()
        fixture.transport.statusError = AgentScreenFailure.forbidden
        await fixture.engine.discover(follow: false)
        XCTAssertEqual(fixture.engine.problem, .ownerOnly)
        XCTAssertEqual(AgentScreenPresentation(fixture.engine.snapshot).card, .ownerOnly)
        fixture.engine.stop()
    }

    private func connectControl(_ fixture: Fixture) async {
        await connectWatch(fixture)
        await fixture.engine.takeControl()
        fixture.control.push(.success(Fixture.frame))
        await until { fixture.engine.inputEnabled }
    }

    private func connectWatch(_ fixture: Fixture) async {
        await fixture.engine.watch()
        fixture.watch.push(.success(Fixture.frame))
        await until { fixture.engine.phase == .watching }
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
    let reconnectedWatch = TestStream()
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
        transport.streams = [watch, control, reconnectedWatch]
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
    var parkNextStatus = false
    var statusWaiter: CheckedContinuation<Void, Never>?
    var afterStatus: (() -> Void)?
    var opens = [AgentScreenRequest]()
    var redeemed = [String]()
    var releases = [AgentScreenRequest]()
    var streams = [TestStream]()
    var device = Fixture.scope.deviceID
    var parkOpen = false
    var openWaiter: CheckedContinuation<Void, Never>?
    var openErrorOnce: Error?
    var parkRedeem = false
    var redeemWaiter: CheckedContinuation<Void, Never>?
    var receiptRoom = Fixture.scope.roomID
    var releaseErrorOnce: Error?
    var afterRelease: (() -> Void)?
    private var handbackJournal: (request: AgentScreenRequest, reply: AgentScreenReleaseReply)?

    func status(session: NativeID?) async throws -> AgentScreenStatus {
        statusSessions.append(session)
        if parkNextStatus {
            parkNextStatus = false
            await withCheckedContinuation { statusWaiter = $0 }
            statusWaiter = nil
        }
        if let statusError { throw statusError }
        let snapshot = currentStatus
        let afterStatus = self.afterStatus
        self.afterStatus = nil
        afterStatus?()
        return snapshot
    }

    func openWatch(session: NativeID?) async throws -> AgentScreenOpenReply {
        try await open(.watch(session: session))
    }

    func prepareControl(session: NativeID, revision: UInt64) async throws -> AgentScreenControlAttempt {
        AgentScreenControlAttempt(
            open: { try await self.open(.control(session: session, revision: revision)) },
            status: { try await self.status(session: session) },
            release: { try await self.release(.release(session: session, revision: $0)) })
    }

    private func open(_ request: AgentScreenRequest) async throws -> AgentScreenOpenReply {
        opens.append(request)
        let mode: AgentScreenMode
        switch request {
        case .watch: mode = .watch
        case let .control(_, revision):
            guard revision == currentStatus.controlRevision else { throw AgentScreenFailure.staleRevision }
            mode = .control
            currentStatus = Fixture.controlled(revision + (currentStatus.viewerHasControl ? 0 : 1))
        default: throw AgentScreenFailure.invalidRequest
        }
        let grant = AgentScreenGrant(
            ticket: String(repeating: ["A", "B", "C", "D"][min(3, opens.count - 1)], count: 43),
            sessionId: Fixture.session, mode: mode,
            binding: .init(ownerUserId: Fixture.scope.ownerUserID, agentPrincipal: Fixture.scope.agentPrincipal,
                           computerId: Fixture.computer),
            viewerDeviceId: device, issuedAt: 900, expiresAt: 30_900)
        let reply = AgentScreenOpenReply(viewer: grant, status: currentStatus)
        if parkOpen { await withCheckedContinuation { openWaiter = $0 } }
        if let openErrorOnce {
            self.openErrorOnce = nil
            throw openErrorOnce
        }
        return reply
    }

    func release(_ request: AgentScreenRequest) async throws -> AgentScreenReleaseReply {
        releases.append(request)
        if let handbackJournal, request == handbackJournal.request { return handbackJournal.reply }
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
        guard revision == currentStatus.controlRevision else { throw AgentScreenFailure.staleRevision }
        currentStatus = Fixture.agent(revision + 1)
        let reply = AgentScreenReleaseReply(released: true, status: currentStatus, continuation: receipt)
        if receipt != nil { handbackJournal = (request, reply) }
        afterRelease?()
        if let releaseErrorOnce {
            self.releaseErrorOnce = nil
            throw releaseErrorOnce
        }
        return reply
    }

    func redeem(_ grant: AgentScreenGrant) async throws -> any AgentScreenStream {
        redeemed.append(grant.ticket)
        if parkRedeem { await withCheckedContinuation { redeemWaiter = $0 } }
        try Task.checkCancellation()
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
    func sendKeys(_ keysyms: [UInt32]) throws {
        for keysym in keysyms {
            delivered.append(.key(keysym: keysym, down: true))
            delivered.append(.key(keysym: keysym, down: false))
        }
    }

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
