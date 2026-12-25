import Foundation
import os

/// Generated resources consumed without a producer checkout or network.
public enum AtumDesign {
    public static let supportedSchemaVersion = 1

    public struct Manifest: Decodable, Equatable, Sendable {
        public let schemaVersion: Int
        public let developmentLanguage: String
        public let locales: [String]
        public let files: [String: String]
    }

    public enum ResourceError: Error {
        case missingResource(String)
        case unsupportedSchema(Int)
        case unlistedResource(String)
    }

    private static let manifestCache = OSAllocatedUnfairLock<[URL: Manifest]>(initialState: [:])

    public static func manifest() throws -> Manifest {
        try manifest(in: .module)
    }

    public static func manifest(in bundle: Bundle) throws -> Manifest {
        let key = bundle.bundleURL.standardizedFileURL
        if let cached = manifestCache.withLock({ $0[key] }) {
            return cached
        }
        let decoded = try decodeManifest(Data(contentsOf: resourceURL("manifest.json", in: bundle)))
        manifestCache.withLock { $0[key] = decoded }
        return decoded
    }

    public static func decodeManifest(_ data: Data) throws -> Manifest {
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        guard manifest.schemaVersion == supportedSchemaVersion else {
            throw ResourceError.unsupportedSchema(manifest.schemaVersion)
        }
        return manifest
    }

    public static func data(for path: String) throws -> Data {
        try Data(contentsOf: url(for: path))
    }

    package static func mappedData(for path: String) throws -> Data {
        try Data(contentsOf: url(for: path), options: .mappedIfSafe)
    }

    /// URL for native font registration; the manifest remains the allowlist.
    public static func url(for path: String) throws -> URL {
        guard try manifest().files[path] != nil else {
            throw ResourceError.unlistedResource(path)
        }
        return try resourceURL(path)
    }

    private static func resourceURL(_ path: String, in bundle: Bundle = .module) throws -> URL {
        guard let root = bundle.resourceURL else {
            throw ResourceError.missingResource(path)
        }
        let url = root.appendingPathComponent("AtumDesign").appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ResourceError.missingResource(path)
        }
        return url
    }
}
