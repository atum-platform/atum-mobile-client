import CoreGraphics
import Foundation

public struct ResolvedLookLayer: Equatable, Sendable {
    public let variant: LookAssetVariant
    public let fit: LookLayer.Fit
    public let tilePixels: Int?
    public let position: LookLayer.Position
    public let opacity: Double

    init(layer: LookLayer, variant: LookAssetVariant) {
        self.variant = variant
        fit = layer.fit
        tilePixels = layer.tilePixels
        position = layer.position
        opacity = layer.opacity
    }
}

public struct ResolvedLookGround: Equatable, Sendable {
    public let tone: LookAppearance
    public let base: String
    public let ink: LookInkRamp
    public let layers: [ResolvedLookLayer]
}

public struct MaterializedLookGround: Sendable {
    public struct Layer: Sendable {
        public let placement: ResolvedLookLayer
        public let image: CGImage

        public init(placement: ResolvedLookLayer, image: CGImage) {
            self.placement = placement
            self.image = image
        }
    }

    public let tone: LookAppearance
    public let base: String
    public let ink: LookInkRamp
    public let layers: [Layer]

    init(tone: LookAppearance, base: String, ink: LookInkRamp, layers: [Layer]) {
        self.tone = tone
        self.base = base
        self.ink = ink
        self.layers = layers
    }

    /// Debug fixtures and tests draw their own layers; production grounds
    /// come only from `LookAssetStore.materialize`.
    public init(ground: ResolvedLookGround, images: [CGImage]) {
        tone = ground.tone
        base = ground.base
        ink = ground.ink
        layers = zip(ground.layers, images).map { Layer(placement: $0, image: $1) }
    }
}

public enum LookPhoneFont: Equatable, Sendable {
    case sans, serif

    init(_ font: LookFont) {
        switch font {
        case .systemSans, .beVietnamPro: self = .sans
        case .systemSerif, .literata: self = .serif
        }
    }
}

public struct LookBubbleCorners: Equatable, Sendable {
    /// Names shared with the phone's `AtumKit.Radius`. `full` is capped
    /// by the actual bubble size by the renderer.
    public enum Radius: String, Sendable { case zero, xs, sm, md, lg, xl, full }

    public let top: Radius
    public let bottomStart: Radius
    public let bottomEnd: Radius

    init(_ radius: LookRadius) {
        switch radius {
        case .none: top = .zero
        case .sm: top = .sm
        case .md: top = .md
        case .lg: top = .lg
        case .xl, .xlTailStart, .xlTailEnd: top = .xl
        case .pill: top = .full
        }
        bottomStart = radius == .xlTailStart ? .xs : top
        bottomEnd = radius == .xlTailEnd ? .xs : top
    }
}

public enum ResolvedLookBubbles: Equatable, Sendable {
    public struct Bubble: Equatable, Sendable {
        public let fill: String
        public let text: String
        public let border: String
        public let corners: LookBubbleCorners
    }

    /// Ordinary phone transcript tokens and shape.
    case standard
    /// Opaque Kit bubbleOwn/onBubbleOwn and sunk/ink in the ground's tone.
    case opaqueAtum(tone: LookAppearance)
    /// The app identity's opaque fills, shared text/border and per-side radii.
    case pack(owner: Bubble, app: Bubble)
}

public struct ResolvedConversationLook: Equatable, Sendable {
    public let selection: RoomLookSelection
    public let backgroundPack: LookPack?
    public let ground: ResolvedLookGround?
    public let accent: String?
    public let bubbles: ResolvedLookBubbles
    public let interfaceFont: LookPhoneFont
    public let bodyFont: LookPhoneFont
    /// The identity's composer colours (`chat.tokens.composer`, or
    /// `chat.tokens_dark.composer` in dark when declared), when declared.
    public var composer: LookChatTokens.Composer? = nil
    /// The identity's composer corner (`chat.tokens.radii.composer`, or the
    /// `tokens_dark` sibling in dark when declared).
    public var composerRadius: LookBubbleCorners.Radius? = nil
}

public struct ResolvedAppPanelLook: Equatable, Sendable {
    public let ground: ResolvedLookGround?
    public let accent: String?
    public let pageBase: String?
    public let pageTone: LookAppearance?
    /// spec/look-pack/v1.3: Atum's controls on each open page, per route.
    public var pages = ResolvedAppPageSurfaces(outer: .light, legacy: nil, appearance: nil)

