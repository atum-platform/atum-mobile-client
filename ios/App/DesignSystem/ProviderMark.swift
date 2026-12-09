import AtumNativeAPI
import SwiftUI
import UIKit

/// A provider's real mark, as the desktop picker draws it
/// (atum-desktop `src/matrix/model-picker-provider-mark.tsx`, #119): the same
/// bundled artwork (`Assets.xcassets/ProviderMarks`, attributed in
/// `Resources/ThirdPartyNotices/ProviderMarks-NOTICE.txt`), the same matching
/// on the provider's id and label, and the same colours. Monochrome marks
/// follow the theme's ink; Claude, Gemini, DeepSeek, MiniMax and Qwen keep
/// their identifying colour; Antigravity is a full-colour image. Atum wears
/// its real logo, the desktop's inset `BrandMark` (`PickerRouteMark`,
/// `model-picker-list.tsx`): the eclipse at 64% on the dark brand tile, in
/// light and dark alike. A provider with no bundled mark falls back to its
/// initial in the shared squircle, as the desktop's `BrandTile` does. A
/// signed-out connection keeps its full-strength mark (desktop round 2).
struct ProviderMark: View {
    enum Art: Equatable {
        case atum
        /// A template asset tinted with `color`, or with the theme's ink when nil.
        case template(asset: String, color: Color?)
        /// A full-colour image drawn as it is.
        case image(asset: String)
        case monogram(String)
    }

    let design: LiveDesign
    let art: Art
    var size: CGFloat = 16

    @ScaledMetric(relativeTo: .body) private var scale = 1.0
    @Environment(\.colorScheme) private var scheme

    init(design: LiveDesign, provider: String, label: String, size: CGFloat = 16) {
        self.design = design
        art = Self.art(provider: provider, label: label)
        self.size = size
    }

    init(design: LiveDesign, art: Art, size: CGFloat = 16) {
        self.design = design
        self.art = art
        self.size = size
    }

    /// Marks grow with the text so a row's mark keeps its place beside the
    /// name, to twice its size at the largest accessibility sizes.
    private var side: CGFloat { (size * min(scale, 2)).rounded() }

    var body: some View {
        Group {
            switch art {
            case .atum:
                AtumBrandTile(design: design, side: side)
            case let .template(asset, color):
                Image(asset)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(color ?? AtumVisualSystem(design: design).color(.ink, scheme: scheme))
                    .frame(width: side, height: side)
            case let .image(asset):
                Image(asset)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: side, height: side)
            case let .monogram(name):
                // AtumAvatar scales itself; give it the base size.
                AtumAvatar(kind: .app, name: name, size: size)
                    .atumDesign(design)
            }
        }
        // One lead column for every kind of mark, so names line up in a list
        // even where AtumAvatar caps its own growth below `side`.
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    /// Desktop `PROVIDER_ICONS`, first match wins, over "id label" in lower case.
    /// Only the marks the desktop bundles as files are shipped; its
    /// package-drawn marks (Google, OpenRouter, Mistral, Ollama, Hugging Face,
    /// NVIDIA, GitHub, Meta) are not in this app, so those fall back to the
    /// initial (see docs/ports/w4-r-picker-visuals.md).
    static func art(provider: String, label: String) -> Art {
        let identity = (provider + " " + label).lowercased()
        if provider == "atum" { return .atum }
        for (matches, art) in table where matches.contains(where: { identity.contains($0) }) {
            return art
        }
        return .monogram(label.isEmpty ? provider : label)
    }

    /// A picker row's mark (desktop `PickerRouteMark`): Atum's logo tile for
    /// Atum's line-up, else the connection's provider, matched over its id and
    /// the row's connection label. The list and the composer chip both draw a
    /// row's mark through here, so the chip never names a connection by
    /// anything the row does not.
    static func art(source: ManagedModelDestinationSource, connectionLabel: String?) -> Art {
        switch source {
        case .atum: .atum
        case .chatGPTPlan: art(provider: "openai", label: connectionLabel ?? "ChatGPT")
        case .opencodeGo: art(provider: "opencode", label: connectionLabel ?? "OpenCode Go")
        case let .ownKey(provider): art(provider: provider, label: connectionLabel ?? provider)
        }
    }

    static func art(for row: PhoneModelPickerProjection.Row) -> Art {
        art(source: row.source, connectionLabel: row.connectionLabel)
    }

