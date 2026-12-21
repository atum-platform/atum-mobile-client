import AtumChat
import Foundation
import SwiftUI
import XCTest
@testable import AtumMobile

/// REQ-APPLE-INTEGRATIONS-01 Wave 3 (S4u): the view-side logic around the
/// S4m seams. The feature gate stays off by default, third-party AI consent
/// always comes before an Allow that may raise the iOS dialog (in chat and in
/// Settings), a prompt shows only in its own assistant chat, and every way a
/// prompt ends (answer, swipe down, Stop, deadline) is handled once.
@MainActor
final class AppleSourcesViewsStateTests: XCTestCase {
    private static let roomA = "!assistantA:atum.example"
    private static let roomB = "!assistantB:atum.example"

    @MainActor
    private final class ConsentBox {
        var granted = true
    }

    private static func pick() -> ApplePrompt {
        .pickContact(id: UUID(), ownerEventID: "$turn1", query: "Alex",
                     candidates: [AppleContactCandidate(id: "c1", givenName: "Alex", familyName: "", organization: "",
                                                        phones: [AppleContactValue(id: "v1", kind: .phone,
                                                                                   label: "mobile", value: "+84 90")],
                                                        emails: [])])
    }

    private func confirm(_ owner: String = "$turn1") -> ApplePrompt {
        .confirm(id: UUID(), ownerEventID: owner,
                 preview: AppleWritePreview(operation: .createReminder, destinationName: "Reminders",
                                            reason: .destinationUnverifiedOrShared, title: "Buy milk"))
    }

    private func consent(_ owner: String = "$turn1", aiFirst: Bool = false) -> ApplePrompt {
        .consent(id: UUID(), ownerEventID: owner, source: .calendar, requiresAIConsentFirst: aiFirst)
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    // MARK: Feature gate

    func testTheFeatureGateIsOffByDefault() {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: AppleSourcesFeatureFlag.defaultsKey)
        defer { defaults.set(saved, forKey: AppleSourcesFeatureFlag.defaultsKey) }
        defaults.removeObject(forKey: AppleSourcesFeatureFlag.defaultsKey)
        XCTAssertFalse(AppleSourcesFeatureFlag.isEnabled)
        // No root installs the engine: every Apple row, card and sheet is absent.
        XCTAssertNil(EnvironmentValues().atumAppleSources)
        let engine = AppleSourcesEngine(isFeatureEnabled: false)
        XCTAssertFalse(engine.state.isFeatureEnabled)
        XCTAssertTrue(AppleSource.allCases.allSatisfy { engine.state.state(for: $0) == .off })
    }

    // MARK: AI consent before the OS dialog

    func testAIConsentComesBeforeTheDisclosureAndItsAllow() {
        XCTAssertEqual(AppleConsentFlow.step(aiConsentGranted: false), .aiConsent)
        XCTAssertEqual(AppleConsentFlow.step(aiConsentGranted: true), .disclosure)
        // Allow never answers `.allowed` (which turns the switch on and may
        // raise the iOS dialog) while third-party AI consent is off.
        XCTAssertNil(AppleConsentFlow.allowOutcome(aiConsentGranted: false))
        XCTAssertEqual(AppleConsentFlow.allowOutcome(aiConsentGranted: true), .allowed)
    }

    func testSettingsSwitchShowsTheDisclosureBeforeTurningOn() {
        XCTAssertEqual(AppleSourcesSettingsPolicy.toggle(to: true), .showDisclosure)
        XCTAssertEqual(AppleSourcesSettingsPolicy.toggle(to: false), .turnOff)
        XCTAssertFalse(AppleSourcesSettingsPolicy.isOn(.off))
        XCTAssertTrue(AppleSourcesSettingsPolicy.isOn(.needsPermission))
        XCTAssertEqual(AppleSourcesSettingsPolicy.followUp(.needsPermission, authorization: .denied, source: .calendar),
                       .openSettings)
        XCTAssertNil(AppleSourcesSettingsPolicy.followUp(.needsPermission, authorization: .notDetermined,
                                                         source: .calendar))
        XCTAssertEqual(AppleSourcesSettingsPolicy.followUp(.limited, authorization: .limited, source: .contacts),
                       .addContacts)
        XCTAssertEqual(AppleSourcesSettingsPolicy.followUp(.restricted, authorization: .restricted,
                                                           source: .reminders), .restricted)
        XCTAssertNil(AppleSourcesSettingsPolicy.followUp(.on, authorization: .fullAccess, source: .calendar))
    }

