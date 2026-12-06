import AtumNativeAPI
import Foundation
import WidgetKit

/// Opens the App Group store. A missing container renders signed out.
enum WidgetSnapshotSource {
    static func live() -> (any WidgetSnapshotReading)? { try? WidgetSnapshotStore() }
}

struct ChatsTimelineProvider: TimelineProvider {
    var makeReader: @Sendable () -> (any WidgetSnapshotReading)? = { WidgetSnapshotSource.live() }
    var now: @Sendable () -> Date = { Date() }

    func placeholder(in context: Context) -> ChatsEntry {
        WidgetFixtures.chatsEntry(family: context.family, date: now(), isPlaceholder: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (ChatsEntry) -> Void) {
        completion(entries(family: context.family, isPreview: context.isPreview)[0])
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ChatsEntry>) -> Void) {
        completion(Timeline(entries: entries(family: context.family, isPreview: context.isPreview),
                            policy: WidgetTimelineBuilder.policy))
    }

    /// The gallery always shows the synthetic fixture, even when signed in (widgets.md §2.7).
    /// Otherwise the snapshot is read exactly once per timeline.
    func entries(family: WidgetFamily, isPreview: Bool) -> [ChatsEntry] {
        let date = now()
        if isPreview { return [WidgetFixtures.chatsEntry(family: family, date: date)] }
        guard let reader = makeReader() else {
            return WidgetTimelineBuilder.chatsEntries(read: nil, family: family, now: date) { _, _, _ in nil }
        }
        let read = reader.readSnapshot(includeIdentity: WidgetTimelineBuilder.includesIdentity(family))
        return WidgetTimelineBuilder.chatsEntries(read: read, family: family, now: date,
                                                  loadFace: WidgetFaceLoader.live(reader: reader))
    }
}

struct ChatTimelineProvider: AppIntentTimelineProvider {
    var makeReader: @Sendable () -> (any WidgetSnapshotReading)? = { WidgetSnapshotSource.live() }
    var now: @Sendable () -> Date = { Date() }

    func placeholder(in context: Context) -> ChatEntry {
        WidgetFixtures.chatEntry(family: context.family, date: now(), isPlaceholder: true)
    }

    func snapshot(for configuration: SelectChatIntent, in context: Context) async -> ChatEntry {
        entries(family: context.family, configured: configuration.chat, isPreview: context.isPreview)[0]
    }

    func timeline(for configuration: SelectChatIntent, in context: Context) async -> Timeline<ChatEntry> {
        Timeline(entries: entries(family: context.family, configured: configuration.chat, isPreview: context.isPreview),
                 policy: WidgetTimelineBuilder.policy)
    }

    func entries(family: WidgetFamily, configured: ChatEntity?, isPreview: Bool) -> [ChatEntry] {
        let date = now()
        if isPreview { return [WidgetFixtures.chatEntry(family: family, date: date)] }
        guard let reader = makeReader() else {
            return WidgetTimelineBuilder.chatEntries(read: nil, family: family, configured: configured, now: date) { _, _, _ in nil }
        }
        let read = reader.readSnapshot(includeIdentity: WidgetTimelineBuilder.includesIdentity(family))
        return WidgetTimelineBuilder.chatEntries(read: read, family: family, configured: configured, now: date,
                                                 loadFace: WidgetFaceLoader.live(reader: reader))
    }
}

/// `ChatEntityQuery` logic (widgets.md §3.4). Entities are scoped to the current generation;
/// suggestions need the identity file, so a locked or signed-out phone suggests nothing.
struct ChatEntityCatalog: Sendable {
    let reader: (any WidgetSnapshotReading)?

    static func live() -> ChatEntityCatalog { ChatEntityCatalog(reader: WidgetSnapshotSource.live()) }

    func suggestedEntities() -> [ChatEntity] {
        guard let read = reader?.readSnapshot(includeIdentity: true), let generation = read.counts.generation,
              let identity = read.identity, identity.generation == generation else { return [] }
        return identity.chats.map { ChatEntity(id: $0.id, generation: generation, name: $0.name) }
    }

    /// Only keys present in the current generation resolve. While locked, a configured chat
    /// stays resolvable from the counts file with the generic "Chat" title, never a name.
    func entities(for identifiers: [String]) -> [ChatEntity] {
        guard let read = reader?.readSnapshot(includeIdentity: true), let generation = read.counts.generation else {
            return []
        }
        if let identity = read.identity, identity.generation == generation {
            let chats = Dictionary(identity.chats.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return identifiers.compactMap { id in
                chats[id].map { ChatEntity(id: $0.id, generation: generation, name: $0.name) }
            }
        }
        let title = String(localized: WidgetCopy.chat)
        return identifiers.filter { read.counts.marks[$0] != nil }
            .map { ChatEntity(id: $0, generation: generation, name: title) }
    }
}
