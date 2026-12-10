import XCTest
@testable import AtumChat

/// Plan §2.6, §2.7, §7.2 P1-4/P1-5: switches default off, "Not now" for 30
/// days, the origin hint's source list, prompt authority, purge.
final class AppleSourcesPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_796_000_000)
    private let granted: [AppleSource: AppleSourceAuthorization] = [.calendar: .fullAccess, .reminders: .fullAccess,
                                                                     .contacts: .limited]

    private func policy() -> AppleSourcesPolicy {
        AppleSourcesPolicy(accountID: "@owner:atum.chat", deviceID: "PHONEA")
    }

    func testEverySwitchStartsOffWhateverTheOSSays() {
        let policy = policy()
        for source in AppleSource.allCases {
            XCTAssertFalse(policy.isOn(source))
            XCTAssertEqual(policy.uiState(source, authorization: .fullAccess), .off)
        }
        XCTAssertEqual(policy.capableSources(authorizations: granted), [])
    }

    func testSwitchAndAuthorizationProjectToTheRowState() {
        var policy = policy()
        policy.setSwitch(.contacts, on: true)
        let expected: [(AppleSourceAuthorization, AppleSourceUIState)] = [
            (.fullAccess, .on), (.limited, .limited), (.notDetermined, .needsPermission),
            (.denied, .needsPermission), (.restricted, .restricted)
        ]
        for (authorization, state) in expected {
            XCTAssertEqual(policy.uiState(.contacts, authorization: authorization), state, authorization.rawValue)
        }
        XCTAssertEqual(policy.uiStates(authorizations: [.contacts: .limited]),
                       [.calendar: .off, .reminders: .off, .contacts: .limited])
    }

    func testNotNowSuppressesTheCardForThirtyDays() {
        var policy = policy()
        policy.recordNotNow(.calendar, now: now)
        XCTAssertTrue(policy.isSuppressed(.calendar, now: now.addingTimeInterval(30 * 86_400 - 1)))
        XCTAssertFalse(policy.isSuppressed(.calendar, now: now.addingTimeInterval(30 * 86_400)))
        XCTAssertFalse(policy.isSuppressed(.reminders, now: now), "per source")
        XCTAssertFalse(policy.isOn(.calendar), "Not now leaves the switch off")
        XCTAssertEqual(policy.contextualPrompt(for: .calendar, authorization: .notDetermined, turnTypedOnThisPhone: true,
                                               sceneIsActive: true, aiConsentGranted: true,
                                               now: now.addingTimeInterval(86_400)),
                       .none(.notNowSuppressed))
        XCTAssertEqual(policy.contextualPrompt(for: .calendar, authorization: .notDetermined, turnTypedOnThisPhone: true,
                                               sceneIsActive: true, aiConsentGranted: true,
                                               now: now.addingTimeInterval(31 * 86_400)),
                       .consentCard, "the card returns after 30 days")
    }

    func testTurningTheRowOnInSettingsClearsNotNow() {
        var policy = policy()
        policy.recordNotNow(.reminders, now: now)
        policy.setSwitch(.reminders, on: true)
        XCTAssertFalse(policy.isSuppressed(.reminders, now: now))
        policy.setSwitch(.reminders, on: false)
        XCTAssertFalse(policy.isSuppressed(.reminders, now: now), "turning off again does not bring Not now back")
    }

    func testOriginHintCarriesOnlyEnabledAndAuthorizedSources() {
        var policy = policy()
        policy.setSwitch(.contacts, on: true)
        policy.setSwitch(.calendar, on: true)
        policy.setSwitch(.reminders, on: true)
        let hint = policy.originHint(roomID: "!r:x", eventID: "$e", nonce: "n",
                                     authorizations: [.calendar: .fullAccess, .reminders: .denied, .contacts: .limited])
        XCTAssertEqual(hint.sources, [.calendar, .contacts])
        XCTAssertEqual(hint.deviceID, "PHONEA")
        XCTAssertTrue(hint.foreground)
    }

    func testOriginHintWithEverySourceOffIsAppleCapableWithAnEmptyList() throws {
        let hint = policy().originHint(roomID: "!r:x", eventID: "$e", nonce: "n", authorizations: granted)
        XCTAssertEqual(hint.sources, [])
        XCTAssertTrue(hint.contentJSON.contains(#""apple":[],"apple_capable":true"#))
    }

    func testOnlyAForegroundTurnTypedOnThisPhoneMayPrompt() {
        let policy = policy()
        XCTAssertEqual(policy.contextualPrompt(for: .calendar, authorization: .notDetermined, turnTypedOnThisPhone: false,
                                               sceneIsActive: true, aiConsentGranted: true, now: now),
                       .none(.noPromptAuthority), "a turn from another device or a scheduled run")
        XCTAssertEqual(policy.contextualPrompt(for: .calendar, authorization: .notDetermined, turnTypedOnThisPhone: true,
                                               sceneIsActive: false, aiConsentGranted: true, now: now),
                       .none(.noPromptAuthority))
        XCTAssertEqual(policy.contextualPrompt(for: .calendar, authorization: .notDetermined, turnTypedOnThisPhone: true,
                                               sceneIsActive: true, aiConsentGranted: true, now: now), .consentCard)
    }

    func testThirdPartyAIConsentComesFirst() {
        XCTAssertEqual(policy().contextualPrompt(for: .contacts, authorization: .notDetermined, turnTypedOnThisPhone: true,
                                                 sceneIsActive: true, aiConsentGranted: false, now: now),
                       .aiConsentFirst)
    }

    func testAnEnabledRowAsksTheOSOrPointsToSettings() {
        var policy = policy()
        policy.setSwitch(.reminders, on: true)
        func prompt(_ authorization: AppleSourceAuthorization) -> AppleContextualPrompt {
            policy.contextualPrompt(for: .reminders, authorization: authorization, turnTypedOnThisPhone: true,
                                    sceneIsActive: true, aiConsentGranted: true, now: now)
        }
        XCTAssertEqual(prompt(.notDetermined), .osPermission)
        XCTAssertEqual(prompt(.denied), .openSettings)
        XCTAssertEqual(prompt(.restricted), .none(.restricted))
        XCTAssertEqual(prompt(.fullAccess), .notNeeded)
    }

    func testRowStateMapsToTheGateStatus() {
        XCTAssertNil(AppleSourceUIState.on.gateStatus)
        XCTAssertNil(AppleSourceUIState.limited.gateStatus)
        XCTAssertEqual(AppleSourceUIState.off.gateStatus, .sourceOff)
        XCTAssertEqual(AppleSourceUIState.needsPermission.gateStatus, .needsPermission)
        XCTAssertEqual(AppleSourceUIState.restricted.gateStatus, .needsPermission)
    }

    func testPurgeOnSignOutReturnsToDefaults() throws {
        var policy = policy()
        policy.setSwitch(.calendar, on: true)
        policy.recordNotNow(.contacts, now: now)
        let data = try JSONEncoder().encode(policy)
        XCTAssertEqual(try JSONDecoder().decode(AppleSourcesPolicy.self, from: data), policy, "persists as JSON")
        policy.purge()
        XCTAssertEqual(policy, self.policy())
        XCTAssertFalse(policy.isOn(.calendar))
        XCTAssertFalse(policy.isSuppressed(.contacts, now: now))
    }
}
