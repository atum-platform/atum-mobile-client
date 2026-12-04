import AtumNativeAPI
import Foundation
import Intents

/// The app installs a live resolver, so hidden/archived/left rooms cannot donate via stale cache.
@MainActor
final class OutgoingShareSuggestions {
    var resolve: ((ShareAccount, String) -> ShareChat?)?
    private let defaults: UserDefaults
    private let allowsDonation: Bool
    private let donate: @MainActor (INInteraction) async throws -> Void
    private let delete: @MainActor (String) async throws -> Void
    init(defaults: UserDefaults = .standard, allowsDonation: Bool = !MobileRealm.current.isProof,
         donate: @escaping @MainActor (INInteraction) async throws -> Void = { try await $0.donate() },
         delete: @escaping @MainActor (String) async throws -> Void = { try await INInteraction.delete(with: $0) }) {
        self.defaults = defaults; self.allowsDonation = allowsDonation
        self.donate = donate; self.delete = delete
    }
    private let key = "atum.share.donatedGroups.v2"
    private var groups: Set<String> { Set(defaults.stringArray(forKey: key) ?? []) }
    func sent(account: ShareAccount, roomID: String) async {
        guard allowsDonation, let chat = resolve?(account, roomID), !chat.recipients.isEmpty else { return }
        let id = ShareSuggestions.identifier(account: account, roomID: roomID)
        var known = groups; known.insert(id)
        // Persist before donation so a crash cannot lose the deletion index.
        defaults.set(Array(known), forKey: key)
        let store = try? NotificationSharedStore()
        let avatar = chat.avatarURI.flatMap { store?.cachedAvatar(uri: $0, pixelSide: 192) }
        let interaction = ShareSuggestions.interaction(chat: chat, account: account, avatar: avatar)
        try? await donate(interaction)
        // A hide/leave/sign-out racing the async donation must delete its late result too.
        if resolve?(account, roomID) == nil {
            // Sign-out may already have removed the index while this donation was in flight.
            known = groups; known.insert(id); defaults.set(Array(known), forKey: key)
            await remove(id)
        }
    }
    private func remove(_ id: String) async {
        do {
            try await delete(id)
            var known = groups; known.remove(id); defaults.set(Array(known), forKey: key)
        } catch { /* Keep failed deletions indexed for the next reconciliation/sign-out. */ }
    }
    func reconcile(directory: ShareDirectory?) async {
        guard allowsDonation else { return }
        let eligible = Set(directory.map { directory in
            directory.chats.map { ShareSuggestions.identifier(account: directory.account, roomID: $0.id) }
        } ?? [])
        for id in groups.subtracting(eligible) { await remove(id) }
    }
}
