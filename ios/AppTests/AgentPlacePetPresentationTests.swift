import Foundation
import UIKit
import XCTest
@testable import AtumMobile
@testable import AtumNativeAPI
import AtumChat

/// W4-AK2: the place icon's words and glyphs, and when the chat companion
/// draws (desktop `agent-place-icon.tsx`, `agent-place-copy.ts`,
/// `pet/agent-pet.tsx:112`).
@MainActor final class AgentPlacePetPresentationTests: XCTestCase {
    private typealias Key = AgentPlaceProjection.LabelKey

    func testPlaceLabelsReadThePinnedKeysWithTheMacNameOrAMac() throws {
        let design = try LiveDesign()
        let aMac = design.text(Key.aMac.rawValue)
        let cases: [(AgentPlaceProjection, String)] = [
            (.cloud, design.text(Key.cloud.rawValue)),
            (.mac(name: "MacBook Air", machine: .laptop, online: true),
             design.text(Key.mac.rawValue, arguments: [.text("MacBook Air")])),
            (.mac(name: nil, machine: .desktop, online: true),
             design.text(Key.mac.rawValue, arguments: [.text(aMac)])),
            (.mac(name: "Mac Studio", machine: .macStudio, online: false),
             design.text(Key.macOff.rawValue, arguments: [.text("Mac Studio")])),
            (.macs(online: true), design.text(Key.macs.rawValue)),
            (.macs(online: false), design.text(Key.macsOff.rawValue)),
        ]
        var labels = Set<String>()
        for (place, expected) in cases {
            let label = AgentPlaceCopy.label(place, design: design)
            XCTAssertEqual(label, expected)
            XCTAssertFalse(label.isEmpty)
            XCTAssertFalse(label.contains("Nguyệt Thực"))
            labels.insert(label)
        }
        XCTAssertEqual(labels.count, cases.count, "every place state reads differently")
        XCTAssertTrue(AgentPlaceCopy.label(.mac(name: "MacBook Air", machine: .laptop, online: true),
                                           design: design).contains("MacBook Air"))
    }

    func testPlaceGlyphsAreTheCloudTheLaptopOrTheGenericMacAndOnlyOfflineDims() throws {
        XCTAssertEqual(AgentPlaceCopy.glyph(.cloud), .cloud)
        XCTAssertEqual(AgentPlaceCopy.glyph(.mac(name: "MacBook Pro", machine: .laptop, online: true)), .laptop)
        for machine in [AgentPlaceProjection.MachineKind.macMini, .macStudio, .desktop] {
            XCTAssertEqual(AgentPlaceCopy.glyph(.mac(name: nil, machine: machine, online: true)), .monitor)
        }
        XCTAssertEqual(AgentPlaceCopy.glyph(.macs(online: false)), .monitor)
        XCTAssertFalse(AgentPlaceProjection.cloud.isDimmed)
        XCTAssertFalse(AgentPlaceProjection.macs(online: true).isDimmed)
        XCTAssertTrue(AgentPlaceProjection.macs(online: false).isDimmed)
        XCTAssertTrue(AgentPlaceProjection.mac(name: nil, machine: .desktop, online: false).isDimmed)

        let design = try LiveDesign()
        for glyph in [AtumGlyph.cloud, .laptop, .monitor] {
            let symbol = AtumVisualSystem(design: design).symbol(glyph)
            XCTAssertNotNil(UIImage(named: symbol), "\(glyph) has no Phosphor symbol asset")
        }
    }