    // MARK: Settings: AI consent at the OS dialog (Sol R1 P1 #2)

    func testRevokingAIConsentAfterSettingsAllowBlocksTheOSDialog() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppleSourcesViewsStateTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = FakeAppleSourcesService()
        service.auth = [.calendar: .notDetermined, .reminders: .notDetermined, .contacts: .notDetermined]
        service.grantOnRequest = [.calendar: .fullAccess, .reminders: .fullAccess]
        let engine = AppleSourcesEngine(service: service, directory: directory, isFeatureEnabled: true,
                                        defaults: UserDefaults(suiteName: "AppleSourcesViewsStateTests-\(UUID())")!)
        let consent = ConsentBox()
        engine.aiConsentGranted = { consent.granted }
        XCTAssertTrue(engine.bind(accountID: "@owner:atum.example", deviceID: "PHONE", installGeneration: "gen-1"))

        // Allow was tapped with consent on; it is withdrawn while the switch
        // waits for the service actor (`LiveAppModel` syncs the fence).
        service.onBeforeRequestAccess = {
            consent.granted = false
            engine.aiConsentDidChange()
        }
        _ = await engine.turnOnFromSettings(.calendar)
        XCTAssertTrue(service.requestAccessCalls.isEmpty, "no OS dialog after AI consent was withdrawn")
        XCTAssertEqual(service.auth[.calendar], .notDetermined)

        // Consent already off when Allow lands: nothing turns on, nothing is asked.
        service.onBeforeRequestAccess = nil
        let refused = await engine.turnOnFromSettings(.reminders)
        XCTAssertNil(refused)
        XCTAssertEqual(engine.state.state(for: .reminders), .off)
        XCTAssertTrue(service.requestAccessCalls.isEmpty)

