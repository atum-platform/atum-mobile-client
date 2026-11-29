import Foundation
import XCTest
@testable import AtumNativeAPI

final class AgentPlaceProjectionTests: XCTestCase {
    private let selection = WorkModelSelection(plan: .codex, model: "current-model")!
    private let firstID = try! NativeID("91a6617e-51ba-4e97-9496-f5a9cac96089")
    private let secondID = try! NativeID("91a6617e-51ba-4e97-9496-f5a9cac9608a")

    func testOnlyASettledCloudRouteWithNoPlanIsCloud() {
        let read = WorkModelSelectionSnapshot(revision: 0, selection: nil)
        XCTAssertNil(AgentPlaceProjection.resolve(home: nil, answering: .cloud, work: nil, macs: []))
        XCTAssertNil(AgentPlaceProjection.resolve(home: nil, answering: .local, work: read, macs: []))
        XCTAssertNil(AgentPlaceProjection.resolve(home: nil, answering: nil, work: read, macs: []))
        let place = AgentPlaceProjection.resolve(home: nil, answering: .cloud, work: read, macs: [])
        XCTAssertEqual(place, .cloud)
        XCTAssertEqual(place?.labelKey, .cloud)
        XCTAssertEqual(place?.isDimmed, false)
    }

    func testNamesTheOnlyMacServingTheSelectedPlanModel() {
        let laptop = machine(firstID, name: "MacBook Air", online: true, models: ["current-model"])
        let otherModel = machine(secondID, name: "Mac mini", online: true, models: ["other-model"])
        let differentPlan = machine(secondID, name: "Mac Studio", online: true, plan: .claude)
        XCTAssertEqual(place(laptop, otherModel, differentPlan), .mac(name: "MacBook Air", machine: .laptop, online: true))
        XCTAssertEqual(place(laptop, otherModel)?.labelKey, .mac)
    }

    func testSeveralServingMacsUseOneOnlineNameOrTheGenericPlace() {
        let online = machine(firstID, name: "Mac mini", online: true)
        let other = machine(secondID, name: "Mac Studio", online: true)
        let offline = machine(secondID, name: "Mac Studio", online: false)
        XCTAssertEqual(place(online, offline), .mac(name: "Mac mini", machine: .macMini, online: true))
        XCTAssertEqual(place(online, other), .macs(online: true))
        XCTAssertEqual(place(online, other)?.labelKey, .macs)
        XCTAssertEqual(place(), .macs(online: true))

        let secondOffline = machine(firstID, name: "Mac mini", online: false)
        XCTAssertEqual(place(offline), .mac(name: "Mac Studio", machine: .macStudio, online: false))
        XCTAssertEqual(place(offline)?.labelKey, .macOff)
        XCTAssertEqual(place(offline, secondOffline), .macs(online: false))
        XCTAssertEqual(place(offline, secondOffline)?.labelKey, .macsOff)
        XCTAssertEqual(place(offline, secondOffline)?.isDimmed, true)
    }

    func testAuthoritativeMacHomeWinsBeforeWorkPlanReadAndUsesHomeReachability() throws {
        let folder = try XCTUnwrap(Bundle.module.url(forResource: "agent-home-v2.5", withExtension: nil))
        let file = folder.appendingPathComponent("fixtures/owner.placement.snapshot.asleep.json")
        let snapshot = try NativeAPI.decode(AgentHomeSnapshot.self, from: Data(contentsOf: file))
        let device = try XCTUnwrap(snapshot.placement.location.deviceID)
        let name = try XCTUnwrap(snapshot.device(device)?.displayName)
        let place = AgentPlaceProjection.resolve(home: snapshot, answering: .local, work: nil, macs: [])
        XCTAssertEqual(place, .mac(name: name, machine: .macMini, online: false))
        XCTAssertEqual(place?.isDimmed, true)

        let unnamed = machine(firstID, name: nil, online: true)
        XCTAssertEqual(self.place(unnamed), .mac(name: nil, machine: .desktop, online: true))
        XCTAssertEqual(AgentPlaceProjection.LabelKey.aMac.rawValue, "src.matrix.agent-place-copy.COPY.aMac")
    }

    func testMacFactsUseConsentAndNinetyMinuteWorkFreshness() throws {
        let now = Date(timeIntervalSince1970: 10_000)
        let body = """
        {"consent":{"provider":"codex","state":"on","devices":["\(firstID.rawValue)"]},"facts":[
          {"deviceServiceId":"\(firstID.rawValue)","provider":"codex","status":"connected",
           "displayName":"Mac mini","observedAt":4600000,"models":[{"id":"current-model"}]},
          {"deviceServiceId":"\(secondID.rawValue)","provider":"codex","status":"connected"}
        ]}
        """
        let snapshot = try JSONDecoder().decode(WorkPlanMachinesSnapshot.self, from: Data(body.utf8))
        let machines = try snapshot.machines(for: .codex, now: now)
        XCTAssertEqual(machines, [machine(firstID, name: "Mac mini", online: true, models: ["current-model"])])
        let later = try snapshot.machines(for: .codex, now: now.addingTimeInterval(1))
        XCTAssertEqual(later.first?.online, false)
        XCTAssertThrowsError(try snapshot.machines(for: .claude, now: now))
    }

    private func place(_ macs: WorkPlanMachine...) -> AgentPlaceProjection? {
        AgentPlaceProjection.resolve(home: nil, answering: .cloud,
                                     work: .init(revision: 1, selection: selection), macs: macs)
    }

    private func machine(_ id: NativeID, name: String?, online: Bool, plan: AccountPlan = .codex,
                         models: Set<String>? = nil) -> WorkPlanMachine {
        .init(id: id, plan: plan, name: name, online: online, models: models)
    }
}
