@testable import AtumMobile
import AtumChat
import AtumNativeAPI
import CoreGraphics
import CryptoKit
import SwiftUI
import UIKit
import XCTest

/// Atum Kit STYLE §5: apps are squircles, every other face is a circle. The
/// mask follows `AvatarShapePolicy` for every kind.
final class AvatarFrameTests: XCTestCase {

    @MainActor
    func testEveryAvatarKindIsDrawnInItsKitFrame() {
        for kind in AtumAvatarKind.allCases {
            let shape = AtumAvatar.shape(for: kind, size: 52)
            switch AvatarShapePolicy.frame(for: kind) {
            case .circle:
                XCTAssertEqual(shape.cornerSize.width, 26, accuracy: 0.001, "\(kind) is round")
                XCTAssertEqual(shape.style, .circular, "\(kind)")
            case .squircle:
                XCTAssertEqual(shape.cornerSize.width, 52 * 0.2237, accuracy: 0.001, "\(kind)")
                XCTAssertEqual(shape.style, .continuous, "\(kind)")
            }
        }
        XCTAssertEqual(AtumAvatar.shape(size: 52).cornerSize.width, 26, accuracy: 0.001,
                       "local artwork such as the Founder raven is a person's face, so round")
    }

    /// The app ratio is the Kit token, not a second copy of it.
    @MainActor
    func testTheAppTileRatioIsTheKitToken() throws {
        let kit = try AtumKit.vendored()
        XCTAssertEqual(AvatarShapePolicy.appCornerRadiusRatio, kit.tokens.phone.appIconCornerRatio, accuracy: 0.0001)
    }
}

@MainActor
final class MatrixAvatarThumbnailCacheTests: XCTestCase {
    private let uri = "mxc://atum.test/shared"
    private let pixelSide = 96
    private let bytesA = Data([1])
    private let bytesB = Data([2])

    /// Forced end, Sign in again, and both sign-out entry points all retire
    /// the cache through LiveAppModel.clearCompanyAccountScope.
    func testAccountEndDropsBytesBeforeAnotherAccountStarts() async {
        let cache = MatrixAvatarThumbnailCache()
        let scopeA = cache.beginAccountScope(sessionGeneration: UUID())
        let initial = await cache.thumbnail(uri: uri, pixelSide: pixelSide, scope: scopeA) { bytesA }
        XCTAssertEqual(initial, bytesA)
        let cached = await cache.thumbnail(uri: uri, pixelSide: pixelSide, scope: scopeA) { nil }
        XCTAssertEqual(cached, bytesA)

        cache.endAccountScope()
        let signedOut = await cache.thumbnail(uri: uri, pixelSide: pixelSide, scope: scopeA) {
            XCTFail("An ended session must not fetch")
            return bytesA
        }
        XCTAssertNil(signedOut)

        let scopeB = cache.beginAccountScope(sessionGeneration: UUID())
        let miss = await cache.thumbnail(uri: uri, pixelSide: pixelSide, scope: scopeB) { nil }
        XCTAssertNil(miss)
        let own = await cache.thumbnail(uri: uri, pixelSide: pixelSide, scope: scopeB) { bytesB }
        XCTAssertEqual(own, bytesB)
        let stale = await cache.thumbnail(uri: uri, pixelSide: pixelSide, scope: scopeA) { nil }
        XCTAssertNil(stale)
    }

    func testFetchThatFinishesAfterAccountChangesCannotReturnOrCacheItsBytes() async {
        let cache = MatrixAvatarThumbnailCache()
        let scopeA = cache.beginAccountScope(sessionGeneration: UUID())
        let generationB = UUID()
        let late = await cache.thumbnail(uri: uri, pixelSide: pixelSide, scope: scopeA) {
            // The SDK call returns only after A has ended and B has started.
            cache.endAccountScope()
            _ = cache.beginAccountScope(sessionGeneration: generationB)
            return bytesA
        }
        XCTAssertNil(late)
        let scopeB = cache.beginAccountScope(sessionGeneration: generationB)
        let miss = await cache.thumbnail(uri: uri, pixelSide: pixelSide, scope: scopeB) { nil }
        XCTAssertNil(miss)
    }

    func testReopeningTheSameInstallationAfterAccountEndRequiresANewScope() async {
        let cache = MatrixAvatarThumbnailCache()
        let generation = UUID()
        let first = cache.beginAccountScope(sessionGeneration: generation)
        XCTAssertEqual(cache.beginAccountScope(sessionGeneration: generation), first)
        cache.endAccountScope()
        let reopened = cache.beginAccountScope(sessionGeneration: generation)
        XCTAssertNotEqual(reopened, first)
        let stale = await cache.thumbnail(uri: uri, pixelSide: pixelSide, scope: first) { bytesA }
        XCTAssertNil(stale)
    }

    func testLegacyUnscopedThumbnailOnDiskIsIgnored() async {
        let legacyURI = "mxc://atum.test/\(UUID().uuidString)"
        let legacyKey = "v1|mxc|\(legacyURI)|\(pixelSide)"
        let disk = AtumRemoteAvatarLoader.diskCache
        let filename = SHA256.hash(data: Data(legacyKey.utf8))
            .map { String(format: "%02x", $0) }.joined() + ".bin"
        let legacyFile = await disk.directory.appendingPathComponent(filename)
        defer { try? FileManager.default.removeItem(at: legacyFile) }
        let stored = await disk.store(bytesA, for: legacyKey)
        XCTAssertTrue(stored)
        let fixture = await disk.data(for: legacyKey)
        XCTAssertEqual(fixture, bytesA)

        let cache = MatrixAvatarThumbnailCache()
        let scope = cache.beginAccountScope(sessionGeneration: UUID())
        let result = await cache.thumbnail(uri: legacyURI, pixelSide: pixelSide, scope: scope) { bytesB }
        XCTAssertEqual(result, bytesB)
    }
}

