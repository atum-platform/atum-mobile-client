import AtumExtensionCore
import Foundation
import UIKit
import WidgetKit

/// Lock-safe projection of `WidgetSnapshot.Counts` (widgets.md §3.1). It never carries a
/// name, face, monogram or Matrix room ID, so the Lock Screen accessories and StandBy layouts,
/// which take only this type, cannot render identity.
struct WidgetCountsContent: Equatable, Sendable {
    enum Status: Equatable, Sendable { case signedOut, empty, ready }

    let status: Status
    /// The authoritative `appIconCount`, computed by the app before truncation.
    let total: Int
    /// The last authoritative roster observation; "Updated <time>" reads it.
    let observedAt: Date?
    /// `now >= observedAt + 6 h` for this entry's date (`>=`, widgets.md §2.7).
    let isOld: Bool

    static let signedOut = WidgetCountsContent(status: .signedOut, total: 0, observedAt: nil, isOld: false)

    init(status: Status, total: Int, observedAt: Date?, isOld: Bool) {
        self.status = status
        self.total = max(0, total)
        self.observedAt = observedAt
        self.isOld = isOld
    }

    /// A missing, unreadable or signed-out snapshot renders signed out.
    init(_ counts: WidgetSnapshot.Counts?, now: Date) {
        guard let counts, counts.state == .signedIn else {
            self = .signedOut
            return
        }
        // Company-only unreads count toward `appIconCount` with no Home rows: still `.ready`,
        // so the authoritative total shows instead of "All caught up".
        let empty = counts.marks.isEmpty && counts.appIconCount == 0
        self.init(status: empty ? .empty : .ready, total: counts.appIconCount,
                  observedAt: counts.observedAt, isOld: counts.isOld(now: now))
    }
}

/// One Home Screen chat (identity). Built only for Home Screen families from an identity file
/// that matched the counts' commit. There is deliberately no message preview field.
struct WidgetRosterChat: Equatable, Identifiable, Sendable {
    let id: String
    let kind: WidgetSnapshot.Kind
    let name: String
    let mark: WidgetSnapshot.Mark
    let latestEventAt: Date?
    let face: UIImage?

    /// The app's PNG already has the right shape for Atum, assistants and apps.
    var clipsFace: Bool { kind == .person || kind == .group }

    var route: WidgetRoute { .chat(roomKey: id) }

    init(id: String, kind: WidgetSnapshot.Kind, name: String, mark: WidgetSnapshot.Mark,
         latestEventAt: Date? = nil, face: UIImage? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.mark = mark
        self.latestEventAt = latestEventAt
        self.face = face
    }

    init(_ chat: WidgetSnapshot.Identity.Chat, mark: WidgetSnapshot.Mark, face: UIImage?) {
        self.init(id: chat.id, kind: chat.kind, name: chat.name, mark: mark,
                  latestEventAt: chat.latestEventAt, face: face)
    }
}

struct ChatsEntry: TimelineEntry {
    let date: Date
    let counts: WidgetCountsContent
    /// Home order, trimmed to what the family shows. `nil` when identity was not requested
    /// (accessory families) or unreadable (locked, torn read, signed out).
    let roster: [WidgetRosterChat]?
    let isPlaceholder: Bool

    init(date: Date, counts: WidgetCountsContent, roster: [WidgetRosterChat]?, isPlaceholder: Bool = false) {
        self.date = date
        self.counts = counts
        self.roster = roster
        self.isPlaceholder = isPlaceholder
    }
}

/// The configured chat, lock-safe part: an opaque room key and its mark.
struct ChatTarget: Equatable, Sendable {
    let roomKey: String
    let mark: WidgetSnapshot.Mark
    /// Present only on Home Screen families while identity is readable.
    let identity: WidgetRosterChat?

    var route: WidgetRoute { .chat(roomKey: roomKey) }
}

struct ChatEntry: TimelineEntry {
    let date: Date
    let counts: WidgetCountsContent
    /// `nil` when the configured chat is missing, its generation changed, or there are no chats.
    let target: ChatTarget?
    let isPlaceholder: Bool

    init(date: Date, counts: WidgetCountsContent, target: ChatTarget?, isPlaceholder: Bool = false) {
        self.date = date
        self.counts = counts
        self.target = target
        self.isPlaceholder = isPlaceholder
    }
}
