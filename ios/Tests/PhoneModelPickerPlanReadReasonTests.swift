import Foundation
import XCTest
@testable import AtumNativeAPI

/// Desktop `model-picker.tsx` `planReadReason` (:458, drawn on each relay pick
/// at :1278): the plans Work reports on a Mac say "Loading models…" while this
/// picker's Work read is pending and "Couldn't reach this assistant's
/// connections…" once it failed or with no Work read at all; once it settles,
/// the Work rows stand for the plans and nothing is said.
@available(macOS 14.0, *)
@MainActor final class PhoneModelPickerPlanReadReasonTests: XCTestCase {
    private struct Offline: Error {}
    private let agent = try! NativeID("7ad4a8b3-58fa-40b9-9f68-d595bbff618e")

    func testTheReasonFollowsTheWorkRead() {
        typealias Projection = PhoneModelPickerProjection
        XCTAssertEqual(Projection.workPlanReadReason(readsWork: false, eligibility: nil), .notReady)
        XCTAssertEqual(Projection.workPlanReadReason(readsWork: false, eligibility: .ready), .notReady)
        XCTAssertEqual(Projection.workPlanReadReason(readsWork: true, eligibility: nil), .loading)
        XCTAssertEqual(Projection.workPlanReadReason(readsWork: true, eligibility: .unavailable), .loading)
        XCTAssertEqual(Projection.workPlanReadReason(readsWork: true, eligibility: .loading), .loading)
        XCTAssertEqual(Projection.workPlanReadReason(readsWork: true, eligibility: .failed), .notReady)
        XCTAssertNil(Projection.workPlanReadReason(readsWork: true, eligibility: .ready))
    }

    func testAnUnreachableEligibilityReadSettlesAsFailed() async {
        let picker = PhoneModelPickerWorkSelection(agentPrincipal: agent, calls: WorkSelectionCalls(
            read: { _, _ in try NativeAPI.decode(WorkModelSelectionSnapshot.self,
                                                 from: Data(#"{"revision":1,"selection":null}"#.utf8)) },
            readEligibility: { _, _ in throw Offline() },
            write: { _, _, _, _ in .conflict }), isCurrent: { true })
        XCTAssertEqual(picker.value?.eligibilityState, .unavailable, "nothing read yet")
        await picker.reload()
        XCTAssertEqual(picker.value?.eligibilityState, .failed)
        XCTAssertEqual(PhoneModelPickerProjection.workPlanReadReason(
            readsWork: true, eligibility: picker.value?.eligibilityState), .notReady)
        XCTAssertTrue(picker.rows.isEmpty, "no stale Work rows stand in for the unreachable read")
    }

    func testAReadEligibilitySettlesAsReady() async {
        let picker = PhoneModelPickerWorkSelection(agentPrincipal: agent, calls: WorkSelectionCalls(
            read: { _, _ in try NativeAPI.decode(WorkModelSelectionSnapshot.self,
                                                 from: Data(#"{"revision":1,"selection":null}"#.utf8)) },
            readEligibility: { _, _ in try NativeAPI.decode(WorkPlanEligibilitySnapshot.self,
                                                            from: Data(#"{"plans":[]}"#.utf8)) },
            write: { _, _, _, _ in .conflict }), isCurrent: { true })
        await picker.reload()
        XCTAssertEqual(picker.value?.eligibilityState, .ready)
        XCTAssertNil(PhoneModelPickerProjection.workPlanReadReason(
            readsWork: true, eligibility: picker.value?.eligibilityState))
    }
}