    private static let table: [([String], Art)] = [
        (["openai-codex", "openai-api", "chatgpt", "codex", "openai"], .template(asset: "provider.openai", color: nil)),
        (["antigravity"], .image(asset: "provider.antigravity")),
        (["anthropic", "claude"], .template(asset: "provider.claude", color: hex(0xD97757))),
        (["deepseek"], .template(asset: "provider.deepseek", color: hex(0x5786FE))),
        (["opencode"], .template(asset: "provider.opencode", color: nil)),
        (["gemini"], .template(asset: "provider.gemini", color: hex(0x8E75B2))),
        (["xai", "grok"], .template(asset: "provider.grok", color: nil)),
        (["minimax"], .template(asset: "provider.minimax", color: hex(0xE73562))),
        (["qwen"], .template(asset: "provider.qwen", color: hex(0x6950EF))),
    ]

    private static func hex(_ value: UInt32) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
              blue: Double(value & 255) / 255, opacity: 1)
    }
}

/// Atum's real logo on its dark tile: the mark (`marks/eclipse.json`, the
/// same file as the desktop's `atum-mark.svg`) on the brand's own `#141311`
/// (`--atum-brand-tile`), which stays dark in light mode too. The one place
/// the phone draws the logo at mark and avatar sizes, using the compiled export.
///
/// - `.pickerMark`: the desktop's inset `BrandMark`
///   (`components/brand-mark.tsx`, `PickerRouteMark` in
///   `model-picker-list.tsx`): the mark at 64%, a 0.5 pt inset hairline of
///   `line-2` (the desktop's `--atum-line-strong`), and the picker's 0.25rem
///   corner on a 16 px mark, kept in proportion as it grows.
/// - `.avatar` / `.avatarInset`: the main assistant's face, the desktop's
///   `AtumAssistantAvatar` with `brand` (`app/atum/assistant-avatar.tsx`): a
///   circle (`.atum-avatar`, `--atum-r-avatar: 9999px`) with no hairline
///   (`.atum-avatar` sets `box-shadow: none`), the mark at 70%, or 64% when
///   `inset` (only the chat list's rows, `roster-conversations.tsx`). The owner
///   chose the real logo there on 2026-10-31: "a redrawn crescent read as a
///   moon".
struct AtumBrandTile: View {
    enum Cut: Equatable {
        case pickerMark
        case avatar
        case avatarInset
    }

    let design: LiveDesign
    let side: CGFloat
    var cut: Cut = .pickerMark

    @Environment(\.colorScheme) private var scheme

    static let tile = Color(.sRGB, red: 0x14 / 255, green: 0x13 / 255, blue: 0x11 / 255, opacity: 1)
    /// The picker mark's (and the inset avatar's) mark over the side.
    static let markScale: CGFloat = 0.64
    static let cornerScale: CGFloat = 4.0 / 16

    /// The mark's side over the tile's for each cut (desktop `size-[64%]` /
    /// `size-[70%]`).
    static func markScale(for cut: Cut) -> CGFloat {
        cut == .avatar ? 0.70 : markScale
    }

    /// The tile's corner: the picker's 4 pt on 16, or a full circle for a face.
    static func cornerRadius(for cut: Cut, side: CGFloat) -> CGFloat {
        cut == .pickerMark ? side * cornerScale : side / 2
    }

    /// Only the picker mark draws the hairline; a face has none on desktop.
    static func hasHairline(_ cut: Cut) -> Bool { cut == .pickerMark }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius(for: cut, side: side))
        let mark = side * Self.markScale(for: cut)
        ZStack {
            shape.fill(Self.tile)
            LiveEclipseMark()
                .frame(width: mark, height: mark)
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay {
            if Self.hasHairline(cut) {
                shape.strokeBorder(design.kit.color(.line2, scheme: scheme), lineWidth: 0.5)
            }
        }
    }
}

