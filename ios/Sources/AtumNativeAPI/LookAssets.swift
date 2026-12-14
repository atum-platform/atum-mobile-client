import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Public, content-addressed art. This phone only passes verified, bounded
/// PNG and WebP bytes to ImageIO. SVG is refused even when its digest is valid.
public enum LookAssetVerification {
    public static func accepts(_ data: Data, variant: LookAssetVariant) -> Bool {
        guard variant.isSupportedRaster, data.count == variant.bytes,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == variant.sha256
        else { return false }

        let expectedType: UTType
        switch variant.mime {
        case .png:
            guard data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { return false }
            expectedType = .png
        case .webp:
            guard data.starts(with: "RIFF".utf8), data.dropFirst(8).starts(with: "WEBP".utf8) else { return false }
            expectedType = .webP
        case .svg:
            return false
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(source) as String? == expectedType.identifier,
              CGImageSourceGetCount(source) == 1,
              let dimensions = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              dimensions[kCGImagePropertyPixelWidth] as? Int == variant.width,
              dimensions[kCGImagePropertyPixelHeight] as? Int == variant.height,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { return false }
        return true
    }
}

/// A ground gets up to four megapixels total, divided across its layers.
/// Small viewports (including picker tiles) request proportionally less.
private struct LookGroundDecodeBudget: Sendable {
    let pixelsPerLayer: Int
    private let viewportMaxEdge: Int

    init(viewportPixels: CGSize, layerCount: Int) {
        func boundedDimension(_ value: CGFloat) -> Int {
            guard value.isFinite, value > 0 else { return 0 }
            return Int(min(value.rounded(.up), 4096))
        }
        let width = boundedDimension(viewportPixels.width)
        let height = boundedDimension(viewportPixels.height)
        viewportMaxEdge = max(width, height)
        pixelsPerLayer = min(width * height, 4_000_000) / max(layerCount, 1)
    }

    func maximumEdge(for variant: LookAssetVariant) -> Int {
        let long = max(variant.width, variant.height)
        let short = min(variant.width, variant.height)
        let budgetEdge = Int(sqrt(Double(pixelsPerLayer) * Double(long) / Double(short)))
        let edge = min(long, viewportMaxEdge, budgetEdge)
        guard edge > 0 else { return 0 }
        // ImageIO can round the shorter edge up by a pixel.
        let roundedShortEdge = (edge * short + long - 1) / long
        return min(edge, pixelsPerLayer / roundedShortEdge)
    }
}

/// Serialize eager ImageIO decodes away from the main actor. The verified
/// byte cache stays compressed so it does not retain decoded ground images.
private actor LookRasterDecoder {
    func decode(_ data: Data, variant: LookAssetVariant, budget: LookGroundDecodeBudget) -> CGImage? {
        let maximumEdge = budget.maximumEdge(for: variant)
        guard maximumEdge > 0, !Task.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumEdge,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              max(image.width, image.height) <= maximumEdge,
              image.width * image.height <= budget.pixelsPerLayer else { return nil }
        return image
    }
}

@MainActor
public final class LookAssetStore {
    public typealias Scope = AccountImageByteCache.Scope
    typealias Fetch = @Sendable (LookAssetVariant) async throws -> Data

    private let cache = AccountImageByteCache()
    private let decoder = LookRasterDecoder()
    private let fetch: Fetch

    public convenience init() {
        self.init(fetch: { try await NativeDomainClient.fetchLookAssetBytes($0) })
    }

    init(fetch: @escaping Fetch) {
        self.fetch = fetch
    }

    public func beginAccountScope(_ account: UUID) -> Scope {
        cache.beginAccountScope(account)
    }

    public func endAccountScope() {
        cache.endAccountScope()
    }

    private func bytes(for variant: LookAssetVariant, scope: Scope) async -> Data? {
        guard variant.isSupportedRaster, !Task.isCancelled else { return nil }
        let key = "\(variant.mime.rawValue)|\(variant.sha256)|\(variant.bytes)|\(variant.width)|\(variant.height)"
        return await cache.data(key: key, scope: scope) {
            await Self.fetchVerified(variant, using: fetch)
        }
    }

    nonisolated private static func fetchVerified(_ variant: LookAssetVariant, using fetch: Fetch) async -> Data? {
        guard let data = try? await fetch(variant), !Task.isCancelled,
              LookAssetVerification.accepts(data, variant: variant) else { return nil }
        return data
    }

    /// Prime only the selected appearance's verified raster bytes. The view
    /// still owns reduced-transparency handling and materialization geometry.
    public func warm(_ ground: ResolvedLookGround, scope: Scope, reduceTransparency: Bool) async {
        guard !reduceTransparency else { return }
        for layer in ground.layers {
            guard cache.scope == scope, !Task.isCancelled else { return }
            _ = await bytes(for: layer.variant, scope: scope)
        }
    }

