import AtumChat
import Foundation
import SwiftUI
import XCTest
@testable import AtumMobile

/// REQ-APPLE-INTEGRATIONS-01 Wave 3 (S4u): the view-side logic around the
/// S4m seams. The feature gate stays off by default, third-party AI consent
/// always comes before an Allow that may raise the iOS dialog, and every way
/// a prompt ends (answer, swipe down, Stop, deadline) is handled once.
@MainActor
final class AppleSourcesViewsStateTests: XCTestCase {
    private final class Clock {
        var now = Date(timeIntervalSince1970: 1_000_000)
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

    // MARK: Presenter: answers, swipe down, Stop, deadline

    func testAnAnsweredPromptLeavesNoNotice() async {
        let clock = Clock()
        let queue = ApplePromptQueue(deadline: .seconds(3_600))
        let presenter = ApplePromptPresenter(now: { clock.now })
        let prompt = confirm()
        let task = Task { await queue.enqueue(prompt) }
        await settle()
        presenter.observe(active: queue.active)
        clock.now += 120
        presenter.answer(queue, id: prompt.id, .confirmed)
        let outcome = await task.value
        XCTAssertEqual(outcome, .confirmed)
        presenter.observe(active: queue.active)
        XCTAssertNil(presenter.notice)
    }

    func testAPromptThatRanOutOnScreenLeavesTheTimedOutLine() async {
        let clock = Clock()
        let queue = ApplePromptQueue(deadline: .milliseconds(20))
        let presenter = ApplePromptPresenter(now: { clock.now })
        let prompt = confirm()
        let task = Task { await queue.enqueue(prompt) }
        await settle()
        presenter.observe(active: queue.active)
        clock.now += 90
        let outcome = await task.value
        XCTAssertEqual(outcome, .timedOut)
        presenter.observe(active: queue.active)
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

    func testStopBeforeTheDeadlineCancelsQuietly() async {
        let clock = Clock()
        let queue = ApplePromptQueue(deadline: .seconds(3_600))
        let presenter = ApplePromptPresenter(now: { clock.now })
        let prompt = confirm("$stopped")
        let task = Task { await queue.enqueue(prompt) }
        await settle()
        presenter.observe(active: queue.active)
        clock.now += 5
        queue.cancelForOwnerEvent("$stopped")
        let outcome = await task.value
        XCTAssertEqual(outcome, .cancelled)
        presenter.observe(active: queue.active)
        XCTAssertNil(presenter.notice)
    }

    func testSwipingAConfirmDownCancelsItAndNothingIsSaved() async {
        let queue = ApplePromptQueue(deadline: .seconds(3_600))
        let presenter = ApplePromptPresenter()
        let prompt = confirm()
        let task = Task { await queue.enqueue(prompt) }
        await settle()
        presenter.observe(active: queue.active)
        XCTAssertEqual(ApplePromptSheetPolicy.sheet(for: queue.active, disclosurePromptID: nil)?.id, prompt.id)
        presenter.sheetPromptID = prompt.id
        presenter.sheetDismissed(queue)
        let outcome = await task.value
        XCTAssertEqual(outcome, .dismissed)
        XCTAssertNil(presenter.sheetPromptID)
    }

    func testASheetClosedByItsOwnAnswerIsNotAnsweredTwice() async {
        let queue = ApplePromptQueue(deadline: .seconds(3_600))
        let presenter = ApplePromptPresenter()
        let first = confirm(), second = confirm()
        let firstTask = Task { await queue.enqueue(first) }
        let secondTask = Task { await queue.enqueue(second) }
        await settle()
        presenter.observe(active: queue.active)
        presenter.sheetPromptID = first.id
        presenter.answer(queue, id: first.id, .confirmed)
        // SwiftUI may write nil as the first sheet leaves: the next prompt stays.
        presenter.sheetDismissed(queue)
        let firstOutcome = await firstTask.value
        XCTAssertEqual(firstOutcome, .confirmed)
        XCTAssertEqual(queue.active?.id, second.id)
        queue.resolve(id: second.id, outcome: .dismissed)
        _ = await secondTask.value
    }

    func testTheConsentCardOpensTheDisclosureAndASwipeOnlyClosesIt() async {
        let queue = ApplePromptQueue(deadline: .seconds(3_600))
        let presenter = ApplePromptPresenter()
        let prompt = consent(aiFirst: true)
        let task = Task { await queue.enqueue(prompt) }
        await settle()
        presenter.observe(active: queue.active)
        // The card shows in the composer stack; no sheet until its Allow.
        XCTAssertNil(ApplePromptSheetPolicy.sheet(for: queue.active, disclosurePromptID: nil))
        XCTAssertFalse(ApplePromptSheetPolicy.covers(queue.active, disclosurePromptID: nil))
        presenter.disclosurePromptID = prompt.id
        XCTAssertEqual(ApplePromptSheetPolicy.sheet(for: queue.active, disclosurePromptID: prompt.id)?.id, prompt.id)
        presenter.sheetPromptID = prompt.id
        presenter.sheetDismissed(queue)
        XCTAssertNil(presenter.disclosurePromptID)
        XCTAssertEqual(queue.active?.id, prompt.id, "the card stays; nothing was answered")
        presenter.answer(queue, id: prompt.id, .notNow)
        let outcome = await task.value
        XCTAssertEqual(outcome, .notNow)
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
    }
}
