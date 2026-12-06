import AtumChat
import AtumNativeAPI
import Foundation
import XCTest

struct WidgetStoreFixture: Sendable {
    static let generation = WidgetSnapshot.generation(for: UUID(uuidString: "12345678-1234-5678-ABCD-ABCDEFABCDEF")!)
    static let otherGeneration = WidgetSnapshot.generation(for: UUID(uuidString: "12345678-1234-5678-ABCD-ABCDEFABCDE0")!)
    static let now = Date(timeIntervalSinceReferenceDate: 123_456)

    let container: URL
    var root: URL { container.appendingPathComponent("AtumWidgets", isDirectory: true) }
    var directory: URL { root.appendingPathComponent(Self.generation, isDirectory: true) }
    var store: WidgetSnapshotStore { WidgetSnapshotStore(root: root) }

    init() throws {
        container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: container) }

    static func chat(_ index: Int, generation: String = WidgetStoreFixture.generation, name: String? = nil,
                     faceFile: String? = nil) -> WidgetSnapshot.Identity.Chat {
        let room = "!chat-\(index):example.test"
        return .init(id: WidgetSnapshot.roomKey(generation: generation, roomID: room), roomID: room,
                     kind: index == 0 ? .atum : .person, name: name ?? "Chat \(index)",
                     faceFile: faceFile, latestEventAt: now, isAtum: index == 0)
    }

    static func snapshot(generation: String = WidgetStoreFixture.generation, chats: [WidgetSnapshot.Identity.Chat]? = nil)
        -> (WidgetSnapshot.Counts, WidgetSnapshot.Identity) {
        let chats = chats ?? [chat(0, generation: generation)]
        let marks = Dictionary(uniqueKeysWithValues: chats.map { ($0.id, WidgetSnapshot.Mark.mention(4)) })
        return (.init(state: .signedIn, generation: generation, observedAt: now, writtenAt: now,
                      appIconCount: 319, marks: marks, atumRoomKey: chats.first(where: \.isAtum)?.id),
                .init(generation: generation, chats: chats))
    }
}

