import XCTest
@testable import AtumChat

/// W4 `M2` single-contact picker rules and `M3b` owner-settings helpers.
final class ContactsDiscoveryReachPickerTests: XCTestCase {
    private typealias Picker = ContactsDiscoveryPicker
    private typealias Presentation = AssistantReachabilityPresentation

    // MARK: Email normalization (privacy: only a well-formed email is ever sent)

    func testNormalizedEmailTrimsAndLowercases() {
        XCTAssertEqual(Picker.normalizedEmail("  Binh.Tran@Example.COM \n"), "binh.tran@example.com")
        XCTAssertEqual(Picker.normalizedEmail("a+tag@sub.example.com"), "a+tag@sub.example.com")
    }

    func testNormalizedEmailRejectsMalformedValues() {
        for raw in ["", "   ", "binh", "@example.com", "binh@", "binh@example", "binh@@example.com",
                    "bi nh@example.com", "binh@example..test", "binh@.example.com", "binh@example.com.",
                    "binh\u{0}@example.com", "a@b@c.example"] {
            XCTAssertNil(Picker.normalizedEmail(raw), raw)
        }
        let longLocal = String(repeating: "a", count: 65) + "@example.com"
        XCTAssertNil(Picker.normalizedEmail(longLocal))
        let longDomain = "a@" + String(repeating: "b", count: 250) + ".test"
        XCTAssertNil(Picker.normalizedEmail(longDomain))
        XCTAssertNil(Picker.normalizedEmail("a@" + String(repeating: "😀", count: 130) + ".test"))
    }

    func testPickedContactYieldsAtMostOneEmailAndNeverGuesses() {
        XCTAssertEqual(Picker.pick(contactEmails: []), .noEmail)
        XCTAssertEqual(Picker.pick(contactEmails: ["not-an-email"]), .noEmail)
        XCTAssertEqual(Picker.pick(contactEmails: [" Binh@Example.com "]), .email("binh@example.com"))
        // The same address twice (case or spacing) is still one person's one email.
        XCTAssertEqual(Picker.pick(contactEmails: ["binh@example.com", "BINH@example.com "]),
                       .email("binh@example.com"))
        // Two different addresses without a choice are never searched.
        XCTAssertEqual(Picker.pick(contactEmails: ["binh@example.com", "binh@work.example.com"]), .ambiguous)
        XCTAssertEqual(Picker.pick(selectedEmail: "Binh@Work.Example.com"), .email("binh@work.example.com"))
        XCTAssertEqual(Picker.pick(selectedEmail: "nope"), .noEmail)
    }

    // MARK: Lookup phases and zero-enumeration-leak copy

    func testLookupPhaseFromResults() {
        XCTAssertEqual(Picker.phase(resultCount: nil), .unavailable)
        XCTAssertEqual(Picker.phase(resultCount: 0), .miss)
        XCTAssertEqual(Picker.phase(resultCount: 2), .hit)
    }

    func testEveryPhaseUsesLockedCopyAndMissIsNeutral() {
        let miss = Picker.copy(for: .miss)
        XCTAssertEqual(miss.title, .lookupNeutralMissTitle)
        XCTAssertEqual(miss.body, .lookupNeutralMissBody)
        XCTAssertEqual(Picker.copy(for: .noEmail).body, .pickerNoEmailNotice)
        XCTAssertEqual(Picker.copy(for: .searching).body, .pickerSearching)
        XCTAssertEqual(Picker.copy(for: .hit).title, .pickerHitTitle)
        XCTAssertEqual(Picker.copy(for: .unavailable).body, .lookupServiceUnavailable)
        XCTAssertEqual(Picker.copy(for: .pickerUnavailable).body, .pickerUnavailableFallback)
        // The neutral miss never says why (unknown, hidden, locked, ignored all read the same).
        let missWords = ContactsDiscoveryReachPendingCopy.text(.lookupNeutralMissBody, locale: "en").lowercased()
        for leak in ["blocked", "hidden", "locked", "deactivated", "opted"] {
            XCTAssertFalse(missWords.contains(leak), leak)
        }
        // The disclosure promises the address book is never read or uploaded, in every locale.
        for locale in ContactsDiscoveryReachPendingCopy.locales {
            XCTAssertFalse(ContactsDiscoveryReachPendingCopy.text(.pickerDisclosureBody, locale: locale).isEmpty)
        }
    }

