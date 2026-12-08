import AtumChat
import AtumNativeAPI
import CryptoKit
@testable import AtumMobile
import UIKit
import XCTest

@MainActor
final class CaptureLifecycleTests: XCTestCase {
    private let owner = CaptureQueue.Owner(account: ShareAccount(userID: "@owner:test", generation: UUID()),
                                           deviceID: "WAVE5A-TEST")
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testBackgroundCompletionStaysHiddenOnReturn() async {
        let capture = CaptureController.Capture(id: UUID(), owner: owner, startedAt: start)
        var overlay = CaptureOverlayPresentation()
        overlay.update(.recording(capture), isBackground: true)
        XCTAssertNil(overlay.presentedID)
        overlay.update(.completed(capture, .savedOnPhone), isBackground: true)
        XCTAssertNil(overlay.presentedID)
        overlay.update(.completed(capture, .savedOnPhone), isBackground: false)
        XCTAssertNil(overlay.presentedID)
    }

    func testForegroundCompletionStaysPresentedUntilFinished() async {
        let capture = CaptureController.Capture(id: UUID(), owner: owner, startedAt: start)
        var overlay = CaptureOverlayPresentation()
        overlay.update(.starting(capture), isBackground: false)
        XCTAssertEqual(overlay.presentedID, capture.id)
        overlay.update(.recording(capture), isBackground: false)
        XCTAssertEqual(overlay.presentedID, capture.id)
        overlay.update(.saving(capture), isBackground: false)
        XCTAssertEqual(overlay.presentedID, capture.id)
        overlay.update(.completed(capture, .sent), isBackground: false)
        XCTAssertEqual(overlay.presentedID, capture.id)
        overlay.end()
        XCTAssertNil(overlay.presentedID)
        overlay.update(.completed(capture, .sent), isBackground: false)
        XCTAssertNil(overlay.presentedID)
    }

    func testOverlayPresentsFromStartingAndClearsOnCancel() async {
        let capture = CaptureController.Capture(id: UUID(), owner: owner, startedAt: start)
        XCTAssertEqual(VoiceCaptureOverlay.Phase(.starting(capture)), .starting(captureID: capture.id))
        XCTAssertNil(VoiceCaptureOverlay.Phase(.idle))

        var overlay = CaptureOverlayPresentation()
        overlay.update(.starting(capture), isBackground: false)
        XCTAssertEqual(overlay.presentedID, capture.id)
        overlay.update(.idle, isBackground: false)
        XCTAssertNil(overlay.presentedID)
    }

    func testOverlayPresentsInPlaceAttentionAndTransitionsIntoCapture() async {
        let attention = CaptureController.Attention(reason: .needsSetup, source: .inApp)
        let capture = CaptureController.Capture(id: UUID(), owner: owner, startedAt: start)
        var overlay = CaptureOverlayPresentation()

        // While backgrounded, attention waits until the scene is foreground.
        overlay.update(.idle, attention: attention, isBackground: true)
        XCTAssertNil(overlay.presentedID)
        overlay.update(.idle, attention: attention, isBackground: false)
        XCTAssertEqual(overlay.target, .attention(attention.id))

        // Completing in-place setup transitions directly into capture in the same window.
        overlay.update(.starting(capture), attention: nil, isBackground: false)
        XCTAssertEqual(overlay.target, .capture(capture.id))
        XCTAssertTrue(overlay.isPresented)

        // Actionable finished errors stay presented without auto-dismissing; sent/saved/tooShort auto-dismiss.
        XCTAssertTrue(VoiceCaptureOverlay.Phase.finished(.sent).autoDismisses)
        XCTAssertTrue(VoiceCaptureOverlay.Phase.finished(.savedOnPhone, hasLocalCopy: true).autoDismisses)
        XCTAssertTrue(VoiceCaptureOverlay.Phase.finished(.tooShort).autoDismisses)
        XCTAssertFalse(VoiceCaptureOverlay.Phase.finished(.failed, hasLocalCopy: false).autoDismisses)
        XCTAssertFalse(VoiceCaptureOverlay.Phase.finished(.micBusy, hasLocalCopy: false).autoDismisses)
    }

