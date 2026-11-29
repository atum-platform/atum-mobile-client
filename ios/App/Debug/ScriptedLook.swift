#if DEBUG
import AtumChat
import AtumNativeAPI
import CoreGraphics
import Foundation
import SwiftUI

/// Debug only: `-AtumScriptedLook <moon|fails|atum>` gives a scripted chat a
/// look (W4-AH2). Two packs are decoded by the real `LookPack` reader and run
/// through the real `LookResolver`: Moon (the frozen platform fixture, an app
/// identity with bubble tokens, plus a declared panel ground) and an Atum
/// gallery pack ("Dusk", a tiled raster ground with no bubble tokens). Layers
/// are drawn here, at the size the view asks for; nothing is fetched.
///
/// - `moon`: an app chat starts on Default (Moon's ground and bubbles).
/// - `fails`: as `moon`, but every save is refused (the failure band).
/// - `atum`: the chat starts on Dusk (opaque Atum bubbles in a person chat).
/// - `conflict`: as `moon`, but desktop writes Moon over the phone's save
///   right after it, and sync never reports it (review r1): only the
///   post-save read of the "server" (`confirm`) can show it.
///
/// A save is logged to `look.txt` (`save default` / `save pack <id>`), answers
/// after 0.4 s, and its sync echo lands 0.3 s later. The confirming read logs
/// `confirm <selection>`, and every change of the room's own selection logs
/// `room <selection>`, so a test can tell the room's value from a preview.
@MainActor
enum ScriptedLook {
    enum Mode: String {
        case moon, fails, atum, conflict
    }

    static let duskID = "00000000-0000-4000-8000-0000000d05c0"

    static func mode(arguments: [String] = ProcessInfo.processInfo.arguments) -> Mode? {
        guard let index = arguments.firstIndex(of: AtumLaunchArguments.scriptedLookFlag) else { return nil }
        guard index + 1 < arguments.count else { return .moon }
        return Mode(rawValue: arguments[index + 1]) ?? .moon
    }

