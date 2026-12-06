import AtumNativeAPI
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

final class WidgetStoreRaceTests: XCTestCase {
    func testSignOutInvalidatesTicketsAcrossInstancesAndKeepsTheLockInode() throws {
        let fixture = try WidgetStoreFixture()
        defer { fixture.cleanUp() }
        let (counts, identity) = WidgetStoreFixture.snapshot()
        let publisher = fixture.store
        let ticket = try publisher.ticket(for: identity.generation, observedAt: WidgetStoreFixture.now)
        try publisher.commit(counts, identity, faces: [:], ticket: ticket)
        let lock = fixture.container.appendingPathComponent("AtumWidgetsLock/lock")
        let inode = try lockInode(lock)

        let resumed = WidgetSnapshotStore(root: fixture.root)
        try resumed.signOut()
        XCTAssertEqual(try lockInode(lock), inode)
        XCTAssertEqual(try String(contentsOf: fixture.root.appendingPathComponent("current"), encoding: .utf8), "signed-out\n")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path), ["current"])
        XCTAssertNil(resumed.readCounts())
        XCTAssertNil(resumed.readIdentity())

        XCTAssertThrowsError(try publisher.commit(counts, identity, faces: [:], ticket: ticket)) {
            XCTAssertEqual($0 as? WidgetSnapshotStore.Failure, .superseded)
        }
        let newTicket = try resumed.ticket(for: WidgetStoreFixture.otherGeneration, observedAt: WidgetStoreFixture.now)
        XCTAssertEqual(newTicket.epoch, ticket.epoch + 1)
        let (newCounts, newIdentity) = WidgetStoreFixture.snapshot(generation: newTicket.generation)
        XCTAssertTrue(try resumed.commit(newCounts, newIdentity, faces: [:], ticket: newTicket))
        XCTAssertEqual(publisher.readIdentity(), newIdentity)
        XCTAssertThrowsError(try publisher.commit(counts, identity, faces: [:], ticket: ticket)) {
            XCTAssertEqual($0 as? WidgetSnapshotStore.Failure, .superseded)
        }
    }

    func testResumedSignOutWipesInterruptedPayloadAndStaging() throws {
        let fixture = try WidgetStoreFixture()
        defer { fixture.cleanUp() }
        let (counts, identity) = WidgetStoreFixture.snapshot()
        let ticket = try fixture.store.ticket(for: identity.generation, observedAt: WidgetStoreFixture.now)
        try fixture.store.commit(counts, identity, faces: [:], ticket: ticket)

        // The process can exit after advancing the epoch and publishing the marker, before removing files.
        let epochFile = fixture.container.appendingPathComponent("AtumWidgetsLock/epoch")
        try Data("\(ticket.epoch + 1)\n".utf8).write(to: epochFile, options: .atomic)
        try Data("signed-out\n".utf8).write(to: fixture.root.appendingPathComponent("current"), options: .atomic)
        let staging = fixture.root.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.copyItem(at: fixture.directory, to: staging)
        XCTAssertNil(fixture.store.readCounts())
        XCTAssertNil(fixture.store.readIdentity())

        let reopened = WidgetSnapshotStore(root: fixture.root)
        try reopened.signOut()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path), ["current"])
        XCTAssertThrowsError(try reopened.commit(counts, identity, faces: [:], ticket: ticket)) {
            XCTAssertEqual($0 as? WidgetSnapshotStore.Failure, .superseded)
        }
    }

    func testFreshEpochCannotReplaceAnotherActiveGeneration() throws {
        let fixture = try WidgetStoreFixture()
        defer { fixture.cleanUp() }
        let (counts, identity) = WidgetStoreFixture.snapshot()
        try fixture.store.commit(counts, identity, faces: [:], ticket: fixture.store.ticket(for: identity.generation, observedAt: WidgetStoreFixture.now))

        let wrongTicket = try fixture.store.ticket(for: WidgetStoreFixture.otherGeneration, observedAt: WidgetStoreFixture.now)
        let (otherCounts, otherIdentity) = WidgetStoreFixture.snapshot(generation: wrongTicket.generation)
        XCTAssertThrowsError(try fixture.store.commit(otherCounts, otherIdentity, faces: [:], ticket: wrongTicket)) {
            XCTAssertEqual($0 as? WidgetSnapshotStore.Failure, .superseded)
        }
        XCTAssertEqual(fixture.store.readCounts(), counts)
        XCTAssertEqual(fixture.store.readIdentity(), identity)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).sorted(),
                       [identity.generation, "current"].sorted())
    }

    func testCombinedReadReturnsIdentityOnlyFromTheCountsGeneration() throws {
        let fixture = try WidgetStoreFixture()
        defer { fixture.cleanUp() }
        let store = fixture.store
        let (originalCounts, originalIdentity) = WidgetStoreFixture.snapshot()
        let originalTicket = try store.ticket(for: originalIdentity.generation, observedAt: WidgetStoreFixture.now)
        try store.commit(originalCounts, originalIdentity, faces: [:], ticket: originalTicket)
        XCTAssertEqual(store.readSnapshot(includeIdentity: true)?.identity, originalIdentity)
        let originalIdentityBytes = try Data(contentsOf: fixture.directory.appendingPathComponent("identity.json"))

        try store.signOut()
        let (counts, identity) = WidgetStoreFixture.snapshot(generation: WidgetStoreFixture.otherGeneration)
        let ticket = try store.ticket(for: identity.generation, observedAt: WidgetStoreFixture.now)
        try store.commit(counts, identity, faces: [:], ticket: ticket)
        let directory = fixture.root.appendingPathComponent(identity.generation, isDirectory: true)
        let identityFile = directory.appendingPathComponent("identity.json")
        let countsFile = directory.appendingPathComponent("counts.json")
        let committedIdentity = try Data(contentsOf: identityFile)
        let encoder = JSONEncoder()

        try originalIdentityBytes.write(to: identityFile)
        let snapshot = try XCTUnwrap(store.readSnapshot(includeIdentity: true))
        XCTAssertEqual(snapshot.counts, counts)
        XCTAssertNil(snapshot.identity)

        try committedIdentity.write(to: identityFile)
        XCTAssertEqual(store.readSnapshot(includeIdentity: true)?.identity, identity)
        XCTAssertNil(store.readSnapshot(includeIdentity: false)?.identity)
        try encoder.encode(originalCounts).write(to: countsFile)
        XCTAssertNil(store.readSnapshot(includeIdentity: true))
    }

    func testCombinedReadDropsIdentityFromAnotherCommitOfTheSameGeneration() throws {
        let fixture = try WidgetStoreFixture()
        defer { fixture.cleanUp() }
        let store = fixture.store
        let (counts, identity) = WidgetStoreFixture.snapshot()
        let ticket = try store.ticket(for: identity.generation, observedAt: WidgetStoreFixture.now)
        try store.commit(counts, identity, faces: [:], ticket: ticket)
        let identityFile = fixture.directory.appendingPathComponent("identity.json")
        let previousIdentity = try Data(contentsOf: identityFile)

        var nextCounts = counts
        nextCounts.appIconCount += 1
        try store.commit(nextCounts, identity, faces: [:], ticket: ticket)
        XCTAssertEqual(store.readSnapshot()?.identity, identity)

        try previousIdentity.write(to: identityFile, options: .atomic)
        let snapshot = try XCTUnwrap(store.readSnapshot())
        XCTAssertEqual(snapshot.counts, nextCounts)
        XCTAssertNil(snapshot.identity)
    }

    func testConcurrentSignOutAndCommitLeaveOnlySignedOutMarker() async throws {
        let fixture = try WidgetStoreFixture()
        defer { fixture.cleanUp() }
        let (counts, identity) = WidgetStoreFixture.snapshot()
        let publisher = fixture.store
        let signer = fixture.store
        let ticket = try publisher.ticket(for: identity.generation, observedAt: WidgetStoreFixture.now)
        try publisher.commit(counts, identity, faces: [:], ticket: ticket)
        var next = counts
        next.appIconCount += 1
        let nextCounts = next

        async let writer: Bool = {
            do { return try publisher.commit(nextCounts, identity, faces: [:], ticket: ticket) }
            catch WidgetSnapshotStore.Failure.superseded { return false }
        }()
        async let signOut: Void = signer.signOut()
        _ = try await (writer, signOut)
        XCTAssertNil(publisher.readCounts())
        XCTAssertNil(publisher.readIdentity())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path), ["current"])
    }

    func testCommitKeepsOnlyReferencedFacesAndReusesRetainedBytes() throws {
        let fixture = try WidgetStoreFixture()
        defer { fixture.cleanUp() }
        let names = (0...24).map { WidgetSnapshotStore.faceFileName(identity: "sample-\($0)") }
        let chats = names.enumerated().map { WidgetStoreFixture.chat($0.offset, faceFile: $0.element) }
        let (counts, identity) = WidgetStoreFixture.snapshot(chats: chats)
        let ticket = try fixture.store.ticket(for: identity.generation, observedAt: WidgetStoreFixture.now)
        let image = try png(side: 168)
        let supplied = Dictionary(uniqueKeysWithValues: names.map { ($0, image) })
        XCTAssertTrue(try fixture.store.commit(counts, identity, faces: supplied, ticket: ticket))
        XCTAssertFalse(try fixture.store.commit(counts, identity, faces: supplied, ticket: ticket))
        let faces = fixture.directory.appendingPathComponent("faces", isDirectory: true)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: faces.path)), Set(names.prefix(24)))
        XCTAssertNil(fixture.store.faceURL(names[24]))
        XCTAssertNil(fixture.store.faceURL("../identity.json"))
        XCTAssertNil(fixture.store.faceURL(names[0] + "\n"))
        XCTAssertNil(fixture.store.faceURL(names[0], generation: WidgetStoreFixture.otherGeneration))

        var reduced = identity
        reduced.chats = Array(chats.prefix(1))
        XCTAssertTrue(try fixture.store.commit(counts, reduced, faces: [:], ticket: ticket))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: faces.path), [names[0]])
        let kept = try XCTUnwrap(fixture.store.faceURL(names[0], generation: identity.generation))
        XCTAssertEqual(try Data(contentsOf: kept), image)

        for directory in [fixture.root, fixture.directory, faces] {
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o700)
            XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        }
    }

    func testInvalidFaceLeavesThePreviousSnapshotReadable() throws {
        let fixture = try WidgetStoreFixture()
        defer { fixture.cleanUp() }
        let (counts, identity) = WidgetStoreFixture.snapshot()
        let ticket = try fixture.store.ticket(for: identity.generation, observedAt: WidgetStoreFixture.now)
        try fixture.store.commit(counts, identity, faces: [:], ticket: ticket)

        let name = WidgetSnapshotStore.faceFileName(identity: "bad-face")
        var nextIdentity = identity
        nextIdentity.chats[0].faceFile = name
        var nextCounts = counts
        nextCounts.appIconCount += 1
        for invalid in [try png(side: 169), Data(repeating: 0, count: 64 * 1_024 + 1)] {
            XCTAssertThrowsError(try fixture.store.commit(nextCounts, nextIdentity, faces: [name: invalid], ticket: ticket)) {
                XCTAssertEqual($0 as? WidgetSnapshotStore.Failure, .invalidFace)
            }
            XCTAssertEqual(fixture.store.readCounts(), counts)
            XCTAssertEqual(fixture.store.readIdentity(), identity)
            XCTAssertNil(fixture.store.faceURL(name))
        }
    }

    private func lockInode(_ file: URL) throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        return try XCTUnwrap(attributes[.systemFileNumber] as? NSNumber).uint64Value
    }

    private func png(side: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return bytes as Data
    }
}
