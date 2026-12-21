import AtumChat
@testable import AtumExtensionCore
@testable import AtumNativeAPI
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
        for quietPhase in [CaptureActivityState.Phase.sent, .savedOnPhone, .sending, .tooShort] {
            var overlay = CaptureOverlayPresentation()
            overlay.update(.recording(capture), isBackground: true)
            XCTAssertNil(overlay.presentedID)
            overlay.update(.completed(capture, quietPhase), isBackground: true)
            XCTAssertNil(overlay.presentedID)
            overlay.update(.completed(capture, quietPhase), isBackground: false)
            XCTAssertNil(overlay.presentedID, "quiet phase \(quietPhase) must not pop up retroactively")
        }
    }

    func testBackgroundFailureAndMicBusyPresentOnForegroundUntilDismissed() async {
        for failurePhase in [CaptureActivityState.Phase.failed, .micBusy, .needsAction] {
            let capture = CaptureController.Capture(id: UUID(), owner: owner, startedAt: start)
            var overlay = CaptureOverlayPresentation()

            // Start fails in background before the app enters foreground.
            overlay.update(.starting(capture), isBackground: true)
            XCTAssertNil(overlay.presentedID)
            overlay.update(.completed(capture, failurePhase), isBackground: true)
            XCTAssertNil(overlay.presentedID)

            // Returning to foreground must surface the actionable error screen.
            overlay.update(.completed(capture, failurePhase), isBackground: false)
            XCTAssertEqual(overlay.target, .capture(capture.id), "phase \(failurePhase) must present on foreground")

            // Backgrounding without dismissing hides the window, then foreground restores it.
            overlay.update(.completed(capture, failurePhase), isBackground: true)
            XCTAssertNil(overlay.presentedID)
            overlay.update(.completed(capture, failurePhase), isBackground: false)
            XCTAssertEqual(overlay.target, .capture(capture.id))

            // Explicit user dismissal suppresses re-presentation across updates and background/foreground cycles.
            overlay.end()
            XCTAssertNil(overlay.presentedID)
            overlay.update(.completed(capture, failurePhase), isBackground: false)
            XCTAssertNil(overlay.presentedID)
            overlay.update(.completed(capture, failurePhase), isBackground: true)
            overlay.update(.completed(capture, failurePhase), isBackground: false)
            XCTAssertNil(overlay.presentedID)

            // A subsequent new capture clears dismissal and can present again if it fails.
            let nextCapture = CaptureController.Capture(id: UUID(), owner: owner, startedAt: start)
            overlay.update(.completed(nextCapture, failurePhase), isBackground: true)
            overlay.update(.completed(nextCapture, failurePhase), isBackground: false)
            XCTAssertEqual(overlay.target, .capture(nextCapture.id))
        }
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
        XCTAssertFalse(VoiceCaptureOverlay.Phase.finished(.sent).autoDismisses)
        XCTAssertFalse(VoiceCaptureOverlay.Phase.finished(.savedOnPhone, hasLocalCopy: true).autoDismisses)
        XCTAssertTrue(VoiceCaptureOverlay.Phase.finished(.tooShort).autoDismisses)
        XCTAssertFalse(VoiceCaptureOverlay.Phase.finished(.sending, hasLocalCopy: true).autoDismisses)
        XCTAssertFalse(VoiceCaptureOverlay.Phase.finished(.needsAction, hasLocalCopy: true).autoDismisses,
                       "a held recording keeps its fix on screen")
        XCTAssertFalse(VoiceCaptureOverlay.Phase.finished(.failed, hasLocalCopy: false).autoDismisses)
        XCTAssertFalse(VoiceCaptureOverlay.Phase.finished(.micBusy, hasLocalCopy: false).autoDismisses)
    }

    // MARK: Visual status after Stop (REQ-VOICE-CAPTURE-VISUAL-STATUS-UX-01)

    private typealias Status = VoiceCaptureStatusPresentation

    private func status(_ phase: VoiceCaptureOverlay.Phase, copy: CaptureCopy, agent: String? = "Raymond",
                        fraction: Double? = nil, chat: Bool = true, voiceCapture: Bool = true,
                        retry: Bool = true) -> Status? {
        Status.make(phase, copy: copy, agent: agent, uploadFraction: fraction, locale: "en",
                    canOpenChat: chat, canOpenVoiceCapture: voiceCapture, canRetry: retry)
    }

    func testStatusIsAVisualProgressNotATextWallWhileSaving() throws {
        let copy = CaptureCopy(design: try LiveDesign())
        XCTAssertNil(status(.starting(captureID: UUID()), copy: copy))
        XCTAssertNil(status(.recording(captureID: UUID(), startedAt: start), copy: copy))

        let saving = try XCTUnwrap(status(.saving(captureID: UUID()), copy: copy))
        XCTAssertEqual(saving.ring, .sweep)
        XCTAssertEqual(saving.tone, .quiet)
        XCTAssertEqual(saving.steps, [.active, .upcoming, .upcoming])
        XCTAssertEqual(saving.title, copy.saving)
        XCTAssertNil(saving.detail)
        XCTAssertNil(saving.primary)
        XCTAssertNil(saving.dismiss, "saving offers no buttons")
    }

    func testSendingIsALiveRingWithOneCalmDone() throws {
        let copy = CaptureCopy(design: try LiveDesign())
        let sending = try XCTUnwrap(status(.finished(.sending, hasLocalCopy: true), copy: copy))
        XCTAssertEqual(sending.ring, .sweep, "unmeasured sending still moves")
        XCTAssertEqual(sending.glyph, .upload)
        XCTAssertEqual(sending.steps, [.done, .active, .upcoming])
        XCTAssertEqual(sending.title, copy.overlaySendingTo("Raymond"))
        XCTAssertNil(sending.detail, "no 'kept on this iPhone' while it is still on its way")
        XCTAssertNotEqual(sending.title, copy.overlayFailedKept)
        XCTAssertNil(sending.primary, "no Open Voice capture during normal sending")
        XCTAssertEqual(sending.dismiss, .done)

        for agent in [nil, ""] as [String?] {
            XCTAssertEqual(status(.finished(.sending), copy: copy, agent: agent)?.title, copy.overlaySending)
        }

        let measured = try XCTUnwrap(status(.finished(.sending), copy: copy, fraction: 0.62))
        XCTAssertEqual(measured.ring, .progress(0.62))
        XCTAssertEqual(measured.detail, Status.percent(0.62, locale: "en"))
        XCTAssertTrue(measured.detail?.contains("62") == true, measured.detail ?? "nil")
        XCTAssertEqual(measured.accessibilitySummary, copy.overlaySendingTo("Raymond") + ", " + (measured.detail ?? ""))
        XCTAssertEqual(measured.announcement, copy.overlaySendingTo("Raymond"), "a passing % is never announced")
        XCTAssertNil(measured.primary)

        // Out of range clamps; not a number is unmeasured.
        XCTAssertEqual(status(.finished(.sending), copy: copy, fraction: 1.7)?.ring, .progress(1))
        XCTAssertEqual(status(.finished(.sending), copy: copy, fraction: -0.2)?.ring, .progress(0))
        XCTAssertEqual(status(.finished(.sending), copy: copy, fraction: .nan)?.ring, .sweep)
        XCTAssertEqual(status(.finished(.sending), copy: copy, fraction: .infinity)?.ring, .sweep)
        // A fraction never leaks into another phase.
        XCTAssertEqual(status(.finished(.sent), copy: copy, fraction: 0.4)?.ring, .full)
        XCTAssertEqual(status(.saving(captureID: UUID()), copy: copy, fraction: 0.4)?.ring, .sweep)
    }

    func testSentOffersTheChatThenDone() throws {
        let copy = CaptureCopy(design: try LiveDesign())
        let sent = try XCTUnwrap(status(.finished(.sent), copy: copy))
        XCTAssertEqual(sent.tone, .ok)
        XCTAssertEqual(sent.ring, .full)
        XCTAssertEqual(sent.glyph, .check)
        XCTAssertEqual(sent.steps, [.done, .done, .done])
        XCTAssertEqual(sent.title, copy.overlaySentTo("Raymond"))
        XCTAssertEqual(sent.detail, copy.overlaySentToDetail("Raymond"))
        XCTAssertEqual(sent.primary, .openChat)
        XCTAssertEqual(sent.dismiss, .done)
        // No chat route (the scripted host): Voice capture instead.
        XCTAssertEqual(status(.finished(.sent), copy: copy, chat: false)?.primary, .openVoiceCapture)
        XCTAssertEqual(status(.finished(.sent), copy: copy, agent: nil)?.primary, .openVoiceCapture)
        XCTAssertNil(status(.finished(.sent), copy: copy, chat: false, voiceCapture: false)?.primary)
        let unnamed = try XCTUnwrap(status(.finished(.sent), copy: copy, agent: nil))
        XCTAssertEqual(unnamed.title, copy.sent)
        XCTAssertEqual(unnamed.detail, copy.sentDetail)
    }

    func testHeldAndSavedStopTheRailOnPausedWithOneTapFix() throws {
        let copy = CaptureCopy(design: try LiveDesign())
        let held = try XCTUnwrap(status(.finished(.needsAction, hasLocalCopy: true), copy: copy))
        XCTAssertEqual(held.tone, .warn)
        XCTAssertEqual(held.ring, .full)
        XCTAssertEqual(held.steps, [.done, .paused, .upcoming])
        XCTAssertEqual(held.title, copy.overlayNeedsAction)
        XCTAssertEqual(held.detail, copy.overlayFailedKept)
        XCTAssertEqual(held.primary, .reviewAndSend)
        XCTAssertEqual(held.dismiss, .dismiss)
        XCTAssertEqual(Status.railLabels(held.steps ?? [], copy: copy),
                       [copy.overlayStepSaved, copy.overlayStepPaused, copy.overlayStepSent])
        XCTAssertEqual(Status.railAccessibilityLabel(held.steps ?? [], copy: copy), copy.overlayStepPaused)

        let saved = try XCTUnwrap(status(.finished(.savedOnPhone, hasLocalCopy: true), copy: copy))
        XCTAssertEqual(saved.glyph, .cloudOff)
        XCTAssertEqual(saved.steps, [.done, .paused, .upcoming])
        XCTAssertEqual(saved.title, copy.savedOnPhone)
        XCTAssertEqual(saved.detail, copy.savedOnPhoneDetail)
        XCTAssertEqual(saved.primary, .openVoiceCapture)
        XCTAssertEqual(saved.dismiss, .dismiss)

        let failedKept = try XCTUnwrap(status(.finished(.failed, hasLocalCopy: true), copy: copy))
        XCTAssertEqual(failedKept.tone, .danger)
        XCTAssertEqual(failedKept.steps, [.done, .paused, .upcoming])
        XCTAssertEqual(failedKept.title, copy.overlayNeedsAction)
        XCTAssertEqual(failedKept.detail, copy.overlayFailedKept)
        XCTAssertEqual(failedKept.primary, .reviewAndSend)
        XCTAssertEqual(status(.finished(.failed, hasLocalCopy: true), copy: copy, voiceCapture: false)?.primary,
                       .retry)
    }

    func testFailuresBeforeSavingHaveNoRail() throws {
        let copy = CaptureCopy(design: try LiveDesign())
        let failed = try XCTUnwrap(status(.finished(.failed, hasLocalCopy: false), copy: copy))
        XCTAssertNil(failed.steps)
        XCTAssertEqual(failed.title, copy.overlayFailedStart)
        XCTAssertNil(failed.detail)
        XCTAssertEqual(failed.primary, .retry)
        XCTAssertTrue(failed.offersRecordings)
        let busy = try XCTUnwrap(status(.finished(.micBusy), copy: copy))
        XCTAssertNil(busy.steps)
        XCTAssertEqual(busy.glyph, .microphone)
        XCTAssertEqual(busy.primary, .retry)
        XCTAssertFalse(status(.finished(.micBusy), copy: copy, voiceCapture: false)?.offersRecordings ?? true)
        XCTAssertNil(status(.finished(.micBusy), copy: copy, retry: false)?.primary)
        let short = try XCTUnwrap(status(.finished(.tooShort), copy: copy))
        XCTAssertNil(short.dismiss, "too short dismisses itself")
        XCTAssertNil(short.steps)
    }

    func testRailAccessibilityLabelNamesWhereTheCaptureStands() throws {
        let copy = CaptureCopy(design: try LiveDesign())
        XCTAssertEqual(Status.railAccessibilityLabel(Status.savingSteps, copy: copy), copy.overlayStepSaved)
        XCTAssertEqual(Status.railAccessibilityLabel(Status.sendingSteps, copy: copy), copy.overlayStepSending)
        XCTAssertEqual(Status.railAccessibilityLabel(Status.sentSteps, copy: copy), copy.overlayStepSent)
        XCTAssertEqual(Status.railLabels(Status.sendingSteps, copy: copy),
                       [copy.overlayStepSaved, copy.overlayStepSending, copy.overlayStepSent])
    }

    /// The overlay's arc belongs to this capture's live attempt only: a stale
    /// measurement from a previous recording or attempt never bleeds in.
    func testLiveUploadFractionIsScopedToThisCaptureAndAttempt() {
        let capture = CaptureController.Capture(id: UUID(), owner: owner, startedAt: start)
        let attempt = CaptureUploadAttempt(recordingID: capture.id, attempt: 2)
        let measured = CaptureUploadMeasurement(attempt: attempt, sentBytes: 620, totalBytes: 1_000)
        func fraction(_ state: CaptureController.State, _ live: CaptureUploadAttempt?,
                      _ measurement: CaptureUploadMeasurement?) -> Double? {
            Status.liveUploadFraction(state: state, attempt: live, measurement: measurement)
        }
        XCTAssertEqual(fraction(.completed(capture, .sending), attempt, measured), 0.62)
        // Only while this capture is sending.
        for phase in [CaptureActivityState.Phase.sent, .needsAction, .savedOnPhone, .failed] {
            XCTAssertNil(fraction(.completed(capture, phase), attempt, measured), "\(phase)")
        }
        XCTAssertNil(fraction(.saving(capture), attempt, measured))
        XCTAssertNil(fraction(.recording(capture), attempt, measured))
        XCTAssertNil(fraction(.idle, attempt, measured))
        // Another recording's attempt.
        let other = CaptureUploadAttempt(recordingID: UUID(), attempt: 2)
        XCTAssertNil(fraction(.completed(capture, .sending), other,
                              CaptureUploadMeasurement(attempt: other, sentBytes: 1, totalBytes: 2)))
        // A measurement left over from an earlier attempt of the same recording.
        let earlier = CaptureUploadMeasurement(attempt: CaptureUploadAttempt(recordingID: capture.id, attempt: 1),
                                               sentBytes: 900, totalBytes: 1_000)
        XCTAssertNil(fraction(.completed(capture, .sending), attempt, earlier))
        // No live attempt or no measurement yet.
        XCTAssertNil(fraction(.completed(capture, .sending), nil, measured))
        XCTAssertNil(fraction(.completed(capture, .sending), attempt, nil))
        // Impossible bytes are unmeasured, not a full ring.
        XCTAssertNil(fraction(.completed(capture, .sending), attempt,
                              CaptureUploadMeasurement(attempt: attempt, sentBytes: 5, totalBytes: 4)))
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

    func testPreStartForegroundPolicySequencingMatchesLockAndPrecheckState() {
        let cases: [(precheck: VoiceCaptureIntentPrecheck, confirmedUnlocked: Bool, canContinue: Bool, expected: Bool)] = [
            // Confirmed unlocked + .start + foreground-capable -> foreground BEFORE starting audio/activity.
            (.start, true, true, true),
            // Confirmed unlocked + .stop (already recording) -> stay in background to stop & send quietly.
            (.stop, true, true, false),
            // Confirmed unlocked + .ignore (.starting / .saving) -> NEVER foreground.
            (.ignore, true, true, false),
            // Locked or unconfirmed cold background launch -> NEVER foreground (would prompt Face ID / passcode).
            (.start, false, true, false),
            (.stop, false, true, false),
            (.ignore, false, true, false),
            // Mode cannot continue in foreground -> false.
            (.start, true, false, false),
            (.stop, true, false, false),
            (.ignore, true, false, false),
            (.start, false, false, false),
            (.stop, false, false, false),
            (.ignore, false, false, false),
        ]
        for (precheck, confirmedUnlocked, canContinue, expected) in cases {
            XCTAssertEqual(
                VoiceCaptureForegroundPolicy.shouldContinueInForegroundBeforeStart(
                    precheck: precheck,
                    isConfirmedUnlocked: confirmedUnlocked,
                    canContinueInForeground: canContinue
                ),
                expected,
                "precheck=\(precheck) confirmedUnlocked=\(confirmedUnlocked) canContinue=\(canContinue)"
            )
        }
    }

    func testForegroundContinuationPolicyNeverPromptsUnlockOnLockedStartOrAttention() {
        let cases: [(VoiceCaptureToggleOutcome, Bool, Bool, Bool)] = [
            // .started: foreground only when confirmed unlocked AND mode allows foreground
            (.started, true, true, true),
            (.started, false, true, false),
            (.started, true, false, false),
            (.started, false, false, false),
            // .needsAttention: also requires confirmed unlocked AND mode allows foreground (never prompt Face ID while locked)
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
        for (outcome, confirmedUnlocked, canContinue, expected) in cases {
            XCTAssertEqual(
                VoiceCaptureForegroundPolicy.shouldContinueInForeground(
                    outcome: outcome,
                    isConfirmedUnlocked: confirmedUnlocked,
                    canContinueInForeground: canContinue
                ),
                expected,
                "outcome=\(outcome) confirmedUnlocked=\(confirmedUnlocked) canContinue=\(canContinue)"
            )
        }
    }

    func testDeviceLockStateColdLaunchDuringLockGraceNeverRequestsForeground() {
        let center = NotificationCenter()
        let lockState = CaptureDeviceLockState(
            notificationCenter: center,
            isProtectedDataAvailable: { true },
            applicationState: { .background }
        )
        lockState.startObserving()

        // Cold background launch during Apple's ~10s lock grace period:
        // isProtectedDataAvailable still reports true, and the lock notification
        // fired before this process existed. hasConfirmedUnlockedInProcess MUST be false.
        XCTAssertFalse(lockState.isLocking)
        XCTAssertTrue(lockState.isUnlocked)
        XCTAssertFalse(lockState.hasConfirmedUnlockedInProcess)
        XCTAssertFalse(lockState.isConfirmedUnlockedForForeground)

        XCTAssertFalse(VoiceCaptureForegroundPolicy.shouldContinueInForegroundBeforeStart(
            precheck: .start,
            isConfirmedUnlocked: lockState.isConfirmedUnlockedForForeground,
            canContinueInForeground: true
        ))
        XCTAssertFalse(VoiceCaptureForegroundPolicy.shouldContinueInForeground(
            outcome: .started,
            isConfirmedUnlocked: lockState.isConfirmedUnlockedForForeground,
            canContinueInForeground: true
        ))
        XCTAssertFalse(VoiceCaptureForegroundPolicy.shouldContinueInForeground(
            outcome: .needsAttention,
            isConfirmedUnlocked: lockState.isConfirmedUnlockedForForeground,
            canContinueInForeground: true
        ))
    }

    func testDeviceLockStateWarmUnlockedAndLockTransitionGating() {
        let center = NotificationCenter()
        var protectedDataAvailable = true
        let appState: UIApplication.State = .background
        let lockState = CaptureDeviceLockState(
            notificationCenter: center,
            isProtectedDataAvailable: { protectedDataAvailable },
            applicationState: { appState }
        )
        lockState.startObserving()
        XCTAssertFalse(lockState.isConfirmedUnlockedForForeground)

        // Warm process becomes active while unlocked -> confirmed unlocked for foreground.
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertTrue(lockState.isUnlocked)
        XCTAssertTrue(lockState.hasConfirmedUnlockedInProcess)
        XCTAssertTrue(lockState.isConfirmedUnlockedForForeground)
        XCTAssertTrue(VoiceCaptureForegroundPolicy.shouldContinueInForegroundBeforeStart(
            precheck: .start,
            isConfirmedUnlocked: lockState.isConfirmedUnlockedForForeground,
            canContinueInForeground: true
        ))
        XCTAssertFalse(VoiceCaptureForegroundPolicy.shouldContinueInForegroundBeforeStart(
            precheck: .stop,
            isConfirmedUnlocked: lockState.isConfirmedUnlockedForForeground,
            canContinueInForeground: true
        ))
        XCTAssertFalse(VoiceCaptureForegroundPolicy.shouldContinueInForegroundBeforeStart(
            precheck: .ignore,
            isConfirmedUnlocked: lockState.isConfirmedUnlockedForForeground,
            canContinueInForeground: true
        ))

        // Lock button pressed: protectedDataWillBecomeUnavailable fires ~10s BEFORE
        // UIApplication.isProtectedDataAvailable turns false. Gate must lock immediately.
        center.post(name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
        XCTAssertTrue(protectedDataAvailable)
        XCTAssertTrue(lockState.isLocking)
        XCTAssertTrue(lockState.isProtectedDataUnavailableOrLocking)
        XCTAssertFalse(lockState.isUnlocked)
        XCTAssertFalse(lockState.hasConfirmedUnlockedInProcess)
        XCTAssertFalse(lockState.isConfirmedUnlockedForForeground)
        // A stray didBecomeActive while isLocking == true must NOT confirm unlock.
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertFalse(lockState.isConfirmedUnlockedForForeground)
        XCTAssertFalse(VoiceCaptureForegroundPolicy.shouldContinueInForegroundBeforeStart(
            precheck: .start,
            isConfirmedUnlocked: lockState.isConfirmedUnlockedForForeground,
            canContinueInForeground: true
        ))
        XCTAssertFalse(VoiceCaptureForegroundPolicy.shouldContinueInForeground(
            outcome: .started,
            isConfirmedUnlocked: lockState.isConfirmedUnlockedForForeground,
            canContinueInForeground: true
        ))
        XCTAssertFalse(VoiceCaptureForegroundPolicy.shouldContinueInForeground(
            outcome: .needsAttention,
            isConfirmedUnlocked: lockState.isConfirmedUnlockedForForeground,
            canContinueInForeground: true
        ))

        // Keys discarded ~10s later: remains locked.
        protectedDataAvailable = false
        XCTAssertFalse(lockState.isUnlocked)
        XCTAssertFalse(lockState.isConfirmedUnlockedForForeground)

        // Device unlocked: protectedDataDidBecomeAvailable clears locking state and confirms unlock.
        protectedDataAvailable = true
        center.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        XCTAssertFalse(lockState.isLocking)
        XCTAssertFalse(lockState.isProtectedDataUnavailableOrLocking)
        XCTAssertTrue(lockState.isUnlocked)
        XCTAssertTrue(lockState.hasConfirmedUnlockedInProcess)
        XCTAssertTrue(lockState.isConfirmedUnlockedForForeground)
        XCTAssertTrue(VoiceCaptureForegroundPolicy.shouldContinueInForegroundBeforeStart(
            precheck: .start,
            isConfirmedUnlocked: lockState.isConfirmedUnlockedForForeground,
            canContinueInForeground: true
        ))
        XCTAssertTrue(VoiceCaptureForegroundPolicy.shouldContinueInForeground(
            outcome: .started,
            isConfirmedUnlocked: lockState.isConfirmedUnlockedForForeground,
            canContinueInForeground: true
        ))
        XCTAssertTrue(VoiceCaptureForegroundPolicy.shouldContinueInForeground(
            outcome: .needsAttention,
            isConfirmedUnlocked: lockState.isConfirmedUnlockedForForeground,
            canContinueInForeground: true
        ))

        // Cold initialization while already locked starts locked and confirms unlock on notification.
        protectedDataAvailable = false
        let coldLocked = CaptureDeviceLockState(
            notificationCenter: center,
            isProtectedDataAvailable: { protectedDataAvailable },
            applicationState: { .background }
        )
        coldLocked.startObserving()
        XCTAssertTrue(coldLocked.isLocking)
        XCTAssertFalse(coldLocked.isUnlocked)
        XCTAssertFalse(coldLocked.isConfirmedUnlockedForForeground)
        protectedDataAvailable = true
        center.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        XCTAssertTrue(coldLocked.isUnlocked)
        XCTAssertTrue(coldLocked.isConfirmedUnlockedForForeground)

        // Foreground initialization while already active & unlocked starts confirmed unlocked.
        let activeInit = CaptureDeviceLockState(
            notificationCenter: center,
            isProtectedDataAvailable: { true },
            applicationState: { .active }
        )
        XCTAssertTrue(activeInit.isConfirmedUnlockedForForeground)
    }

    func testCaptureOwnerCacheRoundTripsActiveGenerationBindingAndRejectsEmptyFields() throws {
        let suite = "CaptureLifecycleTests.Owner." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertNil(CaptureOwnerCache.load(defaults: defaults))
        XCTAssertNil(CaptureOwnerCache.activeGeneration(defaults: defaults))
        CaptureOwnerCache.save(owner, defaults: defaults)
        XCTAssertEqual(CaptureOwnerCache.load(defaults: defaults), owner)
        XCTAssertEqual(CaptureOwnerCache.activeGeneration(defaults: defaults), owner.account.generation)

        // Missing or mismatched active-generation key must invalidate cached owner.
        defaults.set(UUID().uuidString, forKey: CaptureOwnerCache.activeGenerationKey)
        XCTAssertNil(CaptureOwnerCache.load(defaults: defaults))
        defaults.removeObject(forKey: CaptureOwnerCache.activeGenerationKey)
        XCTAssertNil(CaptureOwnerCache.load(defaults: defaults))

        CaptureOwnerCache.save(owner, defaults: defaults)
        XCTAssertEqual(CaptureOwnerCache.load(defaults: defaults), owner)
        CaptureOwnerCache.clear(defaults: defaults)
        XCTAssertNil(CaptureOwnerCache.load(defaults: defaults))
        XCTAssertNil(CaptureOwnerCache.activeGeneration(defaults: defaults))

        let emptyUser = CaptureQueue.Owner(account: ShareAccount(userID: "", generation: UUID()),
                                           deviceID: "DEV")
        let emptyDevice = CaptureQueue.Owner(account: ShareAccount(userID: "@owner:test", generation: UUID()),
                                             deviceID: "")
        CaptureOwnerCache.save(emptyUser, defaults: defaults)
        XCTAssertNil(CaptureOwnerCache.load(defaults: defaults))
        CaptureOwnerCache.save(emptyDevice, defaults: defaults)
        XCTAssertNil(CaptureOwnerCache.load(defaults: defaults))
    }

    func testLockedColdLaunchValidationAndSessionContinuityRules() {
        let otherOwner = CaptureQueue.Owner(account: ShareAccount(userID: "@other:test", generation: UUID()),
                                            deviceID: "OTHER-DEV")

        // Valid cache + matching installation generation -> admitted.
        XCTAssertEqual(
            CaptureSessionContinuity.validatedLockedColdLaunchOwner(
                stageIsBooting: true,
                isProtectedDataUnavailableOrLocking: true,
                hasPendingLocalSignOut: false,
                cachedOwner: owner,
                installation: .matched(owner.account.generation)
            ),
            owner
        )

        // Truly locked device where Class A installation file exists but contents are encrypted -> admitted.
        XCTAssertEqual(
            CaptureSessionContinuity.validatedLockedColdLaunchOwner(
                stageIsBooting: true,
                isProtectedDataUnavailableOrLocking: true,
                hasPendingLocalSignOut: false,
                cachedOwner: owner,
                installation: .unreadableWhileLocked(hasActiveFile: true)
            ),
            owner
        )

        // Signed out while locked (no active installation file) -> rejected.
        XCTAssertNil(
            CaptureSessionContinuity.validatedLockedColdLaunchOwner(
                stageIsBooting: true,
                isProtectedDataUnavailableOrLocking: true,
                hasPendingLocalSignOut: false,
                cachedOwner: owner,
                installation: .unreadableWhileLocked(hasActiveFile: false)
            )
        )

        // Mismatched generation, missing marker, corrupt unlocked marker, pending sign-out, or unlocked -> rejected.
        XCTAssertNil(CaptureSessionContinuity.validatedLockedColdLaunchOwner(
            stageIsBooting: true, isProtectedDataUnavailableOrLocking: true,
            hasPendingLocalSignOut: false, cachedOwner: owner, installation: .matched(UUID())
        ))
        XCTAssertNil(CaptureSessionContinuity.validatedLockedColdLaunchOwner(
            stageIsBooting: true, isProtectedDataUnavailableOrLocking: true,
            hasPendingLocalSignOut: false, cachedOwner: owner, installation: .missing
        ))
        XCTAssertNil(CaptureSessionContinuity.validatedLockedColdLaunchOwner(
            stageIsBooting: true, isProtectedDataUnavailableOrLocking: true,
            hasPendingLocalSignOut: false, cachedOwner: owner, installation: .unreadableWhileUnlocked
        ))
        XCTAssertNil(CaptureSessionContinuity.validatedLockedColdLaunchOwner(
            stageIsBooting: true, isProtectedDataUnavailableOrLocking: true,
            hasPendingLocalSignOut: true, cachedOwner: owner, installation: .matched(owner.account.generation)
        ))
        XCTAssertNil(CaptureSessionContinuity.validatedLockedColdLaunchOwner(
            stageIsBooting: false, isProtectedDataUnavailableOrLocking: true,
            hasPendingLocalSignOut: false, cachedOwner: owner, installation: .matched(owner.account.generation)
        ))
        XCTAssertNil(CaptureSessionContinuity.validatedLockedColdLaunchOwner(
            stageIsBooting: true, isProtectedDataUnavailableOrLocking: false,
            hasPendingLocalSignOut: false, cachedOwner: owner, installation: .matched(owner.account.generation)
        ))

        // Session attachment continuity: same owner preserves an active locked cold-launch recording;
        // any different owner (previous session or in-flight capture) clears it.
        XCTAssertFalse(CaptureSessionContinuity.shouldClearActiveCapture(
            previousSessionOwner: nil, activeCaptureOwner: owner, nextOwner: owner
        ))
        XCTAssertFalse(CaptureSessionContinuity.shouldClearActiveCapture(
            previousSessionOwner: owner, activeCaptureOwner: owner, nextOwner: owner
        ))
        XCTAssertFalse(CaptureSessionContinuity.shouldClearActiveCapture(
            previousSessionOwner: nil, activeCaptureOwner: nil, nextOwner: owner
        ))
        XCTAssertTrue(CaptureSessionContinuity.shouldClearActiveCapture(
            previousSessionOwner: nil, activeCaptureOwner: otherOwner, nextOwner: owner
        ))
        XCTAssertTrue(CaptureSessionContinuity.shouldClearActiveCapture(
            previousSessionOwner: otherOwner, activeCaptureOwner: nil, nextOwner: owner
        ))
    }

    #if DEBUG
    func testLockedColdLaunchModelAdmitsReadyAccessAndSchedulesDeliveryBeforeSessionAttaches() throws {
        let root = scratchRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "CaptureLifecycleTests.LockedModel." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let marker = OIDCInstallationMarker(testDirectory: root.appendingPathComponent("identity"))
        let installation = try marker.createForExplicitSignIn(generation: owner.account.generation)
        XCTAssertEqual(installation.generation, owner.account.generation)

        let destination = CaptureDestination(assistantUserID: "@atum:test", roomID: "!atum:test",
                                             name: "Atum", isPrimary: true)
        CaptureOwnerCache.save(owner, defaults: defaults)
        CapturePrimaryAssistantCache.save(destination, generation: owner.account.generation, defaults: defaults)
        let aiStore = AIProviderConsentStore(defaults: defaults)
        aiStore.record(.allowed, accountID: owner.account.userID)
        VoiceCaptureTranscriptionConsentCache.grant(userID: owner.account.userID,
                                                    assistantUserID: destination.assistantUserID, provider: .openai,
                                                    defaults: defaults)

        let archive = StrandedSessionArchive(marker: marker)
        let model = LiveAppModel(
            marker: marker,
            recovery: MatrixRecoveryKeychain(),
            localSignOut: nil,
            strandedArchive: archive
        )

        // Before hydration, model is .booting with no owner.
        XCTAssertEqual(
            model.resolveCaptureAccess(
                aiConsentChoice: { aiStore.choice(accountID: $0.account.userID) },
                transcriptionConsentGranted: { userID, assistantID in
                    VoiceCaptureTranscriptionConsentCache.isGranted(userID: userID,
                                                                    assistantUserID: assistantID,
                                                                    defaults: defaults)
                }
            ),
            .signedOut
        )

        // Locked cold launch admits verified cached owner & primary destination without network bootstrap.
        XCTAssertTrue(model.hydrateLockedColdLaunchCaptureIfEligible(
            isProtectedDataUnavailableOrLocking: true,
            isProtectedDataAvailable: true,
            defaults: defaults
        ))
        XCTAssertEqual(
            model.resolveCaptureAccess(
                aiConsentChoice: { aiStore.choice(accountID: $0.account.userID) },
                transcriptionConsentGranted: { userID, assistantID in
                    VoiceCaptureTranscriptionConsentCache.isGranted(userID: userID,
                                                                    assistantUserID: assistantID,
                                                                    defaults: defaults)
                }
            ),
            .ready(owner)
        )

        // onQueued schedules delivery even while captureSession is still nil.
        var scheduled: [Date?] = []
        model.handleQueuedCapture(id: UUID(), owner: owner, scheduleDelivery: { scheduled.append($0) })
        XCTAssertEqual(scheduled.count, 1)
        XCTAssertNotNil(scheduled[0])

        // Different owner does not schedule delivery.
        let otherOwner = CaptureQueue.Owner(account: ShareAccount(userID: "@other:test", generation: UUID()),
                                            deviceID: "OTHER")
        model.handleQueuedCapture(id: UUID(), owner: otherOwner, scheduleDelivery: { scheduled.append($0) })
        XCTAssertEqual(scheduled.count, 1)

        // Mismatched installation generation or missing marker rejects hydration.
        let missingMarker = OIDCInstallationMarker(testDirectory: root.appendingPathComponent("missing"))
        let missingModel = LiveAppModel(
            marker: missingMarker,
            recovery: MatrixRecoveryKeychain(),
            localSignOut: nil,
            strandedArchive: StrandedSessionArchive(marker: missingMarker)
        )
        XCTAssertFalse(missingModel.hydrateLockedColdLaunchCaptureIfEligible(
            isProtectedDataUnavailableOrLocking: true,
            isProtectedDataAvailable: true,
            defaults: defaults
        ))

        let mismatchedMarker = OIDCInstallationMarker(testDirectory: root.appendingPathComponent("mismatch"))
        _ = try mismatchedMarker.createForExplicitSignIn(generation: UUID())
        let mismatchedModel = LiveAppModel(
            marker: mismatchedMarker,
            recovery: MatrixRecoveryKeychain(),
            localSignOut: nil,
            strandedArchive: StrandedSessionArchive(marker: mismatchedMarker)
        )
        XCTAssertFalse(mismatchedModel.hydrateLockedColdLaunchCaptureIfEligible(
            isProtectedDataUnavailableOrLocking: true,
            isProtectedDataAvailable: true,
            defaults: defaults
        ))
    }

    func testBackgroundCaptureDeliveryWhileLockedDefersWithoutPoisoningBootingStage() async throws {
        let root = scratchRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "CaptureLifecycleTests.LockedDelivery." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let marker = OIDCInstallationMarker(testDirectory: root.appendingPathComponent("identity"))
        _ = try marker.createForExplicitSignIn(generation: owner.account.generation)
        let destination = CaptureDestination(assistantUserID: "@atum:test", roomID: "!atum:test",
                                             name: "Atum", isPrimary: true)
        CaptureOwnerCache.save(owner, defaults: defaults)
        CapturePrimaryAssistantCache.save(destination, generation: owner.account.generation, defaults: defaults)
        let aiStore = AIProviderConsentStore(defaults: defaults)
        aiStore.record(.allowed, accountID: owner.account.userID)
        VoiceCaptureTranscriptionConsentCache.grant(userID: owner.account.userID,
                                                    assistantUserID: destination.assistantUserID, provider: .openai,
                                                    defaults: defaults)

        let keychain = FixtureSignOutKeychain()
        let model = LiveAppModel(
            marker: marker,
            recovery: MatrixRecoveryKeychain(operations: keychain),
            localSignOut: nil,
            strandedArchive: StrandedSessionArchive(marker: marker, operations: keychain,
                                                    refreshLockURL: root.appendingPathComponent("refresh.lock")),
            captureDefaults: defaults
        )
        XCTAssertEqual(model.stage, .booting)

        var rescheduled: [Date?] = []
        let delivered = await model.runBackgroundCaptureDelivery(
            isProtectedDataUnavailableOrLocking: { true },
            scheduleDelivery: { rescheduled.append($0) }
        )

        XCTAssertFalse(delivered)
        XCTAssertEqual(model.stage, .booting, "Locked BGProcessingTask must not poison stage into .recoveryRequired")
        XCTAssertEqual(rescheduled.count, 1)
        XCTAssertNotNil(rescheduled[0])

        // Subsequent locked Action Button capture still passes admission.
        XCTAssertTrue(model.hydrateLockedColdLaunchCaptureIfEligible(
            isProtectedDataUnavailableOrLocking: true,
            isProtectedDataAvailable: true,
            defaults: defaults
        ))
        XCTAssertEqual(
            model.resolveCaptureAccess(
                aiConsentChoice: { aiStore.choice(accountID: $0.account.userID) },
                transcriptionConsentGranted: { userID, assistantID in
                    VoiceCaptureTranscriptionConsentCache.isGranted(userID: userID,
                                                                    assistantUserID: assistantID,
                                                                    defaults: defaults)
                }
            ),
            .ready(owner)
        )
    }

    func testEndStrandedSessionFencesLockedColdLaunchAdmissionWhileInstallationFileSurvives() async throws {
        let root = scratchRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "CaptureLifecycleTests.EndStranded." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let marker = OIDCInstallationMarker(testDirectory: root.appendingPathComponent("identity"))
        _ = try marker.createForExplicitSignIn(generation: owner.account.generation)
        let destination = CaptureDestination(assistantUserID: "@atum:test", roomID: "!atum:test",
                                             name: "Atum", isPrimary: true)
        CaptureOwnerCache.save(owner, defaults: defaults)
        CapturePrimaryAssistantCache.save(destination, generation: owner.account.generation, defaults: defaults)
        let aiStore = AIProviderConsentStore(defaults: defaults)
        aiStore.record(.allowed, accountID: owner.account.userID)
        VoiceCaptureTranscriptionConsentCache.grant(userID: owner.account.userID,
                                                    assistantUserID: destination.assistantUserID, provider: .openai,
                                                    defaults: defaults)

        let keychain = FixtureSignOutKeychain()
        let model = LiveAppModel(
            marker: marker,
            recovery: MatrixRecoveryKeychain(operations: keychain),
            localSignOut: nil,
            strandedArchive: StrandedSessionArchive(marker: marker, operations: keychain,
                                                    refreshLockURL: root.appendingPathComponent("refresh.lock")),
            captureDefaults: defaults
        )
        model.setStageForTesting(.signedIn(.init(matrixUserID: owner.account.userID, displayName: "Owner")))

        await model.endStrandedSessionForTesting()

        XCTAssertEqual(model.stage, .recoveryRequired)
        XCTAssertTrue(marker.hasActiveInstallationFile(), "Installation file stays on disk until explicit sign-out")
        XCTAssertNil(CaptureOwnerCache.load(defaults: defaults))
        XCTAssertNil(CaptureOwnerCache.activeGeneration(defaults: defaults))
        XCTAssertNil(CapturePrimaryAssistantCache.load(generation: owner.account.generation, defaults: defaults))

        // A subsequent locked cold launch must refuse admission even while the installation file still exists.
        let coldModel = LiveAppModel(
            marker: marker,
            recovery: MatrixRecoveryKeychain(),
            localSignOut: nil,
            strandedArchive: StrandedSessionArchive(marker: marker),
            captureDefaults: defaults
        )
        XCTAssertFalse(coldModel.hydrateLockedColdLaunchCaptureIfEligible(
            isProtectedDataUnavailableOrLocking: true,
            isProtectedDataAvailable: false,
            defaults: defaults
        ))
        XCTAssertFalse(coldModel.hydrateLockedColdLaunchCaptureIfEligible(
            isProtectedDataUnavailableOrLocking: true,
            isProtectedDataAvailable: true,
            defaults: defaults
        ))
        XCTAssertEqual(
            coldModel.resolveCaptureAccess(
                aiConsentChoice: { aiStore.choice(accountID: $0.account.userID) },
                transcriptionConsentGranted: { userID, assistantID in
                    VoiceCaptureTranscriptionConsentCache.isGranted(userID: userID,
                                                                    assistantUserID: assistantID,
                                                                    defaults: defaults)
                }
            ),
            .signedOut
        )
    }

    func testAccountDeletionAcceptanceSynchronouslyFencesLockedColdLaunchAdmission() async throws {
        let root = scratchRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "CaptureLifecycleTests.DeletionFence." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let marker = OIDCInstallationMarker(testDirectory: root.appendingPathComponent("identity"))
        _ = try marker.createForExplicitSignIn(generation: owner.account.generation)
        let destination = CaptureDestination(assistantUserID: "@atum:test", roomID: "!atum:test",
                                             name: "Atum", isPrimary: true)
        CaptureOwnerCache.save(owner, defaults: defaults)
        CapturePrimaryAssistantCache.save(destination, generation: owner.account.generation, defaults: defaults)
        let aiStore = AIProviderConsentStore(defaults: defaults)
        aiStore.record(.allowed, accountID: owner.account.userID)
        VoiceCaptureTranscriptionConsentCache.grant(userID: owner.account.userID,
                                                    assistantUserID: destination.assistantUserID, provider: .openai,
                                                    defaults: defaults)

        let model = LiveAppModel(
            marker: marker,
            recovery: MatrixRecoveryKeychain(),
            localSignOut: nil,
            strandedArchive: StrandedSessionArchive(marker: marker),
            captureDefaults: defaults
        )
        let deletionModel = AccountDeletionModel(
            service: ScriptedAccountDeletionService(switchedOff: false),
            custody: nil,
            accountID: owner.account.userID,
            onAccepted: { model.fenceCaptureAccessForRevokedOrDeletedAccount() }
        )

        await deletionModel.load()
        deletionModel.proceed()
        await deletionModel.confirm()

        guard case .accepted = deletionModel.step else {
            return XCTFail("Expected account deletion to reach .accepted, got \(deletionModel.step)")
        }
        // Even BEFORE async sign-out runs (installation file still on disk), both warm and cold admission are fenced.
        XCTAssertTrue(marker.hasActiveInstallationFile())
        XCTAssertNil(CaptureOwnerCache.load(defaults: defaults))
        XCTAssertNil(CaptureOwnerCache.activeGeneration(defaults: defaults))
        XCTAssertNil(CapturePrimaryAssistantCache.load(generation: owner.account.generation, defaults: defaults))
        XCTAssertFalse(model.hydrateLockedColdLaunchCaptureIfEligible(
            isProtectedDataUnavailableOrLocking: true,
            isProtectedDataAvailable: false,
            defaults: defaults
        ))
        XCTAssertEqual(
            model.resolveCaptureAccess(
                aiConsentChoice: { aiStore.choice(accountID: $0.account.userID) },
                transcriptionConsentGranted: { userID, assistantID in
                    VoiceCaptureTranscriptionConsentCache.isGranted(userID: userID,
                                                                    assistantUserID: assistantID,
                                                                    defaults: defaults)
                }
            ),
            .signedOut
        )

        let coldModel = LiveAppModel(
            marker: marker,
            recovery: MatrixRecoveryKeychain(),
            localSignOut: nil,
            strandedArchive: StrandedSessionArchive(marker: marker),
            captureDefaults: defaults
        )
        XCTAssertFalse(coldModel.hydrateLockedColdLaunchCaptureIfEligible(
            isProtectedDataUnavailableOrLocking: true,
            isProtectedDataAvailable: false,
            defaults: defaults
        ))
        XCTAssertEqual(
            coldModel.resolveCaptureAccess(
                aiConsentChoice: { aiStore.choice(accountID: $0.account.userID) },
                transcriptionConsentGranted: { userID, assistantID in
                    VoiceCaptureTranscriptionConsentCache.isGranted(userID: userID,
                                                                    assistantUserID: assistantID,
                                                                    defaults: defaults)
                }
            ),
            .signedOut
        )
    }

    func testContextlessSignOutFromStatusStopsActiveLockedLaunchRecording() async throws {
        let root = scratchRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "CaptureLifecycleTests.ContextlessSignOut." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let marker = OIDCInstallationMarker(testDirectory: root.appendingPathComponent("identity"))
        _ = try marker.createForExplicitSignIn(generation: owner.account.generation)
        let destination = CaptureDestination(assistantUserID: "@atum:test", roomID: "!atum:test",
                                             name: "Atum", isPrimary: true)
        CaptureOwnerCache.save(owner, defaults: defaults)
        CapturePrimaryAssistantCache.save(destination, generation: owner.account.generation, defaults: defaults)
        let aiStore = AIProviderConsentStore(defaults: defaults)
        aiStore.record(.allowed, accountID: owner.account.userID)
        VoiceCaptureTranscriptionConsentCache.grant(userID: owner.account.userID,
                                                    assistantUserID: destination.assistantUserID, provider: .openai,
                                                    defaults: defaults)

        let keychain = FixtureSignOutKeychain()
        let model = LiveAppModel(
            marker: marker,
            recovery: MatrixRecoveryKeychain(operations: keychain),
            localSignOut: nil,
            strandedArchive: StrandedSessionArchive(marker: marker, operations: keychain,
                                                    refreshLockURL: root.appendingPathComponent("refresh.lock")),
            captureDefaults: defaults
        )
        XCTAssertTrue(model.hydrateLockedColdLaunchCaptureIfEligible(
            isProtectedDataUnavailableOrLocking: true,
            isProtectedDataAvailable: true,
            defaults: defaults
        ))

        let queue = CaptureQueue(root: root.appendingPathComponent("capture-queue"))
        let activity = StubCaptureActivity()
        var createdRecorder: StubCaptureRecorder?
        let controller = CaptureController(
            queue: queue,
            activity: activity,
            access: { [weak model] in
                model?.resolveCaptureAccess(
                    aiConsentChoice: { aiStore.choice(accountID: $0.account.userID) },
                    transcriptionConsentGranted: { userID, assistantID in
                        VoiceCaptureTranscriptionConsentCache.isGranted(userID: userID,
                                                                        assistantUserID: assistantID,
                                                                        defaults: defaults)
                    }
                ) ?? .signedOut
            },
            microphoneStatus: { .allowed },
            haptic: { _ in },
            makeRecording: { _, _, _ in
                let recorder = StubCaptureRecorder()
                createdRecorder = recorder
                return recorder
            }
        )
        model.installTestCaptureController(controller)

        let startOutcome = await controller.toggle(source: .control)
        XCTAssertEqual(startOutcome, .started)
        XCTAssertNotNil(controller.recordingID)
        let recorder = try XCTUnwrap(createdRecorder)
        XCTAssertEqual(recorder.stopCount, 0)

        // Transition into contextless recovery status while the locked-launch capture is still recording.
        model.setStageForTesting(.recoveryRequired)
        let signOutResult = await model.signOutFromStatus(confirmedRecoverySaved: true)

        guard case .signedOut = signOutResult else {
            return XCTFail("Expected contextless signOutFromStatus to succeed, got \(signOutResult)")
        }
        XCTAssertEqual(model.stage, .signedOut(nil))
        XCTAssertEqual(controller.state, .idle)
        XCTAssertNil(controller.recordingID)
        XCTAssertNil(CaptureOwnerCache.load(defaults: defaults))
        XCTAssertNil(CaptureOwnerCache.activeGeneration(defaults: defaults))
        await recorder.waitUntilStopped()
        XCTAssertEqual(recorder.stopCount, 1)
    }
    #endif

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

@MainActor
private final class StubCaptureActivity: CaptureActivityDriving {
    var isEnabled = true
    var cancelled: [UUID] = []

    func start(_ state: CaptureActivityState, onDismissed: @escaping @MainActor () -> Void) throws {}
    func update(_ state: CaptureActivityState) async {}
    func end(_ state: CaptureActivityState) async {}
    func cancel(_ captureID: UUID) async { cancelled.append(captureID) }
}

@MainActor
private final class StubCaptureRecorder: CaptureRecording {
    var stopCount = 0
    var cancelCount = 0
    var onLevel: (@MainActor (Double) -> Void)?
    private var stopWaiters: [CheckedContinuation<Void, Never>] = []

    func start() async -> CaptureRecordingStart { .recording }

    func stop() async -> CaptureRecordingResult {
        stopCount += 1
        let waiters = stopWaiters
        stopWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        return .tooShort
    }

    func cancel() { cancelCount += 1 }

    func waitUntilStopped() async {
        if stopCount > 0 { return }
        await withCheckedContinuation { stopWaiters.append($0) }
    }
}