    /// R17: the companion's actions read desktop's pinned pet copy, distinct
    /// and moniker-free, and the still draws the poses its menu plays.
    func testCompanionActionsReadThePinnedPetCopyAndTheStillDrawsTheirPoses() throws {
        let design = try LiveDesign()
        var words = Set<String>()
        for key in AgentPetCopyKey.allCases {
            let text = design.text(key.rawValue)
            XCTAssertFalse(text.isEmpty, key.rawValue)
            XCTAssertFalse(text.contains("Nguyệt Thực"))
            words.insert(text)
        }
        XCTAssertEqual(words.count, AgentPetCopyKey.allCases.count)
        let art = try XCTUnwrap(AgentPetArt.art(for: .bundled(slug: "gigi")))
        XCTAssertEqual(art.kind, .still)
        for (pose, drawn) in [(PetStageEngine.Pose.wave, PetStageEngine.Pose.wave), (.jump, .jump),
                              (.lounging, .lounging), (.sleep, .lounging), (.run, .run), (.waiting, .idle)] {
            XCTAssertEqual(PetStageEngine.resolve(pose, rows: art.stateRows), drawn, "\(pose)")
        }
    }

    func testBundledStillsDrawOnlyWhenTheirPinnedDigestMatches() {
        for slug in ["gigi", "cookie", "bailey", "mochi"] {
            let art = AgentPetArt.art(for: .bundled(slug: slug))
            XCTAssertNotNil(art, "\(slug) has no installed still")
            XCTAssertGreaterThan(art?.aspect ?? 0, 0.5)
            XCTAssertLessThan(art?.aspect ?? 0, 2)
        }
        XCTAssertNil(AgentPetArt.art(for: .bundled(slug: "unknown")))
        XCTAssertNil(AgentPetArt.art(for: .personal(contentSHA256: String(repeating: "a", count: 64), byteSize: 2_048)),
                     "the phone has no route for a personal pet's bytes")
    }

    func testStageHeightFollowsTheCompanionScaleWithinTheCompactRange() {
        XCTAssertEqual(AgentPetStage.height(scale: 1), AgentPetStage.nominalHeight)
        XCTAssertGreaterThan(AgentPetStage.height(scale: 2), AgentPetStage.height(scale: 1))
        XCTAssertLessThan(AgentPetStage.height(scale: 0.5), AgentPetStage.height(scale: 1))
        XCTAssertEqual(AgentPetStage.height(scale: 3), AgentPetStage.heightRange.upperBound)
        XCTAssertEqual(AgentPetStage.height(scale: 0.1), AgentPetStage.heightRange.lowerBound)
    }

    /// Only a resolved companion with art draws: loading, none, off,
    /// unavailable and a personal pet leave the stage empty.
    func testTheStageDrawsOnlyAResolvedBundledCompanion() async {
        let agent = "@atum:atum.test"
        typealias Binding = AgentPetSelection.Binding
        func selection(_ binding: Binding) -> AgentPetSelection? {
            AgentPetSelection(agent: agent, revision: 1, pet: binding)
        }
        let cases: [(AgentPetSelection?, Bool)] = [
            (selection(Binding(ref: .bundled(slug: "gigi"), enabled: true)), true),
            (selection(Binding(ref: .bundled(slug: "gigi"), enabled: false)), false),
            (selection(Binding(ref: nil, enabled: true)), false),
            (selection(Binding(ref: .personal(petID: "pet-1"), enabled: true)), false),
            (nil, false),
        ]
        let catalog = AgentPetCatalog(agent: agent, items: [], personal: [
            AgentPetCatalog.PersonalPet(petID: "pet-1", displayName: "Bơ", contentSHA256: String(repeating: "a", count: 64), byteSize: 2_048),
        ])
        for (selection, draws) in cases {
            let reader = AgentPetReader(
                agentPrincipal: agent, isPrimary: false, isCurrent: { true },
                readSelection: {
                    guard let selection else { throw NativeDomainClientFailure.invalidResponse }
                    return selection
                },
                readCatalog: { catalog },
                sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })
            await reader.refresh()
            let drawn = reader.value?.companion.flatMap { AgentPetArt.art(for: $0.asset) } != nil
            XCTAssertEqual(drawn, draws, "\(String(describing: selection?.pet))")
            reader.retire()
        }
    }
}
