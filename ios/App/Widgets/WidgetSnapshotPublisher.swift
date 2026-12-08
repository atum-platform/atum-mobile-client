import AtumChat
import AtumNativeAPI
import Foundation
import SwiftUI
import UIKit
import WidgetKit

@MainActor
protocol WidgetPublicationClock: Sendable {
    var now: Date { get }
}

@MainActor
protocol WidgetPublicationScheduler: Sendable {
    var now: ContinuousClock.Instant { get }
    func sleep(until deadline: ContinuousClock.Instant) async throws
}

@MainActor
protocol WidgetFaceRendering: Sendable {
    func png(for face: WidgetSnapshotPublisher.Face) async -> Data?
}

@MainActor
protocol WidgetTimelineReloading: Sendable {
    func reloadTimelines(ofKind kind: String)
}

struct SystemWidgetPublicationClock: WidgetPublicationClock {
    var now: Date { Date() }
}

struct SystemWidgetPublicationScheduler: WidgetPublicationScheduler {
    private let clock = ContinuousClock()
    var now: ContinuousClock.Instant { clock.now }

    func sleep(until deadline: ContinuousClock.Instant) async throws {
        try await clock.sleep(until: deadline)
    }
}

struct SystemWidgetTimelineReloader: WidgetTimelineReloading {
    func reloadTimelines(ofKind kind: String) {
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
    }
}

/// LiveAppModel owns one publisher and admits observations from its current Home scope.
@MainActor
final class WidgetSnapshotPublisher {
    private static let debounce: Duration = .seconds(2)
    private static let widgetKinds = ["com.atum.mobile.widget.chats", "com.atum.mobile.widget.chat"]

    struct Face: Sendable {
        let kind: AtumAvatarKind
        let name: String
        let source: AtumAvatarSource
        let mark: AgentMark?

        var fileName: String {
            let candidates = source.candidates.flatMap { [$0.url.absoluteString, $0.sha256 ?? ""] }
            let identity = [String(describing: kind), name, mark?.shape.rawValue ?? "",
                            mark?.color.rawValue ?? "", source.matrixURI ?? ""] + candidates
            return WidgetSnapshotStore.faceFileName(identity: identity.joined(separator: "\u{0}"))
        }
    }

    struct Draft: Sendable {
        struct Row: Sendable {
            var chat: WidgetSnapshot.Identity.Chat
            let mark: WidgetSnapshot.Mark
            let face: Face
        }

        let appIconCount: Int
        let rows: [Row]
    }

    private struct Publication {
        let id = UUID()
        let ticket: WidgetWriteTicket
        let draft: Draft
    }

    private enum Account: Equatable {
        case unbound
        case purgeRequired
        case signedOut
        case bound(UUID)
    }

    private let store: WidgetSnapshotStore
    private let clock: any WidgetPublicationClock
    private let scheduler: any WidgetPublicationScheduler
    private let renderer: any WidgetFaceRendering
    private let reloader: any WidgetTimelineReloading

    private var account = Account.unbound
    private var pending: Publication?
    private var debounceTask: Task<Void, Never>?
    private var renderTask: Task<Void, Never>?

    init(store: WidgetSnapshotStore, renderer: any WidgetFaceRendering,
         clock: any WidgetPublicationClock = SystemWidgetPublicationClock(),
         scheduler: any WidgetPublicationScheduler = SystemWidgetPublicationScheduler(),
         reloader: any WidgetTimelineReloading = SystemWidgetTimelineReloader()) {
        self.store = store
        self.clock = clock
        self.scheduler = scheduler
        self.renderer = renderer
        self.reloader = reloader
    }

    /// Bind the restored installation before observations. Pass nil on sign-out,
    /// resumed sign-out and bootstrap without an installation.
    func setAccountGeneration(_ generation: UUID?) throws {
        guard let generation else {
            try clearAccount()
            return
        }
        switch account {
        case .bound(generation):
            return
        case .signedOut:
            break
        case .unbound where store.readCounts()?.generation == WidgetSnapshot.generation(for: generation):
            break
        default:
            try clearAccount()
        }
        account = .bound(generation)
    }

    /// The caller checks its live session and Home scope before admitting the observation.
    @discardableResult
    func observe(_ home: HomePresentation, accountGeneration: UUID,
                 isAuthoritative: Bool,
                 excludingRoomIDs: Set<String> = []) -> Task<Void, Never>? {
        guard isAuthoritative, home.rowsProvenance == .live,
              account == .bound(accountGeneration) else { return nil }

        let observedAt = clock.now
        let deadline = scheduler.now.advanced(by: Self.debounce)
        cancelPublication()
        let generation = WidgetSnapshot.generation(for: accountGeneration)
        guard let ticket = try? store.ticket(for: generation, observedAt: observedAt) else { return nil }
        let publication = Publication(
            ticket: ticket,
            draft: Self.draft(from: home, generation: generation, excludingRoomIDs: excludingRoomIDs)
        )
        pending = publication
        let task = Task { [weak self, scheduler, id = publication.id] in
            do {
                try await scheduler.sleep(until: deadline)
                try Task.checkCancellation()
            } catch { return }
            guard let self, self.pending?.id == id else { return }
            self.debounceTask = nil
            await self.startPendingPublication()?.value
        }
        debounceTask = task
        return task
    }

