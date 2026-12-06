import Foundation
import UIKit
import XCTest
@testable import AtumMobile
@testable import AtumNativeAPI
import AtumChat

/// W4-AK2 / REQ-PETS-TO-WORK-01: the place icon's words and glyphs (desktop
/// `agent-place-icon.tsx`, `agent-place-copy.ts`), and verification that
/// iPhone assistant cards mount zero pet rows while bundled pet assets stay
/// intact for future Work reuse.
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

    func testAssistantCardMountsZeroPetRows() {
        let capabilities = AssistantCardCapabilities(
            canMessage: true, persona: .template, hasHome: true,
            hasModel: true, hasSkills: true, hasRoutines: true, canRetire: true
        )
        for role in [AssistantCardRole.primary, .other] {
            let rows = AssistantCardLayout.rows(for: role, capabilities: capabilities)
            XCTAssertFalse(rows.map(\.rawValue).contains("pet"))
        }
    }
}
