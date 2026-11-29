import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import AtumNativeAPI

final class LookAssetTests: XCTestCase {
    private static let viewport = CGSize(width: 390, height: 844)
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
        let loaded = await loader.materialize(ground, viewportPixels: Self.viewport, scope: first)
        let cached = await loader.materialize(ground, viewportPixels: Self.viewport, scope: first)
        XCTAssertEqual(loaded?.layers.map(\.image.width), [1])
        XCTAssertEqual(cached?.layers.map(\.placement), loaded?.layers.map(\.placement))
        let afterCache = await counter.requests
        XCTAssertEqual(afterCache, 1)

        let failed = await loader.materialize(twoLayers, viewportPixels: Self.viewport, scope: first)
        XCTAssertEqual(failed?.base, "#FFFFFF")
        XCTAssertEqual(failed?.layers.count, 0)
        let failedAgain = await loader.materialize(twoLayers, viewportPixels: Self.viewport, scope: first)
        XCTAssertEqual(failedAgain?.layers.count, 0)
        let afterRetry = await counter.requests
        XCTAssertEqual(afterRetry, 3)

        let second = loader.beginAccountScope(UUID())
        let obsolete = await loader.materialize(ground, viewportPixels: Self.viewport, scope: first)
        let otherAccount = await loader.materialize(ground, viewportPixels: Self.viewport, scope: second)
        XCTAssertNil(obsolete)
        XCTAssertEqual(otherAccount?.layers.map(\.placement), loaded?.layers.map(\.placement))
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
        let inFlight = Task { @MainActor in
            await loader.materialize(ground, viewportPixels: Self.viewport, scope: first)
        }
        await gate.waitUntilStarted()
        loader.endAccountScope()
        let newScope = loader.beginAccountScope(account)
        XCTAssertNotEqual(newScope, first)
        await gate.finish(with: png)
        let obsolete = await inFlight.value
        XCTAssertNil(obsolete)
    }

    @MainActor
    func testOversizeSourceIsDownsampledAndAllLayersShareTheViewportBudget() async throws {
        let png = try makePNG(width: 4_000, height: 3_000)
        let variant = LookFixtures.variant(mime: "image/png", data: png, width: 4_000, height: 3_000)
        let layer = LookFixtures.layer(variant: variant)
        let ground = try resolvedGround(layers: [layer, layer])
        let loader = LookAssetStore { _ in png }
        let scope = loader.beginAccountScope(UUID())

        for viewport in [Self.viewport, CGSize(width: 8_000, height: 8_000)] {
            let loaded = await loader.materialize(ground, viewportPixels: viewport, scope: scope)
            let images = try XCTUnwrap(loaded?.layers.map(\.image))
            XCTAssertEqual(images.count, 2)
            let totalPixels = images.reduce(0) { $0 + $1.width * $1.height }
            XCTAssertLessThanOrEqual(totalPixels, min(Int(viewport.width * viewport.height), 4_000_000))
            XCTAssertTrue(images.allSatisfy { $0.width < 4_000 && $0.height < 3_000 })
        }
    }

    @MainActor
    func testCorruptLayerLeavesOnlyThePinnedBaseAndInk() async throws {
        let good = Self.png
        let corrupt = Data(Self.webp.prefix(12))
        let ground = try resolvedGround(layers: [
            LookFixtures.layer(variant: LookFixtures.variant(mime: "image/png", data: good)),
            LookFixtures.layer(variant: LookFixtures.variant(mime: "image/webp", data: corrupt)),
        ])
        XCTAssertEqual(ground.layers.count, 2)
        let loader = LookAssetStore { $0.mime == .png ? good : corrupt }
        let scope = loader.beginAccountScope(UUID())
        let loaded = await loader.materialize(ground, viewportPixels: Self.viewport, scope: scope)
        XCTAssertEqual(loaded?.tone, ground.tone)
        XCTAssertEqual(loaded?.base, ground.base)
        XCTAssertEqual(loaded?.ink, ground.ink)
        XCTAssertEqual(loaded?.layers.count, 0)
    }

    @MainActor
    func testThumbnailRejectionReturnsTheBaseAfterByteVerification() async throws {
        let png = Self.png
        let variant = LookFixtures.variant(mime: "image/png", data: png)
        let ground = try resolvedGround(layers: [LookFixtures.layer(variant: variant)])
        XCTAssertTrue(LookAssetVerification.accepts(png, variant: try XCTUnwrap(ground.layers.first?.variant)))
        let loader = LookAssetStore { _ in png }
        let scope = loader.beginAccountScope(UUID())
        let loaded = await loader.materialize(ground, viewportPixels: .zero, scope: scope)
        XCTAssertEqual(loaded?.base, ground.base)
        XCTAssertEqual(loaded?.layers.count, 0)
    }

    private func makePNG(width: Int, height: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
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
