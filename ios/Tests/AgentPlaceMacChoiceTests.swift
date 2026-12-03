import Foundation
import XCTest
@testable import AtumNativeAPI

/// The place icon with the Mac choice (design `mac-choice-1203` §1.2): the
/// latest `io.atum.served` receipt wins, then a named Mac, then Automatic's
/// prediction from the platform's ranked order, never a guess.
final class AgentPlaceMacChoiceTests: XCTestCase {
    private let selection = WorkModelSelection(plan: .claude, model: "claude-opus-5-5")!
    private let mini = try! NativeID("00000000-0000-4000-8000-0000000000d1")
    private let laptop = try! NativeID("00000000-0000-4000-8000-0000000000d2")

    private var bothAwake: [WorkPlanMachine] {
        [machine(laptop, "MacBook Pro", online: true), machine(mini, "Mac mini", online: true)]
    }

    func testAServedReceiptBeatsThePrediction() {
        let served = place(bothAwake, ranked: [mini, laptop], served: .mac(laptop))
        XCTAssertEqual(served, .mac(name: "MacBook Pro", machine: .laptop, online: true, automatic: true))
        XCTAssertEqual(served?.labelKey, .mac)
    }

    func testWithBothMacsAwakeAndNoReceiptThePredictionIsPlatformOrder() {
        // The regression case: never the Mac listed first by the facts read
        // (or the device the owner is looking from), always the ranked first.
        XCTAssertEqual(place(bothAwake, ranked: [mini, laptop]),
                       .mac(name: "Mac mini", machine: .macMini, online: true, automatic: true))
        XCTAssertEqual(place(bothAwake, ranked: [laptop, mini]),
                       .mac(name: "MacBook Pro", machine: .laptop, online: true, automatic: true))
        // The ranked first is asleep: the next awake Mac in order.
        let firstAsleep = [machine(mini, "Mac mini", online: false), machine(laptop, "MacBook Pro", online: true),
                           machine(try! NativeID("00000000-0000-4000-8000-0000000000d3"), "Mac Studio", online: true)]
        XCTAssertEqual(place(firstAsleep, ranked: [mini, laptop]),
                       .mac(name: "MacBook Pro", machine: .laptop, online: true, automatic: true))
        // An older Shell sends no ranking: "your Macs", no guess.
        XCTAssertEqual(place(bothAwake), .macs(online: true))
    }

    func testANamedMacIsShownAndDimmedWhenAsleep() {
        let asleep = [machine(mini, "Mac mini", online: true), machine(laptop, "MacBook Pro", online: false)]
        let named = place(asleep, ranked: [mini, laptop], device: laptop)
        XCTAssertEqual(named, .mac(name: "MacBook Pro", machine: .laptop, online: false))
        XCTAssertEqual(named?.isDimmed, true)
        XCTAssertEqual(named?.labelKey, .macOff)
        // A receipt from another Mac never replaces the named one.
        XCTAssertEqual(place(asleep, ranked: [mini, laptop], device: laptop, served: .mac(mini)), named)
    }

    func testACloudReceiptForANamedMacSaysTheCloudAnsweredInstead() {
        let asleep = [machine(mini, "Mac mini", online: true), machine(laptop, "MacBook Pro", online: false)]
        let fellBack = place(asleep, device: laptop, served: .cloud)
        XCTAssertEqual(fellBack, .cloudInstead(ofMac: "MacBook Pro"))
        XCTAssertEqual(fellBack?.isDimmed, false)
        XCTAssertEqual(fellBack.map(NativeDisplayPlace.init), .cloud)
        // Under Automatic a cloud receipt is just the cloud.
        XCTAssertEqual(place(bothAwake, ranked: [mini, laptop], served: .cloud), .cloud)
    }

    func testTheIconFollowsReceiptsMacThenCloud() {
        // The served receipt fixture sequence: a Mac answers, then the named Mac sleeps and the cloud answers.
        XCTAssertEqual(place(bothAwake, ranked: [laptop, mini], served: .mac(mini)),
                       .mac(name: "Mac mini", machine: .macMini, online: true, automatic: true))
        XCTAssertEqual(place(bothAwake, ranked: [laptop, mini], device: mini, served: .cloud),
                       .cloudInstead(ofMac: "Mac mini"))
    }

    func testOneMacIsNeverLabelledAutomatic() {
        let one = [machine(mini, "Mac mini", online: true)]
        XCTAssertEqual(place(one, ranked: [mini], served: .mac(mini)),
                       .mac(name: "Mac mini", machine: .macMini, online: true))
    }

    private func place(_ macs: [WorkPlanMachine], ranked: [NativeID]? = nil, device: NativeID? = nil,
                       served: AgentServedPlace? = nil) -> AgentPlaceProjection? {
        AgentPlaceProjection.resolve(home: nil, answering: .cloud,
                                     work: .init(revision: 1, selection: selection, deviceServiceID: device),
                                     macs: macs, ranked: ranked, served: served)
    }

    private func machine(_ id: NativeID, _ name: String, online: Bool) -> WorkPlanMachine {
        .init(id: id, plan: .claude, name: name, online: online, models: nil)
    }
}
