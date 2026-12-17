import AtumChat
import AtumNativeAPI
import AtumVoiceNote
import CryptoKit
@testable import AtumMobile
import XCTest

/// Lane C3: the Settings page's queue projection reads delivery's persisted
/// holds (`CaptureDelivery.Hold` in `lastError`) as held recordings with a
/// shareable file, and never counts them as waiting to send.
@MainActor
final class VoiceCaptureSettingsStateTests: XCTestCase {
    private let owner = CaptureQueue.Owner(account: ShareAccount(userID: "@owner:test", generation: UUID()),
                                           deviceID: "TEST-DEVICE")
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testDeliveryHoldsBecomeHeldRecordingsWithTheirFiles() throws {
        let root = captureTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let tooLarge = try enqueue(UUID(), in: queue)
        let roomChanged = try enqueue(UUID(), in: queue)
        let waiting = try enqueue(UUID(), in: queue)
        let retrying = try enqueue(UUID(), in: queue)
        try queue.updateDelivery(id: tooLarge, owner: owner) { $0.lastError = "mediaTooLarge" }
        try queue.updateDelivery(id: roomChanged, owner: owner) {
            $0.state = .uploading
            $0.lastError = "roomChanged"
        }
        try queue.updateDelivery(id: retrying, owner: owner) { $0.lastError = "deliveryFailed" }

        let items = try queue.items(owner: owner)
        let projected = VoiceCaptureSettingsState.project(queue: items) { item in
            try? queue.files(id: item.id, owner: self.owner).ogg
        }
        XCTAssertEqual(projected.waiting, 2, "retryable items wait; held ones do not")
        XCTAssertEqual(projected.recovered, 0)
        let held = Dictionary(uniqueKeysWithValues: projected.held.map { ($0.id, $0) })
        XCTAssertEqual(held.count, 2)
        XCTAssertEqual(held[tooLarge]?.reason, .tooLarge)
        XCTAssertEqual(held[roomChanged]?.reason, .roomChanged)
        XCTAssertEqual(held[tooLarge]?.file, try queue.files(id: tooLarge, owner: owner).ogg)
        XCTAssertNil(held[waiting])
        XCTAssertNil(held[retrying])
    }

    func testWithoutAFileProviderHeldRowsOfferOnlyDelete() throws {
        let root = captureTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = try enqueue(UUID(), in: queue)
        try queue.updateDelivery(id: id, owner: owner) { $0.lastError = "mediaTooLarge" }
        let projected = VoiceCaptureSettingsState.project(queue: try queue.items(owner: owner))
        XCTAssertEqual(projected.held.map(\.reason), [.tooLarge])
        XCTAssertNil(projected.held.first?.file)
        XCTAssertEqual(projected.waiting, 0)
    }

    func testAcceptedItemsAreNeitherHeldNorWaiting() throws {
        let root = captureTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = try enqueue(UUID(), in: queue)
        try queue.updateDelivery(id: id, owner: owner) {
            $0.state = .intakeAccepted
            $0.lastError = "mediaTooLarge"
        }
        let projected = VoiceCaptureSettingsState.project(queue: try queue.items(owner: owner))
        XCTAssertTrue(projected.held.isEmpty)
        XCTAssertEqual(projected.waiting, 0)
    }

    /// The privacy footer renders one text per sentence so each fits the
    /// screen at AX3 in a 320 pt column; `。` ends a sentence as `.` does.
    func testPrivacyFooterSplitsIntoSentences() {
        let english = "Recordings are encrypted. To route one, your iPhone shares that recording’s key. "
            + "Notes keep the text; the audio isn’t copied to Drive."
        XCTAssertEqual(VoiceCaptureSettingsPage.sentences(english), [
            "Recordings are encrypted.",
            "To route one, your iPhone shares that recording’s key.",
            "Notes keep the text; the audio isn’t copied to Drive.",
        ])
        XCTAssertEqual(VoiceCaptureSettingsPage.sentences("録音は暗号化されています。音声はDriveにコピーされません。"),
                       ["録音は暗号化されています。", "音声はDriveにコピーされません。"])
        XCTAssertEqual(VoiceCaptureSettingsPage.sentences("No terminator"), ["No terminator"])
    }

    func testCreateRoom404TransitionsToUnavailableAndSuppressesGenericError() async {
        var roomState = VoiceCaptureSettingsState.Room.needed
        let initial = VoiceCaptureSettingsState(microphone: .allowed, routingConsent: true, room: .needed)
        let model = VoiceCaptureSettingsModel(state: initial, operations: .init(
            refresh: {
                var next = initial
                next.room = roomState
                return next
            },
            allowMicrophone: {},
            allowRouting: { _ in nil },
            createRoom: {
                roomState = .unavailable
                throw CaptureIntakeClient.Failure(status: 404, code: "capture_unavailable")
            },
            cancel: { _ in .cancelled },
            decide: { _, _ in },
            setAliases: { _, _ in },
            retryNow: {},
            deleteHeld: { _ in },
            openChat: {},
            openSystemSettings: {}
        ))

        await model.createRoom()

        XCTAssertEqual(model.state.room, .unavailable)
        XCTAssertNil(model.failed, "unavailable feature flag should show 'Not available yet', not generic error")
        XCTAssertFalse(model.lastActionFailed)
    }