    /// spec/look-pack/v1.3 Rendering 1: before a page is selected, the panel
    /// home (its bar, the app's name, the page capsules, the pushed native
    /// pages) goes straight to the app default. Nil keeps the legacy panel.
    public var home: ResolvedAppPanelHome? {
        pages.declaredTone(route: nil).map { ResolvedAppPanelHome(tone: $0, keepsArt: ground?.tone == $0) }
    }
}

/// The app panel's home under a declared default: Atum's controls in `tone`.
public struct ResolvedAppPanelHome: Equatable, Sendable {
    /// Light is dark Atum ink, dark is light ink.
    public let tone: LookAppearance
    /// The panel's art reads in `tone` and stays behind the home. Otherwise
    /// (no art, or art in the other tone) the panel stands on an opaque Atum
    /// ground in `tone`: its clear rows (the name, the capsules, the tiles)
    /// sit directly on the ground, so conflicting art would break contrast.
    public let keepsArt: Bool
}

/// An open app page under Atum's bar: the host behind the web content and
/// the tone of Atum's own controls on it (bar, progress, loading, errors).
public struct ResolvedAppPageSurface: Equatable, Sendable {
    /// The pack's page base, kept under any preference; nil paints Atum's
    /// own ground in `tone`.
    public let base: String?
    /// Light is dark Atum ink, dark is light ink.
    public let tone: LookAppearance
    /// The page base reads in the other tone, so the controls stand on an
    /// opaque Atum surface in `tone`.
    public var backsControls = false
}

/// Every route's page from one cached pack and the outer appearance, so a
/// first frame, a route switch, Back or an outer change resolves without a read.
public struct ResolvedAppPageSurfaces: Equatable, Sendable {
    /// Atum's appearance outside the panel (`automatic` follows it).
    public let outer: LookAppearance
    /// The undeclared page base and its own tone (legacy handling).
    public let legacy: ResolvedAppPageSurface?
    public let appearance: LookPanelAppearance?
    /// The panel ground's tone under the legacy rules (nil: no art).
    public var groundTone: LookAppearance? = nil

    /// The tone the web content keeps under the legacy rules: a v1.3
    /// preference never reaches it, nor the panel home's declared tone.
    public var contentTone: LookAppearance { legacy?.tone ?? groundTone ?? outer }

    /// The declared controls tone for the effective route (nil: legacy).
    public func declaredTone(route routeID: String?) -> LookAppearance? {
        switch appearance?.mode(route: routeID) {
        case .light: .light
        case .dark: .dark
        case .automatic: outer
        case nil: nil
        }
    }

    public func surface(route routeID: String?) -> ResolvedAppPageSurface? {
        guard let tone = declaredTone(route: routeID) else { return legacy }
        return ResolvedAppPageSurface(base: legacy?.base, tone: tone,
                                      backsControls: legacy.map { $0.tone != tone } ?? false)
    }
}

public struct LookPickerChoice: Equatable, Identifiable, Sendable {
    public enum Section: Equatable, Sendable { case atum, apps }

    public let pack: LookPack
    public let section: Section
    public let title: String
    public var id: String { pack.id }
    public var selection: RoomLookSelection { .pack(id) }

    public init(pack: LookPack, section: Section, title: String) {
        self.pack = pack
        self.section = section
        self.title = title
    }
}

public enum LookResolver {
    /// Desktop identity applies only to a joined, direct room with exactly
    /// this account and the catalog bot among the joined/invited members.
    public static func identityApp(in apps: [AppDescriptor], direct: Bool, joined: Bool,
                                   ownUserID: String, activeMemberIDs: Set<String>) -> AppDescriptor? {
        guard direct, joined, activeMemberIDs.count == 2, activeMemberIDs.contains(ownUserID) else {
            return nil
        }
        return apps.first { app in
            guard let bot = app.bot?.userID.rawValue else { return false }
            return bot != ownUserID && activeMemberIDs.contains(bot)
        }
    }

    public static func pickerChoices(gallery: [LookPack], appPacks: [(app: AppDescriptor, pack: LookPack)],
                                     locale: String, atumTitle: String) -> [LookPickerChoice] {
        let galleryChoices = gallery.map {
            LookPickerChoice(pack: $0, section: .atum,
                             title: $0.localizedName(locale: locale, fallback: atumTitle))
        }
        let appChoices = appPacks.map {
            LookPickerChoice(pack: $0.pack, section: .apps,
                             title: $0.app.name.localized(locale: locale, fallback: $0.app.app))
        }
        var seen = Set<String>()
        return (galleryChoices + appChoices).filter {
            $0.pack.chat?.background != nil && seen.insert($0.id).inserted
        }
    }

