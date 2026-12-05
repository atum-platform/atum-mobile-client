import AtumNativeAPI
import Foundation
import OSLog

/// Publishes the picker snapshot and owns the single foreground queue consumer.
@MainActor
final class ShareIntake {
    struct Input: Equatable {
        let directory: ShareDirectory
        let sessionID: ObjectIdentifier
    }

    private struct Scope {
        let directory: ShareDirectory
        let session: LiveMatrixSession
        let canSend: (String) -> Bool
        /// REL-B2 at delivery: the consent fence with the SDK membership
        /// proof (`LiveAppModel.aiConsentAdmitsDispatch`).
        let admits: (String) async -> Bool
    }

    private let drainer = ShareQueueDrainer()
    private let suggestions = OutgoingShareSuggestions()
    private let log = Logger(subsystem: "com.atum.mobile", category: "share-queue")
    private var scope: Scope?
    private var worker: Task<Void, Never>?
    private var needsRun = false
    private var foreground = false

    init() {
        suggestions.resolve = { [weak self] account, roomID in
            guard let scope = self?.scope, scope.directory.account == account,
                  scope.canSend(roomID) else { return nil }
            return scope.directory.chats.first { $0.id == roomID }
        }
    }

    func update(_ input: Input?, session: LiveMatrixSession?, canSend: @escaping (String) -> Bool,
                admits: @escaping (String) async -> Bool = { _ in true }) {
        guard let input, let session, input.sessionID == ObjectIdentifier(session) else {
            scope = nil
            worker?.cancel()
            return
        }
        scope = Scope(directory: input.directory, session: session, canSend: canSend, admits: admits)
        resume()
    }

    func setForeground(_ active: Bool) {
        foreground = active
        if active { resume() } else { worker?.cancel() }
    }

    private func resume() {
        guard foreground, scope != nil else { return }
        needsRun = true
        guard worker == nil else { return }
        worker = Task { [weak self] in await self?.run() }
    }

    private func run() async {
        defer {
            worker = nil
            if needsRun { resume() }
        }
        while !Task.isCancelled, needsRun, let scope {
            needsRun = false
            await process(scope)
        }
    }

    private func process(_ scope: Scope) async {
        guard let queue = try? ShareQueue() else { return }
        let directory = scope.directory
        let account = directory.account
        let delivery = ShareQueueDelivery()
        do {
            try await queue.performIO { try $0.publish(directory) }
            try Task.checkCancellation()
            await suggestions.reconcile(directory: directory)
            try Task.checkCancellation()
            let outcome = try await drainer.drain(
                queue: queue, account: account,
                prepare: { job, target in
                    try await delivery.prepare(job: job, delivery: target, queue: queue, session: scope.session,
                                               eligible: { self.canSend(target.roomID, scope: scope) },
                                               admits: { await scope.admits(target.roomID) })
                },
                send: { job, target in
                    try await delivery.send(job: job, delivery: target, session: scope.session,
                                            eligible: { self.canSend(target.roomID, scope: scope) })
                    self.sent(roomID: target.roomID, account: account)
                })
            switch outcome {
            case .complete: break
            case .retryLater: log.notice("Share delivery waiting for a usable room or session")
            case .needsReview: log.notice("Share delivery has an unconfirmed SDK handoff")
            }
        } catch is CancellationError {
            // A newer scene or account update owns the next attempt.
        } catch {
            log.error("Share queue could not be updated")
        }
        await delivery.clean()
    }

    private func canSend(_ roomID: String, scope requested: Scope) -> Bool {
        guard foreground, !Task.isCancelled, let scope, scope.session === requested.session,
              scope.directory.account == requested.directory.account else { return false }
        return scope.directory.chats.contains { $0.id == roomID } && scope.canSend(roomID)
    }

    func sent(roomID: String, account: ShareAccount) {
        Task { [suggestions] in await suggestions.sent(account: account, roomID: roomID) }
    }

    /// Runs before the irreversible part of sign-out. A concurrent extension
    /// commit either wins before this fence and gets cleared, or is refused.
    func suspendIntake() async throws {
        scope = nil
        worker?.cancel()
        if let queue = try? ShareQueue() { try await queue.performIO { try $0.suspendIntake() } }
    }

    func clearAccount() async {
        scope = nil
        worker?.cancel()
        do { if let queue = try? ShareQueue() { try await queue.performIO { try $0.clear() } } }
        catch { log.error("Share queue cleanup needs another attempt") }
        await suggestions.reconcile(directory: nil)
    }

    static func directory(account: ShareAccount, products: [LiveProductRoom], rooms: [LiveMatrixRoomRow],
                          workspace: CompanyWorkspaceModel, allows: (LiveMatrixRoomRow) -> Bool) -> ShareDirectory {
        let rows = Dictionary(rooms.map { ($0.roomID, $0) }, uniquingKeysWith: { first, _ in first })
        let chats = products.lazy.filter { $0.canOpen && !$0.isInvitation && !$0.isLowPriority }
            .sorted {
                let first = $0.latestEventAt ?? .distantPast
                let second = $1.latestEventAt ?? .distantPast
                return first == second ? $0.id < $1.id : first > second
            }
            .compactMap { product -> ShareChat? in
                guard let row = rows[product.id], allows(row) else { return nil }
                let home = HomeRow(product: product, locale: .current)
                let face: ShareChat.Face = switch home.kind {
                case .atum: .atum
                case .assistant: .assistant
                case .app: .app
                case .group: .group
                case .person, .invitation: .person
                }
                let isGroup = home.kind == .group || !row.isDirect
                let recipients = Array(row.memberUserIDs.filter { $0 != account.userID }.prefix(isGroup ? 32 : 1))
                return ShareChat(id: row.roomID,
                                 name: workspace.teamSpaceRoomLabel(roomID: row.roomID)?.name ?? product.title,
                                 isGroup: isGroup, recipients: recipients,
                                 avatarURI: product.matrixAvatarURL ?? row.heroAvatarURL, face: face)
            }
        return ShareDirectory(account: account, chats: Array(chats.prefix(512)))
    }
}