    func testCreateRoomTransientErrorKeepsRoomNeededAndReportsFailure() async {
        let initial = VoiceCaptureSettingsState(microphone: .allowed, routingConsent: true, room: .needed)
        let model = VoiceCaptureSettingsModel(state: initial, operations: .init(
            refresh: { initial },
            allowMicrophone: {},
            allowRouting: { _ in nil },
            createRoom: {
                throw CaptureIntakeClient.Failure(status: 500, code: "server_error")
            },
            cancel: { _ in .cancelled },
            decide: { _, _ in },
            setAliases: { _, _ in },
            retryNow: {},
            deleteHeld: { _ in },
            openChat: {},
            openSystemSettings: {}
        ))

        await model.createRoom()

        XCTAssertEqual(model.state.room, .needed)
        XCTAssertEqual(model.failed, .room)
        XCTAssertTrue(model.lastActionFailed)
    }

    func testCreateRoomNonCaptureUnavailable404StaysRetryable() async {
        let initial = VoiceCaptureSettingsState(microphone: .allowed, routingConsent: true, room: .needed)
        let model = VoiceCaptureSettingsModel(state: initial, operations: .init(
            refresh: { initial },
            allowMicrophone: {},
            allowRouting: { _ in nil },
            createRoom: {
                throw CaptureIntakeClient.Failure(status: 404, code: "not_found")
            },
            cancel: { _ in .cancelled },
            decide: { _, _ in },
            setAliases: { _, _ in },
            retryNow: {},
            deleteHeld: { _ in },
            openChat: {},
            openSystemSettings: {}
        ))

        await model.createRoom()

        XCTAssertEqual(model.state.room, .needed)
        XCTAssertEqual(model.failed, .room)
        XCTAssertTrue(model.lastActionFailed)
    }

    func testOverlayExtraCopyCoversAllFiveLocales() {
        let locales = ["en", "vi", "ja", "zh", "zh-Hant"]
        for (key, row) in CaptureOverlayExtraCopy.tables {
            for locale in locales {
                let raw = row[locale]
                XCTAssertNotNil(raw, "missing \(locale) entry for \(key)")
                XCTAssertFalse(raw?.isEmpty ?? true, "empty \(locale) entry for \(key)")
                let rendered = CaptureOverlayExtraCopy.text(key, locale: locale, arguments: ["agent": "Raymond"])
                XCTAssertFalse(rendered.contains("{agent}"), "unreplaced placeholder in \(key)/\(locale)")
                XCTAssertFalse(rendered.lowercased().contains("proton"), "forbidden word in \(key)/\(locale)")
            }
        }
        for locale in locales {
            XCTAssertTrue(CapturePendingCopy.text("overlay.limit", locale: locale).contains("30:00"), locale)
            XCTAssertTrue(CaptureOverlayExtraCopy.text("overlay.warning", locale: locale).contains("30:00"), locale)
            for key in ["settings.intro", "settings.intro.none"] {
                let text = CapturePendingCopy.text(key, locale: locale, arguments: ["agent": "Raymond"])
                XCTAssertTrue(text.contains("30"), "\(key)/\(locale)")
                XCTAssertFalse(text.contains("10"), "\(key)/\(locale)")
            }
            for key in ["settings.hermes.intro", "settings.hermes.intro.none"] {
                let text = CaptureOverlayExtraCopy.text(key, locale: locale, arguments: ["agent": "Raymond"])
                XCTAssertTrue(text.contains("30"), "\(key)/\(locale)")
                XCTAssertFalse(text.contains("10"), "\(key)/\(locale)")
            }
        }
    }

    /// REQ-VOICE-CAPTURE-VISUAL-STATUS-UX-01: Neon's 2026-12-17 lock, verbatim
    /// and NFC in all five locales, with `{agent}` where the lock has it.
    func testVisualStatusCopyIsTheLockedCopy() {
        let locales = ["en", "vi", "ja", "zh", "zh-Hant"]
        let locked: [String: [String]] = [
            "overlay.step.saved": ["Saved", "Đã lưu", "保存", "已保存", "已儲存"],
            "overlay.step.sending": ["Sending", "Đang gửi", "送信中", "发送中", "傳送中"],
            "overlay.step.sent": ["Sent", "Đã gửi", "送信済み", "已发送", "已傳送"],
            "overlay.step.paused": ["Paused", "Tạm dừng", "一時停止", "已暂停", "已暫停"],
            "overlay.sendingTo": ["Sending to {agent}…", "Đang gửi tới {agent}…", "{agent}に送信中…",
                                  "正在发送给 {agent}…", "正在傳送給 {agent}…"],
            "overlay.done": ["Done", "Xong", "完了", "完成", "完成"],
            "overlay.reviewAndSend": ["Review & send", "Xem & gửi lại", "確認して送信", "查看并发送", "查看並傳送"],
            "overlay.failed.kept": ["Saved on this iPhone.", "Đã lưu trên iPhone này.", "このiPhoneに保存されています。",
                                    "已保存在这台 iPhone 上。", "已儲存在這台 iPhone 上。"],
            "la.sending": ["Sending…", "Đang gửi…", "送信中…", "正在发送…", "正在傳送…"],
            "la.needsAction": ["Couldn’t send", "Chưa gửi được", "送信できませんでした", "未能发送", "未能傳送"],
            "recordings.saving": ["Saving…", "Đang lưu…", "保存中…", "正在保存…", "正在儲存…"],
            "recordings.onPhone": ["Waiting to send", "Đang chờ gửi", "送信待ち", "等待发送", "等待傳送"],
            "recordings.sending": ["Sending…", "Đang gửi…", "送信中…", "正在发送…", "正在傳送…"],
            "recordings.retrying": ["Retrying…", "Đang thử lại…", "再試行中…", "正在重试…", "正在重試…"],
            "recordings.checking": ["Confirming delivery…", "Đang xác nhận…", "送信を確認中…", "正在确认送达…",
                                    "正在確認送達…"],
            "recordings.delivered": ["Sent to {agent}", "Đã gửi tới {agent}", "{agent}に送信済み", "已发送给 {agent}",
                                     "已傳送給 {agent}"],
            "recordings.delivered.none": ["Sent", "Đã gửi", "送信済み", "已发送", "已傳送"],
        ]
        for (key, values) in locked {
            let row = CaptureOverlayExtraCopy.tables[key]
            XCTAssertNotNil(row, key)
            for (locale, value) in zip(locales, values) {
                XCTAssertEqual(row?[locale], value, "\(key)/\(locale)")
                XCTAssertEqual(row?[locale], row?[locale]?.precomposedStringWithCanonicalMapping, "NFC \(key)/\(locale)")
                XCTAssertEqual(value.contains("{agent}"), row?[locale]?.contains("{agent}"), "\(key)/\(locale)")
            }
        }
        // The retired "isn’t reported here" lines are gone, not just unused.
        XCTAssertNil(CaptureOverlayExtraCopy.tables["recordings.processingUnknown"])
        XCTAssertNil(CaptureOverlayExtraCopy.tables["recordings.processingUnknown.none"])
        XCTAssertEqual(CaptureOverlayExtraCopy.text("overlay.sendingTo", locale: "vi", arguments: ["agent": "Raymond"]),
                       "Đang gửi tới Raymond…")
    }

