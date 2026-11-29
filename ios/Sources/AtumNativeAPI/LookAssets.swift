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