    static func actions(roomKind: RoomKind,
                        arguments: [String] = ProcessInfo.processInfo.arguments) -> ChatLookActions? {
        guard let mode = mode(arguments: arguments), let moon = moonPack, let dusk = duskPack else { return nil }
        let state = ScriptedLookState.shared
        state.start(mode == .atum ? .pack(duskID) : .default)
        // Desktop identity: a direct chat with exactly the owner and the app's bot.
        let identity = roomKind == .appBot ? moon : nil
        return ChatLookActions(
            resolve: { appearance, selection in
                LookResolver.conversation(selection: selection ?? state.selection, identity: identity,
                                          available: [dusk, moon], appearance: appearance)
            },
            choices: { _ in
                [LookPickerChoice(pack: dusk, section: .atum, title: dusk.name["vi"] ?? "Dusk"),
                 LookPickerChoice(pack: moon, section: .apps, title: "Moon")]
            },
            materialize: { ground, pixels in
                MaterializedLookGround(ground: ground, images: ground.layers.compactMap {
                    ScriptedLookArt.image(for: $0, pixels: pixels)
                })
            },
            save: { selection in
                switch selection {
                case .default: UITestProbe.append("save default", to: "look.txt")
                case .none: UITestProbe.append("save none", to: "look.txt")
                case let .pack(id): UITestProbe.append("save pack \(id)", to: "look.txt")
                }
                try? await Task.sleep(for: .milliseconds(400))
                guard mode != .fails else { return false }
                state.server = selection
                if mode == .conflict {
                    // Desktop writes Moon over ours; the poll never sees it.
                    state.server = .pack(moon.id)
                    return true
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(300))
                    state.selection = selection
                }
                return true
            },
            confirm: {
                try? await Task.sleep(for: .milliseconds(100))
                UITestProbe.append("confirm " + ScriptedLookState.describe(state.server), to: "look.txt")
                state.selection = state.server
                return state.server
            },
            panel: { appearance in
                roomKind == .appBot ? LookResolver.appPanel(pack: moon, appearance: appearance) : nil
            })
    }

    // MARK: Packs

    static let moonPack: LookPack? = {
        guard var pack = fixture(moonJSON), let chat = pack["chat"] as? [String: Any],
              let background = chat["background"] as? [String: Any], let ground = background["light"] else {
            return nil
        }
        // The fixture declares no panel; the scripted one reuses its chat ground
        // over a paper page base, as desktop's playground app fixture does.
        pack["panel"] = [
            "background": ["light": ground, "dark": NSNull()],
            "derived": ["light": ramp(ink: "#FFFFFF", worst: "#606A96", scrim: "#0E1D60")],
            "page_base": ["light": "#F7F6F2", "dark": NSNull()],
        ] as [String: Any]
        return decode(pack)
    }()

    static let duskPack: LookPack? = {
        let asset: [String: Any] = [
            "sha256": String(repeating: "d", count: 64), "kind": "raster", "width": 128, "height": 128,
            "variants": [
                ["mime": "image/png", "sha256": String(repeating: "d", count: 64), "bytes": 4_096,
                 "width": 128, "height": 128, "use": "full"],
                ["mime": "image/png", "sha256": String(repeating: "e", count: 64), "bytes": 1_024,
                 "width": 64, "height": 64, "use": "thumb"],
            ],
        ]
        func ground(_ tone: String, _ base: String, _ opacity: Double) -> [String: Any] {
            ["tone": tone, "base": base,
             "layers": [["asset": asset, "fit": "tile", "tile_px": 96, "position": "center", "opacity": opacity]]]
        }
        let pack: [String: Any] = [
            "profile": "atum.look-pack/1",
            "pack_id": duskID,
            "version": 1,
            "publisher": ["kind": "atum"],
            "name": ["en": "Dusk", "vi": "Hoàng hôn"],
            "accent": NSNull(),
            "chat": ["background": ["light": ground("light", "#F4EFE6", 0.3),
                                    "dark": ground("dark", "#1F1B24", 0.25)]],
            "regions": [String: Any](),
            "derived": ["light": ramp(ink: "#151515", worst: "#E6DFD3", scrim: "#F4EFE6"),
                        "dark": ramp(ink: "#FFFFFF", worst: "#3A3442", scrim: "#1F1B24")],
            "digest": String(repeating: "c", count: 64),
        ]
        return decode(pack)
    }()

    private static func ramp(ink: String, worst: String, scrim: String) -> [String: Any] {
        ["worst": worst, "ink": ink + "FF", "ink_soft": ink + "F2", "ink_muted": ink + "E6",
         "ink_faint": ink + "B3", "line": ink + "A6", "scrim": scrim]
    }

    private static func fixture(_ json: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }

    private static func decode(_ object: [String: Any]) -> LookPack? {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(LookPack.self, from: data)
    }

    /// `ios/Tests/Fixtures/look-pack-v1/fixtures/moon.published.json` (platform
    /// `spec/look-pack/v1/` at 8a1ae586), its `start_card` left out.
    private static let moonJSON = #"""
    {"profile":"atum.look-pack/1","pack_id":"00000000-0000-4000-8000-177920da9661","version":1,
     "publisher":{"kind":"app","app_id":"00000000-0000-4000-8000-e79acd97ac88"},
     "name":{"vi":"Moon","en":"Moon"},"accent":{"light":"#D8612F","dark":null},
     "chat":{"background":{"light":{"tone":"dark","base":"#0E1D60","layers":[{"asset":{
       "sha256":"7b6e946ecb9cbbe0dd1fe6ea799150b2394694f608f5350223265509d34c62dc","kind":"vector",
       "width":600,"height":600,"variants":[
        {"mime":"image/svg+xml","sha256":"7b6e946ecb9cbbe0dd1fe6ea799150b2394694f608f5350223265509d34c62dc",
         "bytes":40182,"width":600,"height":600,"use":"full"},
        {"mime":"image/webp","sha256":"d641c5f367275faf52797a8895054d764603692dc7dbb111260c78d8a35b99c2",
         "bytes":88666,"width":1440,"height":1440,"use":"full"},
        {"mime":"image/webp","sha256":"e2eb38a09fdc6f2f281d21105e8a3203352d9eab73070532b4fd4484e75800d1",
         "bytes":186522,"width":2880,"height":2880,"use":"full"},
        {"mime":"image/webp","sha256":"a1e49e7d056adb62e9e4fee67f81079ce76c736942a50fb71edc84c5920027ab",
         "bytes":7980,"width":240,"height":160,"use":"thumb"}]},
       "fit":"cover","tile_px":null,"position":"center","opacity":0.38}]},"dark":null},
      "tokens":{"colors":{"foreground":"#FFFFFF","background":"#0E1D60","owner_bubble":"#F7F6F2",
        "app_bubble":"#FFFFFF","bubble_foreground":"#151515","border":"#DDDFE7"},
       "radii":{"owner_bubble":"xl-tail-end","app_bubble":"xl-tail-start","composer":"pill"},
       "fonts":{"ui":"be-vietnam-pro","body":"literata"},
       "composer":{"fill":"#F7F6F2","ink":"#151515","action":"#0E1D60","action_ink":"#FFFFFF"}}},
     "regions":{},
     "derived":{"light":{"worst":"#606A96","ink":"#FFFFFFFF","ink_soft":"#FFFFFFF2","ink_muted":"#FFFFFFE6",
       "ink_faint":"#FFFFFFB3","line":"#FFFFFFA6","scrim":"#0E1D60"}},
     "digest":"2bc4b2435bdb603ebda29b3b27f63c97c1fc346f726011099f27acd37689eb9f"}
    """#
}

/// The scripted room's selection, as its "sync" reports it.
@MainActor
@Observable
final class ScriptedLookState {
    static let shared = ScriptedLookState()

    var selection: RoomLookSelection = .default {
        didSet {
            if selection != oldValue { UITestProbe.append("room " + Self.describe(selection), to: "look.txt") }
        }
    }
    /// What the scripted homeserver holds (the confirming read's answer).
    @ObservationIgnored var server: RoomLookSelection = .default
    @ObservationIgnored private var started = false

    func start(_ initial: RoomLookSelection) {
        guard !started else { return }
        started = true
        selection = initial
        server = initial
    }

    static func describe(_ selection: RoomLookSelection) -> String {
        switch selection {
        case .default: "default"
        case .none: "none"
        case let .pack(id): "pack " + id
        }
    }
}

/// Stand-in art drawn on the device: a soft moon glow for a cover layer and
/// a dotted tile for a tiled one, in white so the declared opacity shows.
enum ScriptedLookArt {
    static func image(for layer: ResolvedLookLayer, pixels: CGSize) -> CGImage? {
        let side = layer.fit == .tile ? 128 : max(1, Int(min(1_024, max(pixels.width, pixels.height))))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let size = CGFloat(side)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        if layer.fit == .tile {
            for (x, y) in [(0.25, 0.25), (0.75, 0.75)] {
                context.fillEllipse(in: CGRect(x: size * x - size * 0.08, y: size * y - size * 0.08,
                                               width: size * 0.16, height: size * 0.16))
            }
        } else {
            let colors = [CGColor(red: 1, green: 1, blue: 1, alpha: 1), CGColor(red: 1, green: 1, blue: 1, alpha: 0)]
            if let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1]) {
                let center = CGPoint(x: size * 0.62, y: size * 0.7)
                context.drawRadialGradient(gradient, startCenter: center, startRadius: size * 0.08,
                                           endCenter: center, endRadius: size * 0.42, options: [])
            }
            context.fillEllipse(in: CGRect(x: size * 0.54, y: size * 0.62, width: size * 0.16, height: size * 0.16))
            for index in 0..<24 {
                let x = CGFloat((index * 37) % 100) / 100
                let y = CGFloat((index * 61) % 100) / 100
                context.fillEllipse(in: CGRect(x: size * x, y: size * y, width: size * 0.006, height: size * 0.006))
            }
        }
        return context.makeImage()
    }
}
#endif
