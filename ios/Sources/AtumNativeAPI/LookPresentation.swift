import AtumChat
import CoreGraphics
import Foundation

// W4-AH2: the pure part of the look pack UI. The views in
// `ios/App/Chat/Views/ChatLookViews.swift` draw what these values decide.

/// One tile of the background picker (desktop `look/look-picker.tsx` `LookChoice`).
public struct LookPickerTile: Equatable, Identifiable, Sendable {
    public enum Section: Hashable, Sendable { case `default`, atum, apps }

    /// Desktop's `data-look-choice`: `default`, `atum:<pack>` or `app:<pack>`.
    public let id: String
    public let section: Section
    public let title: String
    public let selection: RoomLookSelection
    /// The pack the thumbnail previews; nil draws the plain Atum ground.
    public let pack: LookPack?

    public init(id: String, section: Section, title: String, selection: RoomLookSelection, pack: LookPack?) {
        self.id = id
        self.section = section
        self.title = title
        self.selection = selection
        self.pack = pack
    }
}

public enum LookPickerLayout {
    /// Default first, then the gallery and app choices in the engine's order
    /// (`LookResolver.pickerChoices`). The Default tile previews what Default
    /// shows in this room: the identity pack's background, or none.
    public static func tiles(defaultTitle: String, defaultPack: LookPack?,
                             choices: [LookPickerChoice]) -> [LookPickerTile] {
        let first = LookPickerTile(id: "default", section: .default, title: defaultTitle,
                                   selection: .default, pack: defaultPack)
        return [first] + choices.map { choice in
            switch choice.section {
            case .atum:
                LookPickerTile(id: "atum:" + choice.id, section: .atum, title: choice.title,
                               selection: choice.selection, pack: choice.pack)
            case .apps:
                LookPickerTile(id: "app:" + choice.id, section: .apps, title: choice.title,
                               selection: choice.selection, pack: choice.pack)
            }
        }
    }

    /// Desktop `selected()`: the same kind, and for a pack the same pack ID.
    /// A frozen `.none` selection marks no tile.
    public static func isSelected(_ tile: LookPickerTile, current: RoomLookSelection) -> Bool {
        tile.selection == current
    }

    /// The sections that have tiles, in the picker's order.
    public static func sections(_ tiles: [LookPickerTile]) -> [LookPickerTile.Section] {
        [.default, .atum, .apps].filter { section in tiles.contains { $0.section == section } }
    }
}

/// The picker's save and the chat's preview while it saves.
///
/// Desktop `look-picker.tsx` `apply` shows the choice at once, sends it, and
/// on a failure shows the previous choice again with the save-failed band.
/// `app.tsx` keeps the preview until the room's account data equals it or
/// the room changes; the sync echo is authoritative.
public struct LookSelectionSession: Equatable, Sendable {
    public private(set) var preview: RoomLookSelection?
    public private(set) var pending = false
    public private(set) var failed = false
    /// A save went through but its value was not confirmed: the next sync
    /// change is authoritative, whatever it says (review r1).
    public private(set) var awaitingEcho = false
    /// Bumped by every save, so a late bound never ends a newer one.
    public private(set) var save: UInt64 = 0

    public init() {}

    /// What the chat shows now.
    public func effective(current: RoomLookSelection) -> RoomLookSelection { preview ?? current }

    /// Starts a save; false (and nothing changes) while one is pending or
    /// when the choice is already shown.
    public mutating func begin(_ selection: RoomLookSelection, current: RoomLookSelection) -> Bool {
        let shown = effective(current: current)
        guard !pending, selection != shown else { return false }
        pending = true
        failed = false
        awaitingEcho = false
        save &+= 1
        preview = selection
        previous = shown
        return true
    }

    /// The save answered. A refusal shows the previous choice again. A save
    /// whose value was `confirmed` by an authoritative read ends the preview:
    /// `current` is then the room's value, even when another device wrote
    /// over ours. An unconfirmed save waits for the next sync change.
    public mutating func finish(saved: Bool, current: RoomLookSelection, confirmed: Bool = false) {
        pending = false
        if !saved {
            preview = previous
            failed = true
        } else if confirmed {
            preview = nil
        } else {
            awaitingEcho = true
            echoBaseline = current
        }
        previous = nil
        observe(current: current)
    }

    /// The room's selection as sync reports it: a preview it now equals is
    /// done; while an unconfirmed save waits, any change is authoritative (a
    /// desktop write that lands before our echo is seen must not stay hidden).
    public mutating func observe(current: RoomLookSelection) {
        guard !pending else { return }
        if preview == current || (awaitingEcho && current != echoBaseline) {
            preview = nil
            awaitingEcho = false
            echoBaseline = nil
        }
    }