    /// Each recording row leads with its status at a glance.
    func testRecordingRowsLeadWithAVisualStatus() {
        typealias Page = VoiceCaptureSettingsPage
        for delivery in [VoiceCaptureSettingsState.Recording.Delivery.saving, .sending, .checking, .retrying] {
            XCTAssertEqual(Page.recordingStatusIcon(delivery, live: true, reduceMotion: false), .spinner, "\(delivery)")
            XCTAssertEqual(Page.recordingStatusIcon(delivery, live: true, reduceMotion: true), .clock(active: true))
            XCTAssertEqual(Page.recordingStatusIcon(delivery, live: false, reduceMotion: false), .clock(active: true),
                           "history only: nothing is running here yet")
        }
        XCTAssertEqual(Page.recordingStatusIcon(.onPhone, live: true, reduceMotion: false), .clock(active: false))
        XCTAssertEqual(Page.recordingStatusIcon(.delivered(at: nil), live: true, reduceMotion: false), .delivered)
        XCTAssertEqual(Page.recordingStatusIcon(.held(.tooLarge), live: true, reduceMotion: false),
                       .held(unrecoverable: false))
        XCTAssertEqual(Page.recordingStatusIcon(.held(.unrecoverable), live: true, reduceMotion: false),
                       .held(unrecoverable: true))
    }

    /// REQ-VOICE-CAPTURE-MOCKUP-UX-01: the unified setup disclosure names the
    /// provider in every locale, and the recorder's instruction lines carry 30:00.
    func testUnifiedSetupDisclosureNamesProviderInEveryLocale() {
        for locale in ["en", "vi", "ja", "zh", "zh-Hant"] {
            let named = CaptureOverlayExtraCopy.text("overlay.setup.unified.disclosure", locale: locale,
                                                     arguments: ["provider": "OpenRouter"])
            XCTAssertTrue(named.contains("OpenRouter"), locale)
            XCTAssertFalse(named.contains("{provider}"), locale)
            let generic = CaptureOverlayExtraCopy.text("overlay.setup.unified.disclosure.generic", locale: locale)
            XCTAssertFalse(generic.contains("{"), locale)
            XCTAssertTrue(CaptureOverlayExtraCopy.text("overlay.instruction.warning30", locale: locale)
                .contains("30:00"), locale)
            XCTAssertFalse(CaptureOverlayExtraCopy.text("overlay.setup.unified.allowAndRecord", locale: locale).isEmpty)
        }
        XCTAssertEqual(CaptureOverlayExtraCopy.text("overlay.instruction.tapAnywhere", locale: "en"),
                       "Tap anywhere to stop and send")
    }

    func testTranscriptionConsentHoldProjectsAsRecoverableHeldRecording() throws {
        let root = captureTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = try enqueue(UUID(), in: queue)
        try queue.setTarget(id: id, owner: owner, assistantUserID: "@raymond:test", roomID: "!raymond:test")
        try queue.updateDelivery(id: id, owner: owner) { $0.lastError = "transcriptionConsentRequired" }

        let items = try queue.items(owner: owner)
        let projected = VoiceCaptureSettingsState.project(queue: items) { item in
            try? queue.files(id: item.id, owner: self.owner).ogg
        }
        XCTAssertEqual(projected.waiting, 0, "consent-held recording must not count as waiting")
        XCTAssertEqual(projected.held.count, 1)
        XCTAssertEqual(projected.held.first?.id, id)
        XCTAssertEqual(projected.held.first?.reason, .transcriptionConsentRequired)
        XCTAssertEqual(projected.held.first?.targetAssistantUserID, "@raymond:test")
        XCTAssertEqual(projected.held.first?.file, try queue.files(id: id, owner: owner).ogg)
    }

