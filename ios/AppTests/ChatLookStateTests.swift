import AtumNativeAPI
import SwiftUI
import XCTest
@testable import AtumMobile

/// W4-AH2: the app-side look glue: the bubble look the transcript reads,
/// the Kit radii a pack's corners map to, the picker's save and preview
/// through `ChatLookContext`, and the Debug fixture's packs.
@MainActor
final class ChatLookStateTests: XCTestCase {
    private func packs() throws -> (moon: LookPack, dusk: LookPack) {
        (try XCTUnwrap(ScriptedLook.moonPack, "the Moon fixture decodes"),
         try XCTUnwrap(ScriptedLook.duskPack, "the Dusk fixture decodes"))
    }

    func testScriptedPacksDecodeThroughTheRealReader() throws {
        let (moon, dusk) = try packs()
        XCTAssertEqual(moon.id, "00000000-0000-4000-8000-177920da9661")
        XCTAssertNotNil(moon.chat?.tokens)
        XCTAssertEqual(moon.panel?.pageBase?.light, "#F7F6F2")
        XCTAssertEqual(dusk.id, ScriptedLook.duskID)
        XCTAssertNil(dusk.chat?.tokens)
        let ground = try XCTUnwrap(LookResolver.preview(dusk, appearance: .dark, use: .full))
        XCTAssertEqual(ground.base, "#1F1B24")
        XCTAssertEqual(ground.layers.first?.fit, .tile)
        XCTAssertEqual(ground.layers.first?.tilePixels, 96)
        let panel = LookResolver.appPanel(pack: moon, appearance: .light)
        XCTAssertEqual(panel.ground?.base, "#0E1D60")
        XCTAssertEqual(panel.pageTone, .light)
    }

    func testBubbleLookFollowsTheResolvedBubbles() throws {
        let (moon, dusk) = try packs()
        XCTAssertNil(ChatBubbleLook(nil))
        XCTAssertNil(ChatBubbleLook(.standard))
        let borrowed = LookResolver.conversation(selection: .pack(dusk.id), identity: nil,
                                                 available: [dusk], appearance: .light)
        XCTAssertEqual(ChatBubbleLook(borrowed.bubbles), .opaque, "a ground without tokens uses opaque Kit bubbles")
        let identity = LookResolver.conversation(selection: .pack(dusk.id), identity: moon,
                                                 available: [dusk, moon], appearance: .light)
        guard case let .pack(owner, app)? = ChatBubbleLook(identity.bubbles) else {
            return XCTFail("Moon's identity bubbles were lost on a borrowed ground")
        }
        XCTAssertEqual(owner.fill, "#F7F6F2")
        XCTAssertEqual(app.fill, "#FFFFFF")
        XCTAssertEqual(app.text, "#151515")
        let plain = LookResolver.conversation(selection: .none, identity: nil, available: [], appearance: .light)
        XCTAssertNil(ChatBubbleLook(plain.bubbles))
    }

    func testPackCornersMapToKitRadii() throws {
        let kit = try AtumKit.vendored()
        XCTAssertEqual(ChatBubbleLook.radius(.zero, kit), 0)
        XCTAssertEqual(ChatBubbleLook.radius(.xs, kit), kit.radius(.xs))
        XCTAssertEqual(ChatBubbleLook.radius(.xl, kit), kit.radius(.xl))
        XCTAssertEqual(ChatBubbleLook.radius(.full, kit), kit.radius(.full))
        let (moon, _) = try packs()
        let look = LookResolver.conversation(selection: .default, identity: moon, available: [], appearance: .light)
        guard case let .pack(owner, app) = look.bubbles else { return XCTFail("no pack bubbles") }
        let mine = ChatBubbleLook.shape(owner.corners, kit: kit)
        XCTAssertEqual(mine.cornerRadii.bottomTrailing, kit.radius(.xs), "xl-tail-end tails my bubble's end")
        XCTAssertEqual(mine.cornerRadii.bottomLeading, kit.radius(.xl))
        XCTAssertEqual(mine.cornerRadii.topLeading, kit.radius(.xl))
        let theirs = ChatBubbleLook.shape(app.corners, kit: kit)
        XCTAssertEqual(theirs.cornerRadii.bottomLeading, kit.radius(.xs), "xl-tail-start tails the app's start")
        XCTAssertEqual(theirs.cornerRadii.bottomTrailing, kit.radius(.xl))
    }

    /// A stub room whose sync echo is driven by the test.
    private final class Room {
        var selection: RoomLookSelection = .default
        var saves: [RoomLookSelection] = []
        var accepts = true
        /// What the post-save read answers; nil leaves `confirm` unwired.
        var server: RoomLookSelection?
    }

    private func context(_ room: Room, dusk: LookPack) -> ChatLookContext {
        var actions = ChatLookActions(
            resolve: { appearance, selection in
                LookResolver.conversation(selection: selection ?? room.selection, identity: nil,
                                          available: [dusk], appearance: appearance)
            },
            choices: { _ in [LookPickerChoice(pack: dusk, section: .atum, title: "Dusk")] },
            materialize: { _, _ in nil },
            save: { selection in
                room.saves.append(selection)
                return room.accepts
            })
        if room.server != nil {
            actions.confirm = {
                // The live read applies the server's value as the room's own.
                room.selection = room.server ?? room.selection
                return room.server
            }
        }
        return ChatLookContext(actions: actions, model: ChatLookModel())
    }

