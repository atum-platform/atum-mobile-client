import SwiftUI
import UIKit
import XCTest

/// widgets.md §2.3: every generated `WidgetColors` set equals the app's effective palette,
/// resolved through the app's own `AtumKit` code (Kit role first, then the legacy
/// `phone-design.json` role), to 1/255 per channel in light and dark.
final class WidgetPaletteTests: XCTestCase {
    private struct RGBA: Equatable, CustomStringConvertible {
        var red, green, blue, alpha: Double
        var description: String { String(format: "(%.4f, %.4f, %.4f, %.4f)", red, green, blue, alpha) }

        func matches(_ other: RGBA) -> Bool {
            let tolerance = 1.0 / 255.0
            return abs(red - other.red) <= tolerance && abs(green - other.green) <= tolerance
                && abs(blue - other.blue) <= tolerance && abs(alpha - other.alpha) <= tolerance
        }
    }

    /// The asset → legacy role table the generator and `LiveDesign` use.
    private let roles: [WidgetPalette.Token: String] = [
        .cell: "cell", .ink: "ink", .onInk: "onInk", .muted: "muted",
        .danger: "danger", .onDanger: "onDanger", .separator: "ink",
    ]

    private func resource(_ name: String) throws -> Data {
        let bundle = Bundle(for: Self.self)
        if let url = bundle.url(forResource: name, withExtension: "json") { return try Data(contentsOf: url) }
        return try Data(contentsOf: WidgetTestPaths.ios.appendingPathComponent("Vendor/AtumDesign/\(name).json"))
    }

    private func expected(_ token: WidgetPalette.Token, scheme: ColorScheme, kit: AtumKit,
                          legacy: [String: Any]) throws -> RGBA {
        let role = try XCTUnwrap(roles[token])
        var color: RGBA
        if let kitRole = AtumKitLegacyRoles.kitRole(for: role) {
            let value = kit.rgba(kitRole, scheme: scheme)
            color = RGBA(red: value.red, green: value.green, blue: value.blue, alpha: value.alpha)
        } else {
            let table = try XCTUnwrap(legacy[scheme == .dark ? "dark" : "light"] as? [String: Any])
            let value = try XCTUnwrap(table[role] as? [String: Double], "phone-design.\(role)")
            color = RGBA(red: value["red"] ?? -1, green: value["green"] ?? -1, blue: value["blue"] ?? -1,
                         alpha: value["alpha"] ?? -1)
        }
        if token == .separator { color.alpha = scheme == .dark ? 0.12 : 0.08 }
        return color
    }

    private func generated(_ token: WidgetPalette.Token, scheme: ColorScheme) throws -> RGBA {
        let json = try WidgetTestPaths.json("Widgets/Assets.xcassets/WidgetColors/\(token.rawValue).colorset/Contents.json")
        let colors = try XCTUnwrap(json["colors"] as? [[String: Any]])
        let variant = try XCTUnwrap(colors.first { entry in
            let dark = (entry["appearances"] as? [[String: String]])?.contains { $0["value"] == "dark" } ?? false
            return dark == (scheme == .dark)
        })
        let components = try XCTUnwrap((variant["color"] as? [String: Any])?["components"] as? [String: String])
        func value(_ key: String) throws -> Double { try XCTUnwrap(components[key].flatMap(Double.init)) }
        return RGBA(red: try value("red"), green: try value("green"), blue: try value("blue"), alpha: try value("alpha"))
    }

    func testGeneratedColorSetsMatchTheEffectivePalette() throws {
        let kit = try AtumKit(data: resource("atum-kit-tokens"))
        let legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: resource("phone-design")) as? [String: Any])
        XCTAssertEqual(Set(roles.keys), Set(WidgetPalette.Token.allCases), "every token has a role")
        for token in WidgetPalette.Token.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let want = try expected(token, scheme: scheme, kit: kit, legacy: legacy)
                let have = try generated(token, scheme: scheme)
                XCTAssertTrue(want.matches(have), "\(token.rawValue) \(scheme): generated \(have), palette \(want)")
            }
        }
    }

    /// When the catalog is compiled into the test bundle, the runtime colour resolves to the same values.
    func testCompiledColorsResolveWhenAvailable() throws {
        let bundle = Bundle(for: Self.self)
        for token in WidgetPalette.Token.allCases {
            guard let color = UIColor(named: token.rawValue, in: bundle, compatibleWith: nil) else { continue }
            for (scheme, style) in [(ColorScheme.light, UIUserInterfaceStyle.light), (.dark, .dark)] {
                let resolved = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
                var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
                XCTAssertTrue(resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
                let have = RGBA(red: red, green: green, blue: blue, alpha: alpha)
                let want = try generated(token, scheme: scheme)
                XCTAssertTrue(want.matches(have), "\(token.rawValue) \(scheme): runtime \(have), asset \(want)")
            }
        }
    }

    func testPhosphorGlyphsExistInTheExtensionCatalog() {
        for glyph in WidgetGlyph.allCases {
            let folder = WidgetTestPaths.ios.appendingPathComponent("Widgets/Assets.xcassets/Phosphor/\(glyph.rawValue).symbolset")
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Contents.json").path),
                          glyph.rawValue)
        }
    }
}
