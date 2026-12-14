import AtumChat
import AtumNativeAPI
import AtumVoiceNote
@testable import AtumMobile
import XCTest

@MainActor
final class CaptureControllerTests: XCTestCase {
    func testConcurrentStopsAndStaleIDQueueExactlyOnce() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let controller = fixture.controller()
        await controller.toggle(source: .control)
        let id = try XCTUnwrap(controller.recordingID)
        await controller.stopAndSend(captureID: UUID(), trigger: .islandCompactTap)
        XCTAssertEqual(controller.recordingID, id)
        XCTAssertEqual(fixture.recorder?.stops, 0)

        async let button: Void = controller.stopAndSend(captureID: id, trigger: .actionButton)
        async let overlay: Void = controller.stopAndSend(captureID: id, trigger: .inAppOverlay)
        _ = await (button, overlay)
        await controller.intakeAccepted(captureID: id)
        XCTAssertEqual(fixture.recorder?.stops, 1)
        XCTAssertEqual(fixture.queued, [id])
        XCTAssertEqual(fixture.activity.phases, [.recording, .saving, .sending, .sent])
        XCTAssertEqual(try fixture.queue.items(owner: fixture.owner).map(\.state), [.queued])

        await controller.toggle(source: .inApp)
        let next = try XCTUnwrap(controller.recordingID)
        await controller.stopAndSend(captureID: id, trigger: .lockScreenCard)
        XCTAssertEqual(controller.recordingID, next)
        await controller.toggle(source: .control)
        await controller.intakeAccepted(captureID: next)
        XCTAssertEqual(fixture.queued, [id, next])
    }

    func testTimerStopsAt1800SecondsAndUsesTheSameQueuePath() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let clock = CutoffClock()
        let queued = expectation(description: "Timeout queues the recording")
        let controller = fixture.controller(sleep: { try await clock.sleep($0) }, didQueue: { queued.fulfill() })
        await controller.toggle(source: .control)
        guard case let .recording(capture) = controller.state else { return XCTFail("No recording") }
        XCTAssertEqual(capture.endsAt.timeIntervalSince(capture.startedAt), 1_800)
        let delay = await clock.fireWhenScheduled()
        XCTAssertEqual(delay, .milliseconds(1_800_000))
        await fulfillment(of: [queued], timeout: 5)
        await controller.intakeAccepted(captureID: capture.id)
        XCTAssertEqual(fixture.recorder?.stops, 1)
        XCTAssertEqual(fixture.queued, [capture.id])
        XCTAssertEqual(fixture.activity.phases, [.recording, .saving, .sending, .sent])
    }

    func testInterruptionQueuesAudioForOriginalAccountAfterSwitch() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let completed = expectation(description: "Capture is saved on this phone")
        fixture.activity.didEnd = { completed.fulfill() }
        let controller = fixture.controller(sleep: { duration in
            if duration > .seconds(8) { try await Task.sleep(for: duration) }
        })
        await controller.toggle(source: .control)
        let id = try XCTUnwrap(controller.recordingID)
        fixture.access = .ready(.init(account: ShareAccount(userID: "@other:test", generation: UUID()),
                                      deviceID: "OTHER-DEVICE"))
        fixture.systemStop?(.audioInterruption)
        await fulfillment(of: [completed], timeout: 5)
        let saved = try XCTUnwrap(fixture.queue.items(owner: fixture.owner).first)
        XCTAssertEqual(saved.id, id)
        XCTAssertEqual(saved.state, .queued)
        XCTAssertEqual(saved.owner, fixture.owner)
        XCTAssertTrue(fixture.queued.isEmpty)
        XCTAssertEqual(fixture.activity.phases, [.recording, .saving, .savedOnPhone])
    }

    func testTooShortIsDiscardedAndNeverQueued() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        // 750 ms (36_000 frames at 48 kHz): passes 500 ms encoder floor, must still be rejected as < 1000 ms capture minimum.
        fixture.frames = 36_000
        let controller = fixture.controller()
        let started = await controller.startOrRevealFromApp()
        XCTAssertEqual(started, .started)
        let id = try XCTUnwrap(controller.recordingID)
        await controller.stopAndSend(captureID: id, trigger: .inAppOverlay)
        XCTAssertTrue(try fixture.queue.items(owner: fixture.owner).isEmpty)
        XCTAssertTrue(fixture.queued.isEmpty)
        XCTAssertFalse(controller.completedHasLocalCopy)
        XCTAssertEqual(fixture.activity.phases, [.recording, .saving, .tooShort])
    }

    func testDismissingLiveActivityStopsAndStagesCurrentCapture() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let queued = expectation(description: "Dismissal queues the recording")
        let controller = fixture.controller(didQueue: { queued.fulfill() })
        await controller.toggle(source: .control)
        let id = try XCTUnwrap(controller.recordingID)
        fixture.activity.onDismissed?()
        await fulfillment(of: [queued], timeout: 5)
        await controller.intakeAccepted(captureID: id)
        XCTAssertEqual(fixture.recorder?.stops, 1)
        XCTAssertEqual(fixture.queued, [id])
    }

    func testIntentRequiresLiveActivityWhileInAppHeroProceedsWithoutOne() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        fixture.activity.isEnabled = false
        let controller = fixture.controller()

        // Intent path requires Live Activity when disabled.
        let intentDisabled = await controller.toggle(source: .control)
        XCTAssertEqual(intentDisabled, .needsAttention)
        XCTAssertNil(controller.recordingID)
        XCTAssertEqual(controller.attention?.reason, .liveActivitiesDisabled)
        XCTAssertEqual(fixture.unavailable, [.liveActivitiesDisabled])
        XCTAssertTrue(try fixture.queue.items(owner: fixture.owner).isEmpty)

        // Explicit in-app "Record now" / hero path succeeds without Live Activity.
        let heroStart = await controller.startOrRevealFromApp()
        XCTAssertEqual(heroStart, .started)
        XCTAssertNil(controller.attention)
        let firstID = try XCTUnwrap(controller.recordingID)
        XCTAssertTrue(fixture.activity.phases.isEmpty)
        await controller.stopAndSend(captureID: firstID, trigger: .inAppOverlay)
        await controller.intakeAccepted(captureID: firstID)
        XCTAssertEqual(fixture.queued, [firstID])

        // Intent path also refuses if Activity.request throws (cleans up live file & resets to idle).
        fixture.activity.isEnabled = true
        fixture.activity.failStart = true
        let intentStartFailed = await controller.toggle(source: .shortcut)
        XCTAssertEqual(intentStartFailed, .needsAttention)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(controller.attention?.reason, .activityStartFailed)
        XCTAssertEqual(try fixture.queue.items(owner: fixture.owner).count, 1)

        // In-app hero still proceeds cleanly when Live Activity start throws.
        let heroStartOnThrow = await controller.startOrRevealFromApp()
        XCTAssertEqual(heroStartOnThrow, .started)
        let secondID = try XCTUnwrap(controller.recordingID)
        await controller.stopAndSend(captureID: secondID, trigger: .inAppOverlay)
        await controller.intakeAccepted(captureID: secondID)
        XCTAssertEqual(fixture.queued, [firstID, secondID])
    }

    func testToggleOutcomeDistinguishesStartStopAndInAppHeroRevealsWithoutStopping() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let controller = fixture.controller()

        let started = await controller.toggle(source: .control)
        XCTAssertEqual(started, .started)
        let id = try XCTUnwrap(controller.recordingID)
        let tokenBefore = controller.revealToken

        // Tapping the in-app hero while already recording reveals rather than stopping.
        let revealed = await controller.startOrRevealFromApp()
        XCTAssertEqual(revealed, .started)
        XCTAssertEqual(controller.recordingID, id)
        XCTAssertEqual(controller.revealToken, tokenBefore + 1)

        // Second Action Button toggle stops cleanly.
        let stopped = await controller.toggle(source: .control)
        XCTAssertEqual(stopped, .stopped)
        await controller.intakeAccepted(captureID: id)
        XCTAssertEqual(fixture.queued, [id])
    }

    func testUserStopDisarmedFor600msWhileSystemStopsBypassGuard() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let controller = fixture.controller()

        _ = await controller.startOrRevealFromApp()
        let firstID = try XCTUnwrap(controller.recordingID)
        XCTAssertFalse(controller.canUserStop)

        // At 0 ms and 599 ms, user stop is disarmed.
        let atZero = await controller.stopFromUser(captureID: firstID, trigger: .inAppOverlay)
        XCTAssertFalse(atZero)
        fixture.advanceMonotonic(by: .milliseconds(599))
        XCTAssertFalse(controller.canUserStop)
        let at599 = await controller.stopFromUser(captureID: firstID, trigger: .inAppOverlay)
        XCTAssertFalse(at599)
        XCTAssertEqual(controller.recordingID, firstID)

        // At 600 ms, user stop arms and stops once.
        fixture.advanceMonotonic(by: .milliseconds(1))
        XCTAssertTrue(controller.canUserStop)
        let at600 = await controller.stopFromUser(captureID: firstID, trigger: .inAppOverlay)
        XCTAssertTrue(at600)
        await controller.intakeAccepted(captureID: firstID)
        XCTAssertEqual(fixture.queued, [firstID])

        // System stops bypass the 600 ms user-stop guard immediately at 0 ms.
        _ = await controller.startOrRevealFromApp()
        let secondID = try XCTUnwrap(controller.recordingID)
        XCTAssertFalse(controller.canUserStop)
        await controller.stopAndSend(captureID: secondID, trigger: .audioInterruption)
        await controller.intakeAccepted(captureID: secondID)
        XCTAssertEqual(fixture.queued, [firstID, secondID])
    }

    func testResumeAfterSetupRequiresCurrentAttentionID() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        fixture.access = .needsSetup
        fixture.microphoneStatus = .undetermined
        let controller = fixture.controller()

        let outcome = await controller.startOrRevealFromApp()
        XCTAssertEqual(outcome, .needsAttention)
        let micAttention = try XCTUnwrap(controller.attention)
        XCTAssertEqual(micAttention.reason, .microphoneUndetermined)

        // Stale attention ID does nothing.
        fixture.microphoneStatus = .allowed
        await controller.resumeAfterSetup(attentionID: UUID())
        XCTAssertEqual(controller.attention?.id, micAttention.id)
        XCTAssertNil(controller.recordingID)

        // Current attention ID advances to .needsSetup.
        await controller.resumeAfterSetup(attentionID: micAttention.id)
        let setupAttention = try XCTUnwrap(controller.attention)
        XCTAssertEqual(setupAttention.reason, .needsSetup)

        // Completing setup with current attention ID starts recording immediately.
        fixture.access = .ready(fixture.owner)
        await controller.resumeAfterSetup(attentionID: setupAttention.id)
        XCTAssertNil(controller.attention)
        XCTAssertNotNil(controller.recordingID)
    }

    func testCompanySwitchWhileSetupStartsCancelsBeforeRecording() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        fixture.access = .needsSetup
        let gate = StartGate()
        fixture.startGate = gate
        let controller = fixture.controller()
        _ = await controller.startOrRevealFromApp()
        let attention = try XCTUnwrap(controller.attention)
        fixture.access = .ready(fixture.owner)
        var scope = SpaceScope.personal
        let task = Task {
            await controller.resumeAfterSetup(attentionID: attention.id) {
                SpaceCapturePolicy.evaluate(scope: scope, entryPoint: .inApp).isAllowed
            }
        }
        await gate.waitUntilEntered()
        scope = .company(id: "acme")
        await gate.release()
        await task.value
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(fixture.recorder?.cancels, 1)
        XCTAssertTrue(try fixture.queue.items(owner: fixture.owner).isEmpty)
        XCTAssertTrue(fixture.queued.isEmpty)
    }

    func testCancelDuringRecordingDiscardsLiveFileAndNeverQueues() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let controller = fixture.controller()
        await controller.toggle(source: .control)
        let id = try XCTUnwrap(controller.recordingID)
        fixture.recorder?.onLevel?(0.65)
        XCTAssertEqual(controller.audioLevel, 0.65, accuracy: 0.001)

        await controller.cancel(captureID: id)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(controller.audioLevel, 0)
        XCTAssertEqual(fixture.recorder?.cancels, 1)
        XCTAssertEqual(fixture.recorder?.stops, 0)
        XCTAssertTrue(try fixture.queue.items(owner: fixture.owner).isEmpty)
        XCTAssertTrue(fixture.queued.isEmpty)
        XCTAssertEqual(fixture.activity.cancelled, [id])
        XCTAssertEqual(fixture.haptics, [.started, .cancelled])
    }

    func testCancelDuringStartingAbortsBeforeRecording() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let gate = StartGate()
        fixture.startGate = gate
        let controller = fixture.controller()
        let toggleTask = Task { await controller.toggle(source: .control) }
        await gate.waitUntilEntered()
        let id = try XCTUnwrap(controller.activeCaptureID)
        XCTAssertNil(controller.recordingID)

        await controller.cancel(captureID: id)
        await gate.release()
        _ = await toggleTask.value

        XCTAssertEqual(controller.state, .idle)
        XCTAssertGreaterThanOrEqual(fixture.recorder?.cancels ?? 0, 1)
        XCTAssertTrue(try fixture.queue.items(owner: fixture.owner).isEmpty)
        XCTAssertTrue(fixture.queued.isEmpty)
        XCTAssertEqual(fixture.activity.cancelled, [id])
    }

    func testUnavailableAccessReportsExactReason() async {
        let fixture = Fixture()
        defer { fixture.clean() }
        let controller = fixture.controller()

        fixture.access = .signedOut
        _ = await controller.toggle(source: .control)
        fixture.access = .needsSetup
        _ = await controller.toggle(source: .control)
        fixture.access = .roomUnavailable
        _ = await controller.toggle(source: .control)
        fixture.access = .ready(fixture.owner)
        fixture.microphoneStatus = .undetermined
        _ = await controller.toggle(source: .control)
        fixture.microphoneStatus = .denied
        _ = await controller.toggle(source: .control)

        XCTAssertEqual(fixture.unavailable, [.signedOut, .needsSetup, .roomUnavailable,
                                             .microphoneUndetermined, .microphoneDenied])
        XCTAssertEqual(controller.state, .idle)
    }

    func testInitialTargetAndLiveSetTargetPersistAcrossRecordingAndDecodeLegacyMeta() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let primary = CaptureDestination(assistantUserID: "@atum:test", roomID: "!atum:test",
                                         name: "Atum", isPrimary: true)
        let secondary = CaptureDestination(assistantUserID: "@raymond:test", roomID: "!raymond:test",
                                           name: "Raymond", isPrimary: false)
        fixture.initialTarget = primary
        let controller = fixture.controller()

        let started = await controller.startOrRevealFromApp()
        XCTAssertEqual(started, .started)
        let active = try XCTUnwrap(controller.activeCapture)
        XCTAssertEqual(try fixture.queue.items(owner: fixture.owner).first?.targetAssistantUserID, "@atum:test")
        XCTAssertEqual(try fixture.queue.items(owner: fixture.owner).first?.targetRoomID, "!atum:test")

        // Switching destination chip mid-recording updates meta.json atomically before stop/encode.
        try fixture.queue.setTarget(id: active.id, owner: active.owner,
                                    assistantUserID: secondary.assistantUserID, roomID: secondary.roomID)
        await controller.stopAndSend(captureID: active.id, trigger: .inAppOverlay)
        let queued = try XCTUnwrap(fixture.queue.items(owner: fixture.owner).first)
        XCTAssertEqual(queued.state, .queued)
        XCTAssertEqual(queued.targetAssistantUserID, "@raymond:test")
        XCTAssertEqual(queued.targetRoomID, "!raymond:test")

        // Legacy serialized meta.json without targetAssistantUserID / targetRoomID decodes cleanly as nil.
        let legacyID = UUID()
        let legacyCAF = try fixture.queue.begin(id: legacyID, owner: fixture.owner, recordedAt: Date(),
                                                timeZone: .gmt, source: .control)
        let metaURL = legacyCAF.deletingLastPathComponent().appendingPathComponent("meta.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: metaURL)) as? [String: Any])
        json.removeValue(forKey: "targetAssistantUserID")
        json.removeValue(forKey: "targetRoomID")
        try JSONSerialization.data(withJSONObject: json).write(to: metaURL)
        let decoded = try XCTUnwrap(fixture.queue.items(owner: fixture.owner).first { $0.id == legacyID })
        XCTAssertNil(decoded.targetAssistantUserID)
        XCTAssertNil(decoded.targetRoomID)
    }

    func testSelectDestinationFailureLeavesCommittedDestinationUnchanged() async throws {
        struct SimulatedWriteFailure: Error {}
        let root = captureTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = CaptureQueue.Owner(account: ShareAccount(userID: "@owner:test", generation: UUID()),
                                       deviceID: "TEST-DEVICE")
        let primary = CaptureDestination(assistantUserID: "@atum:test", roomID: "!atum:test", name: "Atum", isPrimary: true)
        let secondary = CaptureDestination(assistantUserID: "@linh:test", roomID: "!linh:test", name: "Linh", isPrimary: false)
        var failMetaWrites = false
        let queue = CaptureQueue(root: root, writeMetadata: { data, url in
            if failMetaWrites { throw SimulatedWriteFailure() }
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        })
        let activity = FakeActivity()
        let controller = CaptureController(queue: queue, activity: activity, access: { .ready(owner) },
                                           initialTarget: { primary },
                                           microphoneStatus: { .allowed },
                                           haptic: { _ in },
                                           makeRecording: { url, _, _ in FakeRecorder(url: url, frames: 48_000) })

        let outcome = await controller.startOrRevealFromApp()
        XCTAssertEqual(outcome, .started)
        XCTAssertEqual(controller.displayedDestination, primary)

        failMetaWrites = true
        XCTAssertFalse(controller.selectDestination(secondary))
        XCTAssertEqual(controller.displayedDestination, primary)
        let stored = try XCTUnwrap(queue.items(owner: owner).first)
        XCTAssertEqual(stored.targetAssistantUserID, "@atum:test")
    }

    func testSelectDestinationDuringStartingPreservedIntoRecording() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let primary = CaptureDestination(assistantUserID: "@atum:test", roomID: "!atum:test", name: "Atum", isPrimary: true)
        let secondary = CaptureDestination(assistantUserID: "@linh:test", roomID: "!linh:test", name: "Linh", isPrimary: false)
        let gate = StartGate()
        fixture.initialTarget = primary
        fixture.startGate = gate
        let controller = fixture.controller()

        let startTask = Task { await controller.startOrRevealFromApp() }
        await gate.waitUntilEntered()
        XCTAssertEqual(controller.displayedDestination, primary)
        XCTAssertTrue(controller.selectDestination(secondary))
        XCTAssertEqual(controller.displayedDestination, secondary)

        await gate.release()
        let outcome = await startTask.value
        XCTAssertEqual(outcome, .started)
        XCTAssertEqual(controller.displayedDestination, secondary)
        let stored = try XCTUnwrap(fixture.queue.items(owner: fixture.owner).first)
        XCTAssertEqual(stored.targetAssistantUserID, "@linh:test")
    }

    func testClearForAccountChangeStopsAndFinalizesUnderOriginalOwner() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let controller = fixture.controller()
        let outcome = await controller.startOrRevealFromApp()
        XCTAssertEqual(outcome, .started)
        let activeID = try XCTUnwrap(controller.recordingID)

        fixture.access = .signedOut
        controller.clearForAccountChange()
        XCTAssertEqual(controller.state, .idle)
        XCTAssertNil(controller.attention)

        // Allow background finalization task to encode & enqueue under the original owner.
        for _ in 0..<20 {
            if let item = try fixture.queue.items(owner: fixture.owner).first(where: { $0.id == activeID }),
               item.state == .queued {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let stored = try XCTUnwrap(fixture.queue.items(owner: fixture.owner).first { $0.id == activeID })
        XCTAssertEqual(stored.state, .queued)
        XCTAssertEqual(stored.owner, fixture.owner)
        XCTAssertTrue(fixture.queued.isEmpty, "invalidated session must not trigger delivery on the new state")
        XCTAssertEqual(fixture.activity.cancelled, [activeID])
    }

    func testCancelSurfacesFailureWhenBothTombstoneAndDeleteFail() async throws {
        struct SimulatedFullDiskError: Error {}
        struct SimulatedDeleteError: Error {}
        let root = captureTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = CaptureQueue.Owner(account: ShareAccount(userID: "@owner:test", generation: UUID()),
                                       deviceID: "TEST-DEVICE")
        var failMetaWrites = false
        let queue = CaptureQueue(root: root, removeItem: { _ in throw SimulatedDeleteError() }, writeMetadata: { data, url in
            if failMetaWrites { throw SimulatedFullDiskError() }
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        })
        let activity = FakeActivity()
        var haptics: [CaptureController.HapticEvent] = []
        let controller = CaptureController(queue: queue, activity: activity, access: { .ready(owner) },
                                           microphoneStatus: { .allowed },
                                           haptic: { haptics.append($0) },
                                           makeRecording: { url, _, _ in FakeRecorder(url: url, frames: 48_000) })

        let outcome = await controller.startOrRevealFromApp()
        XCTAssertEqual(outcome, .started)
        let activeID = try XCTUnwrap(controller.recordingID)

        failMetaWrites = true
        await controller.cancel(captureID: activeID)
        guard case let .completed(capture, phase) = controller.state else {
            return XCTFail("Expected .completed(.failed) when both tombstone and deletion fail, got \(controller.state)")
        }
        XCTAssertEqual(capture.id, activeID)
        XCTAssertEqual(phase, .failed)
        XCTAssertTrue(controller.completedHasLocalCopy)
        XCTAssertFalse(haptics.contains(.cancelled))
    }

    func testIntentPrecheckAndInFlightOwnerTrackLifecycleStates() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let gate = StartGate()
        fixture.startGate = gate
        let controller = fixture.controller()

        // .idle -> .start
        XCTAssertEqual(controller.intentPrecheck, .start)
        XCTAssertNil(controller.inFlightCaptureOwner)

        // .starting -> .ignore
        let startTask = Task { await controller.toggle(source: .control) }
        await gate.waitUntilEntered()
        XCTAssertEqual(controller.intentPrecheck, .ignore)
        XCTAssertEqual(controller.inFlightCaptureOwner, fixture.owner)

        // .recording -> .stop
        await gate.release()
        let outcome = await startTask.value
        XCTAssertEqual(outcome, .started)
        XCTAssertEqual(controller.intentPrecheck, .stop)
        XCTAssertEqual(controller.inFlightCaptureOwner, fixture.owner)

        // .saving (during local Opus finalization) -> .ignore
        let stopGate = StartGate()
        fixture.recorder?.stopGate = stopGate
        let id = try XCTUnwrap(controller.recordingID)
        let stopTask = Task { await controller.stopAndSend(captureID: id, trigger: .actionButton) }
        await stopGate.waitUntilEntered()
        await controller.intakeAccepted(captureID: id)
        await controller.deliveryHeld(captureID: id)
        XCTAssertTrue(fixture.queued.isEmpty)
        XCTAssertEqual(controller.intentPrecheck, .ignore)
        XCTAssertEqual(controller.inFlightCaptureOwner, fixture.owner)

        // Instant-release Stop UX: once finalized & durably queued, transitions immediately
        // to .completed(.sending) so the user can start another note without waiting on network RTTs.
        await stopGate.release()
        await stopTask.value
        guard case .completed(_, .sending) = controller.state else { return XCTFail("\(controller.state)") }
        XCTAssertEqual(controller.intentPrecheck, .start)
        XCTAssertNil(controller.inFlightCaptureOwner)

        // Late network ACK upgrades .sending -> .sent in place.
        await controller.intakeAccepted(captureID: id)
        guard case .completed(_, .sent) = controller.state else { return XCTFail("\(controller.state)") }
        XCTAssertEqual(controller.intentPrecheck, .start)
        XCTAssertNil(controller.inFlightCaptureOwner)
    }

    // MARK: Delivery status after stop (Action Button incident)

    /// The 8 s window closes as "still sending" (never "offline"), keeps the
    /// Live Activity open, and a late network ACK settles both exactly once.
    func testEightSecondWindowNeverInfersOfflineAndShowsLateAcknowledgement() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let sending = expectation(description: "Window closes while delivery is still running")
        fixture.activity.didUpdate = { if $0 == .sending { sending.fulfill() } }
        let controller = fixture.controller(sleep: Self.immediateFeedbackWindow)
        await controller.toggle(source: .control)
        let id = try XCTUnwrap(controller.recordingID)
        await controller.stopAndSend(captureID: id, trigger: .actionButton)
        await fulfillment(of: [sending], timeout: 5)

        guard case .completed(_, .sending) = controller.state else { return XCTFail("\(controller.state)") }
        XCTAssertTrue(controller.completedHasLocalCopy)
        XCTAssertEqual(fixture.queued, [id])
        XCTAssertEqual(fixture.activity.phases, [.recording, .saving, .sending])
        XCTAssertTrue(fixture.activity.ended.isEmpty, "the activity stays open for a late acknowledgement")
        XCTAssertFalse(fixture.activity.phases.contains(.savedOnPhone))

        // A new session learns this cold-launch recording's outcome from its manifest.
        try fixture.queue.updateDelivery(id: id, owner: fixture.owner) { $0.state = .intakeAccepted }
        await controller.refreshDeliveryFeedback(owner: fixture.owner)
        guard case .completed(_, .sent) = controller.state else { return XCTFail("\(controller.state)") }
        XCTAssertEqual(fixture.activity.ended, [.sent])

        // A duplicate acknowledgement (relaunched work, second pass) changes nothing.
        await controller.intakeAccepted(captureID: id)
        XCTAssertEqual(fixture.activity.phases, [.recording, .saving, .sending, .sent])
    }

    func testHoldFoundAtTheEightSecondWindowNeedsActionAndKeepsTheRecording() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let ended = expectation(description: "Held capture ends its activity as needing action")
        fixture.activity.didEnd = { ended.fulfill() }
        // Delivery's first pass holds the capture before the window closes.
        let controller = fixture.controller(sleep: Self.immediateFeedbackWindow, didQueue: { [unowned fixture] in
            guard let id = fixture.queued.last else { return }
            _ = try? fixture.queue.updateDelivery(id: id, owner: fixture.owner) {
                $0.lastError = "transcriptionConsentRequired"
            }
        })
        await controller.toggle(source: .control)
        let id = try XCTUnwrap(controller.recordingID)
        await controller.stopAndSend(captureID: id, trigger: .actionButton)
        await fulfillment(of: [ended], timeout: 5)

        guard case .completed(_, .needsAction) = controller.state else { return XCTFail("\(controller.state)") }
        XCTAssertTrue(controller.completedHasLocalCopy)
        XCTAssertEqual(fixture.activity.ended, [.needsAction])
        let held = try XCTUnwrap(fixture.queue.items(owner: fixture.owner).first)
        XCTAssertTrue(held.isHeld)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try fixture.queue.files(id: id, owner: fixture.owner).ogg.path))

        // Granting consent elsewhere and retrying later upgrades the completion in place.
        await controller.intakeAccepted(captureID: id)
        guard case .completed(_, .sent) = controller.state else { return XCTFail("\(controller.state)") }
        XCTAssertEqual(fixture.activity.ended, [.needsAction], "an ended activity is never updated again")
    }

    func testDeliveryHoldBeforeTheWindowCompletesAtOnceAsNeedsAction() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let controller = fixture.controller()
        await controller.toggle(source: .control)
        let id = try XCTUnwrap(controller.recordingID)
        await controller.stopAndSend(captureID: id, trigger: .actionButton)
        guard case .completed(_, .sending) = controller.state else { return XCTFail("\(controller.state)") }
        try fixture.queue.updateDelivery(id: id, owner: fixture.owner) { $0.lastError = "roomChanged" }

        await controller.deliveryHeld(captureID: id)
        await controller.deliveryHeld(captureID: id)
        guard case .completed(_, .needsAction) = controller.state else { return XCTFail("\(controller.state)") }
        XCTAssertEqual(fixture.activity.phases, [.recording, .saving, .sending, .needsAction])
    }

    // MARK: Instant-release Stop UX (`REQ-VOICE-CAPTURE-STREAMLINE-01` Wave V2a)

    func testInstantReleaseStopUXNeverBlocksOnNetworkRTTsAndAllowsImmediateFollowUpRecording() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        // Prove Stop never sleeps on any feedback window: failing sleep if called for <= 10s.
        actor SleepProbe {
            var sleptShort = false
            func markShort() { sleptShort = true }
        }
        let probe = SleepProbe()
        let controller = fixture.controller(sleep: { duration in
            if duration <= .seconds(10) {
                await probe.markShort()
            }
            try await Task.sleep(for: .seconds(3_600))
        })

        let started = await controller.startOrRevealFromApp()
        XCTAssertEqual(started, .started)
        let firstID = try XCTUnwrap(controller.recordingID)

        await controller.stopAndSend(captureID: firstID, trigger: .inAppOverlay)
        let feedbackWindowSlept = await probe.sleptShort
        XCTAssertFalse(feedbackWindowSlept, "Instant-release stop must never block on a multi-second feedback window")
        guard case let .completed(capture, .sending) = controller.state else {
            return XCTFail("Expected immediate .completed(.sending), got \(controller.state)")
        }
        XCTAssertEqual(capture.id, firstID)
        XCTAssertTrue(controller.completedHasLocalCopy)
        XCTAssertNil(controller.inFlightCaptureOwner)
        XCTAssertEqual(controller.intentPrecheck, .start)
        XCTAssertEqual(fixture.queued, [firstID])
        XCTAssertEqual(try fixture.queue.items(owner: fixture.owner).map(\.state), [.queued])

        // User can start another recording immediately without waiting for the first note's network ACK.
        let secondStart = await controller.startOrRevealFromApp()
        XCTAssertEqual(secondStart, .started)
        let secondID = try XCTUnwrap(controller.recordingID)
        XCTAssertNotEqual(firstID, secondID)
        await controller.stopAndSend(captureID: secondID, trigger: .inAppOverlay)
        await controller.intakeAccepted(captureID: secondID)
        guard case let .completed(secondCapture, .sent) = controller.state else {
            return XCTFail("Expected .completed(.sent), got \(controller.state)")
        }
        XCTAssertEqual(secondCapture.id, secondID)
        XCTAssertEqual(fixture.queued, [firstID, secondID])
    }

    func testLateAcknowledgementAfterANewCaptureOnlySettlesItsOwnActivity() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let sending = expectation(description: "First capture is still sending")
        fixture.activity.didUpdate = { if $0 == .sending { sending.fulfill() } }
        let controller = fixture.controller(sleep: Self.immediateFeedbackWindow)
        await controller.toggle(source: .control)
        let first = try XCTUnwrap(controller.recordingID)
        await controller.stopAndSend(captureID: first, trigger: .actionButton)
        await fulfillment(of: [sending], timeout: 5)

        await controller.toggle(source: .control)
        let second = try XCTUnwrap(controller.recordingID)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(fixture.activity.ended, [.sending], "the older activity closes when a new capture starts")

        await controller.intakeAccepted(captureID: first)
        XCTAssertEqual(controller.recordingID, second, "a late ACK never touches the active capture")
        XCTAssertEqual(fixture.activity.ended, [.sending])
    }

    func testSecondStartReservesBeforeEndingPreviousActivityAndFencesOwnerChange() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let queued = expectation(description: "First capture queued")
        fixture.activity.didUpdate = { if $0 == .sending { queued.fulfill() } }
        let controller = fixture.controller(sleep: Self.immediateFeedbackWindow)
        await controller.toggle(source: .control)
        let first = try XCTUnwrap(controller.recordingID)
        await controller.stopAndSend(captureID: first, trigger: .actionButton)
        await fulfillment(of: [queued], timeout: 5)
        let gate = StartGate()
        fixture.activity.endGate = gate
        let next = Task { await controller.toggle(source: .control) }
        await gate.waitUntilEntered()
        let overlapping = await controller.toggle(source: .control)
        XCTAssertEqual(overlapping, .ignored)
        fixture.access = .signedOut
        controller.clearForAccountChange()
        await gate.release()
        let result = await next.value
        XCTAssertEqual(result, .ignored)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(try fixture.queue.items(owner: fixture.owner).map(\.id), [first])
        XCTAssertEqual(fixture.activity.phases.filter { $0 == .recording }.count, 1)
    }

    private static let immediateFeedbackWindow: @Sendable (Duration) async throws -> Void = { duration in
        if duration > .seconds(8) { try await Task.sleep(for: duration) }
    }

    @MainActor
    private final class Fixture {
        let root = captureTestDirectory()
        let owner = CaptureQueue.Owner(account: ShareAccount(userID: "@owner:test", generation: UUID()),
                                       deviceID: "TEST-DEVICE")
        let activity = FakeActivity()
        lazy var queue = CaptureQueue(root: root)
        lazy var access = CaptureController.Access.ready(owner)
        var microphoneStatus = CaptureController.MicrophoneStatus.allowed
        var initialTarget: CaptureDestination?
        var monotonicNow = ContinuousClock.now
        var frames = 48_000
        var queued: [UUID] = []
        var unavailable: [CaptureController.StartUnavailable] = []
        var haptics: [CaptureController.HapticEvent] = []
        var recorder: FakeRecorder?
        var systemStop: (@MainActor (StopTrigger) -> Void)?
        var startGate: StartGate?

        func advanceMonotonic(by duration: Duration) {
            monotonicNow = monotonicNow.advanced(by: duration)
        }

        func controller(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                        didQueue: @escaping () -> Void = {}) -> CaptureController {
            CaptureController(queue: queue, activity: activity, access: { [unowned self] in self.access },
                              initialTarget: { [unowned self] in self.initialTarget },
                              onUnavailable: { [unowned self] in self.unavailable.append($0) },
                              onQueued: { [unowned self] id, _ in self.queued.append(id); didQueue() },
                              microphoneStatus: { [unowned self] in self.microphoneStatus },
                              nowMonotonic: { [unowned self] in self.monotonicNow },
                              sleep: sleep,
                              haptic: { [unowned self] in self.haptics.append($0) },
                              makeRecording: { [unowned self] url, _, stop in
                self.systemStop = stop
                let recorder = FakeRecorder(url: url, frames: self.frames, startGate: self.startGate)
                self.recorder = recorder
                return recorder
            })
        }

        func clean() { try? FileManager.default.removeItem(at: root) }
    }
}

