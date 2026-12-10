import AtumChat
import Foundation
import SwiftUI
import XCTest
@testable import AtumMobile

/// REQ-APPLE-INTEGRATIONS-01 Wave 3 (S4m-Bridge): the to-device bridge over
/// an in-memory transport and an in-memory Apple-sources service. Every path
/// is deterministic; no Synapse, EventKit or Contacts is touched.
@MainActor
final class AppleDeviceBridgeTests: XCTestCase {
    private static let owner = "@owner:atum.test"
    private static let assistant = "@cos:atum.test"
    private static let assistantDevice = "ASSISTDEV"
    private static let phoneDevice = "PHONEDEV"
    private static let room = "!room:atum.test"

    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppleDeviceBridgeTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Origin hint

    func testOriginHintCarriesEmptyAppleListWhenEverySourceIsOff() async throws {
        let h = try await Harness(directory: directory)
        await h.bridge.recordOwnSend(roomID: Self.room, eventID: "$turn1")
        let origins = h.transport.sent(.origin)
        XCTAssertEqual(origins.count, 1)
        XCTAssertEqual(origins[0].recipients, [Self.assistant: ["*"]])
        let hint = try AppleOriginHint.parse(origins[0].content)
        XCTAssertEqual(hint.sources, [])
        XCTAssertEqual(hint.roomID, Self.room)
        XCTAssertEqual(hint.eventID, "$turn1")
        XCTAssertEqual(hint.deviceID, Self.phoneDevice)
        XCTAssertTrue(hint.foreground)
        XCTAssertTrue(origins[0].content.contains("\"apple_capable\":true"))
        XCTAssertEqual(h.engine.gate.ownSends.entry(for: "$turn1", now: h.knobs.now)?.nonce, hint.nonce)
    }

