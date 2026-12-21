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
        XCTAssertEqual(policy.capableSources(authorizations: granted, aiConsentGranted: true), [])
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
                                     authorizations: [.calendar: .fullAccess, .reminders: .denied, .contacts: .limited],
                                     aiConsentGranted: true)
        XCTAssertEqual(hint.sources, [.calendar, .contacts])
        XCTAssertEqual(hint.deviceID, "PHONEA")
        XCTAssertTrue(hint.foreground)
    }

    func testOriginHintWithEverySourceOffIsAppleCapableWithAnEmptyList() throws {
        let hint = policy().originHint(roomID: "!r:x", eventID: "$e", nonce: "n", authorizations: granted,
                                       aiConsentGranted: true)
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

    // MARK: Sol R1 P1 #4: AI consent before an already-enabled source

    func testAnEnabledAuthorizedSourceIsNeverReadyWhileAIConsentIsOff() {
        var policy = policy()
        for source in AppleSource.allCases { policy.setSwitch(source, on: true) }
        for (source, authorization) in [(AppleSource.calendar, AppleSourceAuthorization.fullAccess),
                                        (.reminders, .fullAccess), (.contacts, .limited)] {
            XCTAssertEqual(policy.contextualPrompt(for: source, authorization: authorization, turnTypedOnThisPhone: true,
                                                   sceneIsActive: true, aiConsentGranted: false, now: now),
                           .aiConsentFirst, "\(source) on and authorized still needs AI consent")
            XCTAssertEqual(policy.contextualPrompt(for: source, authorization: authorization, turnTypedOnThisPhone: false,
                                                   sceneIsActive: true, aiConsentGranted: false, now: now),
                           .none(.noPromptAuthority), "\(source): never notNeeded without consent")
            XCTAssertEqual(policy.contextualPrompt(for: source, authorization: authorization, turnTypedOnThisPhone: false,
                                                   sceneIsActive: false, aiConsentGranted: true, now: now),
                           .notNeeded, "\(source) is ready once consent is on")
        }
    }

    func testTheOriginHintListsNoSourceWhileAIConsentIsOff() {
        var policy = policy()
        for source in AppleSource.allCases { policy.setSwitch(source, on: true) }
        XCTAssertEqual(policy.capableSources(authorizations: granted, aiConsentGranted: false), [])
        XCTAssertEqual(policy.capableSources(authorizations: granted, aiConsentGranted: true),
                       [.calendar, .reminders, .contacts])
        let hint = policy.originHint(roomID: "!r:x", eventID: "$e", nonce: "n", authorizations: granted,
                                     aiConsentGranted: false)
        XCTAssertEqual(hint.sources, [])
        XCTAssertTrue(hint.contentJSON.contains(#""apple":[],"apple_capable":true"#),
                      "still apple-capable so the phone can show the consent prerequisite")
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

    // MARK: A-S2 Dynamic Gate Policy

    func testDynamicGateIsStrictlyOffInReleaseUnlessBothInternalFlagAndBetaFeaturesHold() {
        // Release builds ignore the Debug launch argument and require BOTH flags.
        XCTAssertFalse(AppleSourcesGatePolicy.isEnabled(
            isDebugBuild: false, debugLaunchEnabled: false, internalBuildFlag: false, betaFeaturesEnabled: false))
        XCTAssertFalse(AppleSourcesGatePolicy.isEnabled(
            isDebugBuild: false, debugLaunchEnabled: false, internalBuildFlag: false, betaFeaturesEnabled: true))
        XCTAssertFalse(AppleSourcesGatePolicy.isEnabled(
            isDebugBuild: false, debugLaunchEnabled: false, internalBuildFlag: true, betaFeaturesEnabled: false))
        XCTAssertFalse(AppleSourcesGatePolicy.isEnabled(
            isDebugBuild: false, debugLaunchEnabled: true, internalBuildFlag: false, betaFeaturesEnabled: true))
        XCTAssertFalse(AppleSourcesGatePolicy.isEnabled(
            isDebugBuild: false, debugLaunchEnabled: true, internalBuildFlag: true, betaFeaturesEnabled: false))
        XCTAssertTrue(AppleSourcesGatePolicy.isEnabled(
            isDebugBuild: false, debugLaunchEnabled: false, internalBuildFlag: true, betaFeaturesEnabled: true))

        // Debug builds still honor `-AtumAppleSourcesBridge YES` without internal/beta flags.
        XCTAssertTrue(AppleSourcesGatePolicy.isEnabled(
            isDebugBuild: true, debugLaunchEnabled: true, internalBuildFlag: false, betaFeaturesEnabled: false))
        XCTAssertFalse(AppleSourcesGatePolicy.isEnabled(
            isDebugBuild: true, debugLaunchEnabled: false, internalBuildFlag: false, betaFeaturesEnabled: true))
        XCTAssertTrue(AppleSourcesGatePolicy.isEnabled(
            isDebugBuild: true, debugLaunchEnabled: false, internalBuildFlag: true, betaFeaturesEnabled: true))
    }

    func testInternalBuildFlagParserAcceptsOnlyExplicitYesOrTrue() {
        XCTAssertFalse(AppleSourcesGatePolicy.parseInternalBuildFlag(nil))
        XCTAssertFalse(AppleSourcesGatePolicy.parseInternalBuildFlag(""))
        XCTAssertFalse(AppleSourcesGatePolicy.parseInternalBuildFlag("NO"))
        XCTAssertFalse(AppleSourcesGatePolicy.parseInternalBuildFlag("false"))
        XCTAssertFalse(AppleSourcesGatePolicy.parseInternalBuildFlag("$(ATUM_IOS_APPLE_SOURCES_INTERNAL)"))
        XCTAssertFalse(AppleSourcesGatePolicy.parseInternalBuildFlag(false))
        for flag in ["YES", "true", "1"] {
            XCTAssertTrue(AppleSourcesGatePolicy.parseInternalBuildFlag(flag))
        }
        for flag in ["0", "2", "YESplease", "on"] {
            XCTAssertFalse(AppleSourcesGatePolicy.parseInternalBuildFlag(flag))
        }
        XCTAssertFalse(AppleSourcesGatePolicy.parseInternalBuildFlag(NSNumber(value: 2)))
        XCTAssertTrue(AppleSourcesGatePolicy.parseInternalBuildFlag(" yes "))
        XCTAssertTrue(AppleSourcesGatePolicy.parseInternalBuildFlag(true))
    }

    // MARK: P0 #2 Foreground Renewal Deferral Policy

    func testRenewalDeferralProtectsActiveAppleSheetsUpToHardSafetyFloor() {
        let expiresAt = now.addingTimeInterval(45)
        // Active prompt with 45s left -> defers in 2s steps.
        XCTAssertEqual(AppleSessionRenewalPolicy.deferralWaitSeconds(
            hasActiveAppleWork: true, sessionInvalid: false, expiresAt: expiresAt, now: now), 2)
        // Near floor (11s left, floor 10s) -> tightens wait to 1s.
        XCTAssertEqual(AppleSessionRenewalPolicy.deferralWaitSeconds(
            hasActiveAppleWork: true, sessionInvalid: false,
            expiresAt: now.addingTimeInterval(11), now: now), 1)
        XCTAssertEqual(AppleSessionRenewalPolicy.deferralWaitSeconds(
            hasActiveAppleWork: true, sessionInvalid: false,
            expiresAt: now.addingTimeInterval(10.125), now: now), 0.125)
        // At or below 10s hard safety floor -> must renew now so auth never expires silently.
        XCTAssertNil(AppleSessionRenewalPolicy.deferralWaitSeconds(
            hasActiveAppleWork: true, sessionInvalid: false,
            expiresAt: now.addingTimeInterval(10), now: now))
        XCTAssertNil(AppleSessionRenewalPolicy.deferralWaitSeconds(
            hasActiveAppleWork: true, sessionInvalid: false,
            expiresAt: now.addingTimeInterval(3), now: now))
        // Session already invalid -> must renew immediately.
        XCTAssertNil(AppleSessionRenewalPolicy.deferralWaitSeconds(
            hasActiveAppleWork: true, sessionInvalid: true, expiresAt: expiresAt, now: now))
        // No active Apple work -> no deferral.
        XCTAssertNil(AppleSessionRenewalPolicy.deferralWaitSeconds(
            hasActiveAppleWork: false, sessionInvalid: false, expiresAt: expiresAt, now: now))
    }
}
