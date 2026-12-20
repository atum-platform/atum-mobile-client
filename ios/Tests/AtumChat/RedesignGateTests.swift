import AtumChat
import XCTest

/// Plan A1/A3 and RD-2: the four-condition availability check, unknown or
/// stale is off, Work is never drawn in this build, and the bar's names drop
/// below 350 pt.
final class RedesignGateTests: XCTestCase {
    private let facts: [RedesignFact] = [.yes, .no, .unknown, .stale]
    private let spaces: [RedesignSpace?] = [.personal, .company, nil]

    /// T2 + RD-7: client-only redesign features ship alongside server-gated
    /// Personal Work (`work_relay` contract v1).
    func testThisBuildShipsTheT2FeaturesAndServerGatedWork() {
        XCTAssertEqual(RedesignGate.releaseFeatures, [.labelledBar, .floatingMark, .statusAccessory, .spaceSwitch, .work])
        XCTAssertTrue(RedesignGate.releaseFeatures.contains(.work))
        XCTAssertEqual(RedesignFeature.work.contract, .server(supported: [1]))
        for feature in [RedesignFeature.labelledBar, .floatingMark, .statusAccessory, .spaceSwitch] {
            XCTAssertEqual(feature.contract, .clientOnly, "\(feature)")
        }
    }

    /// The whole truth table for the labelled bar: available only for a known
    /// eligible account, a known space and a granted entitlement.
    func testLabelledBarTruthTable() {
        for entitlement in facts {
            for account in facts {
                for space in spaces {
                    for contract in [nil, 0, 1, 99] as [Int?] {
                        let gate = RedesignGate(entitlement: entitlement, account: account,
                                                negotiatedContract: contract)
                        let expected: RedesignAvailability =
                            account != .yes ? .off(.account)
                            : space == nil ? .off(.space)
                            : entitlement != .yes ? .off(.entitlement)
                            : .available
                        XCTAssertEqual(gate.availability(.labelledBar, space: space), expected,
                                       "\(entitlement) \(account) \(String(describing: space)) \(String(describing: contract))")
                    }
                }
            }
        }
    }

    func testUnknownAndStaleInputsAreOff() {
        for fact in [RedesignFact.unknown, .stale, .no] {
            XCTAssertEqual(RedesignGate(entitlement: fact, account: .yes).availability(.labelledBar, space: .personal),
                           .off(.entitlement))
            XCTAssertEqual(RedesignGate(entitlement: .yes, account: fact).availability(.labelledBar, space: .personal),
                           .off(.account))
        }
        XCTAssertEqual(RedesignGate(entitlement: .yes, account: .yes).availability(.labelledBar, space: nil),
                       .off(.space))
        XCTAssertFalse(RedesignGate.off.isAvailable(.labelledBar, space: .personal))
    }

    /// T1 wiring: the signed-in account's `betaFeatures` is the entitlement.
    func testBetaFeaturesWiring() {
        XCTAssertTrue(RedesignGate(signedIn: true, betaFeatures: true).isAvailable(.labelledBar, space: .personal))
        XCTAssertEqual(RedesignGate(signedIn: true, betaFeatures: false).availability(.labelledBar, space: .personal),
                       .off(.entitlement))
        XCTAssertEqual(RedesignGate(signedIn: false, betaFeatures: true).availability(.labelledBar, space: .personal),
                       .off(.account))
    }

    /// Work is strictly fail-closed: available ONLY when compiled in,
    /// server-negotiated contract == 1, signed in, entitled, in personal space,
    /// and never alongside the legacy Team Space tab.
    func testWorkTruthTableAndTeamSpaceExclusion() {
        for entitlement in facts {
            for account in facts {
                for space in spaces {
                    for contract in [nil, 0, 1, 2, 99] as [Int?] {
                        let gate = RedesignGate(entitlement: entitlement, account: account,
                                                negotiatedContract: contract)
                        let expected: RedesignAvailability =
                            contract != 1 ? .off(.contract)
                            : account != .yes ? .off(.account)
                            : space != .personal ? .off(.space)
                            : entitlement != .yes ? .off(.entitlement)
                            : .available
                        XCTAssertEqual(gate.availability(.work, space: space), expected,
                                       "\(entitlement) \(account) \(String(describing: space)) \(String(describing: contract))")
                        XCTAssertEqual(gate.drawsWorkTab(teamSpaceTabShown: false, space: space),
                                       expected == .available)
                        XCTAssertFalse(gate.drawsWorkTab(teamSpaceTabShown: true, space: space))
                    }
                }
            }
        }
    }

    /// A server that advertises no contract or an unsupported version never
    /// turns Work on; supported contract v1 enables it in personal space only.
    func testServerFeatureNeedsASupportedNegotiatedContract() {
        let compiled: Set<RedesignFeature> = [.labelledBar, .work]
        for contract in [nil, 0, 2, 99] as [Int?] {
            let gate = RedesignGate(entitlement: .yes, account: .yes, negotiatedContract: contract, compiledIn: compiled)
            XCTAssertEqual(gate.availability(.work, space: .personal), .off(.contract))
        }
        let supported = RedesignGate(entitlement: .yes, account: .yes, negotiatedContract: 1, compiledIn: compiled)
        XCTAssertEqual(supported.availability(.work, space: .personal), .available)
        XCTAssertEqual(supported.availability(.work, space: .company), .off(.space))
    }

