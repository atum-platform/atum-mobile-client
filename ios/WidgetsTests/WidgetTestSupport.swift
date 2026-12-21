import AtumExtensionCore
import Foundation
import UIKit
import XCTest

/// In-memory snapshot reader. Every call is recorded, so tests can assert one read per
/// timeline and which surfaces asked for identity.
final class FixtureSnapshotReader: WidgetSnapshotReading, @unchecked Sendable {
    private let lock = NSLock()
    private let snapshot: WidgetSnapshot.Read?
    private var requests: [Bool] = []

    init(_ snapshot: WidgetSnapshot.Read?) { self.snapshot = snapshot }

    var identityRequests: [Bool] { lock.withLock { requests } }

    func readSnapshot(includeIdentity: Bool) -> WidgetSnapshot.Read? {
        lock.withLock { requests.append(includeIdentity) }
        guard let snapshot else { return nil }
        // Mirrors the store: identity is returned only when asked for.
        return (snapshot.counts, includeIdentity ? snapshot.identity : nil)
    }

    func faceURL(_ name: String, generation: String) -> URL? { nil }
}

/// Counts face decodes and returns a 1×1 image for every request.
final class CountingFaceLoader: @unchecked Sendable {
    private let lock = NSLock()
    private var requested: [(name: String, pixels: Int)] = []

    var requests: [(name: String, pixels: Int)] { lock.withLock { requested } }

    var loader: WidgetTimelineBuilder.FaceLoader {
        { [self] chat, _, pixels in
            lock.withLock { requested.append((chat.name, pixels)) }
            return UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
        }
    }
}

enum WidgetTestPaths {
    /// The `ios/` directory of this checkout. Simulator test runs can read the host file system.
    static let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    static func json(_ relative: String) throws -> [String: Any] {
        let data = try Data(contentsOf: ios.appendingPathComponent(relative))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

extension WidgetFixtures {
    /// The fixture identity with face files, for face-budget tests.
    static func identityWithFaces(_ chats: [Chat]) -> WidgetSnapshot.Identity {
        var identity = identity(chats: chats)
        identity.chats = identity.chats.enumerated().map { index, chat in
            var chat = chat
            chat.faceFile = String(repeating: String(index % 10), count: 64) + ".png"
            return chat
        }
        return identity
    }

    static func manyChats(_ count: Int) -> [Chat] {
        (0..<count).map { Chat(name: "Chat \($0)", kind: .person, mark: $0.isMultiple(of: 2) ? .count(1) : .none) }
    }
}