    public static func conversation(selection: RoomLookSelection, identity: LookPack?,
                                    available: [LookPack], appearance: LookAppearance) -> ResolvedConversationLook {
        let chosen: LookPack?
        switch selection {
        case .default: chosen = identity
        case .none: chosen = nil
        case .pack(let id): chosen = available.first { $0.id == id && $0.chat?.background != nil } ?? identity
        }
        let background = chosen.flatMap { $0.chat?.background == nil ? nil : $0 }
        let ground = background.flatMap { preview($0, appearance: appearance, use: .full) }
        let tokens = identity?.chat?.tokens(for: appearance)
        let bubbles: ResolvedLookBubbles
        if let tokens {
            let owner = ResolvedLookBubbles.Bubble(fill: tokens.colors.ownerBubble,
                text: tokens.colors.bubbleForeground, border: tokens.colors.border,
                corners: LookBubbleCorners(tokens.radii.ownerBubble))
            let app = ResolvedLookBubbles.Bubble(fill: tokens.colors.appBubble,
                text: tokens.colors.bubbleForeground, border: tokens.colors.border,
                corners: LookBubbleCorners(tokens.radii.appBubble))
            bubbles = .pack(owner: owner, app: app)
        } else if let ground {
            bubbles = .opaqueAtum(tone: ground.tone)
        } else {
            bubbles = .standard
        }
        return ResolvedConversationLook(selection: selection, backgroundPack: background, ground: ground,
            accent: identity?.accent?.value(for: appearance), bubbles: bubbles,
            interfaceFont: tokens.map { LookPhoneFont($0.fonts.ui) } ?? .sans,
            bodyFont: tokens.map { LookPhoneFont($0.fonts.body) } ?? .sans,
            composer: tokens?.composer,
            composerRadius: tokens.map { LookBubbleCorners($0.radii.composer).top })
    }

    public static func preview(_ pack: LookPack, appearance: LookAppearance,
                               use: LookAssetVariant.Use = .thumb) -> ResolvedLookGround? {
        guard let ground = pack.chat?.background?.value(for: appearance) else { return nil }
        let ink = pack.derived[appearance] ?? pack.derived[.light]
        return resolve(ground, ink: ink, use: use)
    }

    public static func appPanel(pack: LookPack?, appearance: LookAppearance) -> ResolvedAppPanelLook {
        let panel = pack?.panel
        let grounds = panel?.background ?? panel?.chrome
        let ramps = panel?.background != nil ? panel?.derived : panel?.chromeDerived
        let rampAppearance: LookAppearance = appearance == .dark && grounds?.dark != nil ? .dark : .light
        let ground = grounds.map { resolve($0.value(for: appearance), ink: ramps?[rampAppearance], use: .full) }
        let pageBase = panel?.pageBase?.value(for: appearance)
            ?? ground.flatMap { $0.tone == .light ? $0.base : nil }
        let legacy = pageBase.map { ResolvedAppPageSurface(base: $0, tone: tone($0)) }
        return ResolvedAppPanelLook(ground: ground, accent: pack?.accent?.value(for: appearance),
                                    pageBase: pageBase, pageTone: legacy?.tone,
                                    pages: ResolvedAppPageSurfaces(outer: appearance, legacy: legacy,
                                                                   appearance: pack?.panelAppearance,
                                                                   groundTone: ground?.tone))
    }

    private static func resolve(_ ground: LookGround, ink: LookInkRamp?,
                                use: LookAssetVariant.Use) -> ResolvedLookGround {
        let layers = ground.layers.compactMap { layer in
            layer.asset.preferredRaster(use: use).map { ResolvedLookLayer(layer: layer, variant: $0) }
        }
        return ResolvedLookGround(tone: ground.tone, base: ground.base,
            ink: ink ?? LookInkRamp(base: ground.base, tone: ground.tone),
            layers: layers.count == ground.layers.count ? layers : [])
    }

    private static func tone(_ color: String) -> LookAppearance {
        let channels = color.dropFirst()
        let linear = [0, 2, 4].map { offset in
            let raw = UInt8(channels.dropFirst(offset).prefix(2), radix: 16) ?? 0
            let value = Double(raw) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        return (luminance + 0.05) / 0.05 >= 1.05 / (luminance + 0.05) ? .light : .dark
    }
}