    func testBackgroundingDuringSavingOrCompletionEndsPresentation() async {
        let capture = CaptureController.Capture(id: UUID(), owner: owner, startedAt: start)
        for state in [CaptureController.State.saving(capture), .completed(capture, .sent)] {
            var overlay = CaptureOverlayPresentation()
            overlay.update(.recording(capture), isBackground: false)
            overlay.update(state, isBackground: false)
            XCTAssertEqual(overlay.presentedID, capture.id)
            overlay.update(state, isBackground: true)
            XCTAssertNil(overlay.presentedID)
            // Completion may only be observed after returning to the app.
            overlay.update(.completed(capture, .sent), isBackground: false)
            XCTAssertNil(overlay.presentedID)
        }
    }

    func testColdLaunchSetupRequestRoutesOnce() async {
        let router = Router()
        router.presentCaptureSetup(request: 0)
        XCTAssertFalse(router.isAccountPresented)
        let requestBeforeMount: UInt64 = 1
        router.presentCaptureSetup(request: requestBeforeMount)
        XCTAssertTrue(router.isAccountPresented)
        XCTAssertEqual(router.settingsRoute, .init(section: .notifications, row: .voiceCapture))
        XCTAssertEqual(router.settingsRouteGeneration, 1)
        router.dismissAccount()
        router.presentCaptureSetup(request: requestBeforeMount)
        XCTAssertFalse(router.isAccountPresented)
        XCTAssertEqual(router.settingsRouteGeneration, 1)
        router.presentCaptureSetup(request: 2)
        XCTAssertTrue(router.isAccountPresented)
        XCTAssertEqual(router.settingsRouteGeneration, 2)
    }

    func testSignOutRoomCacheClearIsScopedToInstallationGeneration() async throws {
        let suite = "CaptureLifecycleTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let outgoingGeneration = owner.account.generation
        let otherGeneration = UUID()
        let outgoingKey = "capture.room." + WidgetSnapshot.generation(for: outgoingGeneration)
        let otherKey = CaptureRegistrationCache.key(for: otherGeneration)
        defaults.set("!outgoing:test", forKey: outgoingKey)
        defaults.set("!other:test", forKey: otherKey)

        CaptureRegistrationCache.clear(generation: outgoingGeneration, defaults: defaults)

        XCTAssertNil(defaults.object(forKey: outgoingKey))
        XCTAssertEqual(defaults.string(forKey: otherKey), "!other:test")
    }

    func testPrimaryAssistantCacheIsScopedToInstallationGeneration() throws {
        let suite = "CaptureLifecycleTests.Primary." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let genA = owner.account.generation
        let genB = UUID()
        let destA = CaptureDestination(assistantUserID: "@atum:test", roomID: "!atum:test",
                                       name: "Atum", isPrimary: true)
        let destB = CaptureDestination(assistantUserID: "@nova:test", roomID: "!nova:test",
                                       name: "Nova", isPrimary: true)

        CapturePrimaryAssistantCache.save(destA, generation: genA, defaults: defaults)
        CapturePrimaryAssistantCache.save(destB, generation: genB, defaults: defaults)
        XCTAssertEqual(CapturePrimaryAssistantCache.load(generation: genA, defaults: defaults), destA)
        XCTAssertEqual(CapturePrimaryAssistantCache.load(generation: genB, defaults: defaults), destB)

        CapturePrimaryAssistantCache.clear(generation: genA, defaults: defaults)
        XCTAssertNil(CapturePrimaryAssistantCache.load(generation: genA, defaults: defaults))
        XCTAssertEqual(CapturePrimaryAssistantCache.load(generation: genB, defaults: defaults), destB)
    }

