import Foundation

public enum LookPackContract {
    public static let negotiationHeader = "X-Atum-Look-Pack"
    public static let negotiationValue = "1"
    public static let packProfile = "atum.look-pack/1"
    public static let galleryProfile = "atum.look-gallery/1"
}

public enum LookAppearance: String, CaseIterable, Decodable, Sendable { case light, dark }

public struct LookAppearances<Value: Equatable & Sendable>: Equatable, Sendable {
    public let light: Value
    public let dark: Value?

    public func value(for appearance: LookAppearance) -> Value {
        appearance == .dark ? dark ?? light : light
    }
}

public struct LookAssetVariant: Decodable, Equatable, Hashable, Sendable {
    public enum MIME: String, Decodable, Sendable {
        case svg = "image/svg+xml", webp = "image/webp", png = "image/png"
    }
    public enum Use: String, Decodable, Sendable { case full, thumb }

    static let maximumBytes = 1_500_000
    static let maximumPixels = 12_000_000

    public let mime: MIME
    public let sha256: String
    public let bytes: Int
    public let width: Int
    public let height: Int
    public let use: Use

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["mime", "sha256", "bytes", "width", "height", "use"])
        mime = try c.value("mime")
        sha256 = try c.lookDigest("sha256")
        bytes = try c.lookInteger("bytes", in: 1...Self.maximumBytes)
        width = try c.lookInteger("width", in: 1...4096)
        height = try c.lookInteger("height", in: 1...4096)
        use = try c.value("use")
    }

    var isSupportedRaster: Bool {
        mime != .svg && width * height <= Self.maximumPixels
    }
}

public struct LookAssetReference: Decodable, Equatable, Sendable {
    public enum Kind: String, Decodable, Sendable { case vector, raster }
    private struct VariantSlot: Hashable {
        let use: LookAssetVariant.Use
        let mime: LookAssetVariant.MIME
        let width: Int
        let height: Int
    }

    public let sha256: String
    public let kind: Kind
    public let width: Int
    public let height: Int
    public let variants: [LookAssetVariant]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["sha256", "kind", "width", "height", "variants"])
        sha256 = try c.lookDigest("sha256")
        kind = try c.value("kind")
        width = try c.lookInteger("width", in: 1...4096)
        height = try c.lookInteger("height", in: 1...4096)
        variants = try c.value("variants")
        guard width * height <= LookAssetVariant.maximumPixels, (1...6).contains(variants.count),
              Set(variants.map {
                  VariantSlot(use: $0.use, mime: $0.mime, width: $0.width, height: $0.height)
              }).count == variants.count else { throw ContractViolation.invalidValue }
    }

    /// Full art uses the largest supported raster. The gallery prefers its
    /// dedicated WebP thumb, or a PNG thumb when that is all the pack supplies.
    public func preferredRaster(use: LookAssetVariant.Use = .full) -> LookAssetVariant? {
        let choices = variants.filter { $0.use == use && $0.isSupportedRaster }
        if use == .thumb { return choices.first { $0.mime == .webp } ?? choices.first }
        return choices.max { $0.width * $0.height < $1.width * $1.height }
    }
}

public struct LookLayer: Decodable, Equatable, Sendable {
    public enum Fit: String, Decodable, Sendable { case cover, contain, tile }
    public enum Position: String, Decodable, Sendable { case center, top, bottom, start, end }

    public let asset: LookAssetReference
    public let fit: Fit
    public let tilePixels: Int?
    public let position: Position
    public let opacity: Double

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        asset = try c.value("asset")
        fit = try c.value("fit")
        tilePixels = try c.nullable("tile_px")
        position = try c.value("position")
        opacity = try c.value("opacity")
        guard (0.05...1).contains(opacity),
              abs(opacity * 100 - (opacity * 100).rounded()) <= Double.ulpOfOne * 100,
              fit == .tile ? tilePixels.map((32...1200).contains) == true : tilePixels == nil
        else { throw ContractViolation.invalidValue }
    }
}

public struct LookGround: Decodable, Equatable, Sendable {
    public let tone: LookAppearance
    public let base: String
    public let layers: [LookLayer]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        tone = try c.value("tone")
        base = try c.lookColor("base")
        let decoded = c.lossyNullable("layers", as: [LookLayer].self)
        layers = decoded.flatMap { $0.count <= 2 ? $0 : nil } ?? []
    }
}