    func testHermesChecklistStepsAndOpenChat() async throws {
        XCTAssertEqual(VoiceCaptureSettingsState.Step.allCases, [.microphone, .consent, .button])

        let needsConsent = VoiceCaptureSettingsState(
            microphone: .allowed,
            routingConsent: false,
            room: .ready,
            agents: [.init(userID: "@atum:test", name: "Atum", aliases: [])]
        )
        XCTAssertFalse(needsConsent.isSetUp)
        XCTAssertEqual(needsConsent.mark(.microphone), .done)
        XCTAssertEqual(needsConsent.mark(.consent), .next)
        XCTAssertEqual(needsConsent.mark(.button), .later)
        XCTAssertEqual(needsConsent.summary, .setUp)

        let noCloud = VoiceCaptureSettingsState(microphone: .allowed, routingConsent: false, room: .unavailable)
        XCTAssertFalse(noCloud.isSetUp)
        XCTAssertFalse(noCloud.isDone(.consent))

        let ready = VoiceCaptureSettingsState(
            microphone: .allowed,
            routingConsent: true,
            room: .ready,
            agents: [.init(userID: "@atum:test", name: "Atum", aliases: [])]
        )
        XCTAssertTrue(ready.isSetUp)
        XCTAssertEqual(ready.mark(.microphone), .done)
        XCTAssertEqual(ready.mark(.consent), .done)
        XCTAssertEqual(ready.mark(.button), .done)
        XCTAssertEqual(ready.summary, .on)

        var opened = 0
        var allowedHeld: [UUID] = []
        let heldID = UUID()
        var current = VoiceCaptureSettingsState(
            microphone: .allowed,
            routingConsent: true,
            room: .ready,
            agents: [.init(userID: "@atum:test", name: "Atum", aliases: [])],
            held: [.init(id: heldID, reason: .transcriptionConsentRequired, file: nil, targetAssistantUserID: "@nova:test")]
        )
        let model = VoiceCaptureSettingsModel(state: current, operations: .init(
            refresh: { current },
            allowMicrophone: {},
            allowRouting: { _ in nil },
            createRoom: {},
            cancel: { _ in .cancelled },
            decide: { _, _ in },
            setAliases: { _, _ in },
            retryNow: {},
            allowHeldTranscription: { id, confirming in
                let shown = CaptureTranscriptionConsentRequest(assistantUserID: "@nova:test", provider: .groq)
                guard confirming == shown else { return shown }
                allowedHeld.append(id)
                current.held.removeAll { $0.id == id }
                return nil
            },
            deleteHeld: { _ in },
            openChat: { opened += 1 },
            openSystemSettings: {}
        ))
        model.openChat()
        XCTAssertEqual(opened, 1)
        await model.allowHeldTranscription(heldID)
        XCTAssertEqual(allowedHeld, [], "the first tap only names the provider")
        let shown = CaptureTranscriptionConsentRequest(assistantUserID: "@nova:test", provider: .groq)
        XCTAssertEqual(model.heldTranscription[heldID], shown)
        await model.confirmHeldTranscription(heldID, request: shown)
        XCTAssertEqual(allowedHeld, [heldID])
        XCTAssertTrue(model.state.held.isEmpty)
        XCTAssertNil(model.heldTranscription[heldID])
        XCTAssertFalse(model.lastActionFailed)
    }

    // MARK: REQ-CAPTURE-DELIVERY-01: deliberate provider consent, honest Try now