    /// Synchronously scrubs confirmed retired capture rooms and their badge
    /// contributions from an existing same-generation snapshot on disk, so
    /// offline cold launches and mid-session confirmations never leave a
    /// retired capture row or stale unread badge visible in widgets.
    ///
    /// Pass `recomputedAppIconCount` computed via `Badge.appIconCount` over
    /// all surviving rows (never derived by subtracting display marks) so muted
    /// mentions and rooms beyond the widget's 24-chat cap stay exact.
    @discardableResult
    func pruneRetiredRooms(_ roomIDs: Set<String>, accountGeneration: UUID,
                           recomputedAppIconCount: Int? = nil) -> Bool {
        guard !roomIDs.isEmpty, account == .bound(accountGeneration) else { return false }
        let generation = WidgetSnapshot.generation(for: accountGeneration)
        let retiredKeys = Set(roomIDs.map { WidgetSnapshot.roomKey(generation: generation, roomID: $0) })

        if let pending,
           pending.draft.rows.contains(where: { roomIDs.contains($0.chat.roomID) || retiredKeys.contains($0.chat.id) }) {
            cancelPublication()
        }

        guard let snapshot = store.readSnapshot(),
              snapshot.counts.generation == generation,
              let identity = snapshot.identity else { return false }

        let exactAppIconCount = recomputedAppIconCount.map { max(0, $0) }
        let hasRetiredChat = identity.chats.contains {
            roomIDs.contains($0.roomID) || retiredKeys.contains($0.id)
        }
        let hasRetiredMark = snapshot.counts.marks.keys.contains(where: { retiredKeys.contains($0) })
        let hasRetiredAtumKey = snapshot.counts.atumRoomKey.map(retiredKeys.contains) == true
        let hasCountMismatch = exactAppIconCount.map { $0 != snapshot.counts.appIconCount } ?? false
        guard hasRetiredChat || hasRetiredMark || hasRetiredAtumKey || hasCountMismatch else { return false }

        if renderTask != nil { cancelPublication() }

        let filteredChats = identity.chats.filter {
            !roomIDs.contains($0.roomID) && !retiredKeys.contains($0.id)
        }
        let filteredMarks = snapshot.counts.marks.filter { !retiredKeys.contains($0.key) }
        let nextAppIconCount = exactAppIconCount ?? (filteredChats.isEmpty ? 0 : snapshot.counts.appIconCount)
        let updatedIdentity = WidgetSnapshot.Identity(generation: generation, chats: filteredChats)
        let updatedCounts = WidgetSnapshot.Counts(
            state: .signedIn,
            generation: generation,
            observedAt: snapshot.counts.observedAt,
            writtenAt: clock.now,
            appIconCount: nextAppIconCount,
            marks: filteredMarks,
            atumRoomKey: filteredChats.first(where: \.isAtum)?.id
        )
        guard let ticket = try? store.ticket(for: generation, observedAt: snapshot.counts.observedAt ?? clock.now),
              (try? store.commit(updatedCounts, updatedIdentity, faces: [:], ticket: ticket)) == true else {
            return false
        }
        reloadWidgets()
        return true
    }

    /// Flush pending work immediately so the scene owner can keep it alive in the background.
    @discardableResult
    func sceneEnteredBackground() -> Task<Void, Never>? {
        startPendingPublication() ?? renderTask
    }

    static func draft(from home: HomePresentation, generation: String,
                      excludingRoomIDs: Set<String> = []) -> Draft {
        let total: Int = if excludingRoomIDs.isEmpty {
            home.appIconCount
        } else {
            Badge.appIconCount(home.rows.compactMap { row -> Badge.AppIconRow? in
                guard !excludingRoomIDs.contains(row.roomID),
                      !excludingRoomIDs.contains(row.id) else { return nil }
                return Badge.AppIconRow(input: row.badgeInput, isListed: true,
                                        isJoined: !row.isInvitation, isHidden: false)
            } + home.companyAppIconRows)
        }
        var rows = [Draft.Row]()
        var seenRoomIDs = Set<String>()
        for row in home.rows {
            guard let kind = snapshotKind(row.kind), row.canOpen,
                  !excludingRoomIDs.contains(row.roomID),
                  !excludingRoomIDs.contains(row.id),
                  !home.hiddenUpgradePredecessors.contains(row.roomID),
                  row.roomID.first == "!", row.roomID.utf8.count > 1,
                  seenRoomIDs.insert(row.roomID).inserted else { continue }
            let chat = WidgetSnapshot.Identity.Chat(
                id: WidgetSnapshot.roomKey(generation: generation, roomID: row.roomID),
                roomID: row.roomID, kind: kind, name: boundedChatName(row.name),
                latestEventAt: row.latestEventAt, isAtum: kind == .atum)
            let face = Face(kind: row.kind.avatarKind, name: row.name,
                            source: row.avatarSource, mark: row.mark)
            rows.append(Draft.Row(chat: chat, mark: WidgetSnapshot.Mark(Badge.mark(for: row.badgeInput)),
                                  face: face))
            if rows.count == WidgetSnapshot.maximumChats { break }
        }
        return Draft(appIconCount: total, rows: rows)
    }

