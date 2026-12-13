import AtumChat
import XCTest

/// RD-3 (plan A4): the floating mark is gated off in this build, personal
/// only (A10), and when it is on it sits after every destination. Without
/// it, or without the prominent role, the slot is today's hero.
final class VoiceMarkPlacementTests: XCTestCase {
    private let facts: [RedesignFact] = [.yes, .no, .unknown, .stale]
    private let spaces: [RedesignSpace?] = [.personal, .company, nil]

    /// T2: the release list carries the mark, so a signed-in beta account
    /// gets it in personal space only (A10); every other input stays off.
    func testFloatingMarkIsLiveForBetaAccountsInPersonalSpaceOnly() {
        XCTAssertTrue(RedesignGate.releaseFeatures.contains(.floatingMark))
        XCTAssertEqual(RedesignFeature.floatingMark.contract, .clientOnly)
        for entitlement in facts {
            for account in facts {
                for space in spaces {
                    for contract in [nil, 0, 1, 99] as [Int?] {
                        let gate = RedesignGate(entitlement: entitlement, account: account,
                                                negotiatedContract: contract)
                        let expected: RedesignAvailability =
                            account != .yes ? .off(.account)
                            : space != .personal ? .off(.space)
                            : entitlement != .yes ? .off(.entitlement)
                            : .available
                        XCTAssertEqual(gate.availability(.floatingMark, space: space), expected)
                    }
                }
            }
        }
        XCTAssertTrue(RedesignGate(signedIn: true, betaFeatures: true).isAvailable(.floatingMark, space: .personal))
        XCTAssertFalse(RedesignGate(signedIn: true, betaFeatures: true).isAvailable(.floatingMark, space: .company))
    }

    /// Compiled in (the scripted host's synthetic opt-in), the mark follows
    /// the same four conditions as the labelled bar, but never in a company
    /// space: A10 offers no way to record there until OC-1 settles.
    func testCompiledInFloatingMarkIsPersonalOnlyAndNeedsEveryCondition() {
        let compiled: Set<RedesignFeature> = [.floatingMark]
        XCTAssertEqual(RedesignFeature.floatingMark.spaces, [.personal])
        for entitlement in facts {
            for account in facts {
                for space in spaces {
                    let gate = RedesignGate(entitlement: entitlement, account: account, compiledIn: compiled)
                    let expected: RedesignAvailability =
                        account != .yes ? .off(.account)
                        : space != .personal ? .off(.space)
                        : entitlement != .yes ? .off(.entitlement)
                        : .available
                    XCTAssertEqual(gate.availability(.floatingMark, space: space), expected,
                                   "\(entitlement) \(account) \(String(describing: space))")
                }
            }
        }
        // The two features are independent: the mark does not turn on the
        // labelled bar, nor the other way round.
        let markOnly = RedesignGate(entitlement: .yes, account: .yes, compiledIn: compiled)
        XCTAssertEqual(markOnly.availability(.labelledBar, space: .personal), .off(.notInThisBuild))
        XCTAssertEqual(RedesignGate(entitlement: .yes, account: .yes, compiledIn: [.labelledBar])
                           .availability(.floatingMark, space: .personal),
                       .off(.notInThisBuild))
    }

    /// Trailing only with the gate on and the prominent role available; an
    /// older SDK or OS, or the gate off, keeps today's hero.
    func testPlacementNeedsTheGateAndTheProminentRole() {
        XCTAssertEqual(VoiceMarkPlacement(floatingMark: true, prominentRole: true), .trailing)
        XCTAssertEqual(VoiceMarkPlacement(floatingMark: true, prominentRole: false), .hero)
        XCTAssertEqual(VoiceMarkPlacement(floatingMark: false, prominentRole: true), .hero)
        XCTAssertEqual(VoiceMarkPlacement(floatingMark: false, prominentRole: false), .hero)
    }

    /// Slot order: today's hero is the centre of four destinations and the
    /// trailing end-cap of three; the floating mark is after every
    /// destination, with or without Team space.
    func testSlotIndex() {
        XCTAssertEqual(VoiceMarkPlacement.hero.index(destinationCount: 4), 2)
        XCTAssertEqual(VoiceMarkPlacement.hero.index(destinationCount: 3), 3)
        XCTAssertEqual(VoiceMarkPlacement.trailing.index(destinationCount: 4), 4)
        XCTAssertEqual(VoiceMarkPlacement.trailing.index(destinationCount: 3), 3)
        for count in 0...5 {
            XCTAssertEqual(VoiceMarkPlacement.trailing.index(destinationCount: count), count)
        }
    }
}
