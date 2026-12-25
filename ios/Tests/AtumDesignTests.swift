import XCTest
@testable import AtumDesign

final class AtumDesignTests: XCTestCase {
    func testCommittedResourcesLoadWithoutProducerCheckout() throws {
        let manifest = try AtumDesign.manifest()
        XCTAssertEqual(manifest.developmentLanguage, "vi")
        XCTAssertEqual(Set(manifest.locales), Set(["en", "vi", "ja", "zh", "zh-Hant"]))
        for path in manifest.files.keys {
            XCTAssertFalse(try AtumDesign.data(for: path).isEmpty, path)
        }
    }

    func testUnlistedResourceFailsClosed() {
        XCTAssertThrowsError(try AtumDesign.data(for: "../outside.json"))
    }

    func testIncompatibleSchemaReportsItsVersion() {
        let data = Data(#"{"schemaVersion":999,"developmentLanguage":"vi","locales":[],"files":{}}"#.utf8)
        XCTAssertThrowsError(try AtumDesign.decodeManifest(data)) { error in
            guard case AtumDesign.ResourceError.unsupportedSchema(999) = error else {
                return XCTFail("Expected unsupported schema, got \(error)")
            }
        }
    }

    func testManifestCachesPerBundleAndPreservesErrorSemanticsForCustomBundles() throws {
        let first = try AtumDesign.manifest()
        let second = try AtumDesign.manifest()
        XCTAssertEqual(first, second)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AtumDesignBundle-\(UUID().uuidString).bundle")
        let designDir = root.appendingPathComponent("AtumDesign")
        try FileManager.default.createDirectory(at: designDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifestURL = designDir.appendingPathComponent("manifest.json")
        let bundle = try XCTUnwrap(Bundle(url: root))

        // Missing manifest throws missingResource and is NOT cached as a failure.
        XCTAssertThrowsError(try AtumDesign.manifest(in: bundle)) { error in
            guard case AtumDesign.ResourceError.missingResource("manifest.json") = error else {
                return XCTFail("Expected missingResource, got \(error)")
            }
        }

        // Write a valid manifest, load once (caches), then delete from disk and verify cache hit.
        try Data(#"{"schemaVersion":1,"developmentLanguage":"en","locales":["en"],"files":{"a.json":"abc"}}"#.utf8)
            .write(to: manifestURL)
        let loaded = try AtumDesign.manifest(in: bundle)
        XCTAssertEqual(loaded.developmentLanguage, "en")
        try FileManager.default.removeItem(at: manifestURL)
        let cached = try AtumDesign.manifest(in: bundle)
        XCTAssertEqual(cached, loaded)

        // A separate bundle with unsupported schema still reports unsupportedSchema.
        let badRoot = FileManager.default.temporaryDirectory.appendingPathComponent("AtumDesignBad-\(UUID().uuidString).bundle")
        let badDir = badRoot.appendingPathComponent("AtumDesign")
        try FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: badRoot) }
        try Data(#"{"schemaVersion":42,"developmentLanguage":"vi","locales":[],"files":{}}"#.utf8)
            .write(to: badDir.appendingPathComponent("manifest.json"))
        let badBundle = try XCTUnwrap(Bundle(url: badRoot))
        XCTAssertThrowsError(try AtumDesign.manifest(in: badBundle)) { error in
            guard case AtumDesign.ResourceError.unsupportedSchema(42) = error else {
                return XCTFail("Expected unsupportedSchema(42), got \(error)")
            }
        }
    }
}