    // MARK: Fail-closed entry visibility

    func testEntryIsHiddenWhenDisabledAndUntilAnAuthoritativeAnswer() {
        XCTAssertFalse(Presentation.entryVisible(status: .disabled, hasPolicy: false))
        XCTAssertFalse(Presentation.entryVisible(status: .disabled, hasPolicy: true))
        XCTAssertFalse(Presentation.entryVisible(status: .idle, hasPolicy: false))
        XCTAssertFalse(Presentation.entryVisible(status: .idle, hasPolicy: true))
        XCTAssertFalse(Presentation.entryVisible(status: .loading, hasPolicy: false))
        XCTAssertFalse(Presentation.entryVisible(status: .failed, hasPolicy: false))
        XCTAssertTrue(Presentation.entryVisible(status: .loaded, hasPolicy: true))
        // 503: the row stays reachable so the calm retry banner can show.
        XCTAssertTrue(Presentation.entryVisible(status: .unavailable, hasPolicy: false))
        XCTAssertTrue(Presentation.entryVisible(status: .failed, hasPolicy: true))
        XCTAssertTrue(Presentation.entryVisible(status: .loading, hasPolicy: true))
    }

    func testPersonCardReachSectionOnlyWhileReachIsActiveOrPersonIsBlocked() {
        let on = snapshot(mode: .friends, reach: true)
        let off = snapshot(mode: .friends, reach: false)
        let onlyMe = snapshot(mode: .onlyMe, reach: true)
        XCTAssertTrue(Presentation.personCardReachVisible(status: .loaded, policy: on, isBlocked: false))
        XCTAssertFalse(Presentation.personCardReachVisible(status: .loaded, policy: off, isBlocked: false))
        XCTAssertFalse(Presentation.personCardReachVisible(status: .loaded, policy: onlyMe, isBlocked: false))
        XCTAssertTrue(Presentation.personCardReachVisible(status: .loaded, policy: off, isBlocked: true))
        XCTAssertFalse(Presentation.personCardReachVisible(status: .disabled, policy: on, isBlocked: true))
        XCTAssertFalse(Presentation.personCardReachVisible(status: .loaded, policy: nil, isBlocked: true))
    }

    // MARK: OD-6 limits as typed

    func testParseUSDToMicroWithoutFloatingPoint() {
        XCTAssertEqual(Presentation.parseUSDToMicro("0.50"), 500_000)
        XCTAssertEqual(Presentation.parseUSDToMicro("0.5"), 500_000)
        XCTAssertEqual(Presentation.parseUSDToMicro("10"), 10_000_000)
        XCTAssertEqual(Presentation.parseUSDToMicro("US$1.25"), 1_250_000)
        XCTAssertEqual(Presentation.parseUSDToMicro(" $3 "), 3_000_000)
        XCTAssertEqual(Presentation.parseUSDToMicro(".75"), 750_000)
        XCTAssertEqual(Presentation.parseUSDToMicro("0,10"), 100_000)
        XCTAssertEqual(Presentation.parseUSDToMicro("0.000001"), 1)
        for bad in ["", "-1", "1.2.3", "abc", "1.0000001", ".", "1e3", "9999999999"] {
            XCTAssertNil(Presentation.parseUSDToMicro(bad), bad)
        }
    }