    /// An unconfirmed save's bound passed with no sync change: the room's
    /// own selection shows again. A newer save is left alone.
    public mutating func echoExpired(save: UInt64) {
        guard !pending, awaitingEcho, save == self.save else { return }
        preview = nil
        awaitingEcho = false
        echoBaseline = nil
    }

    /// The picker closed: its failure band goes with it (desktop `onOpenChange`).
    public mutating func dismissed() { failed = false }

    /// Another room or account: nothing carries over.
    public mutating func reset() {
        // The save count carries over, so a bound from the old room never
        // ends a save made in the new one.
        let save = self.save
        self = LookSelectionSession()
        self.save = save
    }

    private var previous: RoomLookSelection?
    private var echoBaseline: RoomLookSelection?
}

/// Where one decoded layer draws in a viewport, the way the desktop's CSS
/// `background-size` / `background-position` / `background-repeat` place it
/// (`resolve-look.ts` `groundStyle`). Sizes are in points; a CSS pixel is a point.
public enum LookLayerGeometry {
    /// The fractional anchor of `position` (CSS `center`, `center top`,
    /// `center bottom`, `left center`, `right center`).
    public static func anchor(_ position: LookLayer.Position) -> CGPoint {
        switch position {
        case .center: CGPoint(x: 0.5, y: 0.5)
        case .top: CGPoint(x: 0.5, y: 0)
        case .bottom: CGPoint(x: 0.5, y: 1)
        case .start: CGPoint(x: 0, y: 0.5)
        case .end: CGPoint(x: 1, y: 0.5)
        }
    }

    /// The one rectangle a `cover` or `contain` layer fills, or the first
    /// tile's rectangle for `tile` (the others repeat from it).
    public static func frame(fit: LookLayer.Fit, tilePoints: CGFloat?, position: LookLayer.Position,
                             imageSize: CGSize, in viewport: CGSize) -> CGRect {
        let size: CGSize
        switch fit {
        case .cover, .contain:
            guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
            let x = viewport.width / imageSize.width
            let y = viewport.height / imageSize.height
            let scale = fit == .cover ? max(x, y) : min(x, y)
            size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        case .tile:
            let side = max(1, tilePoints ?? 1)
            size = CGSize(width: side, height: side)
        }
        let anchor = anchor(position)
        var origin = CGPoint(x: (viewport.width - size.width) * anchor.x,
                             y: (viewport.height - size.height) * anchor.y)
        if fit == .tile {
            // The repeat starts from the anchored tile, so step back to the
            // first tile at or before the top-leading corner.
            origin.x -= (origin.x / size.width).rounded(.up) * size.width
            origin.y -= (origin.y / size.height).rounded(.up) * size.height
        }
        return CGRect(origin: origin, size: size)
    }

    /// Every tile rectangle covering the viewport.
    public static func tiles(first: CGRect, in viewport: CGSize, limit: Int = 4_096) -> [CGRect] {
        guard first.width >= 1, first.height >= 1 else { return [] }
        var result: [CGRect] = []
        var y = first.minY
        while y < viewport.height, result.count < limit {
            var x = first.minX
            while x < viewport.width, result.count < limit {
                result.append(CGRect(x: x, y: y, width: first.width, height: first.height))
                x += first.width
            }
            y += first.height
        }
        return result
    }

    /// The layer's drawn opacity: Increase Contrast halves it (desktop
    /// `prefers-contrast: more`), Reduce Transparency removes the art and
    /// keeps the base (`prefers-reduced-transparency: reduce`).
    public static func opacity(_ declared: Double, increasedContrast: Bool, reduceTransparency: Bool) -> Double {
        if reduceTransparency { return 0 }
        let value = min(1, max(0, declared))
        return increasedContrast ? value * 0.5 : value
    }
}

/// A validated `#RRGGBB` or `#RRGGBBAA` look colour as sRGB components.
public struct LookColorComponents: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public init?(hex: String) {
        guard hex.first == "#", hex.count == 7 || hex.count == 9 else { return nil }
        let digits = hex.dropFirst()
        var values: [Double] = []
        var index = digits.startIndex
        while index < digits.endIndex {
            let next = digits.index(index, offsetBy: 2)
            guard let byte = UInt8(digits[index..<next], radix: 16) else { return nil }
            values.append(Double(byte) / 255)
            index = next
        }
        red = values[0]
        green = values[1]
        blue = values[2]
        alpha = values.count == 4 ? values[3] : 1
    }

    /// WCAG relative luminance of the opaque colour.
    public var luminance: Double {
        let linear = [red, green, blue].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    /// Light when black ink out-contrasts white on it (desktop `hexTone`).
    public var tone: LookAppearance {
        (luminance + 0.05) / 0.05 >= 1.05 / (luminance + 0.05) ? .light : .dark
    }

    /// The WCAG contrast ratio between two opaque colours.
    public static func contrast(_ a: Self, _ b: Self) -> Double {
        let (high, low) = a.luminance >= b.luminance ? (a.luminance, b.luminance) : (b.luminance, a.luminance)
        return (high + 0.05) / (low + 0.05)
    }
}