final class WidgetSnapshotTests: XCTestCase {
    func testCodableRoundTripKeepsIdentityOutOfCounts() throws {
        let face = WidgetSnapshotStore.faceFileName(identity: "sample")
        let (counts, identity) = WidgetStoreFixture.snapshot(chats: [WidgetStoreFixture.chat(0, name: "Private Name", faceFile: face)])
        let fixture = try WidgetStoreFixture()
        defer { fixture.cleanUp() }
        let ticket = try fixture.store.ticket(for: identity.generation, observedAt: WidgetStoreFixture.now)
        XCTAssertTrue(try fixture.store.commit(counts, identity, faces: [:], ticket: ticket))
        XCTAssertFalse(try fixture.store.commit(counts, identity, faces: [:], ticket: ticket))
        XCTAssertEqual(fixture.store.readCounts(), counts)
        XCTAssertEqual(fixture.store.readIdentity(), identity)

        let bytes = try Data(contentsOf: fixture.directory.appendingPathComponent("counts.json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["schemaVersion", "state", "generation", "commitID", "observedAt", "writtenAt", "appIconCount", "marks", "atumRoomKey"])
        XCTAssertEqual(Set(try XCTUnwrap(json["marks"] as? [String: Any]).keys), [identity.chats[0].id])
        let encoded = String(decoding: bytes, as: UTF8.self)
        for privateValue in [identity.chats[0].name, identity.chats[0].roomID, face] {
            XCTAssertFalse(encoded.contains(privateValue))
        }

        let signedOut = WidgetSnapshot.Counts.signedOut(at: WidgetStoreFixture.now)
        XCTAssertEqual(try JSONDecoder().decode(WidgetSnapshot.Counts.self, from: JSONEncoder().encode(signedOut)), signedOut)
        XCTAssertNil(signedOut.generation)
        XCTAssertEqual(signedOut.state, .signedOut)
        XCTAssertEqual(signedOut.appIconCount, 0)
    }

    func testAllBadgeMarksRoundTrip() throws {
        for badge in [Badge.mention(7), .count(3), .dot, .quietDot, .none] {
            let mark = WidgetSnapshot.Mark(badge)
            let bytes = try JSONEncoder().encode(mark)
            XCTAssertEqual(try JSONDecoder().decode(WidgetSnapshot.Mark.self, from: bytes).badge, badge)
        }
    }

    func testFreshnessUsesObservationAndIncludesSixHourBoundary() {
        var (counts, _) = WidgetStoreFixture.snapshot()
        let boundary = WidgetStoreFixture.now.addingTimeInterval(21_600)
        counts.writtenAt = boundary
        XCTAssertFalse(counts.isOld(now: boundary.addingTimeInterval(-1)))
        XCTAssertTrue(counts.isOld(now: boundary))
        XCTAssertTrue(counts.isOld(now: boundary.addingTimeInterval(1)))
        counts.observedAt = nil
        XCTAssertTrue(counts.isOld(now: WidgetStoreFixture.now))
    }

    func testCommitUsesObservationCapturedBeforeDebounce() throws {
        let fixture = try WidgetStoreFixture()
        defer { fixture.cleanUp() }
        let (initialCounts, identity) = WidgetStoreFixture.snapshot()
        var counts = initialCounts
        let observedAt = WidgetStoreFixture.now
        let ticket = try fixture.store.ticket(for: identity.generation, observedAt: observedAt)
        let writtenAt = observedAt.addingTimeInterval(5)
        counts.observedAt = writtenAt
        counts.writtenAt = writtenAt
        try fixture.store.commit(counts, identity, faces: [:], ticket: ticket)

        let published = try XCTUnwrap(fixture.store.readCounts())
        XCTAssertEqual(ticket.observedAt, observedAt)
        XCTAssertEqual(published.observedAt, observedAt)
        XCTAssertEqual(published.writtenAt, writtenAt)
        XCTAssertTrue(published.isOld(now: observedAt.addingTimeInterval(WidgetSnapshot.oldAfter)))
    }

    func testBoundsPreserveHomeOrderAndAuthoritativeTotal() throws {
        let fixture = try WidgetStoreFixture()
        defer { fixture.cleanUp() }
        let grapheme = "👩🏽‍💻"
        let longName = String(repeating: grapheme, count: 70)
        let chats = (0...24).reversed().map { WidgetStoreFixture.chat($0, name: "  \(longName) \n") }
        let (counts, identity) = WidgetStoreFixture.snapshot(chats: chats)
        let ticket = try fixture.store.ticket(for: identity.generation, observedAt: WidgetStoreFixture.now)
        XCTAssertTrue(try fixture.store.commit(counts, identity, faces: [:], ticket: ticket))
        let readCounts = try XCTUnwrap(fixture.store.readCounts())
        let readIdentity = try XCTUnwrap(fixture.store.readIdentity())
        XCTAssertEqual(readIdentity.chats.map(\.id), Array(chats.prefix(24).map(\.id)))
        XCTAssertEqual(readIdentity.chats.first?.name, String(repeating: grapheme, count: 64))
        XCTAssertEqual(readCounts.marks.count, 24)
        XCTAssertNil(readCounts.marks[chats[24].id])
        XCTAssertNil(readCounts.atumRoomKey)
        XCTAssertEqual(readCounts.marks[chats[0].id], .mention(4))
        XCTAssertEqual(readCounts.appIconCount, counts.appIconCount)
    }

    func testReadsRejectSchemaAndGenerationMismatchIndependently() throws {
        let fixture = try WidgetStoreFixture()
        defer { fixture.cleanUp() }
        let (counts, identity) = WidgetStoreFixture.snapshot()
        let ticket = try fixture.store.ticket(for: identity.generation, observedAt: WidgetStoreFixture.now)
        try fixture.store.commit(counts, identity, faces: [:], ticket: ticket)
        let countsFile = fixture.directory.appendingPathComponent("counts.json")
        let identityFile = fixture.directory.appendingPathComponent("identity.json")
        let encoder = JSONEncoder()

        var changedCounts = counts
        changedCounts.schemaVersion -= 1
        try encoder.encode(changedCounts).write(to: countsFile)
        XCTAssertNil(fixture.store.readCounts())
        XCTAssertEqual(fixture.store.readIdentity(), identity)
        changedCounts.schemaVersion = counts.schemaVersion
        changedCounts.generation = WidgetStoreFixture.otherGeneration
        try encoder.encode(changedCounts).write(to: countsFile)
        XCTAssertNil(fixture.store.readCounts())
        try encoder.encode(counts).write(to: countsFile)

        var changedIdentity = identity
        changedIdentity.schemaVersion -= 1
        try encoder.encode(changedIdentity).write(to: identityFile)
        XCTAssertNil(fixture.store.readIdentity())
        XCTAssertEqual(fixture.store.readCounts(), counts)
        changedIdentity.schemaVersion = identity.schemaVersion
        changedIdentity.generation = WidgetStoreFixture.otherGeneration
        try encoder.encode(changedIdentity).write(to: identityFile)
        XCTAssertNil(fixture.store.readIdentity())
    }

    func testOversizeJSONAndMissingIdentityDoNotLeakOrHideOtherFile() throws {
        let fixture = try WidgetStoreFixture()
        defer { fixture.cleanUp() }
        let (counts, identity) = WidgetStoreFixture.snapshot()
        let ticket = try fixture.store.ticket(for: identity.generation, observedAt: WidgetStoreFixture.now)
        try fixture.store.commit(counts, identity, faces: [:], ticket: ticket)
        let identityFile = fixture.directory.appendingPathComponent("identity.json")
        let countsFile = fixture.directory.appendingPathComponent("counts.json")

        let identityBytes = try Data(contentsOf: identityFile)
        try (identityBytes + Data(repeating: 32, count: 256 * 1_024)).write(to: identityFile)
        XCTAssertNil(fixture.store.readIdentity())
        XCTAssertEqual(fixture.store.readCounts(), counts)
        try FileManager.default.removeItem(at: identityFile)
        XCTAssertNil(fixture.store.readIdentity())
        XCTAssertEqual(fixture.store.readCounts(), counts)

        let countBytes = try Data(contentsOf: countsFile)
        try (countBytes + Data(repeating: 32, count: 16 * 1_024)).write(to: countsFile)
        XCTAssertNil(fixture.store.readCounts())
    }
}