/// The art behind the frame: a disc with transparent corners is filled with
/// its own colour, art that already fills its square is left alone.
final class AvatarArtTests: XCTestCase {
    private func image(_ side: Int = 128, height: Int? = nil,
                       draw: (CGContext, CGRect) -> Void) throws -> CGImage {
        let height = height ?? side
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: side, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        draw(context, CGRect(x: 0, y: 0, width: side, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    private func png(_ image: CGImage) throws -> Data {
        try XCTUnwrap(UIImage(cgImage: image).pngData())
    }

    private let green = CGColor(srgbRed: 0x5A / 255, green: 0x9B / 255, blue: 0x8A / 255, alpha: 1)

    private func disc() throws -> CGImage {
        try image { context, rect in
            context.setFillColor(green)
            context.fillEllipse(in: rect)
        }
    }

    private func fullBleed() throws -> CGImage {
        try image { context, rect in
            context.setFillColor(green)
            context.fill(rect)
        }
    }

    func testAFlatDiscIsSampledForItsOwnColour() throws {
        let fill = try XCTUnwrap(AvatarArtSampler.backplate(of: try disc()))
        XCTAssertEqual(Int(fill.red), 0x5A, accuracy: 2)
        XCTAssertEqual(Int(fill.green), 0x9B, accuracy: 2)
        XCTAssertEqual(Int(fill.blue), 0x8A, accuracy: 2)
        XCTAssertEqual(fill.alpha, 255)
    }

    func testArtThatFillsItsSquareAndGlyphsOnNothingAreLeftAlone() throws {
        XCTAssertNil(AvatarArtSampler.backplate(of: try fullBleed()))
        let glyph = try image { context, rect in
            context.setFillColor(green)
            context.fillEllipse(in: rect.insetBy(dx: 48, dy: 48))
        }
        XCTAssertNil(AvatarArtSampler.backplate(of: glyph), "no rim at the edges to match")
    }

    func testANonSquareThumbnailIsNotMistakenForADisc() throws {
        let wide = try image(128, height: 64) { context, rect in
            context.setFillColor(green)
            context.fillEllipse(in: rect)
        }
        XCTAssertNil(AvatarArtSampler.backplate(of: wide), "the fill crops it, so its corners are not the frame's")
    }

    /// The alpha of one rendered pixel (`x`, `y` from the top left).
    private func alpha(of image: CGImage, x: Int, y: Int) throws -> UInt8 {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return pixel[3]
    }

    /// The owner's complaint, as pixels: a point inside the squircle's rounded
    /// corner but outside the disc is the page showing through without the
    /// backplate, and the disc's own colour with it.
    @MainActor
    func testARenderedDiscFillsTheSquircleCornerNotJustTheCircle() throws {
        let design = try LiveDesign()
        let art = try XCTUnwrap(AtumAvatarArt.decode(data: try png(try disc()), pixelSide: 156))
        XCTAssertNotNil(art.backplate)
        func render(_ art: AtumAvatarArt) throws -> CGImage {
            let renderer = ImageRenderer(content: AtumAvatar(kind: .app, name: "Andy", art: art, size: 52)
                .environment(\.atum, AtumVisualSystem(design: design)))
            renderer.scale = 3
            return try XCTUnwrap(renderer.cgImage)
        }
        // 0.12 of the side from two edges: inside the 0.2237 app corner, outside the disc.
        let probe = Int((52 * 3) * 0.12)
        let filled = try render(art)
        XCTAssertGreaterThanOrEqual(try alpha(of: filled, x: probe, y: probe), 250,
                                    "the corner reads as the squircle")
        XCTAssertGreaterThanOrEqual(try alpha(of: filled, x: filled.width / 2, y: filled.height / 2), 250)
        // The very corner pixel is outside the squircle itself: the frame still clips.
        XCTAssertLessThanOrEqual(try alpha(of: filled, x: 0, y: 0), 5,
                                 "the frame is still a squircle, not a square")

        let bare = try render(AtumAvatarArt(image: art.image, backplate: nil))
        XCTAssertLessThanOrEqual(try alpha(of: bare, x: probe, y: probe), 5,
                                 "without the backplate the corner is the page")
    }

    /// Kit text roles stay readable on the Kit grounds they sit on, in both schemes
    /// (`ink-4` is for icons and strokes only, never text).
    @MainActor
    func testKitTextRolesMeetTextContrastOnTheirGroundsInBothSchemes() throws {
        let kit = try LiveDesign().kit
        for scheme in [ColorScheme.light, .dark] {
            for text in [AtumKit.ColorRole.ink, .ink2, .ink3] {
                for ground in [AtumKit.ColorRole.ground, .surface] {
                    let a = kit.rgba(text, scheme: scheme), b = kit.rgba(ground, scheme: scheme)
                    let ratio = (max(luminance(a), luminance(b)) + 0.05) / (min(luminance(a), luminance(b)) + 0.05)
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(scheme) \(text.rawValue) on \(ground.rawValue)")
                }
            }
            let own = kit.rgba(.onBubbleOwn, scheme: scheme), bubble = kit.rgba(.bubbleOwn, scheme: scheme)
            let ratio = (max(luminance(own), luminance(bubble)) + 0.05) / (min(luminance(own), luminance(bubble)) + 0.05)
            XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(scheme) own bubble")
        }
    }

    private func luminance(_ value: AtumKit.RGBA) -> Double {
        func channel(_ component: Double) -> Double {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(value.red) + 0.7152 * channel(value.green)
            + 0.0722 * channel(value.blue)
    }

    func testARingKeepsItsHoleInsteadOfBeingFilled() throws {
        // Same flat rim and transparent corners as the disc, but hollow.
        let ring = try image { context, rect in
            context.setFillColor(green)
            context.fillEllipse(in: rect)
            context.setBlendMode(.clear)
            context.fillEllipse(in: rect.insetBy(dx: 40, dy: 40))
        }
        let samples = try XCTUnwrap(AvatarArtSampler.samples(of: ring))
        XCTAssertEqual(samples.interior.count, 5)
        XCTAssertTrue(samples.interior.contains { $0.alpha == 0 }, "the hole is sampled")
        XCTAssertNil(AvatarArtSampler.backplate(of: ring), "a donut is not filled")
        let art = try XCTUnwrap(AtumAvatarArt.decode(data: try png(ring), pixelSide: 128))
        XCTAssertNil(art.backplate)
        // A thin ring around a big hole: the inner points are all in the hole.
        let thin = try image { context, rect in
            context.setFillColor(green)
            context.fillEllipse(in: rect)
            context.setBlendMode(.clear)
            context.fillEllipse(in: rect.insetBy(dx: 12, dy: 12))
        }
        XCTAssertNil(AvatarArtSampler.backplate(of: thin))
        // The solid disc is still filled.
        XCTAssertNotNil(AvatarArtSampler.backplate(of: try disc()))
    }

    func testTheDecoderCachesByContentAndStaysBounded() async throws {
        let decoder = AtumAvatarArtDecoder(capacity: 3)
        func solid(_ shade: CGFloat) throws -> Data {
            try png(try image(64) { context, rect in
                context.setFillColor(CGColor(srgbRed: shade, green: 0.2, blue: 0.4, alpha: 1))
                context.fill(rect)
            })
        }
        let first = try solid(0.1)
        _ = await decoder.decoded(data: first, pixelSide: 64)
        _ = await decoder.decoded(data: first, pixelSide: 64)
        var hits = await decoder.hits
        var misses = await decoder.misses
        XCTAssertEqual(hits, 1, "the same bytes at the same size are decoded once")
        XCTAssertEqual(misses, 1)
        // Equal bytes from another source hit; another size is its own entry.
        _ = await decoder.decoded(data: Data(first), pixelSide: 64)
        _ = await decoder.decoded(data: first, pixelSide: 32)
        hits = await decoder.hits
        misses = await decoder.misses
        XCTAssertEqual(hits, 2)
        XCTAssertEqual(misses, 2)

        for index in 1...8 { _ = await decoder.decoded(data: try solid(0.1 + CGFloat(index) / 20), pixelSide: 64) }
        let count = await decoder.cachedCount
        XCTAssertEqual(count, 3, "never more than its capacity")
        // The oldest was evicted, so it decodes again.
        let before = await decoder.misses
        _ = await decoder.decoded(data: first, pixelSide: 64)
        let after = await decoder.misses
        XCTAssertEqual(after, before + 1)
        let bad = await decoder.decoded(data: Data("not an image".utf8), pixelSide: 64)
        XCTAssertNil(bad)
        let afterBad = await decoder.cachedCount
        XCTAssertEqual(afterBad, 3, "a failed decode is not cached")
    }

    func testLoadDecodesOffTheCallersActorAndMatchesTheSyncResult() async throws {
        let data = try png(try disc())
        let maybe = await AtumAvatarArt.load(data: data, pixelSide: 96)
        let loaded = try XCTUnwrap(maybe)
        XCTAssertNotNil(loaded.backplate)
        let none = await AtumAvatarArt.load(data: Data("nope".utf8), pixelSide: 96)
        XCTAssertNil(none)
    }

    func testCandidateLoaderAdvancesPastAnUndecodableFirstCandidate() async throws {
        let first = try XCTUnwrap(URL(string: "https://cdn.atum.test/first.svg"))
        let second = try XCTUnwrap(URL(string: "https://cdn.atum.test/second.png"))
        let valid = try png(try fullBleed())
        var attempted = [URL]()

        let art = await AtumAvatarCandidateLoader.load(
            remoteCandidates: [
                LiveProductRemoteArt(url: first, sha256: nil),
                LiveProductRemoteArt(url: second, sha256: nil),
            ],
            pixelSide: 96
        ) { candidate in
            attempted.append(candidate.url)
            return candidate.url == first ? Data("not a native image".utf8) : valid
        }

        XCTAssertNotNil(art)
        XCTAssertEqual(attempted, [first, second])
    }

    @MainActor
    func testSeenFaceResolvesAndLoadsAPhotoWhenTheMemberProfileArrives() async throws {
        let reader = ChatReader(userID: "@luna:atum.test", name: "Luna")
        let roomFace = ChatFace.room(.monogram("L"), matrixURI: nil, sha256: nil,
                                     candidates: [], name: "Luna", kind: .assistant)
        let before = ChatFace.reader(reader, kind: .assistant, roomFace: roomFace, members: [:])
        XCTAssertNil(before.matrixAvatarURI)
        let member = ChatInfoMember(userID: reader.userID, name: "Luna", matrixAvatarURI: "mxc://atum.test/luna",
                                    isAssistant: true, isCurrentUser: false)
        let after = ChatFace.reader(reader, kind: .assistant, roomFace: roomFace, members: [reader.userID: member])
        XCTAssertEqual(after.matrixAvatarURI, member.matrixAvatarURI)
        XCTAssertNotEqual(before, after, "profile arrival changes the image request")
        let data = try png(try fullBleed())
        var fetched: [String] = []
        let art = await AtumAvatarCandidateLoader.load(matrixURI: after.matrixAvatarURI, pixelSide: 48,
            loadMatrixThumbnail: { uri, _ in fetched.append(uri); return data }, remoteCandidates: [])
        XCTAssertNotNil(art, "the Seen face resolves actual image bytes, not just a monogram")
        XCTAssertEqual(fetched, ["mxc://atum.test/luna"])
        let incoming = ChatFace.incoming(ChatItem(id: "reply", kind: .message, sender: reader.userID),
                                         kind: .assistant, roomTitle: "Luna", roomFace: roomFace,
                                         members: [reader.userID: member])
        XCTAssertEqual(incoming.matrixAvatarURI, after.matrixAvatarURI)
    }

    @MainActor
    func testSeenFaceUsesNewRosterArtAndPreservesTheMemberPhotoFallback() throws {
        let reader = ChatReader(userID: "@luna:atum.test", name: "Luna")
        let url = try XCTUnwrap(URL(string: "https://images.atum.test/luna.png"))
        let photo = LiveProductAvatar.photo(url: url, fallback: "L")
        let fresh = ChatFace.room(photo, matrixURI: nil, sha256: nil, candidates: [], name: "Luna", kind: .assistant)
        let member = ChatInfoMember(userID: reader.userID, name: "Luna", matrixAvatarURI: "mxc://atum.test/profile",
                                    isAssistant: true, isCurrentUser: false)
        let face = ChatFace.reader(reader, kind: .assistant, roomFace: fresh, members: [reader.userID: member])
        XCTAssertEqual(face.avatar, photo)
        XCTAssertTrue(face.prefersRosterPhoto, "desktop gives an identified agent its current roster photo")
        XCTAssertEqual(face.matrixAvatarURI, member.matrixAvatarURI, "the member photo must not be discarded")
        XCTAssertEqual(AtumAvatarCandidateLoader.candidates(avatar: face.avatar, sha256: face.sha256,
                                                           declared: face.candidates).map(\.url), [url])
    }

    @MainActor
    func testAuthoritativeMemberWithoutPhotoDoesNotBorrowAStaleRoomPhoto() {
        let reader = ChatReader(userID: "@luna:atum.test", name: "Luna", avatarURI: "mxc://atum.test/old-event")
        let room = ChatFace.room(nil, matrixURI: "mxc://atum.test/old-room", sha256: nil,
                                candidates: [], name: "Luna", kind: .assistant)
        let member = ChatInfoMember(userID: reader.userID, name: "Luna", matrixAvatarURI: nil,
                                    isAssistant: true, isCurrentUser: false)
        XCTAssertNil(ChatFace.reader(reader, kind: .assistant, roomFace: room,
                                     members: [reader.userID: member]).matrixAvatarURI)
    }

    func testTheCacheEvictsTheLeastRecentlyUsedEntry() {
        var cache = AvatarArtLRU<String, Int>(capacity: 2)
        cache.insert(1, for: "a")
        cache.insert(2, for: "b")
        XCTAssertEqual(cache.value(for: "a"), 1, "touching a makes b the oldest")
        cache.insert(3, for: "c")
        XCTAssertFalse(cache.contains("b"))
        XCTAssertTrue(cache.contains("a"))
        XCTAssertTrue(cache.contains("c"))
        cache.insert(4, for: "c")
        XCTAssertEqual(cache.count, 2)
        XCTAssertEqual(cache.value(for: "c"), 4)
    }

    func testTheSharedDecoderCarriesTheBackplateOnlyForACutOut() throws {
        let cutOut = try XCTUnwrap(AtumAvatarArt.decode(data: try png(try disc()), pixelSide: 96))
        XCTAssertNotNil(cutOut.backplate)
        let full = try XCTUnwrap(AtumAvatarArt.decode(data: try png(try fullBleed()), pixelSide: 96))
        XCTAssertNil(full.backplate)
        XCTAssertNil(AtumAvatarArt.decode(data: Data("not an image".utf8), pixelSide: 96))
    }
}

// MARK: Roster kinds (needs HomeScreen's `HomeRow`)

/// Which roster rows are an "app" (an official app account), and that a
/// roster row's frame follows its kind.
final class RosterAvatarKindTests: XCTestCase {
    @MainActor
    func testRosterKindsResolveToTheirKitFrame() {
        let kinds: [HomeRow.Kind] = [.atum, .assistant, .app, .person, .group, .invitation]
        for kind in kinds {
            let shape = AtumAvatar.shape(for: kind.avatarKind, size: 52)
            XCTAssertEqual(shape.style, kind.avatarKind == .app ? .continuous : .circular, "\(kind)")
        }
    }

    @MainActor
    func testAnOfficialAppRoomIsASquircleAndAPersonRoomIsACircle() {
        let app = HomeRow(product: LiveProductRoom(id: "!andy:atum.test", kind: .agent, title: "Andy",
                                                   isAppBotRoom: true), locale: Locale(identifier: "vi"))
        let appByID = HomeRow(product: LiveProductRoom(id: "app:demoza", kind: .agent, title: "Demoza"),
                              locale: Locale(identifier: "vi"))
        let person = HomeRow(product: LiveProductRoom(id: "!anh:atum.test", kind: .people, title: "Anh"),
                             locale: Locale(identifier: "vi"))
        XCTAssertEqual(app.kind, .app, "a catalog bot room is an app")
        XCTAssertEqual(appByID.kind, .app, "a coming-soon catalog entry (`app:` id) is an app")
        XCTAssertEqual(person.kind, .person)
        XCTAssertEqual(AvatarShapePolicy.frame(for: app.kind.avatarKind), .squircle)
        XCTAssertEqual(AvatarShapePolicy.frame(for: person.kind.avatarKind), .circle)
    }

    // MARK: Assistant marks (HC-1, desktop `at/assistant-avatar.tsx`)

    private let violetStar = AgentMark(shape: .star, color: .violet)

    @MainActor
    func testAMarkAssistantRowCarriesItsMarkAndAPhotoOrOtherKindDoesNot() {
        let locale = Locale(identifier: "en")
        let marked = HomeRow(product: LiveProductRoom(
            id: "!nova:atum.test", kind: .agent, title: "Nova", avatar: .mark(violetStar),
            assistant: LiveProductAssistantMetadata(id: "nova", isDefault: false, order: 1)), locale: locale)
        XCTAssertEqual(marked.kind, .assistant)
        XCTAssertEqual(marked.mark, violetStar, "`.mark` is no longer dropped on Home")
        XCTAssertNil(marked.avatarURL)

        let photo = HomeRow(product: LiveProductRoom(
            id: "!pic:atum.test", kind: .agent, title: "Pic",
            avatar: .photo(url: URL(string: "https://images.atum.test/pic.jpg")!, fallback: "P"),
            assistant: LiveProductAssistantMetadata(id: "pic", isDefault: false, order: 2)), locale: locale)
        XCTAssertNil(photo.mark)
        XCTAssertNotNil(photo.avatarURL)

        let primary = HomeRow(product: LiveProductRoom(
            id: "!atum:atum.test", kind: .agent, title: "Atum", avatar: .eclipse,
            assistant: LiveProductAssistantMetadata(id: "atum", isDefault: true, order: 0)), locale: locale)
        XCTAssertEqual(primary.kind, .atum)
        XCTAssertNil(primary.mark, "the main assistant wears Atum's logo, never a mark")
        XCTAssertTrue(primary.showsMainAssistantBadge)
        XCTAssertFalse(marked.showsMainAssistantBadge)

        let app = HomeRow(id: "!moon", kind: .app, name: "Moon", mark: violetStar)
        XCTAssertNil(app.mark, "an app is a catalog tile, never a mark")
    }

    @MainActor
    func testTheMarkSurvivesTheColdLaunchSnapshot() throws {
        let row = HomeRow(id: "!nova", kind: .assistant, name: "Nova", mark: violetStar)
        let snapshot = row.snapshotRow
        XCTAssertEqual(snapshot.mark, .init(shape: "star", color: "violet"))
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(ChatListSnapshot.Room.self, from: data)
        XCTAssertEqual(HomeRow(snapshot: decoded).mark, violetStar)

        var unknown = snapshot
        unknown.mark = .init(shape: "blob", color: "violet")
        XCTAssertNil(HomeRow(snapshot: unknown).mark, "an unknown shape draws the initial")

        let merged = ChatListSnapshot.merged(cached: [HomeRow(id: "!nova", kind: .assistant, name: "Nova").snapshotRow],
                                             live: [snapshot], liveIsAuthoritative: false)
        XCTAssertEqual(merged.first?.mark, snapshot.mark, "a live mark reaches a cached row")
    }

    func testAvatarTreatmentFollowsDesktopOrder() {
        XCTAssertEqual(AtumAvatar.treatment(kind: .assistant, hasArt: true, mark: violetStar, name: "Nova"),
                       .image, "a photo wins")
        XCTAssertEqual(AtumAvatar.treatment(kind: .assistant, hasArt: false, mark: violetStar, name: "Nova"),
                       .mark(violetStar))
        XCTAssertEqual(AtumAvatar.treatment(kind: .atum, hasArt: false, mark: violetStar, name: "Atum"),
                       .brand)
        XCTAssertEqual(AtumAvatar.treatment(kind: .assistant, hasArt: false, mark: nil, name: "Nova"),
                       .monogram("N"))
        XCTAssertEqual(AtumAvatar.treatment(kind: .app, hasArt: false, mark: violetStar, name: "Moon"),
                       .monogram("M"))
    }
}

/// Owner report, 25 Nov 2026: opening a chat blinked the agent's photo out and
/// back. Every face started with no art and cleared it on each source change,
/// so the title, greeting and transcript faces drew one placeholder frame even
/// when Home had just decoded the same photo. `AtumAvatarArtMemo` seeds the
/// first frame and `AtumAvatarArtTransition` keeps a same-person photo.
@MainActor
final class AvatarArtMemoTests: XCTestCase {
    /// Distinct arts, told apart by their backplate.
    private func art(_ color: Color) -> AtumAvatarArt { AtumAvatarArt(image: Image(systemName: "circle"), backplate: color) }

    private let photoURL = URL(string: "https://images.atum.test/luna.png")!

    func testTheHomeRowAndTheChatTitleListTheSameSources() {
        let home = HomeRow(id: "!luna", kind: .assistant, name: "Luna", avatarURL: photoURL,
                           matrixAvatarURL: "mxc://atum.test/luna", avatarSHA256: "abc")
        let info = ChatInfoPresentation(roomID: "!luna", title: "Luna", kind: .assistant,
                                        avatar: .photo(url: photoURL, fallback: "L"),
                                        matrixAvatarURI: "mxc://atum.test/luna", avatarSHA256: "abc")
        XCTAssertEqual(home.avatarSource, info.avatarSource,
                       "the row and the title read one memo entry for the same room")
        let face = ChatFace.room(info.avatar, matrixURI: info.matrixAvatarURI, sha256: info.avatarSHA256,
                                 candidates: [], name: "Luna", kind: .assistant)
        XCTAssertEqual(face.source.origins(matrixLoads: true), [
            .remote(LiveProductRemoteArt(url: photoURL, sha256: "abc")), .matrix("mxc://atum.test/luna"),
        ], "an agent's transcript face prefers its roster photo, as desktop")
        XCTAssertEqual(info.avatarSource.origins(matrixLoads: false),
                       [.remote(LiveProductRemoteArt(url: photoURL, sha256: "abc"))],
                       "Matrix media counts only when the caller can load it")
    }

    func testAPhotoHomeDecodedSeedsTheChatTitleAsFinal() {
        let memo = AtumAvatarArtMemo(capacity: 8)
        let source = AtumAvatarSource(matrixURI: "mxc://atum.test/luna", avatar: nil, sha256: nil, declared: [])
        XCTAssertNil(memo.hit(for: source, pixelSide: 96, matrixLoads: true))
        // Home decodes its 72 pt thumbnail (216 px).
        memo.store(art(.red), origin: .matrix("mxc://atum.test/luna"), pixelSide: 216)
        let title = memo.hit(for: source, pixelSide: AtumAvatar.thumbnailPixelSide(for: 32), matrixLoads: true)
        XCTAssertEqual(title?.art.backplate, .red, "the 32 pt title wears it on its first frame")
        XCTAssertEqual(title?.isFinal, true, "and needs no load: the copy is sharper than it asks for")
        let larger = memo.hit(for: source, pixelSide: 300, matrixLoads: true)
        XCTAssertEqual(larger?.art.backplate, .red, "a bigger face shows the smaller copy meanwhile")
        XCTAssertEqual(larger?.isFinal, false, "and still loads its own size")
    }

    func testASecondChoiceSourceIsShownButNotFinal() {
        let memo = AtumAvatarArtMemo(capacity: 8)
        let face = ChatFace.room(.photo(url: photoURL, fallback: "L"), matrixURI: "mxc://atum.test/luna",
                                 sha256: nil, candidates: [], name: "Luna", kind: .assistant)
        memo.store(art(.blue), origin: .matrix("mxc://atum.test/luna"), pixelSide: 216)
        let hit = memo.hit(for: face.source, pixelSide: 72, matrixLoads: true)
        XCTAssertEqual(hit?.art.backplate, .blue, "the Matrix photo stands in for the roster photo")
        XCTAssertEqual(hit?.isFinal, false, "the roster photo, its first choice, still loads")
        memo.store(art(.green), origin: .remote(LiveProductRemoteArt(url: photoURL, sha256: nil)), pixelSide: 72)
        let after = memo.hit(for: face.source, pixelSide: 72, matrixLoads: true)
        XCTAssertEqual(after?.art.backplate, .green)
        XCTAssertEqual(after?.isFinal, true)
    }

    func testTheMemoKeepsTheSharpestCopyAndStaysBounded() {
        let memo = AtumAvatarArtMemo(capacity: 2)
        let origin = AtumAvatarArtOrigin.matrix("mxc://atum.test/a")
        let source = AtumAvatarSource(matrixURI: "mxc://atum.test/a", avatar: nil, sha256: nil, declared: [])
        memo.store(art(.red), origin: origin, pixelSide: 216)
        memo.store(art(.blue), origin: origin, pixelSide: 72)
        XCTAssertEqual(memo.hit(for: source, pixelSide: 200, matrixLoads: true)?.art.backplate, .red,
                       "a smaller decode never replaces a sharper one")
        memo.store(art(.green), origin: origin, pixelSide: 216)
        XCTAssertEqual(memo.hit(for: source, pixelSide: 200, matrixLoads: true)?.art.backplate, .green,
                       "a same-size decode is the newer photo")
        memo.store(art(.blue), origin: .matrix("mxc://atum.test/b"), pixelSide: 72)
        memo.store(art(.blue), origin: .matrix("mxc://atum.test/c"), pixelSide: 72)
        XCTAssertEqual(memo.count, 2)
        XCTAssertNil(memo.hit(for: source, pixelSide: 72, matrixLoads: true), "the least recently used went")
    }

    func testASamePersonSourceChangeKeepsThePhotoUntilTheNewOneIsReady() {
        let old = art(.red)
        let kept = AtumAvatarArtTransition.start(hit: nil, current: old, sameIdentity: true, hasSource: true)
        XCTAssertEqual(kept?.backplate, .red, "the room face becoming the room info's face keeps its photo")
        let seeded = AtumAvatarArtTransition.start(hit: art(.green), current: old, sameIdentity: true, hasSource: true)
        XCTAssertEqual(seeded?.backplate, .green, "an already-decoded new photo shows at once")
        XCTAssertNil(AtumAvatarArtTransition.start(hit: nil, current: old, sameIdentity: false, hasSource: true),
                     "a different person never wears the former face's photo")
        XCTAssertNil(AtumAvatarArtTransition.start(hit: nil, current: old, sameIdentity: true, hasSource: false),
                     "a removed photo shows the monogram")
        XCTAssertEqual(AtumAvatarArtTransition.finish(loaded: art(.blue), hit: old)?.backplate, .blue)
        XCTAssertEqual(AtumAvatarArtTransition.finish(loaded: nil, hit: old)?.backplate, .red,
                       "a failed sharper load keeps the memo's copy")
        XCTAssertNil(AtumAvatarArtTransition.finish(loaded: nil, hit: nil))
    }

    func testTheRoomFaceKeepsItsIdentityWhenTheRoomInfoArrives() {
        let before = ChatFace.room(.photo(url: photoURL, fallback: "L"), matrixURI: nil, sha256: nil,
                                   candidates: [], name: "Luna", kind: .assistant)
        let after = ChatFace.room(.photo(url: photoURL, fallback: "L"), matrixURI: "mxc://atum.test/luna",
                                  sha256: "abc", candidates: [], name: "Luna", kind: .assistant)
        XCTAssertNotEqual(before.source, after.source, "the info's sources are a new request")
        XCTAssertEqual(before.identity, after.identity, "but the same person, so the photo stays")
    }

    // MARK: Review r1 (fix round 2)

    private func pngData() throws -> Data {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        return try XCTUnwrap(UIImage(cgImage: try XCTUnwrap(context.makeImage())).pngData())
    }

    /// A Matrix URI is not a secret: account B asking for the URI account A
    /// decoded must not be served A's bitmap, on its first frame or ever.
    func testSignOutEmptiesTheMemoAndASwitchedAccountStartsEmpty() {
        let memo = AtumAvatarArtMemo(capacity: 8)
        let source = AtumAvatarSource(matrixURI: "mxc://atum.test/shared", avatar: nil, sha256: nil, declared: [])
        memo.beginAccountScope("@a:atum.test")
        memo.store(art(.red), origin: .matrix("mxc://atum.test/shared"), pixelSide: 216)
        memo.store(art(.blue), origin: .remote(LiveProductRemoteArt(url: photoURL, sha256: nil)), pixelSide: 216)
        memo.beginAccountScope("@a:atum.test")
        XCTAssertNotNil(memo.hit(for: source, pixelSide: 96, matrixLoads: true),
                        "the same account starting its product again keeps its faces")

        memo.endAccountScope()
        XCTAssertEqual(memo.count, 0, "sign-out drops every decoded face")
        XCTAssertNil(memo.hit(for: source, pixelSide: 96, matrixLoads: true))

        memo.beginAccountScope("@a:atum.test")
        memo.store(art(.red), origin: .matrix("mxc://atum.test/shared"), pixelSide: 216)
        memo.beginAccountScope("@b:atum.test")
        XCTAssertNil(memo.hit(for: source, pixelSide: 96, matrixLoads: true),
                     "an account switch without a sign-out in between drops A's faces too")
    }

    func testADecodeFromASignedOutAccountIsNeitherRememberedNorShown() {
        let memo = AtumAvatarArtMemo(capacity: 8)
        let source = AtumAvatarSource(matrixURI: "mxc://atum.test/shared", avatar: nil, sha256: nil, declared: [])
        memo.beginAccountScope("@a:atum.test")
        let scopeA = memo.scope
        memo.endAccountScope()
        XCTAssertFalse(memo.store(art(.red), origin: .matrix("mxc://atum.test/shared"), pixelSide: 216,
                                  scope: scopeA))
        memo.beginAccountScope("@b:atum.test")
        XCTAssertFalse(memo.store(art(.red), origin: .matrix("mxc://atum.test/shared"), pixelSide: 216,
                                  scope: scopeA), "nor once account B has begun")
        XCTAssertNil(memo.hit(for: source, pixelSide: 96, matrixLoads: true))
        XCTAssertTrue(memo.store(art(.green), origin: .matrix("mxc://atum.test/shared"), pixelSide: 216,
                                 scope: memo.scope))
        XCTAssertEqual(memo.hit(for: source, pixelSide: 96, matrixLoads: true)?.art.backplate, .green)
    }

    func testAnInFlightLoadThatOutlivesSignOutDoesNotWriteTheMemo() async throws {
        let memo = AtumAvatarArtMemo(capacity: 8)
        let data = try pngData()
        let source = AtumAvatarSource(matrixURI: "mxc://atum.test/shared", avatar: nil, sha256: nil, declared: [])
        memo.beginAccountScope("@a:atum.test")
        // The thumbnail arrives after account A signed out and B signed in.
        let outcome = await memo.load(source: source, pixelSide: 48, loadMatrixThumbnail: { _, _ in
            await memo.endAccountScope()
            await memo.beginAccountScope("@b:atum.test")
            return data
        })
        guard case .scopeEnded = outcome else { return XCTFail("expected .scopeEnded, got \(outcome)") }
        XCTAssertEqual(memo.count, 0, "A's decode never reaches B's memo")
        XCTAssertNil(memo.hit(for: source, pixelSide: 48, matrixLoads: true))

        let current = await memo.load(source: source, pixelSide: 48, loadMatrixThumbnail: { _, _ in data })
        guard case .loaded = current else { return XCTFail("expected .loaded, got \(current)") }
        XCTAssertEqual(memo.hit(for: source, pixelSide: 48, matrixLoads: true)?.isFinal, true,
                       "B's own load is remembered")
    }

    func testASmallerSeedIsReplacedWhenTheLargerLoadSucceedsAndKeptWhenItFails() async throws {
        let memo = AtumAvatarArtMemo(capacity: 8)
        let data = try pngData()
        let source = AtumAvatarSource(matrixURI: "mxc://atum.test/luna", avatar: nil, sha256: nil, declared: [])
        memo.store(art(.red), origin: .matrix("mxc://atum.test/luna"), pixelSide: 96)
        let seed = try XCTUnwrap(memo.hit(for: source, pixelSide: 192, matrixLoads: true))
        XCTAssertEqual(seed.art.backplate, .red, "the 64 pt greeting wears the title's copy at once")
        XCTAssertFalse(seed.isFinal, "and still asks for its own size")

        let failed = await memo.load(source: source, pixelSide: 192, loadMatrixThumbnail: { _, _ in nil })
        guard case .failed = failed else { return XCTFail("expected .failed, got \(failed)") }
        XCTAssertEqual(AtumAvatarArtTransition.finish(loaded: nil, hit: seed.art)?.backplate, .red,
                       "a failed larger load keeps the smaller copy")

        let loaded = await memo.load(source: source, pixelSide: 192, loadMatrixThumbnail: { _, _ in data })
        guard case let .loaded(larger) = loaded else { return XCTFail("expected .loaded, got \(loaded)") }
        XCTAssertNotEqual(larger.backplate, .red)
        let after = memo.hit(for: source, pixelSide: 192, matrixLoads: true)
        XCTAssertEqual(after?.isFinal, true, "the larger decode replaces the seed")
        XCTAssertEqual(after?.art.backplate, larger.backplate)
    }

    /// A group row or Seen mark starts as a `.person` face from the event or
    /// receipt, then resolves as a `.member` with a new photo URI once the
    /// member list loads: the same Matrix user, so the photo stays.
    func testTheSameMatrixUserKeepsTheirPhotoAcrossAKindChange() {
        let reader = ChatReader(userID: "@minh:atum.test", name: "Minh", avatarURI: "mxc://atum.test/receipt")
        let before = ChatFace.reader(reader, kind: .group, roomFace: nil, members: [:])
        let member = ChatInfoMember(userID: reader.userID, name: "Minh Nguyen",
                                    matrixAvatarURI: "mxc://atum.test/member", isAssistant: false,
                                    isCurrentUser: false)
        let after = ChatFace.reader(reader, kind: .group, roomFace: nil, members: [reader.userID: member])
        XCTAssertEqual(before.kind, .person)
        XCTAssertEqual(after.kind, .member(isApp: false, isAssistant: false))
        XCTAssertNotEqual(before.source, after.source)
        XCTAssertEqual(before.identity, after.identity, "one Matrix user, whatever kind and name")

        let sent = ChatItem(id: "m1", kind: .message, sender: reader.userID)
        let row = ChatFace.incoming(sent, kind: .group, roomTitle: "Team", roomFace: nil, members: [:])
        let resolved = ChatFace.incoming(sent, kind: .group, roomTitle: "Team", roomFace: nil,
                                         members: [reader.userID: member])
        XCTAssertEqual(row.identity, resolved.identity, "the transcript row too")
        XCTAssertEqual(row.identity, before.identity, "and the row and Seen mark are one person")

        let old = art(.red)
        XCTAssertEqual(AtumAvatarArtTransition.render(stored: old, sameIdentity: before.identity == after.identity,
                                                      hasSource: true, hit: { nil })?.backplate, .red,
                       "the first frame after the change still wears the photo")
        XCTAssertEqual(AtumAvatarArtTransition.start(hit: nil, current: old,
                                                     sameIdentity: before.identity == after.identity,
                                                     hasSource: true)?.backplate, .red)

        let other = ChatFace.reader(ChatReader(userID: "@lan:atum.test", name: "Minh"), kind: .group,
                                    roomFace: nil, members: [:])
        XCTAssertNotEqual(other.identity, before.identity, "a namesake is a different person")
        let title = ChatFace.room(nil, matrixURI: nil, sha256: nil, candidates: [], name: "Team", kind: .group,
                                  roomID: "!team")
        let titled = ChatFace.room(nil, matrixURI: "mxc://atum.test/team", sha256: nil, candidates: [],
                                   name: "Team Space", kind: .group, roomID: "!team")
        XCTAssertEqual(title.identity, titled.identity, "the room face survives its title changing")
    }

    /// The body decides synchronously: a reused view never draws the former
    /// person's photo for the frame before its task runs.
    func testADifferentPersonOrARemovedPhotoClearsOnTheFirstFrame() {
        let old = art(.red)
        XCTAssertNil(AtumAvatarArtTransition.render(stored: old, sameIdentity: false, hasSource: true,
                                                    hit: { nil }),
                     "a different person never wears the former face's photo")
        XCTAssertEqual(AtumAvatarArtTransition.render(stored: old, sameIdentity: false, hasSource: true,
                                                      hit: { self.art(.green) })?.backplate, .green,
                       "the new person's memoised photo shows instead")
        XCTAssertNil(AtumAvatarArtTransition.render(stored: old, sameIdentity: true, hasSource: false,
                                                    hit: { self.art(.green) }),
                     "a removed photo shows the placeholder at once")
        XCTAssertEqual(AtumAvatarArtTransition.render(stored: nil, sameIdentity: true, hasSource: true,
                                                      hit: { self.art(.green) })?.backplate, .green)
    }

    func testTheTrackedLoaderReportsWhichSourceDecoded() async throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let data = try XCTUnwrap(UIImage(cgImage: try XCTUnwrap(context.makeImage())).pngData())
        let source = AtumAvatarSource(matrixURI: "mxc://atum.test/luna", avatar: nil, sha256: nil, declared: [])
        let loaded = await AtumAvatarCandidateLoader.load(source: source, pixelSide: 48,
                                                          loadMatrixThumbnail: { _, _ in data })
        XCTAssertEqual(loaded?.origin, .matrix("mxc://atum.test/luna"))
        let none = await AtumAvatarCandidateLoader.load(source: source, pixelSide: 48,
                                                        loadMatrixThumbnail: { _, _ in nil })
        XCTAssertNil(none)
    }
}
