import AtumNativeAPI
import Foundation
import WidgetKit

/// Synthetic data only (widgets.md §3.7). Gallery previews and placeholders always use these,
/// never the user's snapshot. Tests use the same fixtures for every state.
enum WidgetFixtures {
    /// A fixed instant, so fixtures and tests are deterministic.
    static let referenceDate = Date(timeIntervalSince1970: 1_796_000_000)
    static let installation = UUID(uuidString: "00000000-0000-4000-8000-00000000a7a0")!
    static let generation = WidgetSnapshot.generation(for: installation)
    static let otherGeneration = WidgetSnapshot.generation(for: UUID(uuidString: "00000000-0000-4000-8000-00000000b0b0")!)
    static let commitID = UUID(uuidString: "00000000-0000-4000-8000-0000000c0111")!

    struct Chat: Sendable {
        let name: String
        let kind: WidgetSnapshot.Kind
        let mark: WidgetSnapshot.Mark
        var isAtum: Bool { kind == .atum }
        var roomID: String { "!fixture-\(name):atum.invalid" }
        func key(generation: String = WidgetFixtures.generation) -> String {
            WidgetSnapshot.roomKey(generation: generation, roomID: roomID)
        }
    }

    static let atumChat = Chat(name: "Atum", kind: .atum, mark: .none)
    static let lanChat = Chat(name: "Lan", kind: .person, mark: .count(2))
    static let minhChat = Chat(name: "Minh", kind: .person, mark: .mention(1))
    static let teamChat = Chat(name: "Team", kind: .group, mark: .quietDot)
    static let longName = Chat(name: "Nguyễn Thị Phương Thảo – Nhóm dự án mùa thu", kind: .group, mark: .count(140))

    /// The gallery set, in Home order. Its marks add up to the gallery total of 3.
    static let galleryChats = [atumChat, lanChat, minhChat, teamChat]
    static let galleryTotal = 3
    /// Totals the views must render: zero, the gallery, a two-digit count and the `99+` cap.
    static let totals = [0, 3, 12, 140]

    // MARK: Snapshot fixtures

    enum Scenario: String, CaseIterable, Sendable {
        case signedOut, empty, normal, caughtUp, mentions, quietDot, capped, longName, locked, stale
    }

    static func counts(total: Int, chats: [Chat], observedAt: Date? = referenceDate,
                       generation: String = generation, atum: Bool = true) -> WidgetSnapshot.Counts {
        WidgetSnapshot.Counts(
            state: .signedIn, generation: generation, observedAt: observedAt, writtenAt: observedAt ?? referenceDate,
            appIconCount: total,
            marks: Dictionary(uniqueKeysWithValues: chats.map { ($0.key(generation: generation), $0.mark) }),
            atumRoomKey: atum ? chats.first(where: \.isAtum)?.key(generation: generation) : nil
        )
    }

    static func identity(chats: [Chat], generation: String = generation,
                         latestEventAt: Date = referenceDate) -> WidgetSnapshot.Identity {
        WidgetSnapshot.Identity(generation: generation, chats: chats.enumerated().map { index, chat in
            WidgetSnapshot.Identity.Chat(
                id: chat.key(generation: generation), roomID: chat.roomID, kind: chat.kind, name: chat.name,
                faceFile: nil, latestEventAt: latestEventAt.addingTimeInterval(TimeInterval(-3_600 * index)),
                isAtum: chat.isAtum
            )
        })
    }

    static func read(_ scenario: Scenario, now: Date = referenceDate) -> WidgetSnapshot.Read? {
        switch scenario {
        case .signedOut:
            return nil
        case .empty:
            return (counts(total: 0, chats: [], observedAt: now), identity(chats: []))
        case .normal:
            return (counts(total: galleryTotal, chats: galleryChats, observedAt: now), identity(chats: galleryChats))
        case .caughtUp:
            let read = galleryChats.map { Chat(name: $0.name, kind: $0.kind, mark: .none) }
            return (counts(total: 0, chats: read, observedAt: now), identity(chats: read))
        case .mentions:
            let chats = [Chat(name: "Minh", kind: .person, mark: .mention(12)), atumChat, lanChat]
            return (counts(total: 12, chats: chats, observedAt: now), identity(chats: chats))
        case .quietDot:
            let chats = [Chat(name: "Team", kind: .group, mark: .quietDot), Chat(name: "Lan", kind: .person, mark: .dot)]
            return (counts(total: 0, chats: chats, observedAt: now), identity(chats: chats))
        case .capped:
            return (counts(total: 140, chats: [longName, atumChat], observedAt: now), identity(chats: [longName, atumChat]))
        case .longName:
            let chats = [longName, atumChat, lanChat, minhChat, teamChat]
            return (counts(total: 140, chats: chats, observedAt: now), identity(chats: chats))
        case .locked:
            // Counts are readable after first unlock; identity has complete protection.
            return (counts(total: galleryTotal, chats: galleryChats, observedAt: now), nil)
        case .stale:
            let observed = now.addingTimeInterval(-WidgetSnapshot.oldAfter)
            return (counts(total: galleryTotal, chats: galleryChats, observedAt: observed), identity(chats: galleryChats))
        }
    }

    // MARK: Entries for the gallery and placeholders

    static func chatsEntry(family: WidgetFamily, date: Date, isPlaceholder: Bool = false) -> ChatsEntry {
        let read = read(.normal, now: date)!
        let built = WidgetTimelineBuilder.chatsEntries(read: read, family: family, now: date) { _, _, _ in nil }[0]
        return ChatsEntry(date: date, counts: built.counts, roster: built.roster, isPlaceholder: isPlaceholder)
    }

    /// `family` matters: accessories never carry the chat's identity, even in the gallery.
    static func chatEntry(family: WidgetFamily = .systemSmall, date: Date, isPlaceholder: Bool = false) -> ChatEntry {
        let read = read(.normal, now: date)!
        let built = WidgetTimelineBuilder.chatEntries(read: read, family: family, configured: nil, now: date) { _, _, _ in nil }[0]
        return ChatEntry(date: date, counts: built.counts, target: built.target, isPlaceholder: isPlaceholder)
    }

    // MARK: Voice capture Live Activity

    static let captureID = "6f1c2a8e-4b1d-4e62-9a55-0c3f7d2e9b10"
    static let captureAttributes = VoiceCaptureAttributes(captureID: captureID)

    static func captureState(_ phase: VoiceCaptureAttributes.ContentState.Phase,
                             startedAt: Date = referenceDate) -> VoiceCaptureAttributes.ContentState {
        VoiceCaptureAttributes.ContentState(phase: phase, startedAt: startedAt,
                                            endsAt: startedAt.addingTimeInterval(VoiceCaptureTiming.limit))
    }

    static let activeRecording = captureState(.recording)
}