@MainActor
private final class FakeActivity: CaptureActivityDriving {
    struct StartFailure: Error {}

    var isEnabled = true
    var failStart = false
    var phases: [CaptureActivityState.Phase] = []
    var cancelled: [UUID] = []
    var endGate: StartGate?
    var didEnd: (() -> Void)?
    var didUpdate: ((CaptureActivityState.Phase) -> Void)?
    var ended: [CaptureActivityState.Phase] = []
    var onDismissed: (@MainActor () -> Void)?
    func start(_ state: CaptureActivityState, onDismissed: @escaping @MainActor () -> Void) throws {
        if failStart { throw StartFailure() }
        self.onDismissed = onDismissed
        phases.append(state.phase)
    }
    func update(_ state: CaptureActivityState) async {
        phases.append(state.phase)
        didUpdate?(state.phase)
    }
    func end(_ state: CaptureActivityState) async {
        phases.append(state.phase)
        ended.append(state.phase)
        await endGate?.enterAndWait()
        didEnd?()
    }
    func cancel(_ captureID: UUID) async {
        cancelled.append(captureID)
    }
}

@MainActor
private final class FakeRecorder: CaptureRecording {
    let url: URL
    let frames: Int
    let startGate: StartGate?
    var stopGate: StartGate?
    var stops = 0
    var cancels = 0
    var onLevel: (@MainActor (Double) -> Void)?

