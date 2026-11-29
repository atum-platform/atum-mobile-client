@testable import AtumMobile
import AtumChat
import UIKit
import XCTest

/// R16 lane C (`docs/ports/r16-l4c-first-paint.md`): the pure rules behind
/// the chat's first frame.
@MainActor
final class ChatFirstPaintTests: XCTestCase {
    // MARK: The cold-room mark

    func testColdMarkWaitsOnlyForAnEmptyTranscriptBeforeTheStart() {
        let row = ChatRow(item: ChatItem(id: "m", kind: .message, body: "hi"))
        XCTAssertTrue(TranscriptColdOpen.waits(rows: [], pagination: .idle(hitTimelineStart: false),
                                               availability: .automatic))
        XCTAssertTrue(TranscriptColdOpen.waits(rows: [], pagination: .paginating, availability: .automatic))
        // Rows on screen: never a mark.
        XCTAssertFalse(TranscriptColdOpen.waits(rows: [row], pagination: .paginating, availability: .automatic))
        // The start of the room is reached: that is the empty state.
        XCTAssertFalse(TranscriptColdOpen.waits(rows: [], pagination: .idle(hitTimelineStart: true),
                                                availability: .automatic))
        // Lane A says there is no local timeline: no endless mark.
        XCTAssertFalse(TranscriptColdOpen.waits(rows: [], pagination: .idle(hitTimelineStart: false),
                                                availability: .unavailable))
        XCTAssertEqual(TranscriptColdOpen.delay, .milliseconds(500))
    }

    // MARK: The header seed

    func testSeedDrawsWhatTheRoomInfoLaterDraws() {
        let uri = "mxc://example.test/face"
        let info = ChatInfoPresentation(roomID: "!r:example.test", title: "Lan", kind: .person,
                                        avatar: .monogram("L"), matrixAvatarURI: uri)
        let seed = ChatHeaderSeed(roomID: "!r:example.test", title: "Lan", avatar: .monogram("L"),
                                  matrixAvatarURI: uri)
        let fromInfo = ChatHeaderIdentity(info: info)
        let fromSeed = ChatHeaderIdentity(seed: seed, kind: .person)
        XCTAssertEqual(fromSeed.roomID, fromInfo.roomID)
        XCTAssertEqual(fromSeed.title, fromInfo.title)
        XCTAssertEqual(fromSeed.subtitle, fromInfo.subtitle)
        XCTAssertEqual(fromSeed.avatarKind, fromInfo.avatarKind)
        XCTAssertEqual(fromSeed.avatarSource, fromInfo.avatarSource, "the seed would read another memo entry")
        XCTAssertEqual(fromSeed.isFounder, fromInfo.isFounder)
    }

    func testSeedFromTheOpenedRowKeepsItsFaceSourcesAndAtumsEclipse() {
        let room = LiveProductRoom(id: "!a:example.test", kind: .agent, title: "Atum", avatar: .eclipse,
                                   matrixAvatarURL: "mxc://example.test/atum", avatarSHA256: "abc")
        let seed = ChatHeaderSeed(room: room, subtitle: "  Plans\nthe week  ")
        XCTAssertEqual(seed.matrixAvatarURI, "mxc://example.test/atum")
        XCTAssertEqual(seed.avatarSHA256, "abc")
        let identity = ChatHeaderIdentity(seed: seed, kind: .assistant)
        XCTAssertEqual(identity.avatarKind, .atum)
        XCTAssertTrue(identity.isAssistant)
        XCTAssertEqual(identity.subtitle, "Plans the week", "the header line is one trimmed line")
        XCTAssertFalse(identity.isApp)
        XCTAssertNil(identity.appSeal)
    }

    func testAnAppSeedCarriesItsSealAndOthersNone() {
        let seed = ChatHeaderSeed(roomID: "!b:example.test", title: "Moon", appVerification: .official)
        XCTAssertEqual(ChatHeaderIdentity(seed: seed, kind: .appBot).appSeal, .official)
        XCTAssertNil(ChatHeaderIdentity(seed: seed, kind: .person).appSeal)
    }

    // MARK: Decoded photos

    func testDecodedPhotosFollowTheAccountScope() {
        let memo = ChatMediaDecodedMemo(capacity: 4, maximumBytes: 1 << 24)
        let shared = AtumAvatarArtMemo.shared
        defer { shared.endAccountScope() }
        shared.beginAccountScope("@r16c-a:example.test")
        let scopeA = shared.scope
        let key = ChatMediaDecodedMemo.key(account: "@r16c-a:example.test", handle: "mxc://x/1", width: 30, height: 30)
        memo.store(Self.image(), for: key, scope: scopeA)
        XCTAssertNotNil(memo.image(for: key))

        // Another account: everything the first one decoded is gone, and a
        // decode that began under the first account is dropped.
        shared.beginAccountScope("@r16c-b:example.test")
        XCTAssertNil(memo.image(for: key))
        memo.store(Self.image(), for: key, scope: scopeA)
        XCTAssertNil(memo.image(for: key), "a late decode from a signed-out account was kept")
        XCTAssertNotEqual(key, ChatMediaDecodedMemo.key(account: "@r16c-b:example.test", handle: "mxc://x/1",
                                                        width: 30, height: 30))
    }

    func testDecodedPhotosAreBounded() {
        let memo = ChatMediaDecodedMemo(capacity: 2, maximumBytes: 1 << 24)
        let scope = AtumAvatarArtMemo.shared.scope
        for index in 0..<3 {
            memo.store(Self.image(), for: "k\(index)", scope: scope)
        }
        XCTAssertEqual(memo.count, 2)
        XCTAssertNil(memo.image(for: "k0"), "the oldest photo was not evicted")
        XCTAssertNotNil(memo.image(for: "k2"))
    }

    // MARK: Home

    func testHomeAnimatesOnlyLiveReorders() {
        XCTAssertNil(HomeRowMotion.animatedOrder(ids: ["a", "b"], liveSettled: false),
                     "the cached → live swap would slide rows")
        XCTAssertEqual(HomeRowMotion.animatedOrder(ids: ["a", "b"], liveSettled: true), ["a", "b"])
        XCTAssertEqual(HomePresentation(state: .ready).rowsProvenance, .live)
    }

    private static func image() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4), format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
    }
}
