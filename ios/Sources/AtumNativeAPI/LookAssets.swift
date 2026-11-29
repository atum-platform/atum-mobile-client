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
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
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

@MainActor
public final class LookAssetStore {
    public typealias Scope = AccountImageByteCache.Scope
    typealias Fetch = @Sendable (LookAssetVariant) async throws -> Data

    private let cache = AccountImageByteCache()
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
    public func materialize(_ ground: ResolvedLookGround, scope: Scope) async -> MaterializedLookGround? {
        var layers: [MaterializedLookGround.Layer] = []
        guard cache.scope == scope, !Task.isCancelled else { return nil }
        for layer in ground.layers {
            guard let data = await bytes(for: layer.variant, scope: scope) else {
                guard cache.scope == scope, !Task.isCancelled else { return nil }
                return MaterializedLookGround(tone: ground.tone, base: ground.base, ink: ground.ink, layers: [])
            }
            layers.append(.init(placement: layer, bytes: data))
        }
        guard cache.scope == scope, !Task.isCancelled else { return nil }
        return MaterializedLookGround(tone: ground.tone, base: ground.base, ink: ground.ink, layers: layers)
    }
}
