import AtumExtensionCore
import Foundation
import ImageIO
import UIKit
import WidgetKit

/// The extension's only view of the App Group snapshot. `WidgetSnapshotStore` is the live
/// implementation; tests substitute an in-memory reader.
protocol WidgetSnapshotReading: Sendable {
    func readSnapshot(includeIdentity: Bool) -> WidgetSnapshot.Read?
    func faceURL(_ name: String, generation: String) -> URL?
}

extension WidgetSnapshotStore: WidgetSnapshotReading {}

/// Pure timeline rules (widgets.md §3.4). Providers read once, then hand the result here.
enum WidgetTimelineBuilder {
    /// At most this many faces are decoded per timeline.
    static let faceBudget = 6
    /// The source PNGs are 168×168 px (56 pt at 3×).
    static let maximumFacePixels = 168

    /// `[now]`, plus `observedAt + 6 h` when that is still in the future. Policy is `.never`:
    /// the old treatment appears without a reload, and only the app requests reloads.
    static func entryDates(now: Date, observedAt: Date?) -> [Date] {
        guard let observedAt else { return [now] }
        let oldAt = observedAt.addingTimeInterval(WidgetSnapshot.oldAfter)
        return oldAt > now ? [now, oldAt] : [now]
    }

    static var policy: TimelineReloadPolicy { .never }

    /// Identity is requested only for Home Screen families. StandBy reuses the `systemSmall`
    /// timeline, so its view selects the identity-free layout from
    /// `showsWidgetContainerBackground == false` and never reads `roster`.
    static func includesIdentity(_ family: WidgetFamily) -> Bool {
        switch family {
        case .systemSmall, .systemMedium, .systemLarge: true
        default: false
        }
    }

    /// The face point size a family draws, used to downsample.
    static func facePointSize(chats family: WidgetFamily) -> CGFloat {
        switch family {
        case .systemMedium: WidgetMetrics.mediumFace
        case .systemLarge: WidgetMetrics.largeFace
        default: WidgetMetrics.smallFace
        }
    }

    static func facePixels(points: CGFloat) -> Int {
        min(maximumFacePixels, Int((points * 3).rounded(.up)))
    }

    // MARK: Chats widget

    /// The chats a family shows, in Home order (widgets.md §2.4).
    static func chatsSelection(_ chats: [WidgetSnapshot.Identity.Chat], marks: [String: WidgetSnapshot.Mark],
                               family: WidgetFamily) -> [WidgetSnapshot.Identity.Chat] {
        switch family {
        case .systemSmall:
            let unread = chats.filter { (marks[$0.id] ?? .none) != .none }
            return Array((unread.isEmpty ? chats : unread).prefix(3))
        case .systemMedium:
            return Array(chats.prefix(4))
        case .systemLarge:
            return Array(chats.prefix(6))
        default:
            return []
        }
    }

    typealias FaceLoader = (_ chat: WidgetSnapshot.Identity.Chat, _ generation: String, _ pixels: Int) -> UIImage?

    static func chatsEntries(read: WidgetSnapshot.Read?, family: WidgetFamily, now: Date,
                             loadFace: FaceLoader) -> [ChatsEntry] {
        let counts = WidgetCountsContent(read?.counts, now: now)
        var roster: [WidgetRosterChat]?
        if includesIdentity(family), counts.status != .signedOut, let read, let identity = read.identity,
           identity.generation == read.counts.generation {
            let marks = read.counts.marks
            let selection = chatsSelection(identity.chats, marks: marks, family: family)
            let pixels = facePixels(points: facePointSize(chats: family))
            roster = selection.enumerated().map { index, chat in
                let face = index < faceBudget ? chat.faceFile.flatMap { _ in loadFace(chat, identity.generation, pixels) } : nil
                return WidgetRosterChat(chat, mark: marks[chat.id] ?? .none, face: face)
            }
        }
        return entryDates(now: now, observedAt: counts.status == .signedOut ? nil : read?.counts.observedAt).map { date in
            ChatsEntry(date: date, counts: WidgetCountsContent(read?.counts, now: date), roster: roster)
        }
    }

    // MARK: Chat widget

    /// widgets.md §2.5: the configured chat, else the Atum chat, else the first chat. A configured
    /// entity from another generation is treated as missing.
    static func chatTargetKey(configured: ChatEntity?, counts: WidgetSnapshot.Counts,
                              identity: WidgetSnapshot.Identity?) -> String? {
        if let configured {
            guard configured.generation == counts.generation, counts.marks[configured.id] != nil else { return nil }
            return configured.id
        }
        let candidates = [identity?.chats.first(where: \.isAtum)?.id, counts.atumRoomKey, identity?.chats.first?.id]
        return candidates.compactMap { $0 }.first { counts.marks[$0] != nil }
    }

    static func chatEntries(read: WidgetSnapshot.Read?, family: WidgetFamily, configured: ChatEntity?,
                            now: Date, loadFace: FaceLoader) -> [ChatEntry] {
        let counts = WidgetCountsContent(read?.counts, now: now)
        var target: ChatTarget?
        if counts.status == .ready, let read {
            let identity = includesIdentity(family) && read.identity?.generation == read.counts.generation
                ? read.identity : nil
            if let key = chatTargetKey(configured: configured, counts: read.counts, identity: identity) {
                let mark = read.counts.marks[key] ?? .none
                let roster = identity.flatMap { identity in
                    identity.chats.first(where: { $0.id == key }).map { chat in
                        WidgetRosterChat(chat, mark: mark, face: chat.faceFile.flatMap { _ in
                            loadFace(chat, identity.generation, facePixels(points: WidgetMetrics.chatFace))
                        })
                    }
                }
                target = ChatTarget(roomKey: key, mark: mark, identity: roster)
            }
        }
        return entryDates(now: now, observedAt: counts.status == .signedOut ? nil : read?.counts.observedAt).map { date in
            ChatEntry(date: date, counts: WidgetCountsContent(read?.counts, now: date), target: target)
        }
    }
}

/// Downsampled, never-cached decode of the app-drawn face PNGs.
enum WidgetFaceLoader {
    static func live(reader: any WidgetSnapshotReading) -> WidgetTimelineBuilder.FaceLoader {
        { chat, generation, pixels in
            guard let name = chat.faceFile, let url = reader.faceURL(name, generation: generation) else { return nil }
            return downsample(url, maximumPixels: pixels)
        }
    }

    static func downsample(_ url: URL, maximumPixels: Int) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maximumPixels),
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else { return nil }
        return UIImage(cgImage: image)
    }
}