/// Secondary ink on a look pack bubble: the corner time and the quote
/// (review r1). Publication only proves the declared `bubble_foreground`
/// reads on each fill at full strength (4.5:1, platform `look-pack.ts`
/// `validateTokenContrast`). Dimmed, it can fall below: black on `#777777`
/// is 4.69:1, but at the own corner time's 0.66 it is about 3.3:1. So each
/// side's fill is measured with the foreground composited at the dimmed
/// strength, and the foreground is drawn at full strength whenever dimming
/// would fall below 4.5:1.
public enum LookSecondaryInk {
    public static let minimumContrast = 4.5

    /// The opacity to draw `foreground` at over `fill`: `dimmed` when the
    /// composited ink still reaches 4.5:1, else 1 (the declared strength).
    /// Colours that do not parse keep `dimmed`, as the views draw them.
    public static func opacity(foreground: String, fill: String, dimmed: Double) -> Double {
        guard let ink = LookColorComponents(hex: foreground),
              let ground = LookColorComponents(hex: fill) else { return dimmed }
        return contrast(ink, at: dimmed, over: ground) >= minimumContrast ? dimmed : 1
    }

    /// The WCAG ratio of `ink` composited at `opacity` over the opaque
    /// `fill`, against that fill. Blending is in sRGB, as CSS composites.
    public static func contrast(_ ink: LookColorComponents, at opacity: Double,
                                over fill: LookColorComponents) -> Double {
        let alpha = max(0, min(1, opacity * ink.alpha))
        func mix(_ a: Double, _ b: Double) -> Double { a * alpha + b * (1 - alpha) }
        let blended = LookColorComponents(red: mix(ink.red, fill.red), green: mix(ink.green, fill.green),
                                          blue: mix(ink.blue, fill.blue))
        let opaqueFill = LookColorComponents(red: fill.red, green: fill.green, blue: fill.blue)
        return LookColorComponents.contrast(blended, opaqueFill)
    }
}

extension LookColorComponents {
    /// An opaque colour from sRGB components in 0...1.
    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        alpha = 1
    }
}

/// The ink for words and controls drawn straight on a chat's look ground:
/// the chat's title and bar controls over the ground, and the column's own
/// text and link tint outside any bubble. In order:
///
/// 1. the app's declared `chat.tokens.colors.foreground`, when it reads at
///    4.5:1 on both the ground's base and its ramp's `worst` region (the
///    app's own ground, or any chosen ground it happens to suit);
/// 2. the shown ground's derived `ink` (STYLE §3a: text on the ground takes
///    the pack's derived ramp), when it reads the same way;
/// 3. the plain ink for the ground's tone.
///
/// Nil without a look ground: the chat keeps Atum's own ink.
public enum LookGroundInk {
    public static func resolve(_ look: ResolvedConversationLook) -> String? {
        guard let ground = look.ground else { return nil }
        if let declared = look.foreground, reads(declared, on: ground) { return declared }
        if reads(ground.ink.ink, on: ground) { return ground.ink.ink }
        return LookInkRamp(base: ground.base, tone: ground.tone).ink
    }

    /// Whether `ink` (alpha composited) keeps 4.5:1 on the ground's base and
    /// on its ramp's worst region. A colour that does not parse never reads.
    public static func reads(_ ink: String, on ground: ResolvedLookGround) -> Bool {
        guard let color = LookColorComponents(hex: ink) else { return false }
        return [ground.base, ground.ink.worst].allSatisfy { under in
            guard let fill = LookColorComponents(hex: under) else { return false }
            return LookSecondaryInk.contrast(color, at: 1, over: fill) >= LookSecondaryInk.minimumContrast
        }
    }
}

/// A look pack's accent as a button fill with the ink that reads on it
/// (review r1): the app accent policy (`AppBrand.resolve`), so fill and
/// foreground are chosen together. An accent only stands when the fixed
/// dark label meets 4.5:1 on it (Moon's `#D8612F` gives 4.55:1, where white
/// gave 3.70:1); otherwise nil and the Kit primary draws. Pressed, the fill
/// moves away from the label (towards white under the dark label), so the
/// pressed state only gains contrast.
public struct LookAccentFill: Equatable, Sendable {
    public let fill: String
    public let ink: String
    public let pressedFill: String

    /// How far a press moves the fill (desktop's 12 % press mix).
    public static let pressMix = 0.12