    init(url: URL, frames: Int, startGate: StartGate? = nil, stopGate: StartGate? = nil) {
        self.url = url
        self.frames = frames
        self.startGate = startGate
        self.stopGate = stopGate
    }

    func start() async -> CaptureRecordingStart {
        if let startGate { await startGate.enterAndWait() }
        do {
            try writeCaptureCAF(to: url, frames: frames)
            return .recording
        } catch { return .failed }
    }

    func stop() async -> CaptureRecordingResult {
        stops += 1
        if let stopGate { await stopGate.enterAndWait() }
        await Task.yield()
        do {
            let metadata = try VoiceNoteAudio.finishStreaming(source: url,
                                                               maximumMilliseconds: VoiceCaptureFormat.maximumMilliseconds,
                                                               output: url.deletingPathExtension().appendingPathExtension("ogg"))
            return .encoded(metadata)
        } catch VoiceNoteAudioError.tooShort {
            return .tooShort
        } catch {
            return .failed
        }
    }

    func cancel() {
        cancels += 1
    }
}

private actor StartGate {
    private var entered = false
    private var entryWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    private var released = false

    func enterAndWait() async {
        entered = true
        entryWaiter?.resume()
        entryWaiter = nil
        if released { return }
        await withCheckedContinuation { releaseWaiter = $0 }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { entryWaiter = $0 }
    }

    func release() {
        released = true
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}

private actor CutoffClock {
    private var sleeper: CheckedContinuation<Void, Never>?
    private var waiter: CheckedContinuation<Duration, Never>?
    private var delay: Duration?

    func sleep(_ duration: Duration) async throws {
        if duration <= .seconds(8) {
            try await Task.sleep(for: duration)
            return
        }
        await withCheckedContinuation { continuation in
            if let waiter {
                self.waiter = nil
                waiter.resume(returning: duration)
                continuation.resume()
            } else {
                delay = duration
                sleeper = continuation
            }
        }
    }

    func fireWhenScheduled() async -> Duration {
        if let delay, let sleeper {
            self.delay = nil
            self.sleeper = nil
            sleeper.resume()
            return delay
        }
        return await withCheckedContinuation { waiter = $0 }
    }
}