    /// Layer preparation is atomic for each appearance. A failed or
    /// unsupported layer leaves the declared base and its ink ramp.
    public func materialize(_ ground: ResolvedLookGround, viewportPixels: CGSize,
                            scope: Scope) async -> MaterializedLookGround? {
        guard cache.scope == scope, !Task.isCancelled else { return nil }
        let budget = LookGroundDecodeBudget(viewportPixels: viewportPixels, layerCount: ground.layers.count)
        var layers: [MaterializedLookGround.Layer] = []
        for layer in ground.layers {
            guard let data = await bytes(for: layer.variant, scope: scope),
                  cache.scope == scope,
                  let image = await decoder.decode(data, variant: layer.variant, budget: budget) else {
                guard cache.scope == scope, !Task.isCancelled else { return nil }
                return MaterializedLookGround(tone: ground.tone, base: ground.base, ink: ground.ink, layers: [])
            }
            layers.append(.init(placement: layer, image: image))
        }
        guard cache.scope == scope, !Task.isCancelled else { return nil }
        return MaterializedLookGround(tone: ground.tone, base: ground.base, ink: ground.ink, layers: layers)
    }
}

// Persist only the decoded Look projection. Encoding with the manifest's
// field names lets the existing validator recheck every restored component.
private extension KeyedEncodingContainer<Field> {
    mutating func put<T: Encodable>(_ value: T, _ key: String) throws {
        try encode(value, forKey: Field(key))
    }
}

extension LookPack: Encodable {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.put(LookPackContract.packProfile, "profile")
        try c.put(id, "pack_id")
        try c.put(version, "version")
        try c.put(digest, "digest")
        try c.put(publisher, "publisher")
        try c.put(name, "name")
        try c.put(accent, "accent")
        try c.put(chat, "chat")
        try c.put(panel, "panel")
        try c.put(panelAppearance, "panel_appearance")
        try c.put(startCardBand.map { ["band": $0] }, "start_card")
        try c.put(derived.mapKeysToAppearanceNames(), "derived")
    }
}

extension LookPanelAppearance: Encodable {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.put(defaultMode?.rawValue, "default")
        try c.put(routes.mapValues(\.rawValue), "routes")
    }
}

extension LookPack.Publisher: Encodable {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        switch self {
        case .atum:
            try c.put("atum", "kind")
        case .app(let appID):
            try c.put("app", "kind")
            try c.put(appID, "app_id")
        }
    }
}

extension LookAppearances: Encodable where Value: Encodable {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.put(light, "light")
        try c.put(dark, "dark")
    }
}

extension LookPack.Chat: Encodable {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.put(background, "background")
        try c.put(tokens, "tokens")
        try c.encodeIfPresent(tokensDark, forKey: Field("tokens_dark"))
    }
}

extension LookPack.Panel: Encodable {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.put(background, "background")
        try c.put(derived.mapKeysToAppearanceNames(), "derived")
        try c.put(chrome, "chrome")
        try c.put(chromeDerived.mapKeysToAppearanceNames(), "chrome_derived")
        try c.put(pageBase, "page_base")
    }
}

private extension Dictionary where Key == LookAppearance, Value == LookInkRamp {
    func mapKeysToAppearanceNames() -> [String: LookInkRamp] {
        Dictionary<String, LookInkRamp>(uniqueKeysWithValues: map { ($0.key.rawValue, $0.value) })
    }
}

extension LookGround: Encodable {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.put(tone.rawValue, "tone")
        try c.put(base, "base")
        try c.put(layers, "layers")
    }
}

extension LookLayer: Encodable {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.put(asset, "asset")
        try c.put(fit.rawValue, "fit")
        try c.put(tilePixels, "tile_px")
        try c.put(position.rawValue, "position")
        try c.put(opacity, "opacity")
    }
}

extension LookAssetReference: Encodable {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.put(sha256, "sha256")
        try c.put(kind.rawValue, "kind")
        try c.put(width, "width")
        try c.put(height, "height")
        try c.put(variants, "variants")
    }
}

extension LookAssetVariant: Encodable {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.put(mime.rawValue, "mime")
        try c.put(sha256, "sha256")
        try c.put(bytes, "bytes")
        try c.put(width, "width")
        try c.put(height, "height")
        try c.put(use.rawValue, "use")
    }
}

extension LookInkRamp: Encodable {
    public func encode(to encoder: Encoder) throws {
        try ["worst": worst, "ink": ink, "ink_soft": inkSoft, "ink_muted": inkMuted,
             "ink_faint": inkFaint, "line": line, "scrim": scrim].encode(to: encoder)
    }
}

extension LookChatTokens: Encodable {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.put(["foreground": colors.foreground, "background": colors.background,
                   "owner_bubble": colors.ownerBubble, "app_bubble": colors.appBubble,
                   "bubble_foreground": colors.bubbleForeground, "border": colors.border], "colors")
        try c.put(["owner_bubble": radii.ownerBubble.rawValue, "app_bubble": radii.appBubble.rawValue,
                   "composer": radii.composer.rawValue], "radii")
        try c.put(["ui": fonts.ui.rawValue, "body": fonts.body.rawValue], "fonts")
        try c.put(composer.map {
            ["fill": $0.fill, "ink": $0.ink, "action": $0.action, "action_ink": $0.actionInk]
        }, "composer")
    }
}
