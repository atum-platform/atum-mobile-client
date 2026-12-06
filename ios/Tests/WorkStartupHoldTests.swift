import AtumNativeAPI
import XCTest

/// Desktop #190's Work startup hold (`model-picker.tsx` `chipUnknown`).
final class WorkStartupHoldTests: XCTestCase {
    func testHoldsOnlyAWorkAssistantBeforeItsFirstRead() {
        XCTAssertTrue(WorkStartupHold.holdsChip(expectsWork: true, picked: false,
                                                firstReadLanded: false, graceOver: false))
        XCTAssertFalse(WorkStartupHold.holdsChip(expectsWork: false, picked: false,
                                                 firstReadLanded: false, graceOver: false),
                       "an assistant without Work never holds")
        XCTAssertFalse(WorkStartupHold.holdsChip(expectsWork: true, picked: false,
                                                 firstReadLanded: true, graceOver: false),
                       "a landed read (or a failed one) ends the hold")
    }

    func testAPickNamesItselfAndTheGraceEndsTheHold() {
        XCTAssertFalse(WorkStartupHold.holdsChip(expectsWork: true, picked: true,
                                                 firstReadLanded: false, graceOver: false))
        XCTAssertFalse(WorkStartupHold.holdsChip(expectsWork: true, picked: false,
                                                 firstReadLanded: false, graceOver: true))
        XCTAssertFalse(WorkStartupHold.holdsChip(expectsWork: true, picked: false,
                                                 firstReadLanded: false, graceOver: false,
                                                 hasCachedFace: true),
                       "a durable cached face ends the startup hold immediately (0 s)")
        XCTAssertEqual(WorkStartupHold.grace, .seconds(4), "first-ever cold hold capped at 4 s")
    }

    @MainActor
    func testLandedReadsAreSessionScopedPerAssistant() {
        let reads = WorkStartupReads()
        XCTAssertFalse(reads.hasLanded("acct\u{0}agent-a"))
        XCTAssertFalse(reads.hasLanded(nil))
        reads.markLanded("acct\u{0}agent-a")
        reads.markLanded(nil)
        XCTAssertTrue(reads.hasLanded("acct\u{0}agent-a"))
        XCTAssertFalse(reads.hasLanded("acct\u{0}agent-b"), "another assistant still holds")
        reads.reset()
        XCTAssertFalse(reads.hasLanded("acct\u{0}agent-a"), "a new account holds again")
    }
}