    func testQueuedNotificationStopCallsCancelEndpointOnce() async throws {
        let id = UUID()
        let parsed = try XCTUnwrap(CaptureNotificationStop.captureID(
            category: "capture.queued", userInfo: ["capture_id": id.uuidString.lowercased()]))
        XCTAssertNil(CaptureNotificationStop.captureID(category: "message", userInfo: ["capture_id": id.uuidString]))
        XCTAssertNil(CaptureNotificationStop.captureID(category: "capture.queued", userInfo: ["capture_id": "not a UUID"]))

        var requests = [URLRequest]()
        let intake = CaptureIntakeClient(isCurrent: { true },
                                         binding: { .init(accountBearer: "synthetic", matrixBearer: "synthetic") },
                                         transport: { request in
            requests.append(request)
            await Task.yield()
            return (Data(#"{"state":"cancelled"}"#.utf8), 200)
        })
        let stop = CaptureNotificationStop()
        let cancel: @MainActor (UUID) async throws -> Void = { captureID in
            _ = try await intake.cancel(captureID: captureID)
        }
        let first = Task { try await stop.perform(parsed, cancel: cancel) }
        let duplicate = Task { try await stop.perform(parsed, cancel: cancel) }
        try await first.value
        try await duplicate.value
        try await stop.perform(parsed, cancel: cancel)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.httpMethod, "POST")
        XCTAssertEqual(requests.first?.url?.path, "/api/matrix/v1/captures/\(id.uuidString.lowercased())/cancel")
    }

    func testQueuedNotificationStopCanRetryAfterTransientFailure() async throws {
        let id = UUID()
        let stop = CaptureNotificationStop()
        var attempts = 0
        let cancel: @MainActor (UUID) async throws -> Void = { captureID in
            XCTAssertEqual(captureID, id)
            attempts += 1
            if attempts == 1 { throw URLError(.notConnectedToInternet) }
        }

        do {
            try await stop.perform(id, cancel: cancel)
            XCTFail("Expected the cancel error to propagate")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }

        try await stop.perform(id, cancel: cancel)
        try await stop.perform(id, cancel: cancel)
        XCTAssertEqual(attempts, 2)
    }

    func testDeleteHeldRemovesUnrecoverableAndItsSidecars() async throws {
        let root = scratchRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let staging = CaptureQueue(root: root)
        let source = try staging.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt, source: .control)
        try Data("unreadable CAF".utf8).write(to: source)
        let queue = CaptureQueue(root: root)
        try await queue.recover()
        XCTAssertEqual(try queue.items(owner: owner).first?.state, .unrecoverable)
        let paths = try queue.files(id: id, owner: owner)
        try Data().write(to: paths.directory.appendingPathComponent("delivery.json"))
        let scope = SHA256.hash(data: Data(owner.account.userID.utf8)).map { String(format: "%02x", $0) }.joined()
        let status = root.appendingPathComponent("Status/\(scope)/device-scope")
        try FileManager.default.createDirectory(at: status, withIntermediateDirectories: true)
        let record = status.appendingPathComponent(id.uuidString.lowercased() + ".json")
        let cursor = status.appendingPathComponent("status-cursor.json")
        try Data().write(to: record)
        try Data("42".utf8).write(to: cursor)
        try queue.deleteHeld(id: id, owner: owner)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.directory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.path))
        XCTAssertEqual(try Data(contentsOf: cursor), Data("42".utf8))
    }

    func testDeleteHeldRemovesMediaTooLargeAndRoomChangedOnlyForItsOwner() async throws {
        let root = scratchRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let other = CaptureQueue.Owner(account: .init(userID: owner.account.userID, generation: UUID()),
                                       deviceID: owner.deviceID)
        for (state, error) in [(CaptureQueue.State.uploading, "mediaTooLarge"), (.sent, "roomChanged")] {
            let id = try queued(in: queue)
            try queue.updateDelivery(id: id, owner: owner) { $0.state = state; $0.lastError = error }
            XCTAssertThrowsError(try queue.deleteHeld(id: id, owner: other))
            try queue.deleteHeld(id: id, owner: owner)
        }
        XCTAssertTrue(try queue.items(owner: owner).isEmpty)
    }

    func testDeleteHeldRejectsOrdinaryQueuedItem() async throws {
        let root = scratchRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = try queued(in: queue)
        XCTAssertThrowsError(try queue.deleteHeld(id: id, owner: owner))
        XCTAssertEqual(try queue.items(owner: owner).first?.state, .queued)
    }

    func testActivityStaleDateUsesWarningThresholdOnlyForRecording() async {
        let id = UUID()
        let recording = CaptureActivityState(captureID: id, startedAt: start, endsAt: start + 1_800, phase: .recording)
        let saving = CaptureActivityState(captureID: id, startedAt: start, endsAt: start + 1_800, phase: .saving)
        XCTAssertEqual(recording.staleDate, start + 1_770)
        XCTAssertNil(saving.staleDate)
    }

    func testForegroundContinuationPolicyNeverPromptsUnlockOnLockedStartOrAttention() {
        let cases: [(VoiceCaptureToggleOutcome, Bool, Bool, Bool)] = [
            // .started: foreground only when unlocked AND mode allows foreground
            (.started, true, true, true),
            (.started, false, true, false),
            (.started, true, false, false),
            (.started, false, false, false),
            // .needsAttention: also requires unlocked AND mode allows foreground (never prompt Face ID while locked)
            (.needsAttention, true, true, true),
            (.needsAttention, false, true, false),
            (.needsAttention, true, false, false),
            (.needsAttention, false, false, false),
            // .stopped & .ignored: never continue in foreground
            (.stopped, true, true, false),
            (.stopped, false, true, false),
            (.stopped, true, false, false),
            (.stopped, false, false, false),
            (.ignored, true, true, false),
            (.ignored, false, true, false),
            (.ignored, true, false, false),
            (.ignored, false, false, false),
        ]
        for (outcome, unlocked, canContinue, expected) in cases {
            XCTAssertEqual(
                VoiceCaptureForegroundPolicy.shouldContinueInForeground(
                    outcome: outcome,
                    isUnlocked: unlocked,
                    canContinueInForeground: canContinue
                ),
                expected,
                "outcome=\(outcome) unlocked=\(unlocked) canContinue=\(canContinue)"
            )
        }
    }

    func testDeviceLockStateImmediatelyLocksOnProtectedDataWillBecomeUnavailableBeforeKeyDiscard() {
        let center = NotificationCenter()
        var protectedDataAvailable = true
        let lockState = CaptureDeviceLockState(
            notificationCenter: center,
            isProtectedDataAvailable: { protectedDataAvailable }
        )
        lockState.startObserving()
        XCTAssertTrue(lockState.isUnlocked)
        XCTAssertFalse(lockState.isLocking)
        XCTAssertFalse(lockState.isProtectedDataUnavailableOrLocking)

        // Lock button pressed: protectedDataWillBecomeUnavailable fires ~10s BEFORE
        // UIApplication.isProtectedDataAvailable turns false. Gate must lock immediately.
        center.post(name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
        XCTAssertTrue(protectedDataAvailable)
        XCTAssertTrue(lockState.isLocking)
        XCTAssertTrue(lockState.isProtectedDataUnavailableOrLocking)
        XCTAssertFalse(lockState.isUnlocked)
        XCTAssertFalse(VoiceCaptureForegroundPolicy.shouldContinueInForeground(
            outcome: .started,
            isUnlocked: lockState.isUnlocked,
            canContinueInForeground: true
        ))
        XCTAssertFalse(VoiceCaptureForegroundPolicy.shouldContinueInForeground(
            outcome: .needsAttention,
            isUnlocked: lockState.isUnlocked,
            canContinueInForeground: true
        ))

        // Keys discarded ~10s later: remains locked.
        protectedDataAvailable = false
        XCTAssertFalse(lockState.isUnlocked)

        // Device unlocked: protectedDataDidBecomeAvailable clears locking state.
        protectedDataAvailable = true
        center.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        XCTAssertFalse(lockState.isLocking)
        XCTAssertFalse(lockState.isProtectedDataUnavailableOrLocking)
        XCTAssertTrue(lockState.isUnlocked)
        XCTAssertTrue(VoiceCaptureForegroundPolicy.shouldContinueInForeground(
            outcome: .started,
            isUnlocked: lockState.isUnlocked,
            canContinueInForeground: true
        ))
        XCTAssertTrue(VoiceCaptureForegroundPolicy.shouldContinueInForeground(
            outcome: .needsAttention,
            isUnlocked: lockState.isUnlocked,
            canContinueInForeground: true
        ))

        // Cold initialization while already locked starts locked and unlocks on notification.
        protectedDataAvailable = false
        let coldLocked = CaptureDeviceLockState(
            notificationCenter: center,
            isProtectedDataAvailable: { protectedDataAvailable }
        )
        coldLocked.startObserving()
        XCTAssertTrue(coldLocked.isLocking)
        XCTAssertFalse(coldLocked.isUnlocked)
        protectedDataAvailable = true
        center.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        XCTAssertTrue(coldLocked.isUnlocked)
    }

    func testCompactStopURLAcceptsOnlyAnExactCaptureID() async {
        let id = UUID()
        let prefix = "atum-capture://stop?id="
        XCTAssertEqual(CaptureStopURL.captureID(from: URL(string: prefix + id.uuidString)!), id)
        for url in [prefix + id.uuidString + "&extra=1", prefix + id.uuidString + "#fragment", "atum-capture://stop"] {
            XCTAssertNil(CaptureStopURL.captureID(from: URL(string: url)!))
        }
    }

    private func scratchRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func queued(in queue: CaptureQueue) throws -> UUID {
        let id = UUID()
        let file = try queue.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt, source: .inApp)
        try Data([0]).write(to: file.deletingLastPathComponent().appendingPathComponent("capture.ogg"))
        try queue.markEncoding(id)
        let metadata = try XCTUnwrap(VoiceNoteMetadata(duration: 600, waveform: [5]))
        try queue.enqueue(id, metadata: metadata)
        return id
    }
}