    func testOriginHintListsReadySourcesOnlyWhileAIConsentIsOn() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.calendar)
        h.knobs.consent = false
        await h.bridge.recordOwnSend(roomID: Self.room, eventID: "$turn1")
        h.knobs.consent = true
        await h.bridge.recordOwnSend(roomID: Self.room, eventID: "$turn2")
        let hints = try h.transport.sent(.origin).map { try AppleOriginHint.parse($0.content) }
        XCTAssertEqual(hints.map(\.sources), [[], [.calendar]])
    }

    func testOriginHintSkipsOtherRoomsAndRepeatsOfTheSameTurn() async throws {
        let h = try await Harness(directory: directory)
        await h.bridge.recordOwnSend(roomID: "!people:atum.test", eventID: "$turn1")
        await h.bridge.recordOwnSend(roomID: Self.room, eventID: "$turn2")
        await h.bridge.recordOwnSend(roomID: Self.room, eventID: "$turn2")
        XCTAssertEqual(h.transport.sent(.origin).count, 1)
    }

    // MARK: Admission

    func testNonceBoundReadIsAnsweredOnlyToTheExactSenderDevice() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.calendar)
        h.service.events = [AppleCalendarEventRow(title: "Standup", start: h.knobs.now, end: h.knobs.now + 900,
                                                  allDay: false, location: nil, calendarName: "Work")]
        let nonce = try await h.turn("$turn1")
        await h.bridge.receive(h.request(id: "r1", args: .calendarEvents(start: h.knobs.now, end: h.knobs.now + 86_400,
                                                                         limit: 10), nonce: nonce))
        let responses = h.transport.sent(.response)
        XCTAssertEqual(responses.count, 1)
        XCTAssertEqual(responses[0].recipients, [Self.assistant: [Self.assistantDevice]])
        let response = try AppleDeviceResponse.parse(responses[0].content)
        XCTAssertEqual(response.status, .ok)
        XCTAssertTrue(responses[0].content.contains("Standup"))
        XCTAssertEqual(h.service.calls, ["calendarEvents"])
    }

    func testCleartextWrongSenderRedShieldWrongNonceAndUnprovenRoomAreDroppedWithNoDeviceCall() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.calendar)
        let nonce = try await h.turn("$turn1")
        let args = AppleDeviceArgs.calendarEvents(start: h.knobs.now, end: h.knobs.now + 3_600, limit: 5)
        await h.bridge.receive(h.request(id: "a", args: args, nonce: nonce,
                                         transport: AppleDeviceTransportFacts(isEncrypted: false, attestedSenderID: nil,
                                                                              senderDeviceID: nil)))
        await h.bridge.receive(h.request(id: "b", args: args, nonce: nonce,
                                         transport: .init(isEncrypted: true, attestedSenderID: "@mallory:atum.test",
                                                          senderDeviceID: "EVIL")))
        await h.bridge.receive(h.request(id: "c", args: args, nonce: nonce,
                                         transport: .init(isEncrypted: true, attestedSenderID: Self.assistant,
                                                          senderDeviceID: Self.assistantDevice,
                                                          shieldRedFlag: .unknownDevice)))
        await h.bridge.receive(h.request(id: "d", args: args, nonce: nonce,
                                         transport: .init(isEncrypted: true, attestedSenderID: Self.assistant,
                                                          senderDeviceID: "")))
        await h.bridge.receive(h.request(id: "e", args: args, nonce: String(repeating: "0", count: 64)))
        h.knobs.roomProven = false
        await h.bridge.receive(h.request(id: "f", args: args, nonce: nonce))
        XCTAssertTrue(h.transport.sent(.response).isEmpty)
        XCTAssertTrue(h.service.calls.isEmpty)
    }

    func testMalformedAndUnknownOperationRequestsAreDropped() async throws {
        let h = try await Harness(directory: directory)
        _ = try await h.turn("$turn1")
        for content in ["{}", "not json", #"{"v":1,"id":"x","op":"notes.read","args":{},"room_id":"!room:atum.test","owner_event_id":"$turn1","nonce":"n","expires_at":1}"#] {
            await h.bridge.receive(AppleInboundToDevice(eventType: AppleDeviceWire.EventType.request.rawValue,
                                                        content: content, transport: Harness.assistantTransport))
        }
        XCTAssertTrue(h.transport.sent(.response).isEmpty)
        XCTAssertTrue(h.service.calls.isEmpty)
    }

    func testAIConsentOffRefusesEveryOperationWithSourceOffAndNoDeviceCall() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.calendar)
        let nonce = try await h.turn("$turn1")
        h.knobs.consent = false
        // `status` reads no source: plain `source_off`, no card.
        await h.bridge.receive(h.request(id: "r1", args: .status, nonce: nonce))
        XCTAssertNil(h.engine.prompts.active)
        // A source read on a turn typed here offers the AI-consent prerequisite
        // first; Allow without consent being granted still releases nothing.
        let task = Task { await h.bridge.receive(h.request(id: "r2", args: .calendarEvents(
            start: h.knobs.now, end: h.knobs.now + 60, limit: 1), nonce: nonce)) }
        let prompt = try await h.waitForPrompt()
        guard case let .consent(_, _, source, requiresAIConsentFirst) = prompt else { return XCTFail("expected consent") }
        XCTAssertEqual(source, .calendar)
        XCTAssertTrue(requiresAIConsentFirst)
        h.engine.prompts.resolve(id: prompt.id, outcome: .allowed)
        await task.value
        XCTAssertEqual(try h.statuses(), [.sourceOff, .sourceOff])
        XCTAssertTrue(h.service.calls.isEmpty)
    }

    func testRequestWhileBackgroundedAnswersPhoneNotOpen() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.calendar)
        let nonce = try await h.turn("$turn1")
        h.scene(.background)
        await h.bridge.receive(h.request(id: "r1", args: .calendarEvents(start: h.knobs.now, end: h.knobs.now + 60,
                                                                         limit: 1), nonce: nonce))
        XCTAssertEqual(try h.statuses(), [.phoneNotOpen])
        XCTAssertTrue(h.service.calls.isEmpty)
    }

    // MARK: Writes (OD-2, ledger)

    func testLocalUnsubscribedDestinationAutoSavesWithNoPrompt() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        h.service.target = AppleWriteTarget(calendarID: "local", name: "On My iPhone", verifiedPersonal: true)
        let nonce = try await h.turn("$turn1")
        await h.bridge.receive(h.request(id: "w1", effectID: "e1", args: Self.reminder(external: false), nonce: nonce))
        XCTAssertEqual(try h.statuses(), [.ok])
        XCTAssertEqual(h.service.calls, ["writeTarget", "createReminder"])
        XCTAssertTrue(h.transport.sent(.progress).isEmpty)
        XCTAssertEqual(h.engine.ledger?.ledger.record(effectID: "e1")?.state, .done)
    }

    func testICloudDestinationShowsTheExactPreviewAndSavesOnlyAfterConfirm() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        let nonce = try await h.turn("$turn1")
        let task = Task { await h.bridge.receive(h.request(id: "w1", effectID: "e1", args: Self.reminder(external: false),
                                                           nonce: nonce)) }
        let prompt = try await h.waitForPrompt()
        guard case let .confirm(_, owner, preview) = prompt else { return XCTFail("expected confirm") }
        XCTAssertEqual(owner, "$turn1")
        XCTAssertEqual(preview.reason, .destinationUnverifiedOrShared)
        XCTAssertEqual(preview.destinationName, "Reminders")
        XCTAssertEqual(preview.title, "Buy milk")
        XCTAssertEqual(try AppleDeviceProgress.parse(h.transport.sent(.progress)[0].content).waiting, .confirm)
        XCTAssertEqual(h.service.calls, ["writeTarget"])
        h.engine.prompts.resolve(id: prompt.id, outcome: .confirmed)
        await task.value
        XCTAssertEqual(try h.statuses(), [.ok])
        XCTAssertEqual(h.service.calls, ["writeTarget", "createReminder"])
    }

    func testExternalContentForcesConfirmEvenForALocalDestination() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        h.service.target = AppleWriteTarget(calendarID: "local", name: "On My iPhone", verifiedPersonal: true)
        let nonce = try await h.turn("$turn1")
        let task = Task { await h.bridge.receive(h.request(id: "w1", effectID: "e1", args: Self.reminder(external: true),
                                                           nonce: nonce)) }
        let prompt = try await h.waitForPrompt()
        guard case let .confirm(_, _, preview) = prompt else { return XCTFail("expected confirm") }
        XCTAssertEqual(preview.reason, .externalContentRead)
        h.engine.prompts.resolve(id: prompt.id, outcome: .dismissed)
        await task.value
        XCTAssertEqual(try h.statuses(), [.cancelled])
        XCTAssertEqual(h.service.calls, ["writeTarget"])
        XCTAssertEqual(h.engine.ledger?.ledger.record(effectID: "e1")?.outcome?.status, .cancelled)
    }

    func testConfirmTimeoutAnswersConfirmRequiredAndSavesNothing() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        let nonce = try await h.turn("$turn1")
        let task = Task { await h.bridge.receive(h.request(id: "w1", effectID: "e1", args: Self.reminder(external: false),
                                                           nonce: nonce)) }
        let prompt = try await h.waitForPrompt()
        h.engine.prompts.resolve(id: prompt.id, outcome: .timedOut)
        await task.value
        XCTAssertEqual(try h.statuses(), [.confirmRequired])
        XCTAssertFalse(h.service.calls.contains("createReminder"))
    }

    func testDuplicateEffectIDReturnsTheStoredOutcomeWithoutASecondSave() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        h.service.target = AppleWriteTarget(calendarID: "local", name: "On My iPhone", verifiedPersonal: true)
        let nonce = try await h.turn("$turn1")
        await h.bridge.receive(h.request(id: "w1", effectID: "e1", args: Self.reminder(external: false), nonce: nonce))
        await h.bridge.receive(h.request(id: "w2", effectID: "e1", args: Self.reminder(external: false), nonce: nonce))
        let responses = try h.transport.sent(.response).map { try AppleDeviceResponse.parse($0.content) }
        XCTAssertEqual(responses.map(\.status), [.ok, .ok])
        XCTAssertEqual(responses[0].result, responses[1].result)
        XCTAssertEqual(h.service.calls.filter { $0 == "createReminder" }.count, 1)
    }

    func testCrashRecoveryTurnsAPendingWriteIntoOutcomeUnknownOnRelaunch() async throws {
        let first = try await Harness(directory: directory)
        await first.enable(.reminders)
        let nonce = try await first.turn("$turn1")
        let request = first.parsedRequest(id: "w1", effectID: "e1", args: Self.reminder(external: false), nonce: nonce)
        XCTAssertEqual(try first.engine.ledger?.begin(request, turnExpiresAt: first.knobs.now + 600,
                                                      now: first.knobs.now), .proceed)
        // The process dies here. The relaunched app binds the same account.
        let relaunched = try await Harness(directory: directory)
        await relaunched.enable(.reminders)
        relaunched.engine.gate = first.engine.gate
        XCTAssertEqual(relaunched.engine.ledger?.recoveredInFlight, 1)
        await relaunched.bridge.receive(relaunched.request(id: "w2", effectID: "e1",
                                                           args: Self.reminder(external: false), nonce: nonce))
        XCTAssertEqual(try relaunched.statuses(), [.outcomeUnknown])
        XCTAssertTrue(relaunched.service.calls.isEmpty)
    }

    func testAmbiguousSaveFailureIsOutcomeUnknownAndNeverRetried() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        h.service.target = AppleWriteTarget(calendarID: "local", name: "On My iPhone", verifiedPersonal: true)
        h.service.saveError = .saveFailed
        let nonce = try await h.turn("$turn1")
        await h.bridge.receive(h.request(id: "w1", effectID: "e1", args: Self.reminder(external: false), nonce: nonce))
        h.service.saveError = nil
        await h.bridge.receive(h.request(id: "w2", effectID: "e1", args: Self.reminder(external: false), nonce: nonce))
        XCTAssertEqual(try h.statuses(), [.outcomeUnknown, .outcomeUnknown])
        XCTAssertEqual(h.service.calls.filter { $0 == "createReminder" }.count, 1)
    }

    func testUndeliveredResponseIsResentOnceWithoutReExecuting() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        h.service.target = AppleWriteTarget(calendarID: "local", name: "On My iPhone", verifiedPersonal: true)
        let nonce = try await h.turn("$turn1")
        h.transport.failures = [[Self.assistant: [Self.assistantDevice]], [Self.assistant: [Self.assistantDevice]]]
        await h.bridge.receive(h.request(id: "w1", effectID: "e1", args: Self.reminder(external: false), nonce: nonce))
        let responses = h.transport.sent(.response)
        XCTAssertEqual(responses.count, 2, "one send and exactly one retry")
        XCTAssertEqual(responses[0].content, responses[1].content)
        XCTAssertEqual(h.service.calls.filter { $0 == "createReminder" }.count, 1)
    }

    // MARK: Cancel, Stop, scene

    func testCancelIsBoundToThePendingRequestsSenderAndDevice() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        let nonce = try await h.turn("$turn1")
        let task = Task { await h.bridge.receive(h.request(id: "w1", effectID: "e1", args: Self.reminder(external: false),
                                                           nonce: nonce)) }
        let prompt = try await h.waitForPrompt()
        let cancel = AppleDeviceCancel(id: "w1").contentJSON
        let type = AppleDeviceWire.EventType.cancel.rawValue
        await h.bridge.receive(AppleInboundToDevice(eventType: type, content: cancel, transport: .init(
            isEncrypted: true, attestedSenderID: Self.assistant, senderDeviceID: "OTHERDEV")))
        await h.bridge.receive(AppleInboundToDevice(eventType: type, content: cancel, transport: .init(
            isEncrypted: false, attestedSenderID: nil, senderDeviceID: nil)))
        XCTAssertEqual(h.engine.prompts.active?.id, prompt.id, "a cancel from another device is ignored")
        await h.bridge.receive(AppleInboundToDevice(eventType: type, content: cancel, transport: Harness.assistantTransport))
        await task.value
        XCTAssertNil(h.engine.prompts.active)
        XCTAssertEqual(try h.statuses(), [.cancelled])
        XCTAssertFalse(h.service.calls.contains("createReminder"))
    }

    func testLocalStopOnTheOwnerTurnCancelsItsPrompt() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        let nonce = try await h.turn("$turn1")
        let task = Task { await h.bridge.receive(h.request(id: "w1", effectID: "e1", args: Self.reminder(external: false),
                                                           nonce: nonce)) }
        _ = try await h.waitForPrompt()
        h.engine.cancelPending(ownerEventID: "$turn1")
        await task.value
        XCTAssertEqual(try h.statuses(), [.cancelled])
        XCTAssertFalse(h.service.calls.contains("createReminder"))
    }

    func testBackgroundCancelsTheConfirmAndSendsPresence() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        let nonce = try await h.turn("$turn1")
        let task = Task { await h.bridge.receive(h.request(id: "w1", effectID: "e1", args: Self.reminder(external: false),
                                                           nonce: nonce)) }
        _ = try await h.waitForPrompt()
        h.scene(.background)
        await task.value
        await h.bridge.sendBackgroundPresence()
        XCTAssertEqual(try h.statuses(), [.cancelled])
        XCTAssertFalse(h.service.calls.contains("createReminder"))
        let presence = h.transport.sent(.presence)
        XCTAssertFalse(presence.isEmpty)
        XCTAssertEqual(presence[0].recipients, [Self.assistant: ["*"]])
        XCTAssertEqual(try AppleDevicePresence.parse(presence[0].content).deviceID, Self.phoneDevice)
    }

    func testInactiveSceneKeepsThePromptSoAnOSDialogCanReturn() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        let nonce = try await h.turn("$turn1")
        let task = Task { await h.bridge.receive(h.request(id: "w1", effectID: "e1", args: Self.reminder(external: false),
                                                           nonce: nonce)) }
        let prompt = try await h.waitForPrompt()
        h.scene(.inactive)
        XCTAssertEqual(h.engine.prompts.active?.id, prompt.id)
        h.engine.prompts.resolve(id: prompt.id, outcome: .confirmed)
        await task.value
        XCTAssertEqual(try h.statuses(), [.ok])
        XCTAssertTrue(h.transport.sent(.presence).isEmpty)
    }

    func testBackgroundDuringASilentReadAnswersPhoneNotOpenAndReleasesNothing() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.calendar)
        h.service.events = [AppleCalendarEventRow(title: "Private dinner", start: h.knobs.now, end: h.knobs.now + 60,
                                                  allDay: false, location: nil, calendarName: "Home")]
        h.service.onRead = { @MainActor in h.scene(.background) }
        let nonce = try await h.turn("$turn1")
        await h.bridge.receive(h.request(id: "r1", args: .calendarEvents(start: h.knobs.now, end: h.knobs.now + 600,
                                                                         limit: 5), nonce: nonce))
        XCTAssertEqual(try h.statuses(), [.phoneNotOpen])
        XCTAssertFalse(h.transport.sent(.response).contains { $0.content.contains("Private dinner") })
    }

    // MARK: Contextual consent

    func testSourceOffShowsTheConsentCardAndCompletesTheSameTurnAfterAllow() async throws {
        let h = try await Harness(directory: directory)
        h.service.grantOnRequest[.calendar] = .fullAccess
        let nonce = try await h.turn("$turn1")
        let task = Task { await h.bridge.receive(h.request(id: "r1", args: .calendarEvents(
            start: h.knobs.now, end: h.knobs.now + 600, limit: 5), nonce: nonce)) }
        let prompt = try await h.waitForPrompt()
        guard case let .consent(_, _, source, requiresAIConsentFirst) = prompt else { return XCTFail("expected consent") }
        XCTAssertEqual(source, .calendar)
        XCTAssertFalse(requiresAIConsentFirst)
        XCTAssertEqual(try AppleDeviceProgress.parse(h.transport.sent(.progress)[0].content).waiting, .consent)
        h.engine.prompts.resolve(id: prompt.id, outcome: .allowed)
        await task.value
        XCTAssertEqual(try h.statuses(), [.ok])
        XCTAssertEqual(h.service.requestAccessCalls, [.calendar])
        XCTAssertEqual(h.engine.state.state(for: .calendar), .on)
    }

    func testNotNowSuppressesTheCardForLaterTurns() async throws {
        let h = try await Harness(directory: directory)
        let nonce = try await h.turn("$turn1")
        let task = Task { await h.bridge.receive(h.request(id: "r1", args: .calendarEvents(
            start: h.knobs.now, end: h.knobs.now + 600, limit: 5), nonce: nonce)) }
        let prompt = try await h.waitForPrompt()
        h.engine.prompts.resolve(id: prompt.id, outcome: .notNow)
        await task.value
        await h.bridge.receive(h.request(id: "r2", args: .calendarEvents(start: h.knobs.now, end: h.knobs.now + 600,
                                                                         limit: 5), nonce: nonce))
        XCTAssertEqual(try h.statuses(), [.sourceOff, .sourceOff])
        XCTAssertTrue(h.engine.state.isSuppressed(.calendar))
        XCTAssertTrue(h.service.calls.isEmpty)
    }

    // MARK: Contacts

    func testAmbiguousContactsGoThroughThePickerAndOnlyTheChosenValueLeaves() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.contacts)
        h.service.contacts = [
            AppleContactCandidate(id: "A", givenName: "Lan", familyName: "Nguyen", organization: "",
                                  phones: [AppleContactValue(id: "A#p0", kind: .phone, label: "mobile", value: "+84900000001")],
                                  emails: []),
            AppleContactCandidate(id: "B", givenName: "Lan", familyName: "Tran", organization: "Atum",
                                  phones: [AppleContactValue(id: "B#p0", kind: .phone, label: "work", value: "+84900000002")],
                                  emails: [AppleContactValue(id: "B#e0", kind: .email, label: "home", value: "lan@example.test")])
        ]
        let nonce = try await h.turn("$turn1")
        let task = Task { await h.bridge.receive(h.request(id: "c1", args: .contactsSearch(query: "Lan", limit: 5),
                                                           nonce: nonce)) }
        let prompt = try await h.waitForPrompt()
        guard case let .pickContact(_, _, query, candidates) = prompt else { return XCTFail("expected picker") }
        XCTAssertEqual(query, "Lan")
        XCTAssertEqual(candidates.count, 2)
        XCTAssertEqual(try AppleDeviceProgress.parse(h.transport.sent(.progress)[0].content).waiting, .picker)
        h.engine.prompts.resolve(id: prompt.id, outcome: .picked(contactID: "B", valueID: "B#e0"))
        await task.value
        let sent = h.transport.sent(.response)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(try AppleDeviceResponse.parse(sent[0].content).status, .ok)
        XCTAssertTrue(sent[0].content.contains("lan@example.test"))
        for leaked in ["+84900000001", "+84900000002", "Nguyen"] {
            XCTAssertFalse(sent[0].content.contains(leaked), "only the chosen value may leave the phone")
        }
    }

    func testOneUnambiguousContactIsAnsweredWithoutThePicker() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.contacts)
        h.service.contacts = [AppleContactCandidate(
            id: "A", givenName: "Minh", familyName: "Le", organization: "",
            phones: [AppleContactValue(id: "A#p0", kind: .phone, label: "mobile", value: "+84900000003")], emails: [])]
        let nonce = try await h.turn("$turn1")
        await h.bridge.receive(h.request(id: "c1", args: .contactsSearch(query: "Minh", limit: 5), nonce: nonce))
        XCTAssertEqual(try h.statuses(), [.ok])
        XCTAssertTrue(h.transport.sent(.progress).isEmpty)
    }

    func testPickerDismissedSendsNoContactData() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.contacts)
        h.service.contacts = [
            AppleContactCandidate(id: "A", givenName: "An", familyName: "Vo", organization: "",
                                  phones: [AppleContactValue(id: "A#p0", kind: .phone, label: "a", value: "+84900000004"),
                                           AppleContactValue(id: "A#p1", kind: .phone, label: "b", value: "+84900000005")],
                                  emails: [])
        ]
        let nonce = try await h.turn("$turn1")
        let task = Task { await h.bridge.receive(h.request(id: "c1", args: .contactsSearch(query: "An", limit: 5),
                                                           nonce: nonce)) }
        let prompt = try await h.waitForPrompt()
        h.engine.prompts.resolve(id: prompt.id, outcome: .dismissed)
        await task.value
        XCTAssertEqual(try h.statuses(), [.cancelled])
        XCTAssertFalse(h.transport.sent(.response)[0].content.contains("+849"))
    }

    // MARK: Teardown and sign-out

    func testStopCancelsSubscriptionsAndIgnoresLaterMessages() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.calendar)
        let nonce = try await h.turn("$turn1")
        h.bridge.stop()
        XCTAssertTrue(h.transport.subscriptions.allSatisfy(\.cancelled))
        XCTAssertEqual(h.transport.subscriptions.count, 2)
        await h.bridge.receive(h.request(id: "r1", args: .calendarEvents(start: h.knobs.now, end: h.knobs.now + 60,
                                                                         limit: 1), nonce: nonce))
        XCTAssertTrue(h.transport.sent(.response).isEmpty)
        XCTAssertTrue(h.service.calls.isEmpty)
    }

    func testSignOutPurgeForgetsTurnsSwitchesAndLedgerFiles() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        h.service.target = AppleWriteTarget(calendarID: "local", name: "On My iPhone", verifiedPersonal: true)
        let nonce = try await h.turn("$turn1")
        await h.bridge.receive(h.request(id: "w1", effectID: "e1", args: Self.reminder(external: false), nonce: nonce))
        let folder = AppleWriteLedgerStore.folder(accountID: Self.owner, directory: directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        h.engine.purge(accountID: Self.owner)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertTrue(h.engine.gate.ownSends.entries.isEmpty)
        XCTAssertNil(h.engine.ledger)
        XCTAssertEqual(h.engine.state.state(for: .reminders), .off)
        XCTAssertFalse(h.engine.state.isBound)
        await h.bridge.receive(h.request(id: "w2", effectID: "e2", args: Self.reminder(external: false), nonce: nonce))
        XCTAssertEqual(h.transport.sent(.response).count, 1, "a request for a turn sent before sign-out is dropped")
    }

    func testFeatureFlagOffBindsNothingAndWritesNoFile() throws {
        let engine = AppleSourcesEngine(service: FakeAppleSourcesService(), directory: directory, isFeatureEnabled: false)
        XCTAssertFalse(engine.bind(accountID: Self.owner, deviceID: Self.phoneDevice, installGeneration: "g"))
        XCTAssertNil(engine.ledger)
        XCTAssertFalse(engine.state.isBound)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    // MARK: Fixtures

    private static func reminder(external: Bool) -> AppleDeviceArgs {
        .remindersCreate(.init(title: "Buy milk", externalContentReadInTurn: external))
    }

    @MainActor
    final class Knobs {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var consent = true
        var sessionCurrent = true
        var roomProven = true
    }

    @MainActor
    final class Harness {
        static let assistantTransport = AppleDeviceTransportFacts(isEncrypted: true, attestedSenderID: assistant,
                                                                  senderDeviceID: assistantDevice)
        let knobs: Knobs
        let transport: FakeToDeviceTransport
        let service: FakeAppleSourcesService
        let engine: AppleSourcesEngine
        let bridge: AppleDeviceBridge
        private var sceneHandler: (@MainActor (ScenePhase) -> Void)?

        init(directory: URL) async throws {
            let knobs = Knobs(), transport = FakeToDeviceTransport(), service = FakeAppleSourcesService()
            self.knobs = knobs
            self.transport = transport
            self.service = service
            engine = AppleSourcesEngine(service: service, directory: directory, isFeatureEnabled: true,
                                        prompts: ApplePromptQueue(sleep: { _ in try await Task.sleep(for: .seconds(3_600)) }))
            engine.ownAssistantIDs = { [assistant] }
            engine.assistantForRoom = { $0 == room ? assistant : nil }
            engine.aiConsentGranted = { knobs.consent }
            engine.now = { knobs.now }
            XCTAssertTrue(engine.bind(accountID: owner, deviceID: phoneDevice, installGeneration: "gen-1"))
            let box = SceneBox()
            bridge = AppleDeviceBridge(transport: transport, engine: engine,
                                       sessionIsCurrent: { knobs.sessionCurrent },
                                       roomProof: { _, assistantID in knobs.roomProven && assistantID == assistant },
                                       observeScenePhase: { handler in
                                           box.handler = handler
                                           handler(.active)
                                           return {}
                                       })
            await bridge.start()
            sceneHandler = box.handler
        }

        func scene(_ phase: ScenePhase) {
            sceneHandler?(phase)
        }

        func enable(_ source: AppleSource) async {
            service.auth[source] = .fullAccess
            await engine.state.setSwitch(source, on: true)
        }

        /// Sends an owner turn and returns the nonce from its origin hint.
        func turn(_ eventID: String) async throws -> String {
            await bridge.recordOwnSend(roomID: room, eventID: eventID)
            let origin = try XCTUnwrap(transport.sent(.origin).last)
            return try AppleOriginHint.parse(origin.content).nonce
        }

        func parsedRequest(id: String, effectID: String? = nil, args: AppleDeviceArgs, nonce: String,
                           ownerEventID: String = "$turn1") -> AppleDeviceRequest {
            AppleDeviceRequest(id: id, effectID: effectID, args: args, roomID: room, ownerEventID: ownerEventID,
                               nonce: nonce, expiresAtMillis: Int64((knobs.now.timeIntervalSince1970 + 300) * 1_000))
        }

        func request(id: String, effectID: String? = nil, args: AppleDeviceArgs, nonce: String,
                     transport facts: AppleDeviceTransportFacts = Harness.assistantTransport) -> AppleInboundToDevice {
            AppleInboundToDevice(eventType: AppleDeviceWire.EventType.request.rawValue,
                                 content: parsedRequest(id: id, effectID: effectID, args: args, nonce: nonce).contentJSON,
                                 transport: facts)
        }

        func statuses() throws -> [AppleDeviceStatus] {
            try transport.sent(.response).map { try AppleDeviceResponse.parse($0.content).status }
        }

        func waitForPrompt() async throws -> ApplePrompt {
            for _ in 0..<2_000 {
                if let active = engine.prompts.active { return active }
                try await Task.sleep(for: .milliseconds(1))
            }
            XCTFail("no prompt appeared")
            throw CancellationError()
        }
    }

    @MainActor
    final class SceneBox {
        var handler: (@MainActor (ScenePhase) -> Void)?
    }
}

