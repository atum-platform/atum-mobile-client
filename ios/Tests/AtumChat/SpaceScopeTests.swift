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

        let company = SpaceScope.company(id: "cmp:123")
        XCTAssertEqual(company.storageValue, "company:cmp:123")
        XCTAssertEqual(SpaceScope(storageValue: company.storageValue), company)

        for malformed in ["", "company:", "workspace:abc", "Personal"] {
            XCTAssertNil(SpaceScope(storageValue: malformed), malformed)
        }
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
}
