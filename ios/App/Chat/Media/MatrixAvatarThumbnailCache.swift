import AtumNativeAPI
import Foundation

/// In-memory fast path for authenticated Matrix thumbnails. The SDK owns
/// persistent media in the Matrix installation's SQLite cache.
@MainActor
final class MatrixAvatarThumbnailCache {
    static let shared = MatrixAvatarThumbnailCache()

    typealias Scope = AccountImageByteCache.Scope
    private let memory = AccountImageByteCache()

    func beginAccountScope(sessionGeneration: UUID) -> Scope {
        memory.beginAccountScope(sessionGeneration)
    }

    func endAccountScope() {
        memory.endAccountScope()
    }

    func thumbnail(uri: String, pixelSide: Int, scope: Scope,
                   fetch: () async -> Data?) async -> Data? {
        guard !uri.isEmpty, pixelSide > 0 else { return nil }
        return await memory.data(key: "\(pixelSide)|\(uri)", scope: scope, fetch: fetch)
    }
}