extension LookAppearances: Decodable where Value: Decodable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        light = try c.value("light")
        dark = try c.decodeIfPresent(Value.self, forKey: Field("dark"))
    }
}

public enum LookFont: String, Decodable, Sendable {
    case systemSans = "system-sans", systemSerif = "system-serif"
    case beVietnamPro = "be-vietnam-pro", literata
}

public enum LookRadius: String, Decodable, Sendable {
    case none, sm, md, lg, xl, pill
    case xlTailStart = "xl-tail-start", xlTailEnd = "xl-tail-end"
}

public struct LookChatTokens: Decodable, Equatable, Sendable {
    public struct Colors: Decodable, Equatable, Sendable {
        public let foreground: String
        public let background: String
        public let ownerBubble: String
        public let appBubble: String
        public let bubbleForeground: String
        public let border: String

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["foreground", "background", "owner_bubble", "app_bubble", "bubble_foreground", "border"])
            foreground = try c.lookColor("foreground")
            background = try c.lookColor("background")
            ownerBubble = try c.lookColor("owner_bubble")
            appBubble = try c.lookColor("app_bubble")
            bubbleForeground = try c.lookColor("bubble_foreground")
            border = try c.lookColor("border")
        }
    }

    public struct Radii: Decodable, Equatable, Sendable {
        public let ownerBubble: LookRadius
        public let appBubble: LookRadius
        public let composer: LookRadius

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["owner_bubble", "app_bubble", "composer"])
            ownerBubble = try c.value("owner_bubble")
            appBubble = try c.value("app_bubble")
            composer = try c.value("composer")
        }
    }

    public struct Fonts: Decodable, Equatable, Sendable {
        public let ui: LookFont
        public let body: LookFont

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["ui", "body"])
            ui = try c.value("ui")
            body = try c.value("body")
        }
    }

    public struct Composer: Decodable, Equatable, Sendable {
        public let fill: String
        public let ink: String
        public let action: String
        public let actionInk: String

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["fill", "ink", "action", "action_ink"])
            fill = try c.lookColor("fill")
            ink = try c.lookColor("ink")
            action = try c.lookColor("action")
            actionInk = try c.lookColor("action_ink")
        }
    }

    public let colors: Colors
    public let radii: Radii
    public let fonts: Fonts
    public let composer: Composer?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["colors", "radii", "fonts", "composer"])
        colors = try c.value("colors")
        radii = try c.value("radii")
        fonts = try c.value("fonts")
        composer = try c.nullable("composer")
    }
}

public struct LookInkRamp: Decodable, Equatable, Sendable {
    public let worst: String
    public let ink: String
    public let inkSoft: String
    public let inkMuted: String
    public let inkFaint: String
    public let line: String
    public let scrim: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["worst", "ink", "ink_soft", "ink_muted", "ink_faint", "line", "scrim"])
        worst = try c.lookColor("worst")
        ink = try c.lookColor("ink", alpha: true)
        inkSoft = try c.lookColor("ink_soft", alpha: true)
        inkMuted = try c.lookColor("ink_muted", alpha: true)
        inkFaint = try c.lookColor("ink_faint", alpha: true)
        line = try c.lookColor("line", alpha: true)
        scrim = try c.lookColor("scrim")
    }

    init(base: String, tone: LookAppearance) {
        let foreground = tone == .dark ? "#FFFFFF" : "#151515"
        worst = base
        ink = foreground + "FF"
        inkSoft = foreground + "F2"
        inkMuted = foreground + "E6"
        inkFaint = foreground + "B3"
        line = foreground + "A6"
        scrim = base
    }
}

/// spec/look-pack/v1.3 `panel_appearance` values for Atum's controls on an
/// app page: `light` is dark Atum ink, `dark` light ink, `automatic` follows
/// Atum's own (outer) appearance.
public enum LookPanelAppearanceMode: String, CaseIterable, Decodable, Sendable { case light, dark, automatic }

/// spec/look-pack/v1.3 `panel_appearance`, a top-level sibling of `panel`
/// (so a pack without artwork can carry it): the tone of Atum's controls on
/// an integrated app's pages. A valid exact route value wins over a valid
/// `default`; neither leaves the legacy rules. Unknown fields, an invalid
/// entry and a malformed or oversized (over 128) route map are each
/// ignored on their own. Keys are exact route IDs (`AppRouteIdSchema`),
/// never a path, URL, slug, parent or prefix.
public struct LookPanelAppearance: Decodable, Equatable, Sendable {
    public let defaultMode: LookPanelAppearanceMode?
    public let routes: [String: LookPanelAppearanceMode]

