import Foundation
import XCTest
@testable import AtumNativeAPI

final class LookAssetTests: XCTestCase {
    static let png = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNQcukAAAF6AO9aV4ywAAAAAElFTkSuQmCC")!
    static let webp = Data(base64Encoded: "UklGRh4AAABXRUJQVlA4TBEAAAAvAAAAAAdQoooUsf+BiOh/AAA=")!

    func testVerifiesNativeRasterSizeDigestTypeAndDimensions() throws {
        for (bytes, mime) in [(Self.png, "image/png"), (Self.webp, "image/webp")] {
            let good = LookFixtures.variant(mime: mime, data: bytes)
            func accepts(_ data: Data, _ object: [String: Any]) throws -> Bool {
                LookAssetVerification.accepts(data, variant: try LookFixtures.decode(LookAssetVariant.self, object))
            }
            XCTAssertTrue(try accepts(bytes, good))
            XCTAssertFalse(try accepts(bytes + Data([0]), good))
            let different = Data([bytes.first! ^ 0xff]) + bytes.dropFirst()
            XCTAssertFalse(try accepts(different, good))
            var wrongDimensions = good
            wrongDimensions["width"] = 2
            XCTAssertFalse(try accepts(bytes, wrongDimensions))
            var wrongType = good
            wrongType["mime"] = mime == "image/png" ? "image/webp" : "image/png"
            XCTAssertFalse(try accepts(bytes, wrongType))
            let truncated = Data(bytes.prefix(12))
            XCTAssertFalse(try accepts(truncated, LookFixtures.variant(mime: mime, data: truncated)))
        }
    }

    func testRejectsBothFrozenUnsafeSVGsAndMislabeledRaster() throws {
        for name in ["external.svg", "script.svg", "moon-gravity-well-atum.svg"] {
            let bytes = try LookFixtures.data("assets/" + name)
            for mime in ["image/svg+xml", "image/png", "image/webp"] {
                let variant = try LookFixtures.decode(LookAssetVariant.self, LookFixtures.variant(mime: mime, data: bytes))
                XCTAssertFalse(LookAssetVerification.accepts(bytes, variant: variant), name + " " + mime)
            }
        }
    }

    @MainActor
    func testCachesVerifiedBytesPerAccountAndFallsBackAtomically() async throws {
        let png = Self.png
        let pngVariant = LookFixtures.variant(mime: "image/png", data: png)
        let webpVariant = LookFixtures.variant(mime: "image/webp", data: Self.webp)
        let ground = try resolvedGround(layers: [LookFixtures.layer(variant: pngVariant)])
        let twoLayers = try resolvedGround(layers: [LookFixtures.layer(variant: pngVariant), LookFixtures.layer(variant: webpVariant)])
        let counter = FetchCounter()
        let loader = LookAssetStore { variant in
            await counter.record()
            return variant.mime == .png ? png : Data()
        }

        let first = loader.beginAccountScope(UUID())
        let loaded = await loader.materialize(ground, scope: first)
        let cached = await loader.materialize(ground, scope: first)
        XCTAssertEqual(loaded?.layers.map(\.bytes), [png])
        XCTAssertEqual(cached, loaded)
        let afterCache = await counter.requests
        XCTAssertEqual(afterCache, 1)

        let failed = await loader.materialize(twoLayers, scope: first)
        XCTAssertEqual(failed?.base, "#FFFFFF")
        XCTAssertEqual(failed?.layers, [])
        let failedAgain = await loader.materialize(twoLayers, scope: first)
        XCTAssertEqual(failedAgain, failed)
        let afterRetry = await counter.requests
        XCTAssertEqual(afterRetry, 3)

        let second = loader.beginAccountScope(UUID())
        let obsolete = await loader.materialize(ground, scope: first)
        let otherAccount = await loader.materialize(ground, scope: second)
        XCTAssertNil(obsolete)
        XCTAssertEqual(otherAccount, loaded)
        let afterSwitch = await counter.requests
        XCTAssertEqual(afterSwitch, 4)
    }

    @MainActor
    func testAccountTeardownDiscardsACompletedDownloadFromAnOldScope() async throws {
        let png = Self.png
        let ground = try resolvedGround(layers: [LookFixtures.layer(variant: LookFixtures.variant(mime: "image/png", data: png))])
        let gate = FetchGate()
        let loader = LookAssetStore { _ in await gate.paused() }
        let account = UUID()
        let first = loader.beginAccountScope(account)
        let inFlight = Task { @MainActor in await loader.materialize(ground, scope: first) }
        await gate.waitUntilStarted()
        loader.endAccountScope()
        let newScope = loader.beginAccountScope(account)
        XCTAssertNotEqual(newScope, first)
        await gate.finish(with: png)
        let obsolete = await inFlight.value
        XCTAssertNil(obsolete)
    }

    private func resolvedGround(layers: [[String: Any]]) throws -> ResolvedLookGround {
        var pack = try LookFixtures.object()
        let ground = LookFixtures.ground(base: "#FFFFFF", tone: "light", layers: layers)
        pack["chat"] = ["background": LookFixtures.backgrounds(light: ground)]
        return try XCTUnwrap(LookResolver.preview(LookFixtures.decode(LookPack.self, pack), appearance: .light, use: .full))
    }
}

private actor FetchCounter {
    private(set) var requests = 0
    func record() { requests += 1 }
}

private actor FetchGate {
    private var active: CheckedContinuation<Data, Never>?
    private var waiting: CheckedContinuation<Void, Never>?

    func paused() async -> Data {
        await withCheckedContinuation { continuation in
            active = continuation
            waiting?.resume()
            waiting = nil
        }
    }

    func waitUntilStarted() async {
        guard active == nil else { return }
        await withCheckedContinuation { waiting = $0 }
    }

    func finish(with bytes: Data) {
        active?.resume(returning: bytes)
        active = nil
    }
}