/// The voice capture hero in the bottom bar (REQ-HERO-ATUM-MARK-GLASS-01):
/// the real Eclipse mark (`AtumEclipseMark`, never a redrawn crescent) set in
/// an obsidian glass medallion on the brand tile, pre-drawn so the system bar
/// keeps its own Liquid Glass, press lens and hide-on-push around it.
///
/// - Light: the dark tile reads as a jewel on the bright glass. Obsidian depth
///   (lit from the top left), a faint specular dome over the mark, a lit top
///   rim and a soft contact shadow give it depth instead of a flat disc.
/// - Dark: the same core, slightly smaller, inside a soft ivory corona, the
///   mark's own halo, plus a brighter rim, so it glows on the dark glass
///   instead of sinking into it.
/// - Solid (Reduce Transparency or Increased Contrast): a flat opaque tile with
///   no glow, sheen or shadow. Dark adds a solid ivory ring so the edge holds
///   on the opaque dark bar.
///
/// The colours are the mark's own two (`tile`, `markIvory`), so the medallion
/// reads as the logo at every size. The drawing is plain Core Graphics.
extension AtumBrandTile {
    /// The mark's ivory (`eclipse.svg`'s `#EFEEEA`: the crescent, spark and halo).
    static let markIvory = Color(.sRGB, red: 0xEF / 255, green: 0xEE / 255, blue: 0xEA / 255, opacity: 1)
    /// The mark over the medallion's body diameter: larger than the avatar's
    /// 70% because the hero is the bar's one brand moment. The spark still
    /// clears the rim (it reaches 29.5 of the mark's 32 radius, 79% of the body).
    static let heroMarkScale: CGFloat = 0.86