// MARK: - Doubles

final class FakeSubscription: AppleToDeviceSubscription, @unchecked Sendable {
    private let lock = NSLock()
    private var isCancelled = false
    var cancelled: Bool { lock.withLock { isCancelled } }
    func cancel() { lock.withLock { isCancelled = true } }
}

@MainActor
final class FakeToDeviceTransport: AppleToDeviceTransport {
    struct Sent: Equatable {
        var eventType: String
        var recipients: [String: [String]]
        var content: String
    }

    var deviceID: String? = "PHONEDEV"
    private(set) var log: [Sent] = []
    /// Failures maps returned by successive sends; `[:]` once exhausted.
    var failures: [[String: [String]]] = []
    private(set) var subscriptions: [FakeSubscription] = []
    private(set) var onMessage: (@Sendable (AppleInboundToDevice) -> Void)?
    private(set) var onSent: (@Sendable (String, String) -> Void)?

    func sent(_ type: AppleDeviceWire.EventType) -> [Sent] {
        log.filter { $0.eventType == type.rawValue }
    }

    func ownDeviceID() -> String? { deviceID }

    func send(eventType: String, recipients: [String: [String]], content: String) async throws -> [String: [String]] {
        log.append(Sent(eventType: eventType, recipients: recipients, content: content))
        return failures.isEmpty ? [:] : failures.removeFirst()
    }

