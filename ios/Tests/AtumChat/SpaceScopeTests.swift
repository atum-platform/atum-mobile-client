import AtumChat
import XCTest

/// Train T2 core: RD-5 `SpaceScope` persistence & revocation, A10
/// `SpaceCapturePolicy` capture-in-company hard guard, and A9
/// `SpaceScopedRouting` decoupling company entitlement from tab placement.
final class SpaceScopeTests: XCTestCase {
    // MARK: SpaceScope (A8 / RD-5)

    func testCodablePersistenceRoundTripIsDeterministic() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let decoder = JSONDecoder()

        let personalData = try encoder.encode(SpaceScope.personal)
        XCTAssertEqual(String(data: personalData, encoding: .utf8), #"{"kind":"personal"}"#)
        XCTAssertEqual(try decoder.decode(SpaceScope.self, from: personalData), .personal)

        let company = SpaceScope.company(id: "cmp_acme_01")
        let companyData = try encoder.encode(company)
        XCTAssertEqual(String(data: companyData, encoding: .utf8), #"{"id":"cmp_acme_01","kind":"company"}"#)
        XCTAssertEqual(try decoder.decode(SpaceScope.self, from: companyData), company)
    }

    func testMalformedCodablePayloadsFailClosed() {
        let decoder = JSONDecoder()
        let invalidPayloads = [
            #"{"kind":"unknown"}"#,
            #"{"kind":"company"}"#,
            #"{"kind":"company","id":""}"#,
            #"{"kind":"company","id":"   "}"#,
            #"{"kind":"company","id":"\t\n"}"#,
            #"{"kind":"company","id":" acme"}"#,
            #"{"kind":"company","id":"acme "}"#,
            #"{"kind":"company","id":"acme\n"}"#,
            #"{"kind":"company","id":"acme\u0000"}"#,
            #"{"kind":"personal","id":"cmp_1"}"#,
            #"{}"#,
        ]
        for payload in invalidPayloads {
            XCTAssertThrowsError(try decoder.decode(SpaceScope.self, from: Data(payload.utf8)), payload)
        }
    }

    func testStorageValueRoundTripAndMalformedRejection() {
        XCTAssertEqual(SpaceScope.personal.storageValue, "personal")
        XCTAssertEqual(SpaceScope(storageValue: "personal"), .personal)
        XCTAssertEqual(SpaceScope.decodeOrPersonal(storageValue: "personal"), .personal)

        let company = SpaceScope.company(id: "cmp:123")
        XCTAssertEqual(company.storageValue, "company:cmp:123")
        XCTAssertEqual(SpaceScope(storageValue: company.storageValue), company)
        XCTAssertEqual(SpaceScope.decodeOrPersonal(storageValue: company.storageValue), company)

        let malformedValues = [
            "", "company:", "company: ", "company:   ", "company:\t\n",
            "company: acme", "company:acme ", "company:acme\n",
            "company:acme\u{0000}", "company:ac\u{0007}me",
            "workspace:abc", "Personal", " personal", "personal ",
        ]
        for malformed in malformedValues {
            XCTAssertNil(SpaceScope(storageValue: malformed), malformed)
            XCTAssertEqual(SpaceScope.decodeOrPersonal(storageValue: malformed), .personal, malformed)
        }
        XCTAssertEqual(SpaceScope.decodeOrPersonal(storageValue: nil), .personal)
    }

    func testRedesignSpaceProjectionAndAccessors() {
        XCTAssertTrue(SpaceScope.personal.isPersonal)
        XCTAssertFalse(SpaceScope.personal.isCompany)
        XCTAssertNil(SpaceScope.personal.companyID)
        XCTAssertEqual(SpaceScope.personal.redesignSpace, .personal)

        let company = SpaceScope.company(id: "acme")
        XCTAssertFalse(company.isPersonal)
        XCTAssertTrue(company.isCompany)
        XCTAssertEqual(company.companyID, "acme")
        XCTAssertEqual(company.redesignSpace, .company)
    }

    func testReconciledFallsBackToPersonalWhenMembershipIsRevokedOrEmpty() {
        XCTAssertEqual(SpaceScope.personal.reconciled(confirmedCompanyIDs: []), .personal)
        XCTAssertEqual(SpaceScope.personal.reconciled(confirmedCompanyIDs: ["acme"]), .personal)

        let acme = SpaceScope.company(id: "acme")
        XCTAssertEqual(acme.reconciled(confirmedCompanyIDs: ["acme", "beta"]), acme)
        XCTAssertEqual(acme.reconciled(confirmedCompanyIDs: ["beta"]), .personal)
        XCTAssertEqual(acme.reconciled(confirmedCompanyIDs: []), .personal)
        XCTAssertEqual(SpaceScope.company(id: "").reconciled(confirmedCompanyIDs: [""]), .personal)
        XCTAssertEqual(SpaceScope.company(id: "   ").reconciled(confirmedCompanyIDs: ["   "]), .personal)
        XCTAssertEqual(SpaceScope.company(id: " acme").reconciled(confirmedCompanyIDs: [" acme"]), .personal)
    }

    // MARK: SpaceCapturePolicy (A10)

    func testInAppCaptureAllowedInPersonalAndRefusedInCompany() {
        let personal = SpaceCapturePolicy.evaluate(scope: .personal, entryPoint: .inApp)
        XCTAssertEqual(personal, .allowed)
        XCTAssertTrue(personal.isAllowed)

        let company = SpaceCapturePolicy.evaluate(scope: .company(id: "acme"), entryPoint: .inApp)
        XCTAssertEqual(company, .refused(.companySpaceRecordingDisabled))
        XCTAssertFalse(company.isAllowed)
    }

    func testSystemEntryPointsRemainPersonalOnlyInEverySpace() {
        let systemEntries: [SpaceCapturePolicy.EntryPoint] = [
            .systemActionButton, .systemControlCenter, .systemLockScreen,
        ]
        XCTAssertFalse(SpaceCapturePolicy.EntryPoint.inApp.isSystemEntryPoint)
        for entry in systemEntries {
            XCTAssertTrue(entry.isSystemEntryPoint)
            for scope in [SpaceScope.personal, .company(id: "acme")] {
                let decision = SpaceCapturePolicy.evaluate(scope: scope, entryPoint: entry)
                XCTAssertEqual(decision, .allowedPersonalOnly, "\(entry) in \(scope)")
                XCTAssertTrue(decision.isAllowed)
            }
        }
    }

    // MARK: SpaceScopedRouting (A9)

    func testEntitlementAndTeamSpaceTabPlacementAreIndependent() {
        let legacyEntitled = SpaceScopedRouting(hasCompanyEntitlement: true, spaceSwitchEnabled: false)
        XCTAssertTrue(legacyEntitled.teamSpaceTabShown)
        XCTAssertTrue(legacyEntitled.allowsTeamSpaceTabSelection)

        let switchedEntitled = SpaceScopedRouting(hasCompanyEntitlement: true, spaceSwitchEnabled: true)
        XCTAssertFalse(switchedEntitled.teamSpaceTabShown)
        XCTAssertFalse(switchedEntitled.allowsTeamSpaceTabSelection)

        let legacyUnentitled = SpaceScopedRouting(hasCompanyEntitlement: false, spaceSwitchEnabled: false)
        XCTAssertFalse(legacyUnentitled.teamSpaceTabShown)
        XCTAssertFalse(legacyUnentitled.allowsTeamSpaceTabSelection)

        let switchedUnentitled = SpaceScopedRouting(hasCompanyEntitlement: false, spaceSwitchEnabled: true)
        XCTAssertFalse(switchedUnentitled.teamSpaceTabShown)
        XCTAssertFalse(switchedUnentitled.allowsTeamSpaceTabSelection)
    }

    func testCompanyRoomDestinationLegacyVsSpaceSwitch() {
        let legacy = SpaceScopedRouting(hasCompanyEntitlement: true, spaceSwitchEnabled: false)
        XCTAssertEqual(legacy.companyDestination(companyID: "acme", currentScope: .personal), .teamSpaceTab)
        XCTAssertEqual(legacy.companyDestination(companyID: nil, currentScope: .personal), .teamSpaceTab)
        XCTAssertEqual(legacy.companyDestination(companyID: "acme", currentScope: .personal,
                                                 confirmedCompanyIDs: ["beta"]), .denied)

        let switched = SpaceScopedRouting(hasCompanyEntitlement: true, spaceSwitchEnabled: true)
        XCTAssertEqual(switched.companyDestination(companyID: "acme", currentScope: .personal),
                       .scopedChats(.company(id: "acme")))
        // Preserves current company scope when no explicit companyID is passed.
        XCTAssertEqual(switched.companyDestination(companyID: nil, currentScope: .company(id: "acme")),
                       .scopedChats(.company(id: "acme")))
        // Fails closed when in personal space with no target companyID.
        XCTAssertEqual(switched.companyDestination(companyID: nil, currentScope: .personal), .denied)
        XCTAssertEqual(switched.companyDestination(companyID: "", currentScope: .personal), .denied)
        // Confirmed membership check denies unconfirmed companies.
        XCTAssertEqual(switched.companyDestination(companyID: "acme", currentScope: .personal,
                                                   confirmedCompanyIDs: ["beta"]), .denied)
        XCTAssertEqual(switched.companyDestination(companyID: "acme", currentScope: .personal,
                                                   confirmedCompanyIDs: ["acme"]),
                       .scopedChats(.company(id: "acme")))

        let unentitled = SpaceScopedRouting(hasCompanyEntitlement: false, spaceSwitchEnabled: true)
        XCTAssertEqual(unentitled.companyDestination(companyID: "acme", currentScope: .personal), .denied)
        XCTAssertEqual(SpaceScopedRouting(hasCompanyEntitlement: false, spaceSwitchEnabled: false)
            .companyDestination(companyID: "acme", currentScope: .personal), .denied)
    }

    func testEntitlementLossAndMembershipRevocationClearCompanyNavigation() {
        let lostEntitlement = SpaceScopedRouting(hasCompanyEntitlement: false, spaceSwitchEnabled: true)
        XCTAssertEqual(lostEntitlement.reconcile(currentScope: .company(id: "acme"), hasCompanyNavigation: false),
                       .clearCompanyNavigation(fallbackScope: .personal))
        XCTAssertEqual(lostEntitlement.reconcile(currentScope: .personal, hasCompanyNavigation: true),
                       .clearCompanyNavigation(fallbackScope: .personal))
        XCTAssertEqual(lostEntitlement.reconcile(currentScope: .personal, hasCompanyNavigation: false), .keep)

        let entitled = SpaceScopedRouting(hasCompanyEntitlement: true, spaceSwitchEnabled: true)
        XCTAssertEqual(entitled.reconcile(currentScope: .company(id: "acme"), hasCompanyNavigation: true,
                                          confirmedCompanyIDs: ["acme"]), .keep)
        XCTAssertEqual(entitled.reconcile(currentScope: .company(id: "acme"), hasCompanyNavigation: true,
                                          confirmedCompanyIDs: ["beta"]),
                       .clearCompanyNavigation(fallbackScope: .personal))
        XCTAssertEqual(entitled.reconcile(currentScope: .company(id: "acme"), hasCompanyNavigation: false,
                                          confirmedCompanyIDs: []),
                       .clearCompanyNavigation(fallbackScope: .personal))
    }

    /// Sol R1 P1 #3: Company A -> Personal -> Company B must clear Company A's
    /// retained room/path, and losing membership in A while currently in
    /// Personal must clear A's retained room/path immediately.
    func testRetainedCompanyNavigationCannotCrossCompanyScopesOrSurviveRevocationInPersonal() {
        // Visiting Personal keeps A's retained room while A remains confirmed.
        XCTAssertFalse(SpaceScopedRouting.shouldClearRetainedCompanyNavigation(
            whenSelecting: .personal,
            hasRetainedCompanyNavigation: true,
            retainedCompanyID: "cmp_a"
        ))
        // Returning from Personal to the SAME company keeps A's retained room.
        XCTAssertFalse(SpaceScopedRouting.shouldClearRetainedCompanyNavigation(
            whenSelecting: .company(id: "cmp_a"),
            hasRetainedCompanyNavigation: true,
            retainedCompanyID: "cmp_a"
        ))
        // Switching from Personal (or A directly) into Company B MUST clear A's retained room.
        XCTAssertTrue(SpaceScopedRouting.shouldClearRetainedCompanyNavigation(
            whenSelecting: .company(id: "cmp_b"),
            hasRetainedCompanyNavigation: true,
            retainedCompanyID: "cmp_a"
        ))
        // Retained company navigation with unknown/nil owner fails closed when entering any company.
        XCTAssertTrue(SpaceScopedRouting.shouldClearRetainedCompanyNavigation(
            whenSelecting: .company(id: "cmp_b"),
            hasRetainedCompanyNavigation: true,
            retainedCompanyID: nil
        ))
        // Nothing retained -> nothing to clear.
        XCTAssertFalse(SpaceScopedRouting.shouldClearRetainedCompanyNavigation(
            whenSelecting: .company(id: "cmp_b"),
            hasRetainedCompanyNavigation: false,
            retainedCompanyID: "cmp_a"
        ))

        let routing = SpaceScopedRouting(hasCompanyEntitlement: true, spaceSwitchEnabled: true)
        // Currently in Personal, retained company A still confirmed -> keep.
        XCTAssertEqual(
            routing.reconcile(
                currentScope: .personal,
                hasCompanyNavigation: true,
                confirmedCompanyIDs: ["cmp_a", "cmp_b"],
                retainedCompanyID: "cmp_a"
            ),
            .keep
        )
        // Currently in Personal, membership in retained company A lost -> clear immediately!
        XCTAssertEqual(
            routing.reconcile(
                currentScope: .personal,
                hasCompanyNavigation: true,
                confirmedCompanyIDs: ["cmp_b"],
                retainedCompanyID: "cmp_a"
            ),
            .clearCompanyNavigation(fallbackScope: .personal)
        )
        // Active in B while retained path belongs to A -> clear stale A path, stay in B.
        XCTAssertEqual(
            routing.reconcile(
                currentScope: .company(id: "cmp_b"),
                hasCompanyNavigation: true,
                confirmedCompanyIDs: ["cmp_a", "cmp_b"],
                retainedCompanyID: "cmp_a"
            ),
            .clearCompanyNavigation(fallbackScope: .company(id: "cmp_b"))
        )
    }

    /// Sol R1 P1 #2: Warm and cold company routes from Personal in space-switch
    /// mode land on `.home` with `spaceScope == .company(id:)` and pass route
    /// ownership checks without expecting `.teamSpace` tab selection.
    func testWarmAndColdCompanyRouteOwnershipInLegacyVsSpaceSwitchMode() {
        let switched = SpaceScopedRouting(hasCompanyEntitlement: true, spaceSwitchEnabled: true)
        // Company room routed from Personal resolves to scoped Chats under that company.
        XCTAssertEqual(
            switched.companyDestination(companyID: "cmp_a", currentScope: .personal, confirmedCompanyIDs: ["cmp_a"]),
            .scopedChats(.company(id: "cmp_a"))
        )
        // Whitespace-only or unconfirmed company IDs are denied.
        XCTAssertEqual(
            switched.companyDestination(companyID: "   ", currentScope: .personal, confirmedCompanyIDs: ["cmp_a"]),
            .denied
        )
        XCTAssertEqual(
            switched.companyDestination(companyID: "cmp_a", currentScope: .personal, confirmedCompanyIDs: []),
            .denied
        )

        // Route ownership in scoped mode: company route lives on Home tab + `.company(id:)`.
        XCTAssertTrue(switched.matchesRoute(
            isTeamSpace: true, companyID: "cmp_a",
            selectedTabIsHome: true, selectedTabIsTeamSpace: false,
            currentScope: .company(id: "cmp_a")
        ))
        // Wrong company scope or Personal scope does NOT own a company A route.
        XCTAssertFalse(switched.matchesRoute(
            isTeamSpace: true, companyID: "cmp_a",
            selectedTabIsHome: true, selectedTabIsTeamSpace: false,
            currentScope: .personal
        ))
        XCTAssertFalse(switched.matchesRoute(
            isTeamSpace: true, companyID: "cmp_a",
            selectedTabIsHome: true, selectedTabIsTeamSpace: false,
            currentScope: .company(id: "cmp_b")
        ))
        // Personal route in scoped mode requires Home tab + `.personal` scope.
        XCTAssertTrue(switched.matchesRoute(
            isTeamSpace: false, companyID: nil,
            selectedTabIsHome: true, selectedTabIsTeamSpace: false,
            currentScope: .personal
        ))
        XCTAssertFalse(switched.matchesRoute(
            isTeamSpace: false, companyID: nil,
            selectedTabIsHome: true, selectedTabIsTeamSpace: false,
            currentScope: .company(id: "cmp_a")
        ))

        // Legacy mode: company routes require `.teamSpace` tab; personal routes require `.home` tab.
        let legacy = SpaceScopedRouting(hasCompanyEntitlement: true, spaceSwitchEnabled: false)
        XCTAssertTrue(legacy.matchesRoute(
            isTeamSpace: true, companyID: "cmp_a",
            selectedTabIsHome: false, selectedTabIsTeamSpace: true,
            currentScope: .personal
        ))
        XCTAssertFalse(legacy.matchesRoute(
            isTeamSpace: true, companyID: "cmp_a",
            selectedTabIsHome: true, selectedTabIsTeamSpace: false,
            currentScope: .personal
        ))
        XCTAssertTrue(legacy.matchesRoute(
            isTeamSpace: false, companyID: nil,
            selectedTabIsHome: true, selectedTabIsTeamSpace: false,
            currentScope: .personal
        ))
    }

    /// Sol R1 P1 #1: Switching into a company space mid-flow (e.g., while
    /// awaiting microphone permission or setup completion) fails closed on the
    /// post-await recheck.
    func testInAppCaptureRecheckFailsClosedWhenScopeChangesToCompany() {
        var liveScope: SpaceScope = .personal
        XCTAssertTrue(SpaceCapturePolicy.evaluate(scope: liveScope, entryPoint: .inApp).isAllowed)

        // Scope transitions to company while an async permission/setup step is awaiting.
        liveScope = .company(id: "cmp_a")
        XCTAssertEqual(
            SpaceCapturePolicy.evaluate(scope: liveScope, entryPoint: .inApp),
            .refused(.companySpaceRecordingDisabled)
        )
        XCTAssertFalse(SpaceCapturePolicy.evaluate(scope: liveScope, entryPoint: .inApp).isAllowed)
        // System entry points remain personal-only even in company scope.
        XCTAssertEqual(
            SpaceCapturePolicy.evaluate(scope: liveScope, entryPoint: .systemActionButton),
            .allowedPersonalOnly
        )
    }
}
