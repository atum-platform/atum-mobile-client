import AtumExtensionCore
import Foundation
import WidgetKit

/// Opens the App Group store. A missing container renders signed out.
enum WidgetSnapshotSource {
    static func live() -> (any WidgetSnapshotReading)? { try? WidgetSnapshotStore() }
}

/// Minimal synthetic gallery and placeholder entries required by WidgetKit (widgets.md §2.7).
/// Never reads the user's snapshot; test-only scenarios and preview fixtures live in
/// `WidgetFixtures.swift` (`#if DEBUG`, excluded from Release).
enum WidgetGalleryPlaceholder {
    private static let generation = WidgetSnapshot.generation(
        for: UUID(uuidString: "00000000-0000-4000-8000-00000000a7a0")!
    )
    private static let total = 3

    private static func read(now: Date) -> WidgetSnapshot.Read {
        let rows: [(name: String, kind: WidgetSnapshot.Kind, mark: WidgetSnapshot.Mark)] = [
            ("Atum", .atum, .none),
            ("Lan", .person, .count(2)),
            ("Minh", .person, .mention(1)),
            ("Team", .group, .quietDot),
        ]
        var marks: [String: WidgetSnapshot.Mark] = [:]
        var atumRoomKey: String?
        var chats: [WidgetSnapshot.Identity.Chat] = []
        chats.reserveCapacity(rows.count)
        for (index, row) in rows.enumerated() {
            let roomID = "!fixture-\(row.name):atum.invalid"
            let key = WidgetSnapshot.roomKey(generation: generation, roomID: roomID)
            let isAtum = row.kind == .atum
            marks[key] = row.mark
            if isAtum, atumRoomKey == nil { atumRoomKey = key }
            chats.append(WidgetSnapshot.Identity.Chat(
                id: key, roomID: roomID, kind: row.kind, name: row.name,
                faceFile: nil, latestEventAt: now.addingTimeInterval(TimeInterval(-3_600 * index)),
                isAtum: isAtum
            ))
        }
        let counts = WidgetSnapshot.Counts(
            state: .signedIn, generation: generation, observedAt: now, writtenAt: now,
            appIconCount: total, marks: marks, atumRoomKey: atumRoomKey
        )
        return (counts, WidgetSnapshot.Identity(generation: generation, chats: chats))
    }

    static func chatsEntry(family: WidgetFamily, date: Date, isPlaceholder: Bool = false) -> ChatsEntry {
        let built = WidgetTimelineBuilder.chatsEntries(read: read(now: date), family: family, now: date) { _, _, _ in nil }[0]
        return ChatsEntry(date: date, counts: built.counts, roster: built.roster, isPlaceholder: isPlaceholder)
    }

    /// `family` matters: accessories never carry the chat's identity, even in the gallery.
    static func chatEntry(family: WidgetFamily = .systemSmall, date: Date, isPlaceholder: Bool = false) -> ChatEntry {
        let built = WidgetTimelineBuilder.chatEntries(read: read(now: date), family: family, configured: nil, now: date) { _, _, _ in nil }[0]
        return ChatEntry(date: date, counts: built.counts, target: built.target, isPlaceholder: isPlaceholder)
    }
}

struct ChatsTimelineProvider: TimelineProvider {
    var makeReader: @Sendable () -> (any WidgetSnapshotReading)? = { WidgetSnapshotSource.live() }
    var now: @Sendable () -> Date = { Date() }

    func placeholder(in context: Context) -> ChatsEntry {
        WidgetGalleryPlaceholder.chatsEntry(family: context.family, date: now(), isPlaceholder: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (ChatsEntry) -> Void) {
        completion(entries(family: context.family, isPreview: context.isPreview)[0])
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ChatsEntry>) -> Void) {
        completion(Timeline(entries: entries(family: context.family, isPreview: context.isPreview),
                            policy: WidgetTimelineBuilder.policy))
    }

    /// The gallery always shows the synthetic placeholder, even when signed in (widgets.md §2.7).
    /// Otherwise the snapshot is read exactly once per timeline.
    func entries(family: WidgetFamily, isPreview: Bool) -> [ChatsEntry] {
        let date = now()
        if isPreview { return [WidgetGalleryPlaceholder.chatsEntry(family: family, date: date)] }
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
        WidgetGalleryPlaceholder.chatEntry(family: context.family, date: now(), isPlaceholder: true)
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
        if isPreview { return [WidgetGalleryPlaceholder.chatEntry(family: family, date: date)] }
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