    private static func boundedChatName(_ name: String) -> String {
        // Match AtumNativeAPI's internal WidgetSnapshot.boundedName before comparing snapshots.
        let whitespace = CharacterSet.whitespacesAndNewlines
        return String(name.trimmingCharacters(in: whitespace).prefix(64)).trimmingCharacters(in: whitespace)
    }

    private static func snapshotKind(_ kind: HomeRow.Kind) -> WidgetSnapshot.Kind? {
        switch kind {
        case .atum: .atum
        case .assistant: .assistant
        case .app: .app
        case .person: .person
        case .group: .group
        case .invitation: nil
        }
    }

    private func clearAccount() throws {
        cancelPublication()
        account = .purgeRequired
        defer { reloadWidgets() }
        try store.signOut()
        account = .signedOut
    }

    private func cancelPublication() {
        pending = nil
        debounceTask?.cancel()
        debounceTask = nil
        renderTask?.cancel()
        renderTask = nil
    }

    private func startPendingPublication() -> Task<Void, Never>? {
        guard let pending else { return nil }
        self.pending = nil
        debounceTask?.cancel()
        debounceTask = nil
        let task = Task { [weak self] in
            guard let self else { return }
            await self.renderAndCommit(pending)
        }
        renderTask = task
        return task
    }

    private func renderAndCommit(_ publication: Publication) async {
        let ticket = publication.ticket
        var chats = [WidgetSnapshot.Identity.Chat]()
        var faces = [String: Data]()
        for row in publication.draft.rows {
            if Task.isCancelled { return }
            var chat = row.chat
            let fileName = row.face.fileName
            if faces[fileName] != nil || store.faceURL(fileName, generation: ticket.generation) != nil {
                chat.faceFile = fileName
            } else if let png = await renderer.png(for: row.face) {
                faces[fileName] = png
                chat.faceFile = fileName
            }
            chats.append(chat)
        }
        guard !Task.isCancelled else { return }

        let identity = WidgetSnapshot.Identity(generation: ticket.generation, chats: chats)
        let marks = Dictionary(uniqueKeysWithValues: publication.draft.rows.map { ($0.chat.id, $0.mark) })
        var counts = WidgetSnapshot.Counts(
            state: .signedIn, generation: ticket.generation, observedAt: ticket.observedAt,
            writtenAt: clock.now, appIconCount: publication.draft.appIconCount,
            marks: marks, atumRoomKey: chats.first(where: \.isAtum)?.id)
        if let previous = store.readSnapshot(), previous.identity == identity {
            var comparison = counts
            comparison.writtenAt = previous.counts.writtenAt
            if comparison == previous.counts, faces.isEmpty {
                counts = comparison
            }
        }
        // The store also checks the ticket epoch under its cross-process lock.
        renderTask = nil
        if (try? store.commit(counts, identity, faces: faces, ticket: ticket)) == true {
            reloadWidgets()
        }
    }

    private func reloadWidgets() {
        for kind in Self.widgetKinds {
            reloader.reloadTimelines(ofKind: kind)
        }
    }
}

/// Uses the same avatar view, source loader and appearance as the notification publisher.
struct WidgetAvatarRenderer: WidgetFaceRendering {
    private static let facePointSize: CGFloat = 56
    private static let maximumPNGBytes = 64 * 1_024

    let design: LiveDesign
    let loadMatrixThumbnail: @MainActor (String, Int) async -> Data?

    func png(for face: WidgetSnapshotPublisher.Face) async -> Data? {
        let art = await AtumAvatarCandidateLoader.load(
            source: face.source, pixelSide: AtumAvatar.thumbnailPixelSide(for: Self.facePointSize),
            loadMatrixThumbnail: loadMatrixThumbnail)?.art
        guard !Task.isCancelled,
              art != nil || (face.source.matrixURI == nil && face.source.candidates.isEmpty) else { return nil }

        let view = AtumAvatar(kind: face.kind, name: face.name, art: art, mark: face.mark,
                              size: Self.facePointSize)
            .atumDesign(design)
            .environment(\.colorScheme, .light)
            .environment(\.dynamicTypeSize, .large)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        renderer.isOpaque = false
        guard let png = renderer.uiImage?.pngData(), png.count <= Self.maximumPNGBytes else { return nil }
        return png
    }
}