    public init(defaultMode: LookPanelAppearanceMode?, routes: [String: LookPanelAppearanceMode] = [:]) {
        self.defaultMode = defaultMode
        self.routes = routes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        defaultMode = c.lossyNullable("default")
        let raw = try? c.nestedContainer(keyedBy: Field.self, forKey: Field("routes"))
        var routes: [String: LookPanelAppearanceMode] = [:]
        let keys = raw.map(\.allKeys).flatMap { $0.count <= 128 ? $0 : nil } ?? []
        for key in keys where (try? checkedString(key.stringValue, minimum: 1, maximum: 64,
                                                  pattern: "[a-z][a-z0-9_-]{0,63}")) != nil {
            routes[key.stringValue] = raw?.lossyNullable(key.stringValue)
        }
        self.routes = routes
    }

    /// The effective route's exact value, else the default; nil keeps legacy.
    public func mode(route routeID: String?) -> LookPanelAppearanceMode? {
        routeID.flatMap { routes[$0] } ?? defaultMode
    }
}

public struct LookPack: Decodable, Equatable, Identifiable, Sendable {
    public enum Publisher: Decodable, Equatable, Sendable {
        case atum
        case app(String)

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            switch try c.value("kind", as: String.self) {
            case "atum": self = .atum
            case "app": self = .app(try c.lookID("app_id"))
            default: throw ContractViolation.invalidValue
            }
        }
    }

    public struct Chat: Decodable, Equatable, Sendable {
        public let background: LookAppearances<LookGround>?
        public let tokens: LookChatTokens?
        /// Optional dark-appearance sibling of `tokens` (`chat.tokens_dark`).
        /// Absent, null or malformed degrades to nil without touching the rest.
        public let tokensDark: LookChatTokens?

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            background = c.lossyNullable("background")
            tokens = c.lossyNullable("tokens")
            tokensDark = c.lossyNullable("tokens_dark")
        }

        /// The chat tokens for `appearance`: `tokens_dark` in dark when
        /// declared, otherwise `tokens`.
        public func tokens(for appearance: LookAppearance) -> LookChatTokens? {
            appearance == .dark ? (tokensDark ?? tokens) : tokens
        }
    }

    public struct Panel: Decodable, Equatable, Sendable {
        public let background: LookAppearances<LookGround>?
        public let derived: [LookAppearance: LookInkRamp]
        public let chrome: LookAppearances<LookGround>?
        public let chromeDerived: [LookAppearance: LookInkRamp]
        public let pageBase: LookAppearances<String>?

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            background = c.lossyNullable("background")
            let ramps = try? c.nestedContainer(keyedBy: Field.self, forKey: Field("derived"))
            derived = try ramps?.lookRamps() ?? [:]
            let grounds = c.lossyNullable("chrome", as: LookAppearances<LookGround>.self)
            chrome = grounds.flatMap {
                $0.light.layers.count <= 1 && ($0.dark?.layers.count ?? 0) <= 1 ? $0 : nil
            }
            let chromeRamps = try? c.nestedContainer(keyedBy: Field.self, forKey: Field("chrome_derived"))
            chromeDerived = chromeRamps?.lossyLookRamps() ?? [:]
            let page = try? c.nestedContainer(keyedBy: Field.self, forKey: Field("page_base"))
            pageBase = try? page?.lookColors()
        }
    }

    private struct StartCard: Decodable {
        let band: LookGround?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            band = c.lossyNullable("band")
        }
    }

    public let id: String
    public let version: Int
    public let digest: String
    public let publisher: Publisher
    public let name: [String: String]
    public let accent: LookAppearances<String>?
    public let chat: Chat?
    public let panel: Panel?
    /// spec/look-pack/v1.3; nil keeps the legacy page tone.
    public let panelAppearance: LookPanelAppearance?
    public let startCardBand: LookGround?
    public let derived: [LookAppearance: LookInkRamp]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        guard try c.value("profile", as: String.self) == LookPackContract.packProfile else {
            throw ContractViolation.invalidValue
        }
        id = try c.lookID("pack_id")
        version = try c.lookInteger("version", in: 1...2_147_483_647)
        digest = try c.lookDigest("digest")
        publisher = try c.value("publisher")
        let names = try c.value("name", as: [String: String].self)
        guard (1...LocalizedCopyResolver.maximumLocaleCount).contains(names.count) else {
            throw ContractViolation.invalidValue
        }
        name = try Dictionary(uniqueKeysWithValues: names.map { locale, phrase in
            _ = try checkedString(
                locale,
                minimum: LocalizedCopyResolver.minimumKeyLength,
                maximum: LocalizedCopyResolver.maximumKeyLength,
                pattern: LocalizedCopyResolver.bcp47KeyPattern
            )
            let trimmed = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
            return (locale, try checkedString(trimmed, minimum: 1, maximum: 40))
        })
        if try c.decodeNil(forKey: Field("accent")) {
            accent = nil
        } else {
            let colors = try c.nestedContainer(keyedBy: Field.self, forKey: Field("accent"))
            try colors.closed(["light", "dark"])
            accent = try colors.lookColors()
        }
        chat = c.lossyNullable("chat")
        panel = c.lossyNullable("panel")
        // Gallery packs ignore the extension (v1.3 Rendering 2).
        panelAppearance = publisher == .atum ? nil : c.lossyNullable("panel_appearance")
        startCardBand = c.lossyNullable("start_card", as: StartCard.self)?.band
        derived = try c.nestedContainer(keyedBy: Field.self, forKey: Field("derived")).lookRamps()
    }

    public func localizedName(locale: String, fallback: String = "") -> String {
        LocalizedCopyResolver.resolve(name, locale: locale, fallback: fallback)
    }

    public var assets: [LookAssetReference] {
        let grounds = [chat?.background?.light, chat?.background?.dark, startCardBand,
                       panel?.background?.light, panel?.background?.dark, panel?.chrome?.light, panel?.chrome?.dark]
        var result: [LookAssetReference] = []
        for asset in grounds.compactMap({ $0 }).flatMap(\.layers).map(\.asset) {
            if let existing = result.firstIndex(where: { $0.sha256 == asset.sha256 }) {
                result[existing] = asset
            } else {
                result.append(asset)
            }
        }
        return result
    }
}