    public init?(accentHex: String?) {
        guard case let .accent(fill, label) = AppBrand.resolve(accentHex: accentHex).buttonFill,
              let fillColor = LookColorComponents(hex: fill),
              let labelColor = LookColorComponents(hex: label) else { return nil }
        self.fill = fill
        ink = label
        // A dark label (the policy's) presses towards white, a light one towards black.
        let toward = labelColor.tone == .dark ? 1.0 : 0.0
        func mix(_ value: Double) -> Double { value * (1 - Self.pressMix) + toward * Self.pressMix }
        pressedFill = LookColorComponents(red: mix(fillColor.red), green: mix(fillColor.green),
                                          blue: mix(fillColor.blue)).hex
    }
}

extension LookColorComponents {
    /// `#RRGGBB` of the opaque colour.
    public var hex: String {
        "#" + [red, green, blue].map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
    }
}

/// An app chat's composer chip (Bot API 1.3
/// `atum.chat-chips/1`) on a look's ground takes every colour from the look.
/// The table is Platform's, shared with Desktop,
/// so both clients match. App-agnostic: only the resolved look is read.
///
/// | tone | fill | label, icon, × | border | corner |
/// |---|---|---|---|---|
/// | neutral | `composer.fill` | `composer.ink` | none | `radii.composer` |
/// | subtle | none | derived `ink_soft` | derived `line` | capsule |
/// | accent | pack `accent` | black or white, the higher contrast on the fill | none | capsule |
/// | any, with no `chat.tokens.composer` | none | derived `ink` (`ink_soft` for subtle) | derived `line` | capsule |
///
/// An accent tone on a look with no accent takes the neutral row. Nothing is
/// substituted when a pair misses AA: `textContrast(on:)` measures it so
/// tests (and Platform) see the exact ratio.
public struct LookChipColors: Equatable, Sendable {
    /// Nil draws no fill.
    public let fill: String?
    /// The label, the icon and the dismiss ×.
    public let ink: String
    /// Nil draws no border.
    public let border: String?
    /// Nil keeps the capsule.
    public let corner: LookBubbleCorners.Radius?

    public init(fill: String?, ink: String, border: String?, corner: LookBubbleCorners.Radius? = nil) {
        self.fill = fill
        self.ink = ink
        self.border = border
        self.corner = corner
    }

    /// The accent label: the higher-contrast end of black and white.
    static let black = "#000000"
    static let white = "#FFFFFF"

    /// The chip's colours on `look`; nil when the chat has no look ground,
    /// and the Kit chip draws exactly as before.
    public static func resolve(_ tone: AppBotChatChipTone, look: ResolvedConversationLook) -> LookChipColors? {
        guard let ground = look.ground else { return nil }
        let ramp = ground.ink
        guard let composer = look.composer else {
            return LookChipColors(fill: nil, ink: tone == .subtle ? ramp.inkSoft : ramp.ink, border: ramp.line)
        }
        // A pill under 3:1 against the ground would vanish as a shape: it
        // takes the derived hairline, as does a colour that cannot be
        // measured (same rules on Desktop).
        let vanishes = LookColorComponents(hex: composer.fill).flatMap { fill in
            LookColorComponents(hex: ground.base).map { LookColorComponents.contrast(fill, $0) < 3 }
        } ?? true
        // Every tone takes the composer corner when composer tokens exist.
        let corner = look.composerRadius
        let neutral = LookChipColors(fill: composer.fill, ink: composer.ink,
                                     border: vanishes ? ramp.line : nil, corner: corner)
        switch tone {
        case .neutral:
            return neutral
        case .subtle:
            return LookChipColors(fill: nil, ink: ramp.inkSoft, border: ramp.line, corner: corner)
        case .accent:
            guard let accent = look.accent, let fill = LookColorComponents(hex: accent),
                  let black = LookColorComponents(hex: black),
                  let white = LookColorComponents(hex: white) else { return neutral }
            let ink = LookColorComponents.contrast(black, fill) >= LookColorComponents.contrast(white, fill)
                ? Self.black : Self.white
            return LookChipColors(fill: accent, ink: ink, border: nil, corner: corner)
        }
    }

    /// WCAG ratio of the label against what is under it: the chip's fill,
    /// or `ground` (a look hex, usually the ground's base or its ramp's
    /// `worst`) when there is no fill. Alpha is composited over `ground`.
    public func textContrast(on ground: String) -> Double {
        guard let base = LookColorComponents(hex: ground) else { return 0 }
        func flat(_ hex: String) -> LookColorComponents? {
            guard let color = LookColorComponents(hex: hex) else { return nil }
            func mix(_ x: Double, _ y: Double) -> Double { x * color.alpha + y * (1 - color.alpha) }
            return LookColorComponents(red: mix(color.red, base.red), green: mix(color.green, base.green),
                                       blue: mix(color.blue, base.blue))
        }
        guard let under = flat(fill ?? ground), let label = LookColorComponents(hex: ink) else { return 0 }
        return LookSecondaryInk.contrast(label, at: 1, over: under)
    }
}
