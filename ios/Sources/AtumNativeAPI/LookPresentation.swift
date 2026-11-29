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
        preview = selection
        previous = shown
        return true
    }

    /// The save answered. A refusal shows the previous choice again.
    public mutating func finish(saved: Bool, current: RoomLookSelection) {
        pending = false
        if !saved {
            preview = previous
            failed = true
        }
        previous = nil
        observe(current: current)
    }

    /// The room's selection as sync reports it: a preview it now equals is done.
    public mutating func observe(current: RoomLookSelection) {
        if !pending, preview == current { preview = nil }
    }

    /// The picker closed: its failure band goes with it (desktop `onOpenChange`).
    public mutating func dismissed() { failed = false }

    /// Another room or account: nothing carries over.
    public mutating func reset() { self = LookSelectionSession() }

    private var previous: RoomLookSelection?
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