    /// The hero image, `side` × `side` points, rendered at the screen scale
    /// with original rendering, so the bar never tints it as a selected or
    /// unselected tab. Returns `nil` when `AtumEclipseMark` cannot be loaded
    /// so callers can fall back cleanly instead of drawing a blank medallion.
    static func heroMedallion(
        side: CGFloat,
        dark: Bool,
        solid: Bool,
        scale: CGFloat? = nil,
        markImage: UIImage? = UIImage(named: "AtumEclipseMark")
    ) -> UIImage? {
        guard let mark = markImage else { return nil }
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        if let scale { format.scale = scale }
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            drawHeroMedallion(in: context.cgContext, side: side, dark: dark, solid: solid,
                              tile: UIColor(tile).cgColor, ivory: UIColor(markIvory).cgColor) { rect in
                mark.draw(in: rect)
            }
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    private struct HeroMedallionKey: Hashable {
        let side: CGFloat
        let dark: Bool
        let solid: Bool
        let scale: CGFloat
    }

    /// At most a handful: one per appearance the bar has been drawn in.
    @MainActor private static var heroMedallions: [HeroMedallionKey: UIImage] = [:]

    /// `heroMedallion`, drawn once per appearance (S2a). The tab bar asks on
    /// every shell pass; the same instance also tells UIKit the item's image
    /// did not change. A missing mark is not remembered.
    @MainActor
    static func cachedHeroMedallion(
        side: CGFloat,
        dark: Bool,
        solid: Bool,
        scale: CGFloat,
        markImage: @autoclosure () -> UIImage? = UIImage(named: "AtumEclipseMark")
    ) -> UIImage? {
        let key = HeroMedallionKey(side: side, dark: dark, solid: solid, scale: scale)
        if let cached = heroMedallions[key] { return cached }
        let drawn = heroMedallion(side: side, dark: dark, solid: solid, scale: scale, markImage: markImage())
        heroMedallions[key] = drawn
        return drawn
    }

    /// The body's radius: the light medallion leaves room for its shadow, the
    /// dark one for its corona, the solid one for its 1 pt ring.
    static func heroBodyRadius(side: CGFloat, dark: Bool, solid: Bool) -> CGFloat {
        let radius = side / 2
        if solid { return radius - 1 }
        return dark ? radius - side * 0.07 : radius - side * 0.055
    }

    /// Draws the medallion into a `side` × `side` context with a top-left
    /// origin. `drawMark` draws the Eclipse mark into the rect it's given.
    static func drawHeroMedallion(in ctx: CGContext, side: CGFloat, dark: Bool, solid: Bool,
                                  tile: CGColor, ivory: CGColor, drawMark: (CGRect) -> Void) {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let centre = CGPoint(x: side / 2, y: side / 2)
        let body = heroBodyRadius(side: side, dark: dark, solid: solid)
        let bodyRect = CGRect(x: centre.x - body, y: centre.y - body, width: body * 2, height: body * 2)
        let tileRGB = rgb(tile)
        let ivoryRGB = rgb(ivory)
        func color(_ c: [CGFloat], _ alpha: CGFloat) -> CGColor {
            CGColor(colorSpace: space, components: [c[0], c[1], c[2], alpha]) ?? tile
        }
        func gradient(_ stops: [(CGColor, CGFloat)]) -> CGGradient? {
            CGGradient(colorsSpace: space, colors: stops.map(\.0) as CFArray, locations: stops.map(\.1))
        }
        let lit = mix(tileRGB, ivoryRGB, dark ? 0.16 : 0.12)
        let deep = mix(tileRGB, [0, 0, 0], 0.45)

        // Corona (dark, translucent): the mark's halo, from the body's edge out.
        if dark, !solid, let corona = gradient([(color(ivoryRGB, 0.34), 0), (color(ivoryRGB, 0.10), 0.45),
                                                (color(ivoryRGB, 0), 1)]) {
            ctx.drawRadialGradient(corona, startCenter: centre, startRadius: body - 0.5,
                                   endCenter: centre, endRadius: side / 2, options: [])
        }

        // Body, with a soft contact shadow on light glass.
        ctx.saveGState()
        if !dark, !solid {
            ctx.setShadow(offset: CGSize(width: 0, height: side * 0.02), blur: side * 0.07,
                          color: color([0, 0, 0], 0.32))
        }
        ctx.setFillColor(tile)
        ctx.fillEllipse(in: bodyRect)
        ctx.restoreGState()

        if !solid {
            ctx.saveGState()
            ctx.addEllipse(in: bodyRect)
            ctx.clip()
            // Obsidian depth: lit from the top left, deep at the lower edge.
            if let depth = gradient([(color(lit, 1), 0), (tile, 0.55), (color(deep, 1), 1)]) {
                let light = CGPoint(x: centre.x - body * 0.35, y: centre.y - body * 0.45)
                ctx.drawRadialGradient(depth, startCenter: light, startRadius: 0,
                                       endCenter: centre, endRadius: body, options: [.drawsAfterEndLocation])
            }
            ctx.restoreGState()
        }

        // The real mark.
        let markSide = body * 2 * heroMarkScale
        drawMark(CGRect(x: centre.x - markSide / 2, y: centre.y - markSide / 2, width: markSide, height: markSide))

        // Specular dome: one faint sheen over the upper half, mark included,
        // so the whole medallion reads as glass.
        if !solid {
            ctx.saveGState()
            ctx.addEllipse(in: bodyRect)
            ctx.clip()
            if let sheen = gradient([(color(ivoryRGB, dark ? 0.1 : 0.13), 0), (color(ivoryRGB, 0.03), 0.42),
                                     (color(ivoryRGB, 0), 0.6)]) {
                ctx.drawLinearGradient(sheen, start: CGPoint(x: centre.x, y: bodyRect.minY),
                                       end: CGPoint(x: centre.x, y: bodyRect.maxY), options: [])
            }
            ctx.restoreGState()
        }

        // Rim: a lit hairline, bright at the top and fading round the bottom.
        if solid {
            if dark {
                ctx.setStrokeColor(ivory)
                ctx.setLineWidth(1)
                ctx.strokeEllipse(in: bodyRect.insetBy(dx: 0.5, dy: 0.5))
            }
            return
        }
        let width: CGFloat = dark ? 0.75 : 0.6
        ctx.saveGState()
        ctx.setLineWidth(width)
        ctx.addEllipse(in: bodyRect.insetBy(dx: width / 2, dy: width / 2))
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        if let rim = gradient([(color(ivoryRGB, dark ? 0.8 : 0.62), 0), (color(ivoryRGB, dark ? 0.22 : 0.1), 0.6),
                               (color(ivoryRGB, dark ? 0.34 : 0.2), 1)]) {
            ctx.drawLinearGradient(rim, start: CGPoint(x: centre.x, y: bodyRect.minY),
                                   end: CGPoint(x: centre.x, y: bodyRect.maxY), options: [])
        }
        ctx.restoreGState()
    }

    private static func rgb(_ color: CGColor) -> [CGFloat] {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let c = color.converted(to: space, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
        return c.count >= 3 ? Array(c.prefix(3)) : [c[0], c[0], c[0]]
    }

    private static func mix(_ a: [CGFloat], _ b: [CGFloat], _ t: CGFloat) -> [CGFloat] {
        zip(a, b).map { $0 + ($1 - $0) * t }
    }
}