    /// Setup and held rows name the exact assistant and provider before
    /// anything is granted; a confirmation the page is not showing does
    /// nothing; a provider or primary-assistant switch between the steps
    /// grants nothing and asks again; Not now and `.unavailable` grant
    /// nothing and keep the recording.
    func testTranscriptionConsentIsDisclosedThenConfirmedForThatExactProvider() async {
        typealias Request = CaptureTranscriptionConsentRequest
        let held = UUID()
        let other = UUID()
        var server: VoiceNoteProvider? = .openrouter
        var primary = "@raymond:test"
        var granted: [Request] = []
        var heldGranted: [(UUID, Request)] = []
        var current = VoiceCaptureSettingsState(
            microphone: .allowed, routingConsent: false, room: .ready,
            agents: [.init(userID: "@raymond:test", name: "Raymond", aliases: [])],
            held: [.init(id: held, reason: .transcriptionConsentRequired, file: nil, targetAssistantUserID: "@raymond:test"),
                   .init(id: other, reason: .roomChanged, file: nil, targetAssistantUserID: "@raymond:test")]
        )
        // The live contract: nil checks only; a confirmation grants only when
        // it names this assistant and the provider it still advertises, else
        // the current question comes back.
        func consent(_ confirming: Request?, for assistant: String) throws -> Request? {
            guard let server else { throw VoiceNoteMatrixError.unavailable }
            let live = Request(assistantUserID: assistant, provider: server)
            guard let confirming, confirming == live else { return live }
            granted.append(confirming)
            return nil
        }
        let model = VoiceCaptureSettingsModel(state: current, operations: .init(
            refresh: { current },
            allowMicrophone: {},
            allowRouting: { confirming in
                let next = try consent(confirming, for: primary)
                if next == nil { current.routingConsent = true }
                return next
            },
            createRoom: {},
            cancel: { _ in .cancelled },
            decide: { _, _ in },
            setAliases: { _, _ in },
            retryNow: {},
            allowHeldTranscription: { id, confirming in
                let next = try consent(confirming, for: "@raymond:test")
                if next == nil, let confirming {
                    heldGranted.append((id, confirming))
                    current.held.removeAll { $0.id == id && $0.reason == .transcriptionConsentRequired }
                }
                return next
            },
            deleteHeld: { _ in },
            openChat: {},
            openSystemSettings: {}
        ))

        let raymondOpenRouter = Request(assistantUserID: "@raymond:test", provider: .openrouter)
        // Step 1 names OpenRouter and grants nothing.
        await model.allowRouting()
        XCTAssertEqual(model.routingDisclosure, raymondOpenRouter)
        XCTAssertEqual(granted, [])
        XCTAssertFalse(model.state.routingConsent)
        // A confirmation the page is not showing is ignored.
        await model.confirmRouting(Request(assistantUserID: "@raymond:test", provider: .local))
        await model.confirmRouting(Request(assistantUserID: "@nova:test", provider: .openrouter))
        XCTAssertEqual(granted, [])
        // Not now grants nothing.
        model.dismissRoutingDisclosure()
        XCTAssertNil(model.routingDisclosure)
        XCTAssertEqual(granted, [])

        // The server switches between the steps: nothing is granted and the
        // page asks about the new provider instead.
        await model.allowRouting()
        server = .openai
        await model.confirmRouting(raymondOpenRouter)
        XCTAssertEqual(granted, [])
        XCTAssertEqual(model.routingDisclosure, Request(assistantUserID: "@raymond:test", provider: .openai))
        server = .openrouter

        // The primary assistant switches between the steps to one that also
        // advertises OpenRouter: nothing is granted, the page asks about it.
        await model.allowRouting()
        XCTAssertEqual(model.routingDisclosure, raymondOpenRouter)
        primary = "@nova:test"
        await model.confirmRouting(raymondOpenRouter)
        XCTAssertEqual(granted, [])
        XCTAssertFalse(model.state.routingConsent)
        XCTAssertEqual(model.routingDisclosure, Request(assistantUserID: "@nova:test", provider: .openrouter))
        primary = "@raymond:test"

        await model.allowRouting()
        await model.confirmRouting(raymondOpenRouter)
        XCTAssertEqual(granted, [raymondOpenRouter])
        XCTAssertNil(model.routingDisclosure)
        XCTAssertTrue(model.state.routingConsent)

        // Held row: the same two steps; only this recording is released.
        await model.allowHeldTranscription(held)
        XCTAssertEqual(model.heldTranscription[held], raymondOpenRouter)
        XCTAssertEqual(model.state.held.map(\.id), [held, other], "checking keeps the recording held")
        await model.confirmHeldTranscription(held, request: raymondOpenRouter)
        XCTAssertEqual(heldGranted.map { $0.0 }, [held])
        XCTAssertEqual(heldGranted.map { $0.1 }, [raymondOpenRouter])
        XCTAssertEqual(model.state.held.map(\.id), [other], "the unrelated roomChanged hold is untouched")
        XCTAssertNil(model.heldTranscription[held])

        // An unfamiliar provider: honest failure, nothing granted or released.
        server = nil
        current.held.append(.init(id: held, reason: .transcriptionConsentRequired, file: nil,
                                  targetAssistantUserID: "@raymond:test"))
        await model.refresh()
        await model.allowHeldTranscription(held)
        XCTAssertTrue(model.lastActionFailed)
        XCTAssertEqual(model.failed, .heldConsent(held))
        XCTAssertNil(model.heldTranscription[held])
        XCTAssertEqual(heldGranted.count, 1)
        XCTAssertEqual(model.state.held.map(\.id), [other, held])
    }

    /// "Try now" that ran and failed again says so instead of looking done.
    func testTryNowThatRunsAndFailsShowsItsError() async {
        var tries = 0
        var fails = true
        let state = VoiceCaptureSettingsState(microphone: .allowed, routingConsent: true, room: .ready, waiting: 1)
        let model = VoiceCaptureSettingsModel(state: state, operations: .init(
            refresh: { state },
            allowMicrophone: {},
            allowRouting: { _ in nil },
            createRoom: {},
            cancel: { _ in .cancelled },
            decide: { _, _ in },
            setAliases: { _, _ in },
            retryNow: {
                tries += 1
                if fails { throw CaptureDelivery.Failure.transcriptionUnavailable }
            },
            deleteHeld: { _ in },
            openChat: {},
            openSystemSettings: {}
        ))
        await model.retryNow()
        XCTAssertEqual(tries, 1)
        XCTAssertTrue(model.lastActionFailed)
        XCTAssertEqual(model.failed, .retry)
        fails = false
        await model.retryNow()
        XCTAssertEqual(tries, 2)
        XCTAssertFalse(model.lastActionFailed)
        XCTAssertNil(model.failed)
    }

    /// R3 P1: a pass-level "Try now" failure (a queue read) whose refresh
    /// lists nothing waiting keeps its error, and the row that renders it, on
    /// the page until the next "Try now" succeeds.
    func testTryNowPassLevelFailureKeepsItsErrorWhenNothingIsListedWaiting() async {
        var waiting = 1
        var fails = true
        let model = VoiceCaptureSettingsModel(
            state: VoiceCaptureSettingsState(microphone: .allowed, routingConsent: true, room: .ready, waiting: 1),
            operations: .init(
                refresh: {
                    VoiceCaptureSettingsState(microphone: .allowed, routingConsent: true, room: .ready,
                                              waiting: waiting)
                },
                allowMicrophone: {},
                allowRouting: { _ in nil },
                createRoom: {},
                cancel: { _ in .cancelled },
                decide: { _, _ in },
                setAliases: { _, _ in },
                retryNow: {
                    if fails {
                        // The queue could not be read: the pass failed and
                        // the refresh projects zero waiting items.
                        waiting = 0
                        throw CaptureManualPasses.Failure.passFailed
                    }
                },
                deleteHeld: { _ in },
                openChat: {},
                openSystemSettings: {}
            ))
        XCTAssertTrue(model.showsRetry)
        await model.retryNow()
        XCTAssertEqual(model.state.waiting, 0)
        XCTAssertTrue(model.lastActionFailed)
        XCTAssertEqual(model.failed, .retry)
        XCTAssertTrue(model.showsRetry, "the retry error stays on the page with nothing waiting")

        // A later refresh still showing nothing waiting does not hide it.
        await model.refresh()
        XCTAssertEqual(model.failed, .retry)
        XCTAssertTrue(model.showsRetry)

        // The next "Try now" that succeeds clears it, and the row goes.
        fails = false
        await model.retryNow()
        XCTAssertFalse(model.lastActionFailed)
        XCTAssertNil(model.failed)
        XCTAssertFalse(model.showsRetry)

        // With recordings waiting the row shows regardless of errors.
        waiting = 2
        await model.refresh()
        XCTAssertTrue(model.showsRetry)
    }