    /// Review r1: desktop wrote "none" over the phone's Dusk before the echo.
    /// The post-save read ends the preview on desktop's choice.
    func testAConflictingDesktopWriteWinsThroughThePostSaveRead() async throws {
        let (_, dusk) = try packs()
        let room = Room()
        room.server = RoomLookSelection.none
        let look = context(room, dusk: dusk)
        look.model.enter(scope: "a")
        await look.choose(.pack(dusk.id), appearance: .light)
        XCTAssertEqual(room.saves, [.pack(dusk.id)])
        XCTAssertNil(look.model.session.preview, "the phone's preview hid desktop's choice")
        XCTAssertFalse(look.model.session.awaitingEcho)
        XCTAssertEqual(look.shown(.light)?.selection, RoomLookSelection.none)
    }

    /// Review r1: an unconfirmed save yields to the next sync change, even
    /// one that is not the value we wrote.
    func testAnUnconfirmedSaveYieldsToAConflictingSyncChange() async throws {
        let (_, dusk) = try packs()
        let room = Room()
        let look = context(room, dusk: dusk)
        look.model.enter(scope: "a")
        await look.choose(.pack(dusk.id), appearance: .light)
        XCTAssertTrue(look.model.session.awaitingEcho)
        XCTAssertEqual(look.shown(.light)?.selection, .pack(dusk.id))
        room.selection = RoomLookSelection.none
        look.model.observe(current: look.current(.light))
        XCTAssertNil(look.model.session.preview)
        XCTAssertEqual(look.shown(.light)?.selection, RoomLookSelection.none)
    }

    func testChoosingShowsAtOnceSavesOnceAndYieldsToSync() async throws {
        let (_, dusk) = try packs()
        let room = Room()
        let look = context(room, dusk: dusk)
        look.model.enter(scope: "@me:x\u{1F}!room:x")
        XCTAssertNil(look.shown(.light)?.ground, "Default in a plain room has no ground")
        await look.choose(.pack(dusk.id), appearance: .light)
        XCTAssertEqual(room.saves, [.pack(dusk.id)])
        XCTAssertEqual(look.shown(.light)?.selection, .pack(dusk.id), "the preview holds until sync agrees")
        XCTAssertEqual(look.shown(.light)?.ground?.base, "#F4EFE6")
        await look.choose(.pack(dusk.id), appearance: .light)
        XCTAssertEqual(room.saves.count, 1, "the shown choice is not sent again")
        room.selection = .pack(dusk.id)
        look.model.observe(current: look.current(.light))
        XCTAssertNil(look.model.session.preview)
        XCTAssertEqual(look.shown(.light)?.selection, .pack(dusk.id))
        XCTAssertFalse(look.model.session.failed)
    }

    func testRefusedSaveRestoresTheRoomsChoiceAndARoomChangeForgetsThePreview() async throws {
        let (_, dusk) = try packs()
        let room = Room()
        room.accepts = false
        let look = context(room, dusk: dusk)
        look.model.enter(scope: "a")
        await look.choose(.pack(dusk.id), appearance: .dark)
        XCTAssertTrue(look.model.session.failed)
        XCTAssertEqual(look.shown(.dark)?.selection, .default)
        look.model.pickerClosed()
        XCTAssertFalse(look.model.session.failed)

        room.accepts = true
        await look.choose(.pack(dusk.id), appearance: .dark)
        XCTAssertEqual(look.shown(.dark)?.selection, .pack(dusk.id))
        look.model.enter(scope: "a")
        XCTAssertEqual(look.shown(.dark)?.selection, .pack(dusk.id), "the same room keeps its preview")
        look.model.enter(scope: "b")
        XCTAssertNil(look.model.session.preview, "another room starts without one")
    }

    func testAppearanceAndColourHelpers() {
        XCTAssertEqual(LookAppearance(ColorScheme.dark), .dark)
        XCTAssertEqual(LookAppearance(ColorScheme.light), .light)
        XCTAssertEqual(LookAppearance.dark.colorScheme, .dark)
        XCTAssertEqual(Color(lookHex: "not a colour"), .clear)
    }

    /// r17 owner report: the app name in the panel header drew near-white on
    /// Moon's light ground in Dark Mode. The name takes the ink of the scheme
    /// the look scope sets (the ground's tone), whatever the window's scheme.
    func testPanelHeaderNameDrawsTheGroundTonesInkInEitherWindowScheme() throws {
        let atum = AtumVisualSystem(design: try LiveDesign())
        func resolved(_ color: Color, window: ColorScheme) -> Color.Resolved {
            var environment = EnvironmentValues()
            environment.colorScheme = window
            return color.resolve(in: environment)
        }
        func lightness(_ color: Color, window: ColorScheme) -> Float {
            let rgb = resolved(color, window: window)
            return 0.2126 * rgb.red + 0.7152 * rgb.green + 0.0722 * rgb.blue
        }
        for window in [ColorScheme.light, .dark] {
            for tone in [LookAppearance.light, .dark] {
                let name = ChatInfoHome.titleInk(atum, scheme: tone.colorScheme)
                XCTAssertEqual(resolved(name, window: window),
                               resolved(atum.color(.ink, scheme: tone.colorScheme), window: window),
                               "the name is the \(tone) ground's ink in a \(window) window")
                if tone == .light {
                    XCTAssertLessThan(lightness(name, window: window), 0.5,
                                      "a light ground's name stays dark in a \(window) window")
                } else {
                    XCTAssertGreaterThan(lightness(name, window: window), 0.5,
                                         "a dark ground's name stays light in a \(window) window")
                }
            }
        }
        // The header keeps the explicit style: an uncoloured name falls back
        // to the window's primary inside the List's cell.
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/Chat/Views/ChatInfoSheet.swift"), encoding: .utf8)
        let title = try XCTUnwrap(source.range(of: "Text(verbatim: info.title)"))
        let styled = source[title.upperBound...].prefix(200)
        XCTAssertTrue(styled.contains(".foregroundStyle(Self.titleInk(atum, scheme: scheme))"),
                      "the header's name carries the look-aware ink")
    }
}