    func subscribeToDeviceMessages(eventTypes: [String],
                                   onMessage: @escaping @Sendable (AppleInboundToDevice) -> Void)
        -> any AppleToDeviceSubscription {
        self.onMessage = onMessage
        let subscription = FakeSubscription()
        subscriptions.append(subscription)
        return subscription
    }

    func subscribeToSentEvents(onSent: @escaping @Sendable (String, String) -> Void) async throws
        -> any AppleToDeviceSubscription {
        self.onSent = onSent
        let subscription = FakeSubscription()
        subscriptions.append(subscription)
        return subscription
    }
}

/// In-memory Calendar, Reminders and Contacts. Thread-safe: the bridge calls
/// it from the main actor and its async methods run off it.
final class FakeAppleSourcesService: AppleSourcesProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var _auth: [AppleSource: AppleSourceAuthorization] = [:]
    private var _grantOnRequest: [AppleSource: AppleSourceAuthorization] = [:]
    private var _calls: [String] = []
    private var _requestAccessCalls: [AppleSource] = []
    private var _events: [AppleCalendarEventRow] = []
    private var _contacts: [AppleContactCandidate] = []
    private var _target = AppleWriteTarget(calendarID: "icloud", name: "Reminders", verifiedPersonal: false)
    private var _saveError: AppleSourcesServiceError?
    private var _onRead: (@MainActor @Sendable () -> Void)?

    private func locked<T>(_ body: () -> T) -> T { lock.withLock(body) }

    var auth: [AppleSource: AppleSourceAuthorization] {
        get { locked { _auth } } set { locked { _auth = newValue } }
    }
    var grantOnRequest: [AppleSource: AppleSourceAuthorization] {
        get { locked { _grantOnRequest } } set { locked { _grantOnRequest = newValue } }
    }
    var calls: [String] { locked { _calls } }
    var requestAccessCalls: [AppleSource] { locked { _requestAccessCalls } }
    var events: [AppleCalendarEventRow] {
        get { locked { _events } } set { locked { _events = newValue } }
    }
    var contacts: [AppleContactCandidate] {
        get { locked { _contacts } } set { locked { _contacts = newValue } }
    }
    var target: AppleWriteTarget {
        get { locked { _target } } set { locked { _target = newValue } }
    }
    var saveError: AppleSourcesServiceError? {
        get { locked { _saveError } } set { locked { _saveError = newValue } }
    }
    var onRead: (@MainActor @Sendable () -> Void)? {
        get { locked { _onRead } } set { locked { _onRead = newValue } }
    }

    private func record(_ call: String) { locked { _calls.append(call) } }

    func authorizationStatus(for source: AppleSource) -> AppleSourceAuthorization {
        locked { _auth[source] ?? .notDetermined }
    }

    func requestAccess(for source: AppleSource) async -> AppleSourceAuthorization {
        locked {
            _requestAccessCalls.append(source)
            if (_auth[source] ?? .notDetermined) == .notDetermined { _auth[source] = _grantOnRequest[source] ?? .denied }
            return _auth[source] ?? .denied
        }
    }

    func calendarEvents(from start: Date, to end: Date, maxRows: Int) async throws -> ApplePage<AppleCalendarEventRow> {
        record("calendarEvents")
        if let onRead { await onRead() }
        let rows = events
        return ApplePage(rows: Array(rows.prefix(maxRows)), more: rows.count > maxRows)
    }

    func remindersList(scope: AppleReminderScope, days: Int?, maxRows: Int,
                       now: Date) async throws -> ApplePage<AppleReminderRow> {
        record("remindersList")
        return ApplePage(rows: [], more: false)
    }

    func writeTarget(for args: AppleDeviceArgs) async throws -> AppleWriteTarget {
        record("writeTarget")
        return target
    }

    func createCalendarEvent(_ args: AppleDeviceArgs.CalendarCreate,
                             in target: AppleWriteTarget) async throws -> AppleSavedItem {
        record("createCalendarEvent")
        if let saveError { throw saveError }
        return AppleSavedItem(id: "evt-1", title: args.title, destinationName: target.name, start: args.start,
                              end: args.end, allDay: args.allDay)
    }

    func createReminder(_ args: AppleDeviceArgs.ReminderCreate, in target: AppleWriteTarget) async throws -> AppleSavedItem {
        record("createReminder")
        if let saveError { throw saveError }
        return AppleSavedItem(id: "rem-1", title: args.title, destinationName: target.name, due: args.due)
    }

    func completeReminder(id: String, in target: AppleWriteTarget) async throws -> AppleSavedItem {
        record("completeReminder")
        if let saveError { throw saveError }
        return AppleSavedItem(id: id, title: "Done", destinationName: target.name, completed: true)
    }

    func searchContacts(query: String, maxRows: Int) async throws -> [AppleContactCandidate] {
        record("searchContacts")
        return Array(contacts.prefix(maxRows))
    }
}