    /// A `roomChanged` row (owner's 1.0.17 screenshot) shows its destination
    /// before anything is sent, follows the fresh check on confirm, and never
    /// confirms a proposal it isn't showing.
    func testHeldRecoveryShowsDestinationBeforeSendingAndFollowsFreshChecks() async {
        let id = UUID()
        let raymond = CaptureDestination(assistantUserID: "@raymond:test", roomID: "!raymond:test",
                                         name: "Raymond", isPrimary: false)
        let moved = CaptureDestination(assistantUserID: "@raymond:test", roomID: "!raymond-new:test",
                                       name: "Raymond", isPrimary: false)
        let proposal = CaptureDelivery.HeldRecoveryProposal(id: id, destination: raymond,
                                                            previousRoomID: "!raymond-old:test", attempts: 1)
        let fresh = CaptureDelivery.HeldRecoveryProposal(id: id, destination: moved,
                                                         previousRoomID: "!raymond-old:test", attempts: 1)
        var current = VoiceCaptureSettingsState(held: [.init(id: id, reason: .roomChanged, file: nil)])
        var confirmed: [CaptureDelivery.HeldRecoveryProposal] = []
        var next = CaptureDelivery.HeldRecoveryResult.changed(.confirm(fresh))
        let model = VoiceCaptureSettingsModel(state: current, operations: .init(
            refresh: { current },
            allowMicrophone: {},
            allowRouting: { _ in nil },
            createRoom: {},
            cancel: { _ in .cancelled },
            decide: { _, _ in },
            setAliases: { _, _ in },
            retryNow: {},
            checkHeldRecovery: { _ in .confirm(proposal) },
            confirmHeldRecovery: { shown in
                confirmed.append(shown)
                if next == .queued { current.held = [] }
                return next
            },
            deleteHeld: { _ in },
            openChat: {},
            openSystemSettings: {}
        ))

        await model.confirmHeldRecovery(proposal)
        XCTAssertTrue(confirmed.isEmpty, "nothing is sent without a shown destination")
        await model.checkHeldRecovery(id)
        XCTAssertEqual(model.heldRecovery[id], .confirm(proposal))
        XCTAssertTrue(confirmed.isEmpty, "checking never sends")

        await model.confirmHeldRecovery(proposal)
        XCTAssertEqual(confirmed, [proposal])
        XCTAssertEqual(model.heldRecovery[id], .confirm(fresh), "a changed room asks again")
        await model.confirmHeldRecovery(proposal)
        XCTAssertEqual(confirmed.count, 1, "a stale proposal can't be confirmed")

        next = .queued
        await model.confirmHeldRecovery(fresh)
        XCTAssertEqual(confirmed, [proposal, fresh])
        XCTAssertNil(model.heldRecovery[id], "a released row drops its prompt")
        XCTAssertTrue(model.state.held.isEmpty)
        XCTAssertFalse(model.lastActionFailed)
    }

    func testBlockedHeldRecoveryKeepsShareAndDeleteAndDeleteClearsThePrompt() async {
        let id = UUID()
        var current = VoiceCaptureSettingsState(held: [.init(id: id, reason: .roomChanged, file: nil)])
        var deleted: [UUID] = []
        let model = VoiceCaptureSettingsModel(state: current, operations: .init(
            refresh: { current },
            allowMicrophone: {},
            allowRouting: { _ in nil },
            createRoom: {},
            cancel: { _ in .cancelled },
            decide: { _, _ in },
            setAliases: { _, _ in },
            retryNow: {},
            checkHeldRecovery: { _ in .blocked(.assistantUnavailable) },
            confirmHeldRecovery: { _ in
                XCTFail("a blocked row never confirms")
                return .queued
            },
            deleteHeld: { id in
                deleted.append(id)
                current.held.removeAll { $0.id == id }
            },
            openChat: {},
            openSystemSettings: {}
        ))

        await model.checkHeldRecovery(id)
        XCTAssertEqual(model.heldRecovery[id], .blocked(.assistantUnavailable))
        XCTAssertEqual(model.state.held.map(\.id), [id], "a blocked recording stays held")
        await model.deleteHeld(id)
        XCTAssertEqual(deleted, [id])
        XCTAssertNil(model.heldRecovery[id])
    }

