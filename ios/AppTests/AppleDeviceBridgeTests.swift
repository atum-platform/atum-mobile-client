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
        h.service.events = [AppleCalendarEventRow(id: "evt-row", title: "Standup", start: h.knobs.now, end: h.knobs.now + 900,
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
        h.service.events = [AppleCalendarEventRow(id: "evt-row", title: "Private dinner", start: h.knobs.now, end: h.knobs.now + 60,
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
        try h.engine.purge()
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

    // MARK: Sol R1 P1 #1: the fence at the save boundary

    /// A local, verified destination auto-saves, so the only gate between
    /// dispatch and `save` is the fence the service reads on its executor.
    private func dispatchLocalReminder(_ h: Harness, effectID: String = "e1") async throws {
        h.service.target = AppleWriteTarget(calendarID: "local", name: "On My iPhone", verifiedPersonal: true)
        let nonce = try await h.turn("$turn1")
        await h.bridge.receive(h.request(id: "w-\(effectID)", effectID: effectID, args: Self.reminder(external: false),
                                         nonce: nonce))
    }

    func testStopAfterDispatchBeforeTheSaveBoundaryNeverSaves() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        h.service.onBeforeSave = { @MainActor in h.engine.cancelPending(ownerEventID: "$turn1") }
        try await dispatchLocalReminder(h)
        XCTAssertEqual(h.service.calls, ["writeTarget", "createReminder"], "the bridge did dispatch the write")
        XCTAssertEqual(h.service.saveCount, 0)
        XCTAssertEqual(try h.statuses(), [.cancelled])
        let record = h.engine.ledger?.ledger.record(effectID: "e1")
        XCTAssertEqual(record?.state, .done)
        XCTAssertEqual(record?.outcome?.status, .cancelled, "nothing was saved: a known outcome")
    }

    func testConsentWithdrawalOrSwitchOffAfterDispatchBeforeTheSaveBoundaryNeverSaves() async throws {
        let consent = try await Harness(directory: directory.appendingPathComponent("consent"))
        await consent.enable(.reminders)
        consent.service.onBeforeSave = { @MainActor in consent.setConsent(false) }
        try await dispatchLocalReminder(consent)
        XCTAssertEqual(consent.service.saveCount, 0)
        XCTAssertEqual(try consent.statuses(), [.sourceOff])
        XCTAssertEqual(consent.engine.ledger?.ledger.record(effectID: "e1")?.outcome?.status, .sourceOff)

        let switchOff = try await Harness(directory: directory.appendingPathComponent("switch"))
        await switchOff.enable(.reminders)
        switchOff.service.onBeforeSave = { @MainActor in await switchOff.engine.state.setSwitch(.reminders, on: false) }
        try await dispatchLocalReminder(switchOff)
        XCTAssertEqual(switchOff.service.saveCount, 0)
        XCTAssertEqual(try switchOff.statuses(), [.sourceOff])
    }

    func testTeardownSignOutOrBackgroundAfterDispatchBeforeTheSaveBoundaryNeverSaves() async throws {
        let teardown = try await Harness(directory: directory.appendingPathComponent("teardown"))
        await teardown.enable(.reminders)
        teardown.service.onBeforeSave = { @MainActor in teardown.bridge.stop() }
        try await dispatchLocalReminder(teardown)
        XCTAssertEqual(teardown.service.saveCount, 0)
        XCTAssertTrue(teardown.transport.sent(.response).isEmpty, "a torn-down session answers nothing")
        XCTAssertEqual(teardown.engine.ledger?.ledger.record(effectID: "e1")?.outcome?.status, .phoneNotOpen)

        let signOut = try await Harness(directory: directory.appendingPathComponent("signout"))
        await signOut.enable(.reminders)
        signOut.service.onBeforeSave = { @MainActor in signOut.engine.beginSignOut() }
        try await dispatchLocalReminder(signOut)
        XCTAssertEqual(signOut.service.saveCount, 0)

        let background = try await Harness(directory: directory.appendingPathComponent("background"))
        await background.enable(.reminders)
        background.service.onBeforeSave = { @MainActor in
            background.scene(.background)
            background.scene(.active)
        }
        try await dispatchLocalReminder(background)
        XCTAssertEqual(background.service.saveCount, 0)
        XCTAssertEqual(try background.statuses(), [.phoneNotOpen])
    }

    // MARK: Sol R1 P1 #2: no data leaves after authorization ends

    /// Spec §6 (Sol R2 P1 #1): once the save committed, a Stop or a cancel
    /// alone never hides it. With the session, the foreground, AI consent,
    /// the switch and the grant all still valid the answer is `ok` with the
    /// saved receipt, the one the ledger stored.
    func testStopOrCancelAfterACommittedSaveAnswersOkWithTheSavedReceipt() async throws {
        let stops: [(String, @MainActor @Sendable (Harness) async -> Void)] = [
            ("local stop", { $0.engine.cancelPending(ownerEventID: "$turn1") }),
            ("bridge stop", { $0.bridge.cancelPending(ownerEventID: "$turn1") }),
            ("remote cancel", { h in
                await h.bridge.receive(AppleInboundToDevice(
                    eventType: AppleDeviceWire.EventType.cancel.rawValue,
                    content: AppleDeviceCancel(id: "w-e1").contentJSON, transport: Harness.assistantTransport))
            })
        ]
        for (name, stop) in stops {
            let h = try await Harness(directory: directory.appendingPathComponent("stop-after-save-\(name)"))
            await h.enable(.reminders)
            h.service.onAfterSave = { @MainActor in await stop(h) }
            try await dispatchLocalReminder(h)
            XCTAssertEqual(h.service.saveCount, 1, name)
            XCTAssertNil(h.engine.lastCommittedSave)
            let record = h.engine.ledger?.ledger.record(effectID: "e1")
            XCTAssertEqual(record?.state, .done, name)
            XCTAssertEqual(record?.outcome?.status, .ok, name)
            let responses = try h.responses()
            XCTAssertEqual(responses.map(\.status), [.ok], "\(name): a cancel never hides a committed save")
            XCTAssertEqual(responses.first?.effectID, "e1", name)
            XCTAssertNotNil(responses.first?.result, name)
            XCTAssertEqual(responses.first?.result, record?.outcome?.result, "\(name): the stored receipt")
            let result = try Self.resultObject(h.transport.sent(.response)[0].content)
            XCTAssertEqual(result["id"] as? String, "rem-1", name)
            XCTAssertEqual((result["saved"] as? [String: Any])?["title"] as? String, "Buy milk", name)
            XCTAssertEqual(result["confirmed"] as? Bool, false, name)
        }
    }

    /// Spec §5.1/§5.2 (Sol R2 P1 #1): when release authorization ended
    /// independently after the save (AI consent, the switch, the background;
    /// also with a Stop on top), the receipt is suppressed: `outcome_unknown`
    /// with no result, never "nothing was saved", and the ledger keeps `done`.
    func testConsentSwitchOrBackgroundAfterACommittedSaveAnswersOutcomeUnknownAndKeepsDone() async throws {
        let revocations: [(String, @MainActor @Sendable (Harness) async -> Void)] = [
            ("consent", { $0.setConsent(false) }),
            ("switch", { await $0.engine.state.setSwitch(.reminders, on: false) }),
            ("grant", { h in
                h.service.auth[.reminders] = .denied
                h.engine.state.refreshAuthorization()
            }),
            ("background", { h in
                h.scene(.background)
                h.scene(.active)
            }),
            ("stop and consent", { h in
                h.engine.cancelPending(ownerEventID: "$turn1")
                h.setConsent(false)
            })
        ]
        for (name, revoke) in revocations {
            let h = try await Harness(directory: directory.appendingPathComponent("revoke-after-save-\(name)"))
            await h.enable(.reminders)
            h.service.onAfterSave = { @MainActor in await revoke(h) }
            try await dispatchLocalReminder(h)
            XCTAssertEqual(h.service.saveCount, 1, name)
            let record = h.engine.ledger?.ledger.record(effectID: "e1")
            XCTAssertEqual(record?.state, .done, "\(name): the committed save is never rolled back")
            XCTAssertEqual(record?.outcome?.status, .ok, name)
            XCTAssertNotNil(record?.outcome?.result, name)
            let sent = h.transport.sent(.response)
            XCTAssertEqual(sent.count, 1, name)
            let response = try AppleDeviceResponse.parse(sent[0].content)
            XCTAssertEqual(response.status, .outcomeUnknown, "\(name): never claims nothing was saved (spec §5.2)")
            XCTAssertNil(response.result, name)
            for leaked in ["Buy milk", "On My iPhone", "rem-1"] { XCTAssertFalse(sent[0].content.contains(leaked), name) }
        }
    }

    func testStopBetweenAFailedSendAndItsRetryStillSendsTheSavedReceipt() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        h.transport.onSend = { @MainActor sent in
            if sent.eventType == AppleDeviceWire.EventType.response.rawValue,
               h.transport.sent(.response).count == 1 { h.engine.cancelPending(ownerEventID: "$turn1") }
        }
        h.service.target = AppleWriteTarget(calendarID: "local", name: "On My iPhone", verifiedPersonal: true)
        let nonce = try await h.turn("$turn1")
        h.transport.failures = [[Self.assistant: [Self.assistantDevice]]]
        await h.bridge.receive(h.request(id: "w1", effectID: "e1", args: Self.reminder(external: false), nonce: nonce))
        let sent = h.transport.sent(.response)
        XCTAssertEqual(sent.count, 2)
        guard sent.count == 2 else { return }
        XCTAssertEqual(sent[0].content, sent[1].content, "the retry carries the same receipt")
        XCTAssertEqual(try AppleDeviceResponse.parse(sent[1].content).status, .ok)
    }

    func testRevocationBetweenAFailedSendAndItsRetrySuppressesReadData() async throws {
        let revocations: [(String, @MainActor @Sendable (Harness) -> Void, AppleDeviceStatus)] = [
            ("consent", { $0.setConsent(false) }, .sourceOff),
            ("stop", { $0.engine.cancelPending(ownerEventID: "$turn1") }, .cancelled),
            ("background", { $0.scene(.background); $0.scene(.active) }, .phoneNotOpen)
        ]
        for (name, revoke, expected) in revocations {
            let h = try await Harness(directory: directory.appendingPathComponent("retry-read-\(name)"))
            await h.enable(.calendar)
            h.service.events = [AppleCalendarEventRow(id: "evt-row", title: "Private dinner", start: h.knobs.now, end: h.knobs.now + 60,
                                                      allDay: false, location: nil, calendarName: "Home")]
            let nonce = try await h.turn("$turn1")
            h.transport.failures = [[Self.assistant: [Self.assistantDevice]]]
            h.transport.onSend = { @MainActor sent in
                if sent.eventType == AppleDeviceWire.EventType.response.rawValue,
                   h.transport.sent(.response).count == 1 { revoke(h) }
            }
            await h.bridge.receive(h.request(id: "r1", args: .calendarEvents(start: h.knobs.now, end: h.knobs.now + 600,
                                                                             limit: 5), nonce: nonce))
            let sent = h.transport.sent(.response)
            XCTAssertEqual(sent.count, 2, name)
            XCTAssertTrue(sent[0].content.contains("Private dinner"), "the first attempt was authorized")
            XCTAssertFalse(sent[1].content.contains("Private dinner"), "\(name): the retry must not resend the data")
            XCTAssertEqual(try AppleDeviceResponse.parse(sent[1].content).status, expected, name)
        }
    }

    func testRevocationBetweenAFailedSendAndItsRetrySuppressesTheWriteEcho() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        h.transport.onSend = { @MainActor sent in
            if sent.eventType == AppleDeviceWire.EventType.response.rawValue,
               h.transport.sent(.response).count == 1 { h.setConsent(false) }
        }
        h.service.target = AppleWriteTarget(calendarID: "local", name: "On My iPhone", verifiedPersonal: true)
        let nonce = try await h.turn("$turn1")
        h.transport.failures = [[Self.assistant: [Self.assistantDevice]]]
        await h.bridge.receive(h.request(id: "w1", effectID: "e1", args: Self.reminder(external: false), nonce: nonce))
        let sent = h.transport.sent(.response)
        XCTAssertEqual(sent.count, 2)
        XCTAssertFalse(sent[1].content.contains("Buy milk"))
        XCTAssertEqual(try AppleDeviceResponse.parse(sent[1].content).status, .outcomeUnknown)
        XCTAssertEqual(h.engine.ledger?.ledger.record(effectID: "e1")?.state, .done)
        XCTAssertEqual(h.service.saveCount, 1)
    }

    func testTeardownBetweenAFailedSendAndItsRetryDropsTheRetry() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.calendar)
        let nonce = try await h.turn("$turn1")
        h.transport.failures = [[Self.assistant: [Self.assistantDevice]]]
        h.transport.onSend = { @MainActor sent in
            if sent.eventType == AppleDeviceWire.EventType.response.rawValue { h.knobs.sessionCurrent = false }
        }
        await h.bridge.receive(h.request(id: "r1", args: .calendarEvents(start: h.knobs.now, end: h.knobs.now + 600,
                                                                         limit: 5), nonce: nonce))
        XCTAssertEqual(h.transport.sent(.response).count, 1)
    }

    // MARK: Sol R1 P1 #3: background invalidation is sticky per request

    func testBackgroundWhileProgressIsSuspendedPreventsTheConsentPromptEvenAfterForeground() async throws {
        let h = try await Harness(directory: directory)
        let nonce = try await h.turn("$turn1")
        h.transport.onSend = { @MainActor sent in
            guard sent.eventType == AppleDeviceWire.EventType.progress.rawValue else { return }
            h.scene(.background)
            h.scene(.active)
        }
        let task = Task { await h.bridge.receive(h.request(id: "r1", args: .calendarEvents(
            start: h.knobs.now, end: h.knobs.now + 600, limit: 5), nonce: nonce)) }
        try await h.waitForResponses(1)
        let queued = h.engine.prompts.active
        // Unblocks a regressed bridge so the test fails instead of hanging.
        h.engine.prompts.cancelAllForSignOut()
        await task.value
        XCTAssertEqual(h.transport.sent(.progress).count, 1)
        XCTAssertNil(queued, "no prompt is queued for an invalidated request")
        XCTAssertEqual(try h.statuses(), [.phoneNotOpen])
        XCTAssertTrue(h.service.requestAccessCalls.isEmpty)
        XCTAssertTrue(h.service.calls.isEmpty)
    }

    func testBackgroundWhileProgressIsSuspendedPreventsTheOSPermissionCall() async throws {
        let h = try await Harness(directory: directory)
        h.service.grantOnRequest[.calendar] = .notDetermined
        await h.engine.state.setSwitch(.calendar, on: true)
        let asked = h.service.requestAccessCalls.count
        let nonce = try await h.turn("$turn1")
        h.transport.onSend = { @MainActor sent in
            guard sent.eventType == AppleDeviceWire.EventType.progress.rawValue else { return }
            h.scene(.background)
            h.scene(.active)
        }
        await h.bridge.receive(h.request(id: "r1", args: .calendarEvents(start: h.knobs.now, end: h.knobs.now + 600,
                                                                         limit: 5), nonce: nonce))
        XCTAssertEqual(try AppleDeviceProgress.parse(h.transport.sent(.progress)[0].content).waiting, .consent)
        XCTAssertEqual(h.service.requestAccessCalls.count, asked, "the OS dialog is never requested")
        XCTAssertEqual(try h.statuses(), [.phoneNotOpen])
        XCTAssertTrue(h.service.calls.isEmpty)
    }

    // MARK: Sol R2 P1 #2: the fence at the OS permission boundary

    /// The request passed every main-actor check (progress sent, liveness
    /// re-checked) and its `requestAccess` waits for the service actor. A
    /// background (even with a return to the front), a Stop or a consent
    /// withdrawal in that window must keep the OS dialog off screen.
    func testInvalidationAfterProgressButBeforeTheServiceRunsNeverCallsTheOSPermissionAPI() async throws {
        let invalidations: [(String, @MainActor @Sendable (Harness) -> Void, AppleDeviceStatus)] = [
            ("background", { h in
                h.scene(.background)
                h.scene(.active)
            }, .phoneNotOpen),
            ("stop", { $0.engine.cancelPending(ownerEventID: "$turn1") }, .cancelled),
            ("consent", { $0.setConsent(false) }, .sourceOff)
        ]
        for (name, invalidate, expected) in invalidations {
            let h = try await Harness(directory: directory.appendingPathComponent("os-permission-\(name)"))
            h.service.grantOnRequest[.calendar] = .notDetermined
            await h.engine.state.setSwitch(.calendar, on: true)
            h.service.auth[.calendar] = .notDetermined
            h.service.grantOnRequest[.calendar] = .fullAccess
            let asked = h.service.requestAccessCalls.count
            h.service.onBeforeRequestAccess = { @MainActor in invalidate(h) }
            let nonce = try await h.turn("$turn1")
            await h.bridge.receive(h.request(id: "r1", args: .calendarEvents(start: h.knobs.now, end: h.knobs.now + 600,
                                                                             limit: 5), nonce: nonce))
            XCTAssertEqual(try AppleDeviceProgress.parse(h.transport.sent(.progress)[0].content).waiting, .consent, name)
            XCTAssertEqual(h.service.requestAccessCalls.count, asked, "\(name): the OS dialog is never requested")
            XCTAssertEqual(h.service.authorizationStatus(for: .calendar), .notDetermined, name)
            XCTAssertEqual(try h.statuses(), [expected], name)
            XCTAssertTrue(h.service.calls.isEmpty, name)
        }
    }

    /// The same window on the contextual card's Allow, which turns the switch
    /// on through `AppleSourcesState.setSwitch(_:on:authorize:)`.
    func testBackgroundAfterAllowButBeforeTheServiceRunsNeverCallsTheOSPermissionAPI() async throws {
        let h = try await Harness(directory: directory)
        h.service.grantOnRequest[.calendar] = .fullAccess
        h.service.onBeforeRequestAccess = { @MainActor in
            h.scene(.background)
            h.scene(.active)
        }
        let nonce = try await h.turn("$turn1")
        let task = Task { await h.bridge.receive(h.request(id: "r1", args: .calendarEvents(
            start: h.knobs.now, end: h.knobs.now + 600, limit: 5), nonce: nonce)) }
        let prompt = try await h.waitForPrompt()
        h.engine.prompts.resolve(id: prompt.id, outcome: .allowed)
        await task.value
        XCTAssertTrue(h.service.requestAccessCalls.isEmpty, "the OS dialog is never requested")
        XCTAssertEqual(try h.statuses(), [.phoneNotOpen])
        XCTAssertTrue(h.service.calls.isEmpty)
    }

    /// A Settings tap has no request: nothing fences the dialog.
    func testSettingsSwitchStillShowsTheOSPermissionDialog() async throws {
        let h = try await Harness(directory: directory)
        h.service.grantOnRequest[.calendar] = .fullAccess
        await h.engine.state.setSwitch(.calendar, on: true)
        XCTAssertEqual(h.service.requestAccessCalls, [.calendar])
        XCTAssertEqual(h.engine.state.state(for: .calendar), .on)
    }

    func testBackgroundDuringASuspendedReadAnswersPhoneNotOpenEvenAfterForeground() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.calendar)
        h.service.events = [AppleCalendarEventRow(id: "evt-row", title: "Private dinner", start: h.knobs.now, end: h.knobs.now + 60,
                                                  allDay: false, location: nil, calendarName: "Home")]
        h.service.onRead = { @MainActor in
            h.scene(.background)
            h.scene(.active)
        }
        let nonce = try await h.turn("$turn1")
        await h.bridge.receive(h.request(id: "r1", args: .calendarEvents(start: h.knobs.now, end: h.knobs.now + 600,
                                                                         limit: 5), nonce: nonce))
        XCTAssertEqual(try h.statuses(), [.phoneNotOpen])
        XCTAssertFalse(h.transport.sent(.response).contains { $0.content.contains("Private dinner") })
        // A request admitted after the return to the front is not affected.
        h.service.onRead = nil
        await h.bridge.receive(h.request(id: "r2", args: .calendarEvents(start: h.knobs.now, end: h.knobs.now + 600,
                                                                         limit: 5), nonce: nonce))
        XCTAssertEqual(try h.statuses(), [.phoneNotOpen, .ok])
    }

    func testInactiveDuringTheOSPermissionDialogStillCompletes() async throws {
        let h = try await Harness(directory: directory)
        h.service.grantOnRequest[.calendar] = .notDetermined
        await h.engine.state.setSwitch(.calendar, on: true)
        h.service.grantOnRequest[.calendar] = .fullAccess
        h.service.auth[.calendar] = .notDetermined
        h.service.events = [AppleCalendarEventRow(id: "evt-row", title: "Standup", start: h.knobs.now, end: h.knobs.now + 60,
                                                  allDay: false, location: nil, calendarName: "Work")]
        h.service.onRequestAccess = { @MainActor in h.scene(.inactive) }
        h.service.onRead = { @MainActor in h.scene(.active) }
        let nonce = try await h.turn("$turn1")
        await h.bridge.receive(h.request(id: "r1", args: .calendarEvents(start: h.knobs.now, end: h.knobs.now + 600,
                                                                         limit: 5), nonce: nonce))
        XCTAssertEqual(try h.statuses(), [.ok], "F4-11c: `.inactive` never invalidates a request")
        XCTAssertTrue(h.transport.sent(.response)[0].content.contains("Standup"))
    }

    // MARK: Sol R1 P1 #4: sign-out purge

    func testSignOutPurgeRemovesTheLedgerAndSourcesStateFiles() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        try await dispatchLocalReminder(h)
        let ledgerFile = try XCTUnwrap(h.engine.ledger?.file)
        let stateFile = AppleWriteLedgerStore.folder(accountID: Self.owner, directory: directory)
            .appendingPathComponent("sources-state.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: ledgerFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stateFile.path))
        try h.engine.purge()
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertFalse(h.engine.isPurgePending)
    }

    func testContextlessPurgeFromAFreshEngineRemovesEveryAccountsFiles() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        try await dispatchLocalReminder(h)
        // `signOutFromStatus` and a resumed bootstrap have no account context.
        let fresh = AppleSourcesEngine(service: FakeAppleSourcesService(), directory: directory, isFeatureEnabled: true,
                                       defaults: h.defaults)
        try fresh.purge()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testPurgeIsIdempotentWhenTheFolderIsAlreadyAbsent() throws {
        let defaults = UserDefaults(suiteName: "AppleDeviceBridgeTests-\(UUID().uuidString)")!
        let engine = AppleSourcesEngine(service: FakeAppleSourcesService(), directory: directory, isFeatureEnabled: true,
                                        defaults: defaults)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertNoThrow(try engine.purge())
        XCTAssertNoThrow(try engine.purge())
        XCTAssertFalse(engine.isPurgePending)
        XCTAssertNoThrow(try AppleProtectedFile.remove(directory.appendingPathComponent("missing.json")))
    }

    func testPurgeThatCannotRemoveAFileThrowsAndTheNextLaunchFinishesIt() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        try await dispatchLocalReminder(h)
        let folder = AppleWriteLedgerStore.folder(accountID: Self.owner, directory: directory)
        // A folder whose entries cannot be removed.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        XCTAssertThrowsError(try h.engine.purge())
        XCTAssertTrue(h.engine.isPurgePending, "a failed purge is never forgotten")
        XCTAssertNil(h.engine.ledger)
        XCTAssertFalse(h.engine.state.isBound)
        // The relaunch (bootstrap) retries before any account binds.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        let relaunched = AppleSourcesEngine(service: FakeAppleSourcesService(), directory: directory,
                                            isFeatureEnabled: true, defaults: h.defaults)
        XCTAssertTrue(relaunched.isPurgePending)
        try relaunched.resumePendingPurge()
        XCTAssertFalse(relaunched.isPurgePending)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        // Nothing pending: a later launch does nothing.
        XCTAssertNoThrow(try relaunched.resumePendingPurge())
    }

    // MARK: Sol R1 P1 #5 and spec `{contacts, picked}`

    func testContactsLimitOneWithTwoMatchingPeopleStillRequiresThePicker() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.contacts)
        h.service.contacts = [
            AppleContactCandidate(id: "A", givenName: "Lan", familyName: "Nguyen", organization: "",
                                  phones: [AppleContactValue(id: "A#p0", kind: .phone, label: "mobile", value: "+84900000001")],
                                  emails: []),
            AppleContactCandidate(id: "B", givenName: "Lan", familyName: "Tran", organization: "",
                                  phones: [AppleContactValue(id: "B#p0", kind: .phone, label: "work", value: "+84900000002")],
                                  emails: [])
        ]
        let nonce = try await h.turn("$turn1")
        let task = Task { await h.bridge.receive(h.request(id: "c1", args: .contactsSearch(query: "Lan", limit: 1),
                                                           nonce: nonce)) }
        let prompt = try await h.waitForPrompt()
        guard case let .pickContact(_, _, _, candidates) = prompt else { return XCTFail("expected picker") }
        XCTAssertEqual(candidates.map(\.id), ["A"], "`limit` bounds the local list (spec §3)")
        XCTAssertTrue(h.transport.sent(.response).isEmpty, "nothing leaves before the person chooses")
        h.engine.prompts.resolve(id: prompt.id, outcome: .dismissed)
        await task.value
        XCTAssertEqual(try h.statuses(), [.cancelled])
        for leaked in ["+84900000001", "+84900000002", "Nguyen", "Tran"] {
            XCTAssertFalse(h.transport.sent(.response)[0].content.contains(leaked))
        }
    }

    func testContactsPickerListsAtMostTheRequestLimitButCountsEveryMatch() async throws {
        XCTAssertEqual(AppleContactsSearchResult.candidateLimit(maxRows: 1), 1)
        XCTAssertEqual(AppleContactsSearchResult.candidateLimit(maxRows: 3), 3)
        XCTAssertEqual(AppleContactsSearchResult.candidateLimit(maxRows: 10), 10)
        XCTAssertEqual(AppleContactsSearchResult.candidateLimit(maxRows: 25), 10, "never past the spec's 10")
        let h = try await Harness(directory: directory)
        await h.enable(.contacts)
        h.service.contacts = (0..<12).map { index in
            AppleContactCandidate(id: "P\(index)", givenName: "Lan", familyName: "Person \(index)", organization: "",
                                  phones: [AppleContactValue(id: "P\(index)#p0", kind: .phone, label: "mobile",
                                                             value: "+8490000010\(index)")], emails: [])
        }
        let nonce = try await h.turn("$turn1")
        let task = Task { await h.bridge.receive(h.request(id: "c1", args: .contactsSearch(query: "Lan", limit: 3),
                                                           nonce: nonce)) }
        let prompt = try await h.waitForPrompt()
        guard case let .pickContact(_, _, _, candidates) = prompt else { return XCTFail("expected picker") }
        XCTAssertEqual(candidates.map(\.id), ["P0", "P1", "P2"])
        h.engine.prompts.resolve(id: prompt.id, outcome: .picked(contactID: "P2", valueID: "P2#p0"))
        await task.value
        let picked = try Self.contactsResult(h.transport.sent(.response)[0].content)
        XCTAssertEqual(picked.picked, true)
        XCTAssertEqual(picked.contacts.count, 1)
    }

    func testContactsResultCarriesPickedTrueOnlyForThePickersOneValue() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.contacts)
        h.service.contacts = [AppleContactCandidate(
            id: "A", givenName: "An", familyName: "Vo", organization: "",
            phones: [AppleContactValue(id: "A#p0", kind: .phone, label: "a", value: "+84900000004"),
                     AppleContactValue(id: "A#p1", kind: .phone, label: "b", value: "+84900000005")],
            emails: [AppleContactValue(id: "A#e0", kind: .email, label: "home", value: "an@example.test")])]
        let nonce = try await h.turn("$turn1")
        // One person with two phones is ambiguous too.
        let task = Task { await h.bridge.receive(h.request(id: "c1", args: .contactsSearch(query: "An", limit: 5),
                                                           nonce: nonce)) }
        let prompt = try await h.waitForPrompt()
        h.engine.prompts.resolve(id: prompt.id, outcome: .picked(contactID: "A", valueID: "A#p1"))
        await task.value
        let picked = try Self.contactsResult(h.transport.sent(.response)[0].content)
        XCTAssertEqual(picked.picked, true)
        XCTAssertEqual(picked.contacts.count, 1)
        XCTAssertEqual(picked.contacts[0]["phones"] as? [[String: String]], [["label": "b", "value": "+84900000005"]])
        XCTAssertEqual((picked.contacts[0]["emails"] as? [Any])?.count, 0)

        h.service.contacts = [AppleContactCandidate(
            id: "M", givenName: "Minh", familyName: "Le", organization: "",
            phones: [AppleContactValue(id: "M#p0", kind: .phone, label: "mobile", value: "+84900000003")], emails: [])]
        await h.bridge.receive(h.request(id: "c2", args: .contactsSearch(query: "Minh", limit: 5), nonce: nonce))
        let direct = try Self.contactsResult(h.transport.sent(.response)[1].content)
        XCTAssertEqual(direct.picked, false)
        XCTAssertEqual(direct.contacts.count, 1)

        h.service.contacts = []
        await h.bridge.receive(h.request(id: "c3", args: .contactsSearch(query: "Nobody", limit: 5), nonce: nonce))
        let none = try Self.contactsResult(h.transport.sent(.response)[2].content)
        XCTAssertEqual(none.picked, false)
        XCTAssertTrue(none.contacts.isEmpty)
    }

    // MARK: spec `rules.recorded_write`

    func testRefusedRepeatOfARecordedWriteAnswersOutcomeUnknownWithoutTheEcho() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        try await dispatchLocalReminder(h)
        XCTAssertEqual(try h.statuses(), [.ok])
        let nonce = try XCTUnwrap(h.engine.gate.ownSends.entry(for: "$turn1", now: h.knobs.now)?.nonce)
        // The response was lost; the owner turned Reminders off; the retransmit
        // would be refused `source_off` (or offered the card).
        await h.engine.state.setSwitch(.reminders, on: false)
        let task = Task { await h.bridge.receive(h.request(id: "w-retx", effectID: "e1",
                                                           args: Self.reminder(external: false), nonce: nonce)) }
        try await h.waitForResponses(2)
        let queued = h.engine.prompts.active
        h.engine.prompts.cancelAllForSignOut()
        await task.value
        XCTAssertNil(queued, "no consent card for a recorded write")
        // The phone went to the background: a fresh write's refusal stands.
        h.scene(.background)
        await h.bridge.receive(h.request(id: "w-retx2", effectID: "e1", args: Self.reminder(external: false), nonce: nonce))
        await h.bridge.receive(h.request(id: "w-new", effectID: "e2", args: Self.reminder(external: false), nonce: nonce))
        let responses = try h.responses()
        XCTAssertEqual(responses.map(\.status), [.ok, .outcomeUnknown, .outcomeUnknown, .phoneNotOpen])
        for response in responses.dropFirst() { XCTAssertNil(response.result) }
        for sent in h.transport.sent(.response).dropFirst() { XCTAssertFalse(sent.content.contains("Buy milk")) }
        XCTAssertEqual(h.engine.ledger?.ledger.record(effectID: "e1")?.state, .done, "read-only: begin never ran")
        XCTAssertNil(h.engine.ledger?.ledger.record(effectID: "e2"))
        XCTAssertEqual(h.service.saveCount, 1)
    }

    // MARK: Sol R1 P2: the Stop hook does nothing while the flag is off

    func testFeatureFlagOffStopTracksNoOwnerEvent() {
        let engine = AppleSourcesEngine(service: FakeAppleSourcesService(), directory: directory, isFeatureEnabled: false)
        engine.cancelPending(ownerEventID: "$turn1")
        XCTAssertFalse(engine.prompts.isOwnerEventCancelled("$turn1"))
        engine.aiConsentDidChange()
        XCTAssertEqual(engine.fence.decision(for: "r1"), .phoneNotOpen)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    // MARK: Frozen spec `apple-device/v1` result shapes (§3, §12.1)

    private static func assertKeys(_ object: [String: Any]?, required: Set<String>, optional: Set<String> = [],
                                   _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let object else { return XCTFail("\(message): missing object", file: file, line: line) }
        let keys = Set(object.keys)
        XCTAssertTrue(required.isSubset(of: keys), "\(message): missing \(required.subtracting(keys))", file: file, line: line)
        XCTAssertTrue(keys.isSubset(of: required.union(optional)),
                      "\(message): unexpected \(keys.subtracting(required.union(optional)))", file: file, line: line)
    }

    /// An instant with an explicit offset and zero or three fractional digits.
    private static func assertInstant(_ value: Any?, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let text = value as? String ?? ""
        let pattern = #"^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])T([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]([.][0-9]{3})?(Z|[+-]([01][0-9]|2[0-3]):[0-5][0-9])$"#
        XCTAssertNotNil(text.range(of: pattern, options: .regularExpression), "\(message): \(text)", file: file, line: line)
        let whole = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        XCTAssertNotNil(whole.date(from: text) ?? fractional.date(from: text), message, file: file, line: line)
    }

    func testReadResultsMatchTheFrozenSpecShapes() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.calendar)
        await h.enable(.reminders)
        await h.enable(.contacts)
        h.service.auth[.contacts] = .limited
        h.engine.state.refreshAuthorization()
        let long = String(repeating: "é", count: 250)
        h.service.events = [
            AppleCalendarEventRow(id: "EVT-1:ABC", title: long, start: h.knobs.now, end: h.knobs.now + 900, allDay: false,
                                  location: "Room 3", calendarName: ""),
            AppleCalendarEventRow(id: "has space", title: "Dropped", start: h.knobs.now, end: h.knobs.now + 60,
                                  allDay: true, location: nil, calendarName: "Home")
        ]
        h.service.reminders = [
            AppleReminderRow(id: "R-1", title: "", due: .date(AppleLocalDate(year: 2026, month: 12, day: 12)!), listName: "Groceries"),
            AppleReminderRow(id: "R-2", title: "Call", due: .timed(h.knobs.now), listName: "Groceries"),
            AppleReminderRow(id: "R-3", title: "Someday", due: nil, listName: "Groceries")
        ]
        h.service.contacts = [AppleContactCandidate(
            id: "A", givenName: "", familyName: "", organization: "Lotus Lane Studio",
            phones: [AppleContactValue(id: "A#p0", kind: .phone, label: "", value: "+12025550143")], emails: [])]
        let nonce = try await h.turn("$turn1")
        await h.bridge.receive(h.request(id: "s", args: .status, nonce: nonce))
        await h.bridge.receive(h.request(id: "e", args: .calendarEvents(start: h.knobs.now, end: h.knobs.now + 86_400,
                                                                        limit: 10), nonce: nonce))
        await h.bridge.receive(h.request(id: "r", args: .remindersList(scope: .open, days: nil, limit: 10), nonce: nonce))
        await h.bridge.receive(h.request(id: "c", args: .contactsSearch(query: "Lotus", limit: 10), nonce: nonce))
        XCTAssertEqual(try h.statuses(), [.ok, .ok, .ok, .ok])
        let sent = h.transport.sent(.response)

        let status = try Self.resultObject(sent[0].content)
        XCTAssertEqual(status as? [String: String], ["calendar": "ready", "reminders": "ready", "contacts": "limited"])

        let events = try Self.resultObject(sent[1].content)
        Self.assertKeys(events, required: ["events", "more"], "calendar.events")
        XCTAssertEqual(events["more"] as? Bool, true, "a row with a non-wire identifier is left out and counted")
        let rows = try XCTUnwrap(events["events"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 1)
        Self.assertKeys(rows[0], required: ["id", "title", "start", "end", "all_day", "calendar"],
                        optional: ["location", "notes"], "event row")
        XCTAssertEqual(rows[0]["id"] as? String, "EVT-1:ABC")
        XCTAssertEqual((rows[0]["title"] as? String)?.unicodeScalars.count, 200, "row titles clip to 200 code points")
        XCTAssertEqual(rows[0]["calendar"] as? String, "Calendar", "an untitled calendar still has a 1–200 name")
        XCTAssertEqual(rows[0]["location"] as? String, "Room 3")
        XCTAssertNil(rows[0]["notes"], "rows carry no notes")
        Self.assertInstant(rows[0]["start"], "event start")
        Self.assertInstant(rows[0]["end"], "event end")

        let reminders = try Self.resultObject(sent[2].content)
        Self.assertKeys(reminders, required: ["reminders", "more"], "reminders.list")
        let reminderRows = try XCTUnwrap(reminders["reminders"] as? [[String: Any]])
        XCTAssertEqual(reminderRows.count, 3)
        for row in reminderRows { Self.assertKeys(row, required: ["id", "title", "list"], optional: ["due", "notes"], "reminder row") }
        XCTAssertEqual(reminderRows[0]["title"] as? String, "", "a row title may be empty")
        XCTAssertEqual(reminderRows[0]["due"] as? String, "2026-12-12")
        Self.assertInstant(reminderRows[1]["due"], "timed due")
        XCTAssertNil(reminderRows[2]["due"])

        let contacts = try Self.resultObject(sent[3].content)
        Self.assertKeys(contacts, required: ["contacts", "picked"], "contacts.search")
        let person = try XCTUnwrap((contacts["contacts"] as? [[String: Any]])?.first)
        Self.assertKeys(person, required: ["name", "phones", "emails"], optional: ["organization"], "contact row")
        XCTAssertEqual(person["name"] as? String, "Lotus Lane Studio", "a company card is named by its organization")
        XCTAssertEqual(person["phones"] as? [[String: String]], [["value": "+12025550143"]], "an empty label is left out")
    }

    func testWriteReceiptsMatchTheFrozenSpecShapesAndTheOD2Invariant() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.calendar)
        await h.enable(.reminders)
        let nonce = try await h.turn("$turn1")
        // Auto-save to a verified personal list: confirmed false.
        h.service.target = AppleWriteTarget(calendarID: "local", name: "On My iPhone", verifiedPersonal: true)
        let start = Date(timeIntervalSince1970: 1_800_003_600)
        await h.bridge.receive(h.request(id: "w1", effectID: "e1", args: .calendarCreate(.init(
            title: "Dentist", start: start, end: start + 2_700, location: "22 Ly Thuong Kiet", notes: "Card",
            externalContentReadInTurn: false)), nonce: nonce))
        await h.bridge.receive(h.request(id: "w2", effectID: "e2", args: .remindersCreate(.init(
            title: "Rice", due: .date(AppleLocalDate(year: 2026, month: 12, day: 14)!), notes: "Jasmine",
            repeatRule: .weekly, externalContentReadInTurn: false)), nonce: nonce))
        await h.bridge.receive(h.request(id: "w3", effectID: "e3", args: .remindersComplete(
            reminderID: "R-9", externalContentReadInTurn: false), nonce: nonce))
        // An iCloud list needs the exact preview: confirmed true.
        h.service.target = AppleWriteTarget(calendarID: "icloud", name: "Groceries", verifiedPersonal: false)
        let task = Task { await h.bridge.receive(h.request(id: "w4", effectID: "e4", args: Self.reminder(external: false),
                                                           nonce: nonce)) }
        let prompt = try await h.waitForPrompt()
        h.engine.prompts.resolve(id: prompt.id, outcome: .confirmed)
        await task.value
        XCTAssertEqual(try h.statuses(), [.ok, .ok, .ok, .ok])
        let sent = h.transport.sent(.response)

        let event = try Self.resultObject(sent[0].content)
        Self.assertKeys(event, required: ["id", "saved", "destination", "confirmed"], "calendar.create")
        let savedEvent = event["saved"] as? [String: Any]
        Self.assertKeys(savedEvent, required: ["title", "start", "end", "all_day"], optional: ["location", "notes"],
                        "calendar.create saved")
        XCTAssertEqual(savedEvent?["title"] as? String, "Dentist")
        XCTAssertEqual(savedEvent?["all_day"] as? Bool, false)
        XCTAssertEqual(savedEvent?["location"] as? String, "22 Ly Thuong Kiet")
        XCTAssertEqual(savedEvent?["notes"] as? String, "Card")
        Self.assertInstant(savedEvent?["start"], "saved start")
        XCTAssertEqual(ISO8601DateFormatter().date(from: savedEvent?["start"] as? String ?? ""), start)
        XCTAssertEqual(event["destination"] as? NSDictionary, ["name": "On My iPhone", "verified_personal": true])
        XCTAssertEqual(event["confirmed"] as? Bool, false)

        let reminder = try Self.resultObject(sent[1].content)
        Self.assertKeys(reminder, required: ["id", "saved", "destination", "confirmed"], "reminders.create")
        XCTAssertEqual(reminder["saved"] as? [String: String],
                       ["title": "Rice", "due": "2026-12-14", "notes": "Jasmine", "repeat": "weekly"])

        let completion = try Self.resultObject(sent[2].content)
        Self.assertKeys(completion, required: ["id", "title", "destination", "confirmed"], "reminders.complete")
        XCTAssertEqual(completion["id"] as? String, "R-9")
        XCTAssertEqual(completion["title"] as? String, "Done")

        let confirmed = try Self.resultObject(sent[3].content)
        XCTAssertEqual(confirmed["destination"] as? NSDictionary, ["name": "Groceries", "verified_personal": false])
        XCTAssertEqual(confirmed["confirmed"] as? Bool, true, "the person tapped Save on the exact preview")

        // OD-2: `confirmed: false` always comes with `verified_personal: true`.
        for content in sent.map(\.content) {
            let result = try Self.resultObject(content)
            if result["confirmed"] as? Bool == false {
                XCTAssertEqual((result["destination"] as? [String: Any])?["verified_personal"] as? Bool, true)
            }
        }
    }

    // MARK: Sol R3 regressions (retransmit after Stop, switch-off during OS dialog hop, receipt edges)

    func testStopThenRetransmitAfterCommittedSaveReplaysOKReceipt() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        h.service.target = AppleWriteTarget(calendarID: "local", name: "On My iPhone", verifiedPersonal: true)
        let nonce = try await h.turn("$turn1")
        let args = Self.reminder(external: false)
        await h.bridge.receive(h.request(id: "w1", effectID: "e1", args: args, nonce: nonce))
        XCTAssertEqual(h.service.saveCount, 1)
        XCTAssertEqual(try h.statuses(), [.ok])

        // Local Stop fires after the save committed, then the assistant retransmits with a new request ID.
        h.bridge.cancelPending(ownerEventID: "$turn1")
        await h.bridge.receive(h.request(id: "w2", effectID: "e1", args: args, nonce: nonce))
        XCTAssertEqual(h.service.saveCount, 1, "retransmit must never save a second time")
        let replies = try h.responses()
        XCTAssertEqual(replies.map(\.status), [.ok, .ok], "Stop alone never turns a committed write into cancelled")
        XCTAssertEqual(replies[1].result, replies[0].result, "retransmit replays the stored receipt")

        // If release authorization independently ended, a further retransmit returns result-free outcome_unknown.
        h.setConsent(false)
        await h.bridge.receive(h.request(id: "w3", effectID: "e1", args: args, nonce: nonce))
        let afterRevoke = try h.responses()
        XCTAssertEqual(afterRevoke.last?.status, .outcomeUnknown)
        XCTAssertNil(afterRevoke.last?.result)
        XCTAssertEqual(h.engine.ledger?.ledger.record(effectID: "e1")?.state, .done)
    }

    func testStopThenRetransmitWithAmbiguousOrConflictingWriteNeverReturnsCancelled() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        h.service.target = AppleWriteTarget(calendarID: "local", name: "On My iPhone", verifiedPersonal: true)
        let nonce = try await h.turn("$turn1")
        let args = Self.reminder(external: false)
        await h.bridge.receive(h.request(id: "w1", effectID: "e1", args: args, nonce: nonce))

        // Ambiguous throw leaves outcome_unknown in the ledger.
        let ambiguousArgs = AppleDeviceArgs.remindersCreate(.init(title: "Ambiguous", externalContentReadInTurn: false))
        try h.engine.ledger?.markOutcomeUnknown(
            effectID: {
                let req = h.parsedRequest(id: "w-amb", effectID: "e-amb", args: ambiguousArgs, nonce: nonce)
                _ = try? h.engine.ledger?.begin(req, turnExpiresAt: h.knobs.now + 600, now: h.knobs.now)
                return "e-amb"
            }(),
            now: h.knobs.now
        )

        h.bridge.cancelPending(ownerEventID: "$turn1")
        await h.bridge.receive(h.request(id: "w-amb-retry", effectID: "e-amb", args: ambiguousArgs, nonce: nonce))
        let differentArgs = AppleDeviceArgs.remindersCreate(.init(title: "Different", externalContentReadInTurn: false))
        await h.bridge.receive(h.request(id: "w-conflict", effectID: "e1", args: differentArgs, nonce: nonce))
        XCTAssertEqual(try h.statuses(), [.ok, .outcomeUnknown, .conflict])
    }

    func testTurningSourceOffDuringActorHopBlocksOSPermissionOnBothPaths() async throws {
        // 1. Direct `.osPermission` path: switch is already on, OS grant is notDetermined.
        do {
            let h = try await Harness(directory: directory.appendingPathComponent("direct"))
            h.service.auth[.calendar] = .notDetermined
            h.service.grantOnRequest[.calendar] = .fullAccess
            // Turn switch on without triggering requestAccess by momentarily setting authorized, then back to notDetermined.
            h.service.auth[.calendar] = .fullAccess
            await h.engine.state.setSwitch(.calendar, on: true)
            h.service.auth[.calendar] = .notDetermined
            h.engine.state.refreshAuthorization()
            XCTAssertTrue(h.service.requestAccessCalls.isEmpty)

            h.service.onBeforeRequestAccess = { [weak h] in
                guard let h else { return }
                await h.engine.state.setSwitch(.calendar, on: false)
            }
            let nonce = try await h.turn("$turn1")
            await h.bridge.receive(h.request(
                id: "p1", args: .calendarEvents(start: h.knobs.now, end: h.knobs.now + 3_600, limit: 10), nonce: nonce))
            XCTAssertTrue(h.service.requestAccessCalls.isEmpty, "turning switch off during actor hop must block OS dialog")
            XCTAssertEqual(try h.statuses(), [.sourceOff])
        }

        // 2. Contextual Allow path: switch starts off, user taps Allow, then turns switch off during the actor hop.
        do {
            let h = try await Harness(directory: directory.appendingPathComponent("allow"))
            h.service.auth[.calendar] = .notDetermined
            h.service.grantOnRequest[.calendar] = .fullAccess
            h.service.onBeforeRequestAccess = { [weak h] in
                guard let h else { return }
                await h.engine.state.setSwitch(.calendar, on: false)
            }
            let nonce = try await h.turn("$turn1")
            let task = Task {
                await h.bridge.receive(h.request(
                    id: "p2", args: .calendarEvents(start: h.knobs.now, end: h.knobs.now + 3_600, limit: 10), nonce: nonce))
            }
            let prompt = try await h.waitForPrompt()
            h.engine.prompts.resolve(id: prompt.id, outcome: .allowed)
            await task.value
            XCTAssertTrue(h.service.requestAccessCalls.isEmpty, "turning switch off after Allow during actor hop must block OS dialog")
            XCTAssertEqual(try h.statuses(), [.sourceOff])
        }
    }

    func testWriteReceiptPreservesMillisecondsAndRejectsNonWireSavedID() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.calendar)
        h.service.target = AppleWriteTarget(calendarID: "local", name: "On My iPhone", verifiedPersonal: true)
        let nonce = try await h.turn("$turn1")
        let start = Date(timeIntervalSince1970: 1_800_003_600.375)
        let end = Date(timeIntervalSince1970: 1_800_006_300.625)
        await h.bridge.receive(h.request(id: "w-ms", effectID: "e-ms", args: .calendarCreate(.init(
            title: "Precise", start: start, end: end, externalContentReadInTurn: false)), nonce: nonce))
        XCTAssertEqual(try h.statuses(), [.ok])
        let event = try Self.resultObject(try XCTUnwrap(h.transport.sent(.response).last?.content))
        let savedEvent = try XCTUnwrap(event["saved"] as? [String: Any])
        Self.assertInstant(savedEvent["start"], "fractional start")
        Self.assertInstant(savedEvent["end"], "fractional end")
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        XCTAssertEqual(fractional.date(from: savedEvent["start"] as? String ?? ""), start)
        XCTAssertEqual(fractional.date(from: savedEvent["end"] as? String ?? ""), end)

        // Non-wire-safe EventKit ID never leaves as an invalid ok receipt and never claims nothing was saved.
        h.service.savedEventID = "has space"
        await h.bridge.receive(h.request(id: "w-badid", effectID: "e-badid", args: .calendarCreate(.init(
            title: "Bad ID", start: start, end: end, externalContentReadInTurn: false)), nonce: nonce))
        XCTAssertEqual(try h.statuses(), [.ok, .outcomeUnknown])
        XCTAssertEqual(h.engine.ledger?.ledger.record(effectID: "e-badid")?.state, .outcomeUnknown)
    }

    // MARK: P0 #1–3, P1 #1–5 & A-S2 Reliability Regression Tests

    func testSlowSubscriptionCannotHoldStartupOrAttachAfterEpochChange() async throws {
        let h = try await Harness(directory: directory)
        h.bridge.stop()
        let transport = FakeToDeviceTransport()
        let bridge = AppleDeviceBridge(transport: transport, engine: h.engine,
            sessionIsCurrent: { h.knobs.sessionCurrent }, roomProof: { _, _ in true },
            observeScenePhase: { _ in {} })
        transport.pauseSubscription = true
        await bridge.start(timeout: .milliseconds(30))
        XCTAssertTrue(bridge.isRunning)
        XCTAssertNotNil(transport.onMessage)
        h.knobs.sessionCurrent = false
        transport.subscriptionWaiter?.resume()
        for _ in 0..<200 where transport.subscriptions.last?.cancelled != true {
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertTrue(try XCTUnwrap(transport.subscriptions.last).cancelled)
        bridge.stop()

        let failed = FakeToDeviceTransport()
        failed.throwSubscription = true
        let degraded = AppleDeviceBridge(transport: failed, engine: h.engine,
            sessionIsCurrent: { true }, roomProof: { _, _ in true }, observeScenePhase: { _ in {} })
        await degraded.start()
        XCTAssertTrue(degraded.isRunning)
        XCTAssertNotNil(failed.onMessage)
        degraded.stop()
    }

    func testStopDoesNotDuplicateAnAlreadySendingResponse() async throws {
        let h = try await Harness(directory: directory)
        let nonce = try await h.turn("$turn1")
        h.transport.pauseSend = true
        let request = Task { await h.bridge.receive(h.request(id: "sending", args: .status, nonce: nonce)) }
        try await h.waitForResponses(1)
        await h.bridge.stopGracefully(timeout: .milliseconds(30))
        XCTAssertEqual(h.transport.sendWaiters.count, 1)
        h.transport.resumeSends()
        await request.value
        XCTAssertEqual(try h.statuses(), [.ok])
    }

    func testGracefulStopAndBackgroundPresenceReturnEvenIfTransportIgnoresCancellation() async throws {
        var ended = 0
        let h = try await Harness(directory: directory, beginBackgroundAssertion: { _ in { ended += 1 } })
        await h.enable(.reminders)
        let nonce = try await h.turn("$turn1")
        let task = Task {
            await h.bridge.receive(h.request(id: "offline", effectID: "offline-write",
                                             args: Self.reminder(external: true), nonce: nonce))
        }
        _ = try await h.waitForPrompt()
        h.transport.pauseSend = true
        await h.bridge.sendBackgroundPresence(timeout: .milliseconds(30))
        XCTAssertEqual(ended, 1)
        let cancelled = Task { await h.bridge.sendBackgroundPresence() }
        for _ in 0..<200 where h.transport.sendWaiters.count < 2 { try await Task.sleep(for: .milliseconds(1)) }
        cancelled.cancel()
        await cancelled.value
        XCTAssertEqual(ended, 2)
        await h.bridge.stopGracefully(timeout: .milliseconds(30))
        XCTAssertEqual(try h.statuses(), [.phoneNotOpen])
        XCTAssertNil(try h.responses().first?.result)
        h.transport.resumeSends()
        await task.value
        XCTAssertEqual(ended, 2)
        XCTAssertEqual(try h.statuses(), [.phoneNotOpen])
    }

    func testStartupAwaitsBothSubscriptionsBeforeFirstSyncOrSendQueueEvent() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.calendar)
        XCTAssertTrue(h.bridge.isRunning)
        XCTAssertEqual(h.transport.subscriptions.count, 2, "to-device and send-queue listeners both attached after await start()")
        XCTAssertNotNil(h.transport.onMessage)
        XCTAssertNotNil(h.transport.onSent)

        // Simulate an immediate send-queue flush followed by an immediate to-device request.
        h.transport.onSent?(Self.room, "$cold-turn")
        for _ in 0..<200 where h.transport.sent(.origin).isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        let origin = try XCTUnwrap(h.transport.sent(.origin).last)
        let nonce = try AppleOriginHint.parse(origin.content).nonce
        h.transport.onMessage?(h.request(id: "cold-req", args: .status, nonce: nonce, ownerEventID: "$cold-turn"))
        try await h.waitForResponses(1)
        XCTAssertEqual(try h.statuses(), [.ok])
    }

    func testGracefulStopWhileConfirmSheetIsActiveRepliesPhoneNotOpenAndFencesRespond() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        h.service.target = AppleWriteTarget(calendarID: "icloud", name: "Reminders", verifiedPersonal: false)
        let nonce = try await h.turn("$turn1")
        let task = Task {
            await h.bridge.receive(h.request(id: "w-grace", effectID: "e-grace",
                                             args: Self.reminder(external: false), nonce: nonce))
        }
        _ = try await h.waitForPrompt()
        XCTAssertEqual(h.bridge.pendingRequestCount, 1)

        await h.bridge.stopGracefully()
        await task.value

        XCTAssertFalse(h.bridge.isRunning)
        XCTAssertNil(h.engine.prompts.active)
        XCTAssertEqual(h.service.saveCount, 0)
        // Exactly one terminal response sent; resumed write task's `respond()` is fenced.
        XCTAssertEqual(try h.statuses(), [.phoneNotOpen])
        XCTAssertEqual(h.engine.ledger?.ledger.record(effectID: "e-grace")?.outcome?.status, .phoneNotOpen)
    }

    func testGracefulStopDuringMidSaveWriteRepliesOutcomeUnknownNotNothingSaved() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        h.service.target = AppleWriteTarget(calendarID: "local", name: "On My iPhone", verifiedPersonal: true)
        h.service.onBeforeSave = { @MainActor in
            await h.bridge.stopGracefully()
        }
        let nonce = try await h.turn("$turn1")
        await h.bridge.receive(h.request(id: "w-mid", effectID: "e-mid",
                                         args: Self.reminder(external: false), nonce: nonce))
        XCTAssertEqual(h.service.saveCount, 0)
        XCTAssertEqual(try h.statuses(), [.outcomeUnknown])
        XCTAssertNil(try h.responses().first?.result)
    }

    func testBackgroundPresenceAcquiresAndEndsBoundedAssertion() async throws {
        var begun: [String] = []
        var endedCount = 0
        let h = try await Harness(
            directory: directory,
            beginBackgroundAssertion: { name in
                begun.append(name)
                return { endedCount += 1 }
            }
        )
        _ = try await h.turn("$turn1")
        await h.bridge.sendBackgroundPresence()
        XCTAssertEqual(begun, ["atum.apple-presence"])
        XCTAssertEqual(endedCount, 1)
        XCTAssertEqual(h.transport.sent(.presence).count, 1)
    }

    func testOriginHintRetryWaitsBackoffDelayBeforeSecondAttempt() async throws {
        var delays: [Duration] = []
        let h = try await Harness(
            directory: directory,
            retrySleep: { duration in
                await MainActor.run { delays.append(duration) }
            }
        )
        h.transport.failures = [[Self.assistant: ["*"]], [:]]
        await h.bridge.recordOwnSend(roomID: Self.room, eventID: "$retry-turn")
        XCTAssertEqual(h.transport.sent(.origin).count, 2)
        XCTAssertEqual(delays, [AppleDeviceBridge.originRetryDelay])
    }

    func testCommittedWritesPublishRoomScopedAddedBannerEventOnlyOnSuccess() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.calendar)
        await h.enable(.reminders)
        h.service.target = AppleWriteTarget(calendarID: "local", name: "On My iPhone", verifiedPersonal: true)
        let nonce = try await h.turn("$turn1")
        let start = h.knobs.now, end = h.knobs.now + 3_600

        // 1. Calendar create -> .calendar
        await h.bridge.receive(h.request(id: "c1", effectID: "ec1", args: .calendarCreate(.init(
            title: "Lunch", start: start, end: end, externalContentReadInTurn: false)), nonce: nonce))
        XCTAssertEqual(h.engine.lastCommittedSave?.roomID, Self.room)
        XCTAssertEqual(h.engine.lastCommittedSave?.kind, .calendar)
        let firstID = h.engine.lastCommittedSave?.id

        // Replay of the same effectID must NOT re-emit a new banner event.
        await h.bridge.receive(h.request(id: "c1-retx", effectID: "ec1", args: .calendarCreate(.init(
            title: "Lunch", start: start, end: end, externalContentReadInTurn: false)), nonce: nonce))
        XCTAssertEqual(h.engine.lastCommittedSave?.id, firstID)

        // 2. Reminders create -> .reminders
        await h.bridge.receive(h.request(id: "r1", effectID: "er1", args: Self.reminder(external: false), nonce: nonce))
        XCTAssertEqual(h.engine.lastCommittedSave?.kind, .reminders)

        // 3. Reminders complete -> .completedReminder
        await h.bridge.receive(h.request(id: "d1", effectID: "ed1",
                                         args: .remindersComplete(reminderID: "rem-1", externalContentReadInTurn: false),
                                         nonce: nonce))
        XCTAssertEqual(h.engine.lastCommittedSave?.kind, .completedReminder)
        let completedID = h.engine.lastCommittedSave?.id

        // 4. Throwing save must NOT emit a new banner event.
        h.service.saveError = .saveFailed
        await h.bridge.receive(h.request(id: "f1", effectID: "ef1", args: Self.reminder(external: false), nonce: nonce))
        XCTAssertEqual(h.engine.lastCommittedSave?.id, completedID)
    }

    func testFailedLedgerFinishDoesNotAnnounceACommittedSave() async throws {
        let h = try await Harness(directory: directory)
        await h.enable(.reminders)
        let file = try XCTUnwrap(h.engine.ledger?.file)
        h.service.onAfterSave = { @MainActor in
            do {
                try FileManager.default.removeItem(at: file)
                try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
            } catch { XCTFail("Could not simulate ledger persistence failure") }
        }
        try await dispatchLocalReminder(h)
        XCTAssertEqual(h.service.saveCount, 1)
        XCTAssertNil(h.engine.lastCommittedSave)
    }

    func testDeniedOSPermissionRecordsRoomScopedRecoveryPromptWhileAnsweringNeedsPermission() async throws {
        let h = try await Harness(directory: directory)
        h.service.auth[.calendar] = .denied
        await h.engine.state.setSwitch(.calendar, on: true)
        let nonce = try await h.turn("$turn1")
        await h.bridge.receive(h.request(id: "d-cal", args: .calendarEvents(
            start: h.knobs.now, end: h.knobs.now + 3_600, limit: 5), nonce: nonce))
        XCTAssertEqual(try h.statuses(), [.needsPermission])
        XCTAssertEqual(h.engine.lastDeniedPrompt?.roomID, Self.room)
        XCTAssertEqual(h.engine.lastDeniedPrompt?.source, .calendar)
    }

    func testEventKitResetFiresOnGrantTransitionAndNilRemindersThrowsReadFailed() async throws {
        XCTAssertThrowsError(try LiveAppleSourcesService.unwrapFetchedReminders(nil)) { error in
            XCTAssertEqual(error as? AppleSourcesServiceError, .readFailed)
        }
        XCTAssertEqual(try LiveAppleSourcesService.unwrapFetchedReminders([]), [])

        let h = try await Harness(directory: directory)
        h.service.auth[.reminders] = .denied
        h.engine.state.refreshAuthorization()
        XCTAssertEqual(h.service.resetEventStoreCalls, 0)

        // User enables Reminders in iOS Settings and returns to foreground -> resets EKEventStore.
        h.service.auth[.reminders] = .fullAccess
        h.engine.state.refreshAuthorization()
        for _ in 0..<200 where h.service.resetEventStoreCalls == 0 { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertEqual(h.service.resetEventStoreCalls, 1)

        // When fetchReminders fails (throws .readFailed), bridge responds .unavailable (never ok with []).
        await h.engine.state.setSwitch(.reminders, on: true)
        h.service.remindersError = .readFailed
        let nonce = try await h.turn("$turn1")
        await h.bridge.receive(h.request(id: "rem-fail", args: .remindersList(scope: .open, days: nil, limit: 10),
                                         nonce: nonce))
        XCTAssertEqual(try h.statuses(), [.unavailable])
    }

    func testLimitedContactsPickerRefreshUpdatesCandidatesAndAllowsPickingNewlyGrantedContact() async throws {
        let h = try await Harness(directory: directory)
        h.service.auth[.contacts] = .limited
        await h.engine.state.setSwitch(.contacts, on: true)
        let initialA = AppleContactCandidate(id: "c1", givenName: "Alex", familyName: "One", organization: "",
                                             phones: [AppleContactValue(id: "p1", kind: .phone, label: "mobile", value: "+111")],
                                             emails: [])
        let initialB = AppleContactCandidate(id: "c2", givenName: "Alex", familyName: "Two", organization: "",
                                             phones: [AppleContactValue(id: "p2", kind: .phone, label: "mobile", value: "+222")],
                                             emails: [])
        let newlyGranted = AppleContactCandidate(id: "c3", givenName: "Alex", familyName: "New", organization: "",
                                                 phones: [AppleContactValue(id: "p3", kind: .phone, label: "work", value: "+333")],
                                                 emails: [])
        h.service.contacts = [initialA, initialB]
        let nonce = try await h.turn("$turn1")
        let task = Task {
            await h.bridge.receive(h.request(id: "ct-lim", args: .contactsSearch(query: "Alex", limit: 5), nonce: nonce))
        }
        let prompt = try await h.waitForPrompt()

        let wrongRoom = await h.engine.refreshPickContactCandidates(promptID: prompt.id, roomID: "!other",
                                                                     approvedIDs: ["c3"])
        XCTAssertTrue(wrongRoom.isEmpty)
        h.setConsent(false)
        let revoked = await h.engine.refreshPickContactCandidates(promptID: prompt.id, roomID: Self.room,
                                                                   approvedIDs: ["c3"])
        XCTAssertTrue(revoked.isEmpty)
        XCTAssertEqual(h.service.calls.filter { $0 == "searchContacts" }.count, 1)
        h.setConsent(true)
        // User grants access to a third contact via iOS 18+ ContactAccessButton.
        h.service.contacts = [initialA, initialB, newlyGranted]
        let refreshed = await h.engine.refreshPickContactCandidates(promptID: prompt.id, roomID: Self.room, approvedIDs: ["c3"])
        XCTAssertEqual(refreshed.map(\.id), ["c3", "c1", "c2"])
        if case let .pickContact(_, _, _, liveCandidates)? = h.engine.prompts.active {
            XCTAssertEqual(liveCandidates.map(\.id), ["c3", "c1", "c2"])
        } else {
            XCTFail("expected updated pickContact prompt")
        }

        // Picking the newly granted contact succeeds and sends only its value.
        h.engine.prompts.resolve(id: prompt.id, outcome: .picked(contactID: "c3", valueID: "p3"))
        await task.value
        XCTAssertEqual(try h.statuses(), [.ok])
        let parsed = try Self.contactsResult(try XCTUnwrap(h.transport.sent(.response).last?.content))
        XCTAssertEqual(parsed.picked, true)
        XCTAssertEqual(parsed.contacts.count, 1)
        XCTAssertTrue(h.transport.sent(.response).last?.content.contains("+333") == true)
        XCTAssertFalse(h.transport.sent(.response).last?.content.contains("+111") == true)
    }

    func testExpiredPickerCannotRefreshOrReleaseAndReactivationRestoresSwitchFence() async throws {
        let h = try await Harness(directory: directory)
        h.service.auth[.contacts] = .limited
        await h.engine.state.setSwitch(.contacts, on: true)
        h.engine.setFeatureEnabled(false)
        h.bridge.stop()
        h.engine.setFeatureEnabled(true)
        XCTAssertTrue(h.engine.bind(accountID: Self.owner, deviceID: Self.phoneDevice, installGeneration: "gen-1"))
        let bridge = AppleDeviceBridge(transport: h.transport, engine: h.engine,
            sessionIsCurrent: { true }, roomProof: { _, _ in true },
            observeScenePhase: { handler in handler(.active); return {} })
        await bridge.start()
        await bridge.recordOwnSend(roomID: Self.room, eventID: "$turn1")
        let nonce = try AppleOriginHint.parse(XCTUnwrap(h.transport.sent(.origin).last).content).nonce
        h.service.contacts = (1...3).map { index in
            AppleContactCandidate(id: "c\(index)", givenName: "Alex", familyName: "", organization: "",
                phones: [AppleContactValue(id: "p", kind: .phone, label: "work", value: "+111")], emails: [])
        }
        let request = Task { await bridge.receive(h.request(id: "expires", args: .contactsSearch(query: "Alex", limit: 1),
                                                           nonce: nonce)) }
        let prompt = try await h.waitForPrompt()
        let fresh = await h.engine.refreshPickContactCandidates(promptID: prompt.id, roomID: Self.room,
                                                                 approvedIDs: ["c3"])
        XCTAssertEqual(fresh.map(\.id), ["c3"])
        h.knobs.now.addTimeInterval(301)
        let expired = await h.engine.refreshPickContactCandidates(promptID: prompt.id, roomID: Self.room,
                                                                   approvedIDs: ["c2"])
        XCTAssertTrue(expired.isEmpty)
        h.engine.prompts.resolve(id: prompt.id, outcome: .picked(contactID: "c3", valueID: "p"))
        await request.value
        XCTAssertEqual(try h.statuses(), [.phoneNotOpen])
        XCTAssertNil(try h.responses().first?.result)
        bridge.stop()
    }

    func testDynamicInternalGateRequiresBothBuildFlagAndBetaFeaturesAndKeepsSwitchesOffByDefault() {
        let suite = UserDefaults(suiteName: "AppleDeviceBridgeTests-Gate-\(UUID().uuidString)")!
        XCTAssertFalse(AppleSourcesFeatureFlag.isEnabled(betaFeatures: false, defaults: suite, internalBuildFlag: false))
        XCTAssertFalse(AppleSourcesFeatureFlag.isEnabled(betaFeatures: true, defaults: suite, internalBuildFlag: false))
        XCTAssertFalse(AppleSourcesFeatureFlag.isEnabled(betaFeatures: false, defaults: suite, internalBuildFlag: true))
        XCTAssertTrue(AppleSourcesFeatureFlag.isEnabled(betaFeatures: true, defaults: suite, internalBuildFlag: true))

        suite.set(true, forKey: AppleSourcesFeatureFlag.defaultsKey)
        defer { suite.removeObject(forKey: AppleSourcesFeatureFlag.defaultsKey) }
        #if DEBUG
        XCTAssertTrue(AppleSourcesFeatureFlag.isEnabled(betaFeatures: false, defaults: suite, internalBuildFlag: false))
        #else
        XCTAssertFalse(AppleSourcesFeatureFlag.isEnabled(betaFeatures: false, defaults: suite, internalBuildFlag: true))
        #endif
        let engine = AppleSourcesEngine(service: FakeAppleSourcesService(), directory: directory, isFeatureEnabled: false,
                                        defaults: suite)
        XCTAssertFalse(engine.bind(accountID: Self.owner, deviceID: Self.phoneDevice, installGeneration: "gen-1"))
        engine.setFeatureEnabled(true)
        XCTAssertTrue(engine.state.isFeatureEnabled)
        XCTAssertTrue(engine.bind(accountID: Self.owner, deviceID: Self.phoneDevice, installGeneration: "gen-1"))
        XCTAssertTrue(AppleSource.allCases.allSatisfy { engine.state.state(for: $0) == .off })

        engine.setFeatureEnabled(false)
        XCTAssertFalse(engine.state.isFeatureEnabled)
        XCTAssertNil(engine.lastCommittedSave)
        XCTAssertNil(engine.lastDeniedPrompt)
    }

    private static func resultObject(_ content: String) throws -> [String: Any] {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
        return try XCTUnwrap(object["result"] as? [String: Any])
    }

    private static func contactsResult(_ content: String) throws -> (picked: Bool?, contacts: [[String: Any]]) {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
        let result = try XCTUnwrap(object["result"] as? [String: Any])
        return (result["picked"] as? Bool, try XCTUnwrap(result["contacts"] as? [[String: Any]]))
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
        let defaults: UserDefaults
        private var sceneHandler: (@MainActor (ScenePhase) -> Void)?

        init(directory: URL, defaults: UserDefaults? = nil,
             beginBackgroundAssertion: @escaping AppleDeviceBridge.BackgroundAssertionFactory = { _ in {} },
             retrySleep: @escaping @Sendable (Duration) async throws -> Void = { _ in }) async throws {
            let knobs = Knobs(), transport = FakeToDeviceTransport(), service = FakeAppleSourcesService()
            self.knobs = knobs
            self.transport = transport
            self.service = service
            let defaults = defaults ?? UserDefaults(suiteName: "AppleDeviceBridgeTests-\(UUID().uuidString)")!
            self.defaults = defaults
            engine = AppleSourcesEngine(service: service, directory: directory, isFeatureEnabled: true,
                                        prompts: ApplePromptQueue(sleep: { _ in try await Task.sleep(for: .seconds(3_600)) }),
                                        defaults: defaults)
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
                                       },
                                       beginBackgroundAssertion: beginBackgroundAssertion,
                                       retrySleep: retrySleep)
            await bridge.start()
            sceneHandler = box.handler
        }

        func scene(_ phase: ScenePhase) {
            sceneHandler?(phase)
        }

        /// What `LiveAppModel` does on every consent revision.
        func setConsent(_ granted: Bool) {
            knobs.consent = granted
            engine.aiConsentDidChange()
        }

        func responses() throws -> [AppleDeviceResponse] {
            try transport.sent(.response).map { try AppleDeviceResponse.parse($0.content) }
        }

        func waitForResponses(_ count: Int) async throws {
            for _ in 0..<2_000 {
                if transport.sent(.response).count >= count { return }
                try await Task.sleep(for: .milliseconds(1))
            }
            XCTFail("expected \(count) responses")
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
                     ownerEventID: String = "$turn1",
                     transport facts: AppleDeviceTransportFacts = Harness.assistantTransport) -> AppleInboundToDevice {
            AppleInboundToDevice(eventType: AppleDeviceWire.EventType.request.rawValue,
                                 content: parsedRequest(id: id, effectID: effectID, args: args, nonce: nonce,
                                                        ownerEventID: ownerEventID).contentJSON,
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

    var pauseSubscription = false
    var throwSubscription = false
    var subscriptionWaiter: CheckedContinuation<Void, Never>?
    var pauseSend = false
    var sendWaiters: [CheckedContinuation<Void, Never>] = []
    func resumeSends() {
        pauseSend = false
        for waiter in sendWaiters { waiter.resume() }
        sendWaiters.removeAll()
    }
    var deviceID: String? = "PHONEDEV"
    private(set) var log: [Sent] = []
    /// Failures maps returned by successive sends; `[:]` once exhausted.
    var failures: [[String: [String]]] = []
    private(set) var subscriptions: [FakeSubscription] = []
    private(set) var onMessage: (@Sendable (AppleInboundToDevice) -> Void)?
    private(set) var onSent: (@Sendable (String, String) -> Void)?
    /// Runs inside each send, after it is logged and before it returns: the
    /// moment the bridge is suspended on that send.
    var onSend: (@MainActor (Sent) -> Void)?

    func sent(_ type: AppleDeviceWire.EventType) -> [Sent] {
        log.filter { $0.eventType == type.rawValue }
    }

    func ownDeviceID() -> String? { deviceID }

    func send(eventType: String, recipients: [String: [String]], content: String) async throws -> [String: [String]] {
        let sent = Sent(eventType: eventType, recipients: recipients, content: content)
        log.append(sent)
        let outcome = failures.isEmpty ? [:] : failures.removeFirst()
        onSend?(sent)
        if pauseSend { await withCheckedContinuation { sendWaiters.append($0) } }
        return outcome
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
        if throwSubscription { throw CancellationError() }
        if pauseSubscription { await withCheckedContinuation { subscriptionWaiter = $0 } }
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
    private var _onBeforeSave: (@MainActor @Sendable () async -> Void)?
    private var _onAfterSave: (@MainActor @Sendable () async -> Void)?
    private var _onRequestAccess: (@MainActor @Sendable () async -> Void)?
    private var _onBeforeRequestAccess: (@MainActor @Sendable () async -> Void)?
    private var _reminders: [AppleReminderRow] = []
    private var _remindersError: AppleSourcesServiceError?
    private var _resetEventStoreCalls = 0
    private var _saveCount = 0
    private var _savedEventID = "evt-1"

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
    /// Runs inside a write after the bridge dispatched it to the service and
    /// before the save boundary (where the fence is consulted).
    var onBeforeSave: (@MainActor @Sendable () async -> Void)? {
        get { locked { _onBeforeSave } } set { locked { _onBeforeSave = newValue } }
    }
    /// Runs after a save committed, before the service returns.
    var onAfterSave: (@MainActor @Sendable () async -> Void)? {
        get { locked { _onAfterSave } } set { locked { _onAfterSave = newValue } }
    }
    /// Runs while the OS permission dialog would be on screen.
    var onRequestAccess: (@MainActor @Sendable () async -> Void)? {
        get { locked { _onRequestAccess } } set { locked { _onRequestAccess = newValue } }
    }
    /// Runs when the service actor picks up `requestAccess`, before the
    /// fence is read: the window after the bridge's last main-actor check
    /// (Sol R2 P1 #2).
    var onBeforeRequestAccess: (@MainActor @Sendable () async -> Void)? {
        get { locked { _onBeforeRequestAccess } } set { locked { _onBeforeRequestAccess = newValue } }
    }
    var reminders: [AppleReminderRow] {
        get { locked { _reminders } } set { locked { _reminders = newValue } }
    }
    var remindersError: AppleSourcesServiceError? {
        get { locked { _remindersError } } set { locked { _remindersError = newValue } }
    }
    var resetEventStoreCalls: Int { locked { _resetEventStoreCalls } }
    /// Saves that actually committed (the `EKEventStore.save` stand-in).
    var saveCount: Int { locked { _saveCount } }
    var savedEventID: String {
        get { locked { _savedEventID } } set { locked { _savedEventID = newValue } }
    }

    private func record(_ call: String) { locked { _calls.append(call) } }

    func authorizationStatus(for source: AppleSource) -> AppleSourceAuthorization {
        locked { _auth[source] ?? .notDetermined }
    }

    /// Mirrors `LiveAppleSourcesService`: only a not-yet-asked source shows
    /// the dialog, and only when the fence, read right before the OS call,
    /// still allows it. `requestAccessCalls` records the OS calls made.
    func requestAccess(for source: AppleSource,
                       authorize: @escaping AppleRequestAuthorization) async -> AppleSourceAuthorization {
        if let onBeforeRequestAccess { await onBeforeRequestAccess() }
        if authorizationStatus(for: source) == .notDetermined, authorize() != nil {
            return authorizationStatus(for: source)
        }
        if let onRequestAccess { await onRequestAccess() }
        return locked {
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
        if let remindersError { throw remindersError }
        let rows = reminders
        return ApplePage(rows: Array(rows.prefix(maxRows)), more: rows.count > maxRows)
    }

    func resetEventStore() async {
        locked { _resetEventStoreCalls += 1 }
    }

    func writeTarget(for args: AppleDeviceArgs) async throws -> AppleWriteTarget {
        record("writeTarget")
        return target
    }

    /// Mirrors `LiveAppleSourcesService`: the fence is consulted right
    /// before the save and a refusal saves nothing.
    private func save(_ authorize: AppleWriteAuthorization) async throws {
        if let onBeforeSave { await onBeforeSave() }
        if let blocked = authorize() { throw AppleSourcesServiceError.notSaved(blocked) }
        if let saveError { throw saveError }
        locked { _saveCount += 1 }
        if let onAfterSave { await onAfterSave() }
    }

    func createCalendarEvent(_ args: AppleDeviceArgs.CalendarCreate, in target: AppleWriteTarget,
                             authorize: @escaping AppleWriteAuthorization) async throws -> AppleSavedItem {
        record("createCalendarEvent")
        try await save(authorize)
        return AppleSavedItem(id: savedEventID, title: args.title, destinationName: target.name)
    }

    func createReminder(_ args: AppleDeviceArgs.ReminderCreate, in target: AppleWriteTarget,
                        authorize: @escaping AppleWriteAuthorization) async throws -> AppleSavedItem {
        record("createReminder")
        try await save(authorize)
        return AppleSavedItem(id: "rem-1", title: args.title, destinationName: target.name)
    }

    func completeReminder(id: String, in target: AppleWriteTarget,
                          authorize: @escaping AppleWriteAuthorization) async throws -> AppleSavedItem {
        record("completeReminder")
        try await save(authorize)
        return AppleSavedItem(id: id, title: "Done", destinationName: target.name)
    }

    /// Mirrors `LiveAppleSourcesService`: every match is counted before
    /// the limit.
    func searchContacts(query: String, maxRows: Int, preferredIDs: Set<String>) async throws -> AppleContactsSearchResult {
        record("searchContacts")
        let all = contacts.filter { preferredIDs.contains($0.id) } + contacts.filter { !preferredIDs.contains($0.id) }
        return AppleContactsSearchResult(
            candidates: Array(all.prefix(AppleContactsSearchResult.candidateLimit(maxRows: maxRows))),
            totalMatchCount: all.count)
    }
}
