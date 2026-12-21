import AtumExtensionCore
import XCTest

/// widgets.md §3.4: entities are scoped to the current generation, and suggestions need the
/// identity file, so a locked or signed-out phone suggests nothing.
final class ChatEntityQueryTests: XCTestCase {
    private let now = WidgetFixtures.referenceDate

    func testSuggestionsComeFromIdentityInHomeOrder() {
        let catalog = ChatEntityCatalog(reader: FixtureSnapshotReader(WidgetFixtures.read(.normal, now: now)))
        let suggestions = catalog.suggestedEntities()
        XCTAssertEqual(suggestions.map(\.name), ["Atum", "Lan", "Minh", "Team"])
        XCTAssertEqual(suggestions.map(\.id), WidgetFixtures.galleryChats.map { $0.key() })
        XCTAssertTrue(suggestions.allSatisfy { $0.generation == WidgetFixtures.generation })
    }

    func testSuggestionsAreEmptyWhenLockedSignedOutOrUnavailable() {
        XCTAssertEqual(ChatEntityCatalog(reader: FixtureSnapshotReader(WidgetFixtures.read(.locked, now: now)))
            .suggestedEntities().count, 0)
        XCTAssertEqual(ChatEntityCatalog(reader: FixtureSnapshotReader(nil)).suggestedEntities().count, 0)
        XCTAssertEqual(ChatEntityCatalog(reader: nil).suggestedEntities().count, 0)
    }

    func testSuggestionsIgnoreIdentityFromAnotherGeneration() {
        let chats = WidgetFixtures.galleryChats
        let read: WidgetSnapshot.Read = (WidgetFixtures.counts(total: 3, chats: chats),
                                         WidgetFixtures.identity(chats: chats, generation: WidgetFixtures.otherGeneration))
        XCTAssertEqual(ChatEntityCatalog(reader: FixtureSnapshotReader(read)).suggestedEntities().count, 0)
    }

    func testEntitiesResolveOnlyCurrentGenerationKeys() {
        let catalog = ChatEntityCatalog(reader: FixtureSnapshotReader(WidgetFixtures.read(.normal, now: now)))
        let previousAccountKey = WidgetFixtures.lanChat.key(generation: WidgetFixtures.otherGeneration)
        let entities = catalog.entities(for: [WidgetFixtures.minhChat.key(), previousAccountKey, "not-a-key"])
        XCTAssertEqual(entities.map(\.id), [WidgetFixtures.minhChat.key()])
        XCTAssertEqual(entities.first?.name, "Minh")
        XCTAssertEqual(entities.first?.generation, WidgetFixtures.generation)
    }

    func testEntitiesWhileLockedResolveFromCountsWithoutNames() {
        let catalog = ChatEntityCatalog(reader: FixtureSnapshotReader(WidgetFixtures.read(.locked, now: now)))
        let entities = catalog.entities(for: [WidgetFixtures.lanChat.key(),
                                              WidgetFixtures.lanChat.key(generation: WidgetFixtures.otherGeneration)])
        XCTAssertEqual(entities.map(\.id), [WidgetFixtures.lanChat.key()])
        XCTAssertNotEqual(entities.first?.name, "Lan", "a locked phone never exposes a name")
        XCTAssertEqual(entities.first?.generation, WidgetFixtures.generation)
    }

    func testEntitiesAreEmptyWhenSignedOut() {
        XCTAssertTrue(ChatEntityCatalog(reader: FixtureSnapshotReader(nil)).entities(for: [WidgetFixtures.lanChat.key()]).isEmpty)
        XCTAssertTrue(ChatEntityCatalog(reader: nil).entities(for: [WidgetFixtures.lanChat.key()]).isEmpty)
    }

    func testQueryIsWiredToTheCatalogInTheExtension() async throws {
        // The hostless bundle reads whatever the simulator's App Group holds (normally nothing).
        // Whatever it holds, the query only ever resolves the keys it was asked for.
        let query = ChatEntityQuery()
        let resolved = try await query.entities(for: [WidgetFixtures.lanChat.key()])
        XCTAssertTrue(resolved.allSatisfy { $0.id == WidgetFixtures.lanChat.key() })
        let suggested = try await query.suggestedEntities()
        XCTAssertTrue(suggested.allSatisfy { WidgetRoute.isValidRoomKeyForTests($0.id) })
    }
}

private extension WidgetRoute {
    static func isValidRoomKeyForTests(_ key: String) -> Bool {
        WidgetRoute(url: WidgetRoute.chat(roomKey: key).url) == .chat(roomKey: key)
    }
}