    func testEditableUSDRoundTripsTheDefaults() {
        XCTAssertEqual(Presentation.editableUSD(Presentation.defaultContactCapMicroUsd), "0.50")
        XCTAssertEqual(Presentation.editableUSD(Presentation.defaultMonthlyBudgetMicroUsd), "10")
        for micro: Int64 in [0, 1, 500_000, 1_250_000, 10_000_000, 49_999_999] {
            XCTAssertEqual(Presentation.parseUSDToMicro(Presentation.editableUSD(micro)), micro)
        }
    }

    func testLimitsDraftErrorsUseLockedLines() {
        XCTAssertNil(Presentation.limitsDraftError(contactCapMicroUsd: 500_000, monthlyBudgetMicroUsd: 10_000_000,
                                                   allocatedMicroUsd: 2_000_000))
        XCTAssertEqual(Presentation.limitsDraftError(contactCapMicroUsd: 2_000_000, monthlyBudgetMicroUsd: 1_000_000,
                                                     allocatedMicroUsd: 0),
                       Presentation.CopyLine(.reachErrorCapAboveBudget))
        let below = Presentation.limitsDraftError(contactCapMicroUsd: 500_000, monthlyBudgetMicroUsd: 1_000_000,
                                                  allocatedMicroUsd: 2_500_000)
        XCTAssertEqual(below, Presentation.CopyLine(.reachErrorBudgetBelowAllocated, arguments: [.text("US$2.50")]))
        XCTAssertEqual(below?.resolve(locale: "en").contains("US$2.50"), true)
    }

    // MARK: Copy resolver (pinned export wins, locked table otherwise)

    func testPinnedExportWinsAndLockedTableIsTheFallback() {
        let line = Presentation.CopyLine(.reachToggleSubtitleOn, arguments: [.text("US$0.50"), .text("US$10")])
        let pinned = line.resolve(locale: "en") { key, _ in
            key == ContactsDiscoveryReachPendingCopy.Key.reachToggleSubtitleOn.exportKey ? "PINNED" : nil
        }
        XCTAssertEqual(pinned, "PINNED")
        let fallback = line.resolve(locale: "vi") { _, _ in nil }
        XCTAssertEqual(fallback, ContactsDiscoveryReachPendingCopy.text(.reachToggleSubtitleOn, locale: "vi",
                                                                        arguments: line.arguments))
        XCTAssertTrue(fallback.contains("US$0.50") && fallback.contains("US$10"))
        // An empty pinned value never blanks the line.
        XCTAssertEqual(line.resolve(locale: "en") { _, _ in "" }, line.resolve(locale: "en"))
    }

    func testEnableConfirmationCarriesAllFiveDisclosuresWithTheDraftLimits() {
        let confirmation = Presentation.reachEnableConfirmation(perContactCapMicroUsd: 1_000_000,
                                                                 monthlyBudgetMicroUsd: 20_000_000)
        XCTAssertEqual(confirmation.budgetLine.arguments, [.text("US$1"), .text("US$20")])
        let keys: [ContactsDiscoveryReachPendingCopy.Key] = [confirmation.budgetLine.key, confirmation.billingLine,
                                                             confirmation.friendsLine, confirmation.inviteKeepLine,
                                                             confirmation.visibilityLine]
        XCTAssertEqual(Set(keys).count, 5)
        for locale in ContactsDiscoveryReachPendingCopy.locales {
            for key in keys { XCTAssertFalse(ContactsDiscoveryReachPendingCopy.text(key, locale: locale).isEmpty) }
        }
    }

    private func snapshot(mode: Presentation.AudienceMode, reach: Bool) -> Presentation.PolicySnapshot {
        Presentation.PolicySnapshot(audienceMode: mode, publicDiscoverable: false, fundingReady: true,
                                    contactsReachSupported: true, contactsReach: reach,
                                    contactMonthlyMicroUsd: 500_000, contactsMonthlyBudgetMicroUsd: 10_000_000,
                                    contactsAllocatedMicroUsd: 0, contactsSpendMicroUsd: 0,
                                    strangerMonthlyMicroUsd: 0, strangerDailyTurns: 5, strangerMaxMonthlyVisitors: 50)
    }
}