    /// Owner 1.0.18: tapping Check and send left the row exactly as it was.
    /// A check that still can't resolve now says when it last tried, so
    /// every tap visibly lands, and the button stays a working retry.
    func testEveryUnresolvedCheckShowsWhenItLastTriedAndAResolvedCheckClearsIt() async {
        let id = UUID()
        let raymond = CaptureDestination(assistantUserID: "@raymond:test", roomID: "!raymond:test",
                                         name: "Raymond", isPrimary: false)
        let proposal = CaptureDelivery.HeldRecoveryProposal(id: id, destination: raymond,
                                                            previousRoomID: nil, attempts: 1)
        let current = VoiceCaptureSettingsState(held: [.init(id: id, reason: .roomChanged, file: nil)])
        var answer = CaptureDelivery.HeldRecoveryCheck.blocked(.checking)
        var checks = 0
        let model = VoiceCaptureSettingsModel(state: current, operations: .init(
            refresh: { current },
            allowMicrophone: {},
            allowRouting: { _ in nil },
            createRoom: {},
            cancel: { _ in .cancelled },
            decide: { _, _ in },
            setAliases: { _, _ in },
            retryNow: {},
            checkHeldRecovery: { _ in
                checks += 1
                return answer
            },
            confirmHeldRecovery: { _ in
                XCTFail("checking never confirms")
                return .queued
            },
            deleteHeld: { _ in },
            openChat: {},
            openSystemSettings: {}
        ))
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        model.now = { clock }

        await model.checkHeldRecovery(id)
        XCTAssertEqual(model.heldRecovery[id], .blocked(.checking))
        XCTAssertEqual(model.heldRecoveryCheckedAt[id], clock)
        XCTAssertFalse(model.busy.contains(.heldRecovery(id)), "the retry button is enabled again")

        clock += 7
        await model.checkHeldRecovery(id)
        XCTAssertEqual(checks, 2, "each tap runs a new check")
        XCTAssertEqual(model.heldRecoveryCheckedAt[id], clock, "the row changes on every tap")

        answer = .confirm(proposal)
        await model.checkHeldRecovery(id)
        XCTAssertEqual(model.heldRecovery[id], .confirm(proposal))
        XCTAssertNil(model.heldRecoveryCheckedAt[id])
        XCTAssertFalse(model.lastActionFailed)
    }

    func testTranscriptionConsentCacheIsScopedPerUserAndAssistant() throws {
        let suite = "VoiceCaptureSettingsStateTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertFalse(VoiceCaptureTranscriptionConsentCache.isGranted(userID: "@a:test", assistantUserID: "@atum:test", defaults: defaults))
        VoiceCaptureTranscriptionConsentCache.grant(userID: "@a:test", assistantUserID: "@atum:test", provider: .groq,
                                                    defaults: defaults)
        XCTAssertTrue(VoiceCaptureTranscriptionConsentCache.isGranted(userID: "@a:test", assistantUserID: "@atum:test", defaults: defaults))
        XCTAssertEqual(VoiceCaptureTranscriptionConsentCache.grantedProvider(userID: "@a:test", assistantUserID: "@atum:test",
                                                                             defaults: defaults), .groq)
        XCTAssertFalse(VoiceCaptureTranscriptionConsentCache.isGranted(userID: "@a:test", assistantUserID: "@nova:test", defaults: defaults))
        XCTAssertFalse(VoiceCaptureTranscriptionConsentCache.isGranted(userID: "@b:test", assistantUserID: "@atum:test", defaults: defaults))

        VoiceCaptureTranscriptionConsentCache.clear(for: "@a:test", defaults: defaults)
        XCTAssertFalse(VoiceCaptureTranscriptionConsentCache.isGranted(userID: "@a:test", assistantUserID: "@atum:test", defaults: defaults))
        XCTAssertNil(VoiceCaptureTranscriptionConsentCache.grantedProvider(userID: "@a:test", assistantUserID: "@atum:test",
                                                                           defaults: defaults))
    }

    /// REQ-CAPTURE-DELIVERY-01: the readiness mark follows the server. A
    /// `.required` (e.g. the assistant switched to OpenRouter) or
    /// `.unavailable` answer drops it; a pre-provider mark is not trusted as
    /// provider-checked; other assistants' marks are untouched.
    func testTranscriptionConsentCacheFollowsServerAnswersPerProvider() throws {
        let suite = "VoiceCaptureSettingsStateTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        typealias Cache = VoiceCaptureTranscriptionConsentCache
        let user = "@a:test"

        // A mark the previous build wrote (assistant only, no provider).
        let legacyKey = "capture.transcriptionConsent."
            + SHA256.hash(data: Data(user.utf8)).map { String(format: "%02x", $0) }.joined()
        defaults.set(["@raymond:test"], forKey: legacyKey)
        XCTAssertTrue(Cache.isGranted(userID: user, assistantUserID: "@raymond:test", defaults: defaults))
        XCTAssertNil(Cache.grantedProvider(userID: user, assistantUserID: "@raymond:test", defaults: defaults),
                     "a legacy mark is re-checked online, never taken as provider-checked")

        Cache.record(.allowed(.local), userID: user, assistantUserID: "@raymond:test", defaults: defaults)
        Cache.record(.allowed(.openai), userID: user, assistantUserID: "@atum:test", defaults: defaults)
        XCTAssertEqual(Cache.grantedProvider(userID: user, assistantUserID: "@raymond:test", defaults: defaults), .local)

        Cache.record(.required(.openrouter), userID: user, assistantUserID: "@raymond:test", defaults: defaults)
        XCTAssertFalse(Cache.isGranted(userID: user, assistantUserID: "@raymond:test", defaults: defaults))
        XCTAssertNil(Cache.grantedProvider(userID: user, assistantUserID: "@raymond:test", defaults: defaults))
        XCTAssertEqual(Cache.grantedProvider(userID: user, assistantUserID: "@atum:test", defaults: defaults), .openai)

        Cache.record(.allowed(.openrouter), userID: user, assistantUserID: "@raymond:test", defaults: defaults)
        XCTAssertEqual(Cache.grantedProvider(userID: user, assistantUserID: "@raymond:test", defaults: defaults), .openrouter)
        Cache.record(.unavailable, userID: user, assistantUserID: "@raymond:test", defaults: defaults)
        XCTAssertFalse(Cache.isGranted(userID: user, assistantUserID: "@raymond:test", defaults: defaults))
        XCTAssertTrue(Cache.isGranted(userID: user, assistantUserID: "@atum:test", defaults: defaults))
    }