    /// A3: five destinations are never drawn. Even an available Work is not
    /// drawn while the Team space tab is shown.
    func testWorkNeverJoinsATeamSpaceBar() {
        XCTAssertEqual(RedesignFeature.work.spaces, [.personal])
        let gate = RedesignGate(signedIn: true, betaFeatures: true, negotiatedContract: 1)
        XCTAssertTrue(gate.drawsWorkTab(teamSpaceTabShown: false, space: .personal))
        XCTAssertFalse(gate.drawsWorkTab(teamSpaceTabShown: true, space: .personal))
    }

    func testNotInThisBuildWinsOverEveryOtherCondition() {
        let gate = RedesignGate(entitlement: .yes, account: .yes, negotiatedContract: 1, compiledIn: [])
        for feature in RedesignFeature.allCases {
            for space in spaces {
                XCTAssertEqual(gate.availability(feature, space: space), .off(.notInThisBuild))
            }
        }
    }

    func testBarShowsNamesFrom350Points() {
        XCTAssertEqual(RootBarLayout.compactWidth, 350)
        for width in [393.0, 402, 430, 375, 350, 1024] {
            XCTAssertTrue(RootBarLayout.showsTitles(labelledBar: true, width: width), "\(width)")
            XCTAssertFalse(RootBarLayout.showsTitles(labelledBar: false, width: width), "\(width)")
        }
        for width in [320.0, 349.5, 0] {
            XCTAssertFalse(RootBarLayout.showsTitles(labelledBar: true, width: width), "\(width)")
        }
        XCTAssertFalse(RootBarLayout.showsTitles(labelledBar: true, width: nil), "an unmeasured bar is icon-only")
    }

    /// T2: `statusAccessory` (RD-4) and `spaceSwitch` (RD-5) are live for a
    /// signed-in beta account; the accessory only in personal space (A10),
    /// the switch in both. Non-beta and signed-out accounts stay on the
    /// legacy shell.
    func testStatusAccessoryAndSpaceSwitchFollowTheBetaEntitlement() {
        XCTAssertTrue(RedesignGate.releaseFeatures.contains(.statusAccessory))
        XCTAssertTrue(RedesignGate.releaseFeatures.contains(.spaceSwitch))
        XCTAssertEqual(RedesignFeature.statusAccessory.spaces, [.personal])
        XCTAssertEqual(RedesignFeature.spaceSwitch.spaces, [.personal, .company])

        let beta = RedesignGate(signedIn: true, betaFeatures: true)
        XCTAssertTrue(beta.isAvailable(.statusAccessory, space: .personal))
        XCTAssertEqual(beta.availability(.statusAccessory, space: .company), .off(.space))
        XCTAssertTrue(beta.isAvailable(.spaceSwitch, space: .personal))
        XCTAssertTrue(beta.isAvailable(.spaceSwitch, space: .company))
        XCTAssertFalse(beta.isAvailable(.work, space: .personal))

        for gate in [RedesignGate(signedIn: true, betaFeatures: false),
                     RedesignGate(signedIn: false, betaFeatures: true), .off] {
            for feature in [RedesignFeature.statusAccessory, .spaceSwitch, .floatingMark, .labelledBar] {
                XCTAssertFalse(gate.isAvailable(feature, space: .personal), "\(feature)")
            }
        }
    }

    /// Full four-condition truth table for `statusAccessory` (personal only)
    /// and `spaceSwitch` (personal and company) when compiled in.
    func testStatusAccessoryAndSpaceSwitchTruthTableWhenCompiledIn() {
        let compiled: Set<RedesignFeature> = [.statusAccessory, .spaceSwitch]
        for entitlement in facts {
            for account in facts {
                for space in spaces {
                    let gate = RedesignGate(entitlement: entitlement, account: account, compiledIn: compiled)

                    let expectedAccessory: RedesignAvailability =
                        account != .yes ? .off(.account)
                        : space != .personal ? .off(.space)
                        : entitlement != .yes ? .off(.entitlement)
                        : .available
                    XCTAssertEqual(gate.availability(.statusAccessory, space: space), expectedAccessory,
                                   "statusAccessory \(entitlement) \(account) \(String(describing: space))")

                    let expectedSpaceSwitch: RedesignAvailability =
                        account != .yes ? .off(.account)
                        : space == nil ? .off(.space)
                        : entitlement != .yes ? .off(.entitlement)
                        : .available
                    XCTAssertEqual(gate.availability(.spaceSwitch, space: space), expectedSpaceSwitch,
                                   "spaceSwitch \(entitlement) \(account) \(String(describing: space))")
                }
            }
        }
    }
}