public struct LookGallery: Decodable, Equatable, Sendable {
    public let items: [LookPack]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        guard try c.value("profile", as: String.self) == LookPackContract.galleryProfile else {
            throw ContractViolation.invalidValue
        }
        let list = try c.value("items", as: LossyDecodableArray<LookPack>.self)
        guard list.sourceCount <= 24 else { throw ContractViolation.invalidValue }
        var seen = Set<String>()
        items = list.elements.filter { seen.insert($0.id).inserted }
    }
}

func validatedLookID(_ value: String) throws -> String {
    try checkedString(value, minimum: 36, maximum: 36,
                      pattern: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[1-5][0-9A-Fa-f]{3}-[89ABab][0-9A-Fa-f]{3}-[0-9A-Fa-f]{12}")
        .lowercased()
}

private extension KeyedDecodingContainer where Key == Field {
    func lookID(_ key: String) throws -> String { try validatedLookID(value(key)) }

    func lookInteger(_ key: String, in bounds: ClosedRange<Int>) throws -> Int {
        let number = try value(key, as: Int.self)
        guard bounds.contains(number) else { throw ContractViolation.invalidValue }
        return number
    }

    func lookDigest(_ key: String) throws -> String {
        try string(key, minimum: 64, maximum: 64, pattern: "[0-9a-f]{64}")
    }

    func lookColor(_ key: String, alpha: Bool = false) throws -> String {
        let digits = alpha ? 8 : 6
        return try string(key, minimum: digits + 1, maximum: digits + 1, pattern: "#[0-9A-Fa-f]{\(digits)}")
    }

    func lookColors() throws -> LookAppearances<String> {
        let light = try lookColor("light")
        let dark = try decodeNil(forKey: Field("dark")) ? nil : lookColor("dark")
        return LookAppearances(light: light, dark: dark)
    }

    func lookRamps() throws -> [LookAppearance: LookInkRamp] {
        var result: [LookAppearance: LookInkRamp] = [:]
        for appearance in LookAppearance.allCases where contains(Field(appearance.rawValue)) {
            result[appearance] = try value(appearance.rawValue)
        }
        return result
    }

    func lossyLookRamps() -> [LookAppearance: LookInkRamp] {
        var result: [LookAppearance: LookInkRamp] = [:]
        for appearance in LookAppearance.allCases {
            result[appearance] = lossyNullable(appearance.rawValue)
        }
        return result
    }
}