    // MARK: History before delivery attaches (1.0.17 "can't find recordings")

    func testHistoryListsAPreUpdateV1RecordingWithoutWritingAnything() throws {
        let root = captureTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        // A v1 manifest, as an earlier build wrote it: `deviceID`, no target,
        // and an older generation of the same account.
        let legacy = try enqueue(UUID(), in: queue)
        let meta = try queue.files(id: legacy, owner: owner).directory.appendingPathComponent("meta.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: meta)) as? [String: Any])
        json["v"] = 1
        json["deviceID"] = json.removeValue(forKey: "startDeviceId")
        json["generation"] = UUID().uuidString
        json.removeValue(forKey: "targetAssistantUserID")
        json.removeValue(forKey: "targetRoomID")
        try JSONSerialization.data(withJSONObject: json).write(to: meta)
        let held = try enqueue(UUID(), in: queue)
        try queue.updateDelivery(id: held, owner: owner) {
            $0.state = .uploading
            $0.lastError = "transcriptionConsentRequired"
        }
        let interrupted = try enqueue(UUID(), in: queue)
        try queue.updateDelivery(id: interrupted, owner: owner) { $0.state = .uploading }
        let stranger = CaptureQueue.Owner(account: ShareAccount(userID: "@stranger:test", generation: UUID()),
                                          deviceID: "TEST-DEVICE")
        _ = try queue.begin(id: UUID(), owner: stranger, recordedAt: start, timeZone: .gmt, source: .control)
        let before = try snapshot(root)

        let state = VoiceCaptureSettingsState.history(owner: owner, queue: queue, protectedDataAvailable: true,
                                                      primaryAssistantUserID: "@raymond:test")
        XCTAssertEqual(state.access, .historyOnly)
        let rows = Dictionary(uniqueKeysWithValues: state.recordings.map { ($0.id, $0) })
        XCTAssertEqual(Set(rows.keys), [legacy, held, interrupted], "another account's recording was listed")
        XCTAssertEqual(rows[legacy]?.delivery, .onPhone)
        XCTAssertEqual(rows[legacy]?.assistantUserID, "@raymond:test")
        XCTAssertEqual(rows[held]?.delivery, .held(.transcriptionConsentRequired))
        XCTAssertEqual(rows[interrupted]?.delivery, .onPhone, "nothing is sending while delivery is detached")
        XCTAssertEqual(state.held.map(\.id), [held])
        XCTAssertNotNil(state.held.first?.file, "a held recording stays shareable")
        XCTAssertEqual(state.waiting, 2)
        XCTAssertEqual(state.summary, .needsAction(1))
        XCTAssertEqual(try snapshot(root), before, "reading the history wrote to the store")
    }

    func testHistoryIsLockedWithoutAnOwnerOrReadableProtectedData() throws {
        let root = captureTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        _ = try enqueue(UUID(), in: queue)
        for state in [
            VoiceCaptureSettingsState.history(owner: nil, queue: queue, protectedDataAvailable: true),
            VoiceCaptureSettingsState.history(owner: owner, queue: queue, protectedDataAvailable: false),
            VoiceCaptureSettingsState.history(owner: owner, queue: nil, protectedDataAvailable: true),
        ] {
            XCTAssertEqual(state, .locked)
            XCTAssertTrue(state.recordings.isEmpty)
            XCTAssertEqual(state.summary, .unavailable)
        }
        let empty = VoiceCaptureSettingsState.history(owner: owner, queue: CaptureQueue(root: captureTestDirectory()),
                                                      protectedDataAvailable: true)
        XCTAssertEqual(empty.access, .historyOnly)
        XCTAssertEqual(empty.summary, .connecting)
    }

    func testReadOnlyOperationsRefuseEverySetupAndSendRoute() async {
        let model = VoiceCaptureSettingsModel(state: .locked, operations: .readOnly(refresh: { .locked }))
        await model.allowRouting()
        XCTAssertTrue(model.lastActionFailed)
        await model.createRoom()
        XCTAssertTrue(model.lastActionFailed)
        await model.allowHeldTranscription(UUID())
        XCTAssertTrue(model.lastActionFailed)
        XCTAssertEqual(model.summary, .unavailable)
    }

    /// Every file under `root`, path and bytes.
    private func snapshot(_ root: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = enumerator?.nextObject() as? URL {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            files[url.path] = try Data(contentsOf: url)
        }
        return files
    }

    private func enqueue(_ id: UUID, in queue: CaptureQueue) throws -> UUID {
        let caf = try queue.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt, source: .control)
        try Data([1]).write(to: caf)
        let files = try queue.files(id: id, owner: owner)
        try CaptureContractFixture.oggHeader.write(to: files.ogg)
        try queue.markEncoding(id)
        try queue.enqueue(id, metadata: XCTUnwrap(VoiceNoteMetadata(duration: 500, waveform: [12])))
        return id
    }
}
