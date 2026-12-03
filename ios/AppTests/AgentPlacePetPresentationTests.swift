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
    /// and moniker-free, and her sheet draws every pose its menu plays.
    func testCompanionActionsReadThePinnedPetCopyAndTheSheetDrawsTheirPoses() throws {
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
        let tuning = try XCTUnwrap(AgentPetArt.tuning)
        XCTAssertTrue(art.isSheet)
        for pose in [PetStageEngine.Pose.wave, .jump, .lounging, .sleep, .run, .waiting, .failed, .review] {
            XCTAssertEqual(PetStageEngine.resolve(pose, rows: art.stateRows, tuning: tuning), pose, "\(pose)")
        }
    }

    func testMenuCommandsPlayBeforeTheDismissedInputArrives() async throws {
        let tuning = try XCTUnwrap(AgentPetArt.tuning)
        let gestures: [(PetStageEngine.Action, PetStageEngine.Pose)] = [
            (.wave, .wave), (.sit, .waiting), (.lounge, .lounging),
        ]
        for (action, pose) in gestures {
            let driver = AgentPetStageDriver(restKey: #function, tuning: tuning)
            defer { driver.stop() }
            var input = AgentPetStageDriver.Input(
                width: 400, petWidth: 64, rows: PetStageEngine.allRows, locomotion: .walk, loopMs: 1_100,
                reducedMotion: false, actionsPresented: true, away: false, work: .idle)
            driver.update(input)
            XCTAssertEqual(driver.pose, .idle)
            XCTAssertTrue(driver.paused)

            // The button calls the driver before SwiftUI sends the new input.
            driver.command(action)
            XCTAssertEqual(driver.pose, pose)
            XCTAssertFalse(driver.paused)

            input.actionsPresented = false
            driver.update(input)
            XCTAssertEqual(driver.pose, pose)
            XCTAssertFalse(driver.paused)
        }
    }

    func testMenuCommandRespectsReduceMotionAwayAndWork() async throws {
        let tuning = try XCTUnwrap(AgentPetArt.tuning)
        let cases: [(reducedMotion: Bool, away: Bool, work: PetStageEngine.Work, pose: PetStageEngine.Pose)] = [
            (true, false, .idle, .idle),
            (false, true, .idle, .idle),
            (false, false, .working, .run),
        ]
        for state in cases {
            let driver = AgentPetStageDriver(restKey: #function, tuning: tuning)
            defer { driver.stop() }
            driver.update(.init(width: 400, petWidth: 64, rows: PetStageEngine.allRows,
                                locomotion: .walk, loopMs: 1_100, reducedMotion: state.reducedMotion,
                                actionsPresented: true, away: state.away, work: state.work))
            driver.command(.wave)
            XCTAssertEqual(driver.pose, state.pose)
            XCTAssertEqual(driver.paused, state.work == .idle)
        }
    }

    /// Wave 4s: every bundled pet draws its pinned, digest-checked sheet at
    /// the phone's whole-pixel size (PET-SEAT: 69⅓ pt on 3x, 52 pt on 2x),
    /// feet on the line.
    func testBundledSheetsDrawOnlyWhenTheirPinnedDigestMatches() throws {
        let tuning = try XCTUnwrap(AgentPetArt.tuning)
        for slug in ["gigi", "cookie", "bailey", "mochi"] {
            let art = try XCTUnwrap(AgentPetArt.art(for: .bundled(slug: slug)), "\(slug) has no installed sheet")
            guard case let .sheet(sprite, sheet) = art.kind else { return XCTFail("\(slug) draws a still") }
            let layout = art.layout(scale: 1, tuning: tuning, displayScale: 3)
            let height: CGFloat = 208.0 / 3
            XCTAssertEqual(layout.height, height, accuracy: 0.001, "\(slug)")
            XCTAssertEqual(layout.width, 64, accuracy: 0.001, "\(slug)")
            XCTAssertEqual(art.layout(scale: 1, tuning: tuning, displayScale: 2).height, 52, accuracy: 0.001)
            XCTAssertEqual(layout.belowFeet, height * (208 - 195) / 208, accuracy: 0.01)
            XCTAssertEqual(layout.footY, height * 195 / 208, accuracy: 0.01)
            XCTAssertLessThan(layout.lane, layout.height)
            let paint = sprite.paint(pose: .run, direction: 1, mirror: false, tuning: tuning)
            for frame in 0..<paint.frames {
                let cell = try XCTUnwrap(sheet.cell(row: paint.row, frame: frame))
                XCTAssertEqual([cell.width, cell.height], [192, 208])
            }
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