        // Consent on throughout: the dialog shows, as before.
        consent.granted = true
        engine.aiConsentDidChange()
        let on = await engine.turnOnFromSettings(.reminders)
        XCTAssertEqual(service.requestAccessCalls, [.reminders])
        XCTAssertEqual(on, .on)
    }

    // MARK: Presenter: answers, swipe down, Stop, deadline

    func testAnAnsweredPromptLeavesNoNotice() async {
        let queue = ApplePromptQueue(deadline: .seconds(3_600))
        let presenter = ApplePromptPresenter()
        let prompt = confirm()
        let task = Task { await queue.enqueue(prompt, roomID: Self.roomA) }
        await settle()
        presenter.observe(queue, room: Self.roomA)
        presenter.answer(queue, room: Self.roomA, id: prompt.id, .confirmed)
        let outcome = await task.value
        XCTAssertEqual(outcome, .confirmed)
        presenter.observe(queue, room: Self.roomA)
        XCTAssertNil(presenter.notice)
    }

    func testAPromptThatRanOutOnScreenLeavesTheTimedOutLine() async {
        let queue = ApplePromptQueue(deadline: .milliseconds(20))
        let presenter = ApplePromptPresenter()
        let prompt = confirm()
        let task = Task { await queue.enqueue(prompt, roomID: Self.roomA) }
        await settle()
        presenter.observe(queue, room: Self.roomA)
        let outcome = await task.value
        XCTAssertEqual(outcome, .timedOut)
        XCTAssertEqual(queue.outcome(of: prompt.id), .timedOut)
        presenter.observe(queue, room: Self.roomA)
        XCTAssertEqual(presenter.notice, .expired(confirm: true))
        XCTAssertEqual(AppleAddedBanner.key(presenter.notice!), .confirmTimedOut)
        presenter.clearNotice()
        XCTAssertNil(presenter.notice)
    }

    func testAnExpiredConsentCardUsesTheCardLine() {
        XCTAssertEqual(AppleAddedBanner.key(.expired(confirm: false)), .cardExpired)
        XCTAssertEqual(AppleAddedBanner.key(.added(.init(.createEvent))), .addedCalendar)
        XCTAssertEqual(AppleAddedBanner.key(.added(.init(.createReminder))), .addedReminders)
        XCTAssertEqual(AppleAddedBanner.key(.added(.init(.completeReminder))), .completedReminder)
    }

    func testStopCancelsQuietlyEvenAfterTheDeadlineWouldHavePassed() async {
        // The line follows the queue's outcome, not the time on screen: a
        // late Stop (or background) never reads as a timeout (Sol R1 P2).
        for stop in [{ (queue: ApplePromptQueue) in queue.cancelForOwnerEvent("$stopped") },
                     { (queue: ApplePromptQueue) in queue.cancelAllForBackground() }] {
            let queue = ApplePromptQueue(deadline: .seconds(3_600))
            let presenter = ApplePromptPresenter()
            let prompt = confirm("$stopped")
            let task = Task { await queue.enqueue(prompt, roomID: Self.roomA) }
            await settle()
            presenter.observe(queue, room: Self.roomA)
            stop(queue)
            let outcome = await task.value
            XCTAssertEqual(outcome, .cancelled)
            presenter.observe(queue, room: Self.roomA)
            XCTAssertNil(presenter.notice)
        }
    }

    func testSwipingAConfirmDownCancelsItAndNothingIsSaved() async {
        let queue = ApplePromptQueue(deadline: .seconds(3_600))
        let presenter = ApplePromptPresenter()
        let prompt = confirm()
        let task = Task { await queue.enqueue(prompt, roomID: Self.roomA) }
        await settle()
        presenter.observe(queue, room: Self.roomA)
        XCTAssertEqual(ApplePromptSheetPolicy.sheet(for: presenter.prompt(queue, room: Self.roomA),
                                                    disclosurePromptID: nil)?.id, prompt.id)
        presenter.sheetPromptID = prompt.id
        presenter.sheetDismissed(queue, room: Self.roomA)
        let outcome = await task.value
        XCTAssertEqual(outcome, .dismissed)
        XCTAssertNil(presenter.sheetPromptID)
    }

    func testASheetClosedByItsOwnAnswerIsNotAnsweredTwice() async {
        let queue = ApplePromptQueue(deadline: .seconds(3_600))
        let presenter = ApplePromptPresenter()
        let first = confirm(), second = confirm()
        let firstTask = Task { await queue.enqueue(first, roomID: Self.roomA) }
        await settle()
        let secondTask = Task { await queue.enqueue(second, roomID: Self.roomA) }
        await settle()
        presenter.observe(queue, room: Self.roomA)
        presenter.sheetPromptID = first.id
        presenter.answer(queue, room: Self.roomA, id: first.id, .confirmed)
        // SwiftUI may write nil as the first sheet leaves: the next prompt stays.
        presenter.sheetDismissed(queue, room: Self.roomA)
        let firstOutcome = await firstTask.value
        XCTAssertEqual(firstOutcome, .confirmed)
        XCTAssertEqual(queue.active?.id, second.id)
        queue.resolve(id: second.id, outcome: .dismissed)
        _ = await secondTask.value
    }

    func testSwipingTheConsentDisclosureDownDismissesItAndUnblocksTheQueue() async {
        let queue = ApplePromptQueue(deadline: .seconds(3_600))
        let presenter = ApplePromptPresenter()
        let prompt = consent(aiFirst: true)
        let next = confirm("$turn2")
        let task = Task { await queue.enqueue(prompt, roomID: Self.roomA) }
        await settle()
        let nextTask = Task { await queue.enqueue(next, roomID: Self.roomA) }
        await settle()
        presenter.observe(queue, room: Self.roomA)
        // The card shows in the composer stack; no sheet until its Allow.
        XCTAssertNil(ApplePromptSheetPolicy.sheet(for: presenter.prompt(queue, room: Self.roomA),
                                                  disclosurePromptID: nil))
        XCTAssertFalse(ApplePromptSheetPolicy.covers(queue.active, disclosurePromptID: nil))
        presenter.disclosurePromptID = prompt.id
        XCTAssertEqual(ApplePromptSheetPolicy.sheet(for: presenter.prompt(queue, room: Self.roomA),
                                                    disclosurePromptID: prompt.id)?.id, prompt.id)
        presenter.sheetPromptID = prompt.id
        presenter.sheetDismissed(queue, room: Self.roomA)
        // Resolved at once, like the confirm and the picker (Sol R1 P1 #1):
        // the waiter does not sit out the 90 s, and the next prompt moves up.
        let outcome = await task.value
        XCTAssertEqual(outcome, .dismissed)
        XCTAssertNil(presenter.disclosurePromptID)
        XCTAssertEqual(queue.active?.id, next.id)
        queue.resolve(id: next.id, outcome: .dismissed)
        _ = await nextTask.value
    }

    // MARK: Prompts stay in their own assistant chat (Sol R1 P1 #3)

    func testAPromptForRoomAIsNeitherShownNorAnsweredInRoomB() async {
        let queue = ApplePromptQueue(deadline: .seconds(3_600))
        let inA = ApplePromptPresenter(), inB = ApplePromptPresenter()
        let prompt = AppleSourcesViewsStateTests.pick()
        let task = Task { await queue.enqueue(prompt, roomID: Self.roomA) }
        await settle()
        inA.observe(queue, room: Self.roomA)
        inB.observe(queue, room: Self.roomB)

        // Room B: no card, no sheet, nothing covered, and no way to answer.
        XCTAssertNil(inB.prompt(queue, room: Self.roomB))
        XCTAssertNil(ApplePromptSheetPolicy.sheet(for: inB.prompt(queue, room: Self.roomB), disclosurePromptID: nil))
        XCTAssertFalse(ApplePromptSheetPolicy.covers(inB.prompt(queue, room: Self.roomB), disclosurePromptID: nil))
        inB.answer(queue, room: Self.roomB, id: prompt.id, .picked(contactID: "c1", valueID: "v1"))
        inB.sheetPromptID = prompt.id
        inB.sheetDismissed(queue, room: Self.roomB)
        XCTAssertEqual(queue.active?.id, prompt.id, "room B's host cannot answer room A's prompt")
        XCTAssertNil(queue.outcome(of: prompt.id))

        // Room A: shown as a sheet and answered normally.
        XCTAssertEqual(ApplePromptSheetPolicy.sheet(for: inA.prompt(queue, room: Self.roomA),
                                                    disclosurePromptID: nil)?.id, prompt.id)
        inA.answer(queue, room: Self.roomA, id: prompt.id, .picked(contactID: "c1", valueID: "v1"))
        let outcome = await task.value
        XCTAssertEqual(outcome, .picked(contactID: "c1", valueID: "v1"))
        XCTAssertNil(queue.active)
    }

    func testAPromptWithoutARoomShowsInNoChat() async {
        let queue = ApplePromptQueue(deadline: .seconds(3_600))
        let presenter = ApplePromptPresenter()
        let prompt = confirm()
        let task = Task { await queue.enqueue(prompt) }
        await settle()
        XCTAssertNil(presenter.prompt(queue, room: Self.roomA))
        presenter.answer(queue, room: Self.roomA, id: prompt.id, .confirmed)
        XCTAssertEqual(queue.active?.id, prompt.id)
        queue.cancel(id: prompt.id)
        _ = await task.value
    }

    // MARK: Confirm preview and picker rows

    func testTheConfirmPreviewListsEveryValueWithLockedLabels() {
        let preview = AppleWritePreview(operation: .createReminder, destinationName: "Personal",
                                        reason: .externalContentRead, title: "Call Alex",
                                        due: .timed(Date(timeIntervalSince1970: 1_800_000_000)), repeatRule: .weekly,
                                        location: "  ", notes: "Bring the forms")
        let rows = AppleConfirmFields.rows(preview, locale: Locale(identifier: "en"),
                                           timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(rows.map(\.label), [.fieldTitle, .fieldDue, .fieldRepeat, .fieldNotes, .fieldDestination])
        XCTAssertEqual(rows.first?.content, [.verbatim("Call Alex")])
        XCTAssertEqual(rows[2].content, [.word(.repeatWeekly)])
        XCTAssertEqual(rows.last?.content, [.verbatim("Personal")])
        XCTAssertEqual(AppleConfirmFields.titleKey(.createReminder), .confirmTitleCreateReminder)
        XCTAssertEqual(AppleSourcesPendingCopy.reason(preview.reason), .reasonExternalContent)

        let event = AppleWritePreview(operation: .createEvent, destinationName: "Home",
                                      reason: .destinationUnverifiedOrShared, title: "Lunch",
                                      start: Date(timeIntervalSince1970: 1_800_000_000),
                                      end: Date(timeIntervalSince1970: 1_800_086_400), allDay: true)
        let eventRows = AppleConfirmFields.rows(event, locale: Locale(identifier: "vi"),
                                                timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(eventRows.map(\.label), [.fieldTitle, .fieldWhen, .fieldDestination])
        XCTAssertEqual(eventRows[1].content.last, .word(.fieldAllDay))
    }

    func testThePickerNamesOrganizationOnlyContactsCleanly() {
        let person = AppleContactCandidate(id: "a", givenName: "Alex", familyName: "Tran", organization: "Atum",
                                           phones: [AppleContactValue(id: "p", kind: .phone, label: "mobile",
                                                                      value: "+84 90")],
                                           emails: [AppleContactValue(id: "e", kind: .email, label: "work",
                                                                      value: "a@example.com")])
        let names = AppleContactPickRows.names(person, locale: Locale(identifier: "en"))
        XCTAssertTrue(names.primary.contains("Alex"))
        XCTAssertEqual(names.secondary, "Atum")
        XCTAssertTrue(AppleContactPickRows.showsCaptions(person))
        let company = AppleContactCandidate(id: "b", givenName: "", familyName: "", organization: "Clinic",
                                            phones: [], emails: [])
        let companyNames = AppleContactPickRows.names(company, locale: Locale(identifier: "en"))
        XCTAssertEqual(companyNames.primary, "Clinic")
        XCTAssertNil(companyNames.secondary)
        XCTAssertFalse(AppleContactPickRows.showsCaptions(company))
        XCTAssertEqual(AppleContactPickRows.displayCandidates([person, company]).map(\.id), ["a"])
    }

    func testCommittedSaveAndDeniedPromptEventsAreRoomScopedAndHandledOnce() {
        let inA = ApplePromptPresenter(), inB = ApplePromptPresenter()
        let save = AppleCommittedSaveEvent(roomID: Self.roomA, kind: .calendar)
        inB.observeCommittedSave(save, room: Self.roomB)
        XCTAssertNil(inB.notice)
        inA.observeCommittedSave(save, room: Self.roomA)
        XCTAssertEqual(inA.notice, .added(.calendar))
        XCTAssertNil(inA.visibleNotice(in: Self.roomB, save: save))
        XCTAssertNil(inA.visibleNotice(in: Self.roomA, save: nil))
        inA.clearRoomState()
        inA.observeCommittedSave(save, room: Self.roomA)
        XCTAssertNil(inA.notice, "same commit event ID is never replayed")

        let denied = AppleDeniedSourceNotice(roomID: Self.roomA, source: .reminders)
        inB.observeDeniedPrompt(denied, room: Self.roomB)
        XCTAssertNil(inB.deniedSource)
        inA.observeDeniedPrompt(denied, room: Self.roomA)
        XCTAssertEqual(inA.deniedSource, .reminders)
        XCTAssertNil(inA.visibleDenial(in: Self.roomB, denial: denied))
        XCTAssertNil(inA.visibleDenial(in: Self.roomA, denial: nil))
        inA.clearRoomState()
        XCTAssertNil(inA.deniedSource)
    }
}
