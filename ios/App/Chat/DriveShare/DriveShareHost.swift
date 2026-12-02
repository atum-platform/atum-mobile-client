import AtumChat
import AtumNativeAPI
import Foundation
import Observation
import SwiftUI

/// Drive "Share access" (`atum.identity-forward/1`) for the signed-in account.
/// It exists only while `/me` advertises `Atum-Identity-Forward: 1`
/// (`LiveAppModel.driveShareHost`); without it the environment value is nil and
/// every share surface stays hidden: the share event draws its plain fallback
/// line and Drive offers only its existing Share.
///
/// Authority stays with the platform: card names and states come from the
/// authenticated receipt, opening goes through `open` and a 120-second stream
/// grant, and sending is prepare → the returned event → confirm, kept in a
/// durable outbox until confirmed.
@MainActor
@Observable
final class DriveShareHost {
    /// A two-person chat with another person, from the phone's synced rooms.
    /// The platform checks the room again at prepare and confirm.
    struct Target: Identifiable, Equatable {
        let id: String
        let name: String
        let avatarURL: String?
        let recipient: String
        /// nil while the SDK does not know; "Share access" waits for false.
        let isEncrypted: Bool?
    }

    enum SendState: Equatable {
        case idle, sending, shared, alreadyShared, failed, retryLater
    }

    struct Preview: Identifiable, Equatable {
        let id = UUID()
        let url: URL
        let name: String
    }

    private(set) var cards = [String: DriveShareCardState]()
    private(set) var opening = Set<String>()
    private(set) var stopping = Set<String>()
    private(set) var sendStates = [String: SendState]()
    var preview: Preview?

    @ObservationIgnored private let client: NativeDomainClient
    @ObservationIgnored private let session: LiveMatrixSession
    @ObservationIgnored private let outbox: DriveShareOutbox
    @ObservationIgnored private var sender: DriveShareSender!
    @ObservationIgnored private let targetRows: @MainActor () -> [Target]
    @ObservationIgnored private var loading = Set<String>()
    @ObservationIgnored private var revokeRequests = [String: NativeID]()

    init(client: NativeDomainClient, session: LiveMatrixSession, outbox: DriveShareOutbox,
         targets: @escaping @MainActor () -> [Target]) {
        self.client = client
        self.session = session
        self.outbox = outbox
        targetRows = targets
        sender = DriveShareSender(outbox: outbox, steps: DriveShareSendSteps(
            prepare: { try await client.driveSharePrepare($0) },
            sendEvent: { [weak self] roomID, transaction, content in
                guard let self else { throw DriveShareFailure.cancelled }
                let recipient = self.outbox.entries.first { $0.roomID == roomID && $0.transactionID == transaction }?
                    .recipient
                guard let recipient else { throw DriveShareFailure.invalidResponse }
                return try await session.sendDriveShareEvent(roomID: roomID, recipient: recipient,
                                                             transactionID: transaction, content: content)
            },
            confirm: { try await client.driveShareConfirm($0) }))
    }

    /// Built for exactly this domain client and Matrix session.
    func isBound(client: NativeDomainClient, session: LiveMatrixSession) -> Bool {
        self.client === client && self.session === session
    }

    // MARK: Receive

    func state(_ grantID: String) -> DriveShareCardState { cards[grantID] ?? .loading }

    /// The card's name and state, read once per card (and again on demand).
    func load(_ grantID: String, force: Bool = false) async {
        guard let id = try? NativeID(grantID), loading.insert(grantID).inserted else { return }
        defer { loading.remove(grantID) }
        if !force, let known = cards[grantID], known != .failed { return }
        do {
            cards[grantID] = .from(try await client.driveShareReceipt(id))
        } catch {
            cards[grantID] = .from(error)
        }
    }

    /// Open → ranged download inside the grant → Quick Look. The file lives
    /// in a private temporary folder and is removed when the preview closes.
    func open(_ grantID: String) async {
        guard state(grantID).allowsOpen, let id = try? NativeID(grantID), opening.insert(grantID).inserted else {
            return
        }
        defer { opening.remove(grantID) }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("drive-share-open", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let partial = folder.appendingPathComponent("download")
            let client = self.client
            let opened = try await DriveShareDownload(
                open: { try await client.driveShareOpen(id) },
                fetch: { grant, range in try await DriveShareIngress.fetch(grantID: id, streamGrant: grant, range: range) }
            ).run(to: partial)
            // The display name was checked against the contract (no "/", no
            // control characters), so it is a safe last path component.
            let named = folder.appendingPathComponent(opened.name)
            try FileManager.default.moveItem(at: partial, to: named)
            if case let .active(_, role) = state(grantID) { cards[grantID] = .active(name: opened.name, role: role) }
            preview = Preview(url: named, name: opened.name)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            let next = DriveShareCardState.from(error)
            // A transient failure keeps the card openable; an ended share says so.
            if next != .failed { cards[grantID] = next }
        }
    }

    func closePreview() {
        if let preview { try? FileManager.default.removeItem(at: preview.url.deletingLastPathComponent()) }
        preview = nil
    }

    /// The grantor's "Stop sharing" (revoke an active grant, cancel a prepared one).
    func stopSharing(_ grantID: String) async {
        guard state(grantID).allowsStopSharing, let id = try? NativeID(grantID),
              stopping.insert(grantID).inserted else { return }
        defer { stopping.remove(grantID) }
        // One request ID per grant for this session, so a retry replays.
        let requestID = revokeRequests[grantID] ?? (try! NativeID(UUID().uuidString.lowercased()))
        revokeRequests[grantID] = requestID
        do {
            let revoked = try await client.driveShareRevoke(DriveShareRevokeRequest(grantID: id, requestID: requestID))
            cards[grantID] = revoked.state == .revoked ? .revoked(name: state(grantID).name) : .unavailable
        } catch {
            if case .revoked = DriveShareCardState.from(error) { cards[grantID] = .revoked(name: state(grantID).name) }
            await load(grantID, force: true)
        }
    }

    // MARK: Send

    func targets(matching query: String) -> [Target] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = targetRows()
        guard !needle.isEmpty else { return rows }
        return rows.filter {
            $0.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    func sendState(itemID: String, roomID: String) -> SendState { sendStates[itemID + "\n" + roomID] ?? .idle }

    /// "Share access": prepare → send the returned event → confirm. Repeat taps
    /// reuse the outbox entry, so they are the same request.
    func shareAccess(itemID: String, name: String, to target: Target) async {
        let key = itemID + "\n" + target.id
        guard sendStates[key] != .sending, sendStates[key] != .shared, target.isEncrypted == false else { return }
        sendStates[key] = .sending
        switch await sender.share(itemID: itemID, roomID: target.id, recipient: target.recipient) {
        case let .shared(grantID):
            sendStates[key] = .shared
            // The grantor's own card may have read "prepared" while the send
            // was in flight; it is active now. The name is the owner's own file.
            cards[grantID.rawValue] = .active(name: name, role: .grantor)
        case .alreadyShared: sendStates[key] = .alreadyShared
        case .retryLater: sendStates[key] = .retryLater
        case .refused: sendStates[key] = .failed
        }
    }

    /// "Send a copy": the file's bytes as an ordinary Matrix file. Not revocable.
    func sendCopy(itemID: String, name: String, mimetype: String?, size: Int64,
                  localFile: () async throws -> URL, to target: Target) async {
        let key = itemID + "\n" + target.id
        guard sendStates[key] != .sending, sendStates[key] != .shared, size >= 0 else { return }
        sendStates[key] = .sending
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("drive-share-copy", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            let source = try await localFile()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let staged = folder.appendingPathComponent(name)
            try FileManager.default.copyItem(at: source, to: staged)
            try await session.sendDriveCopy(roomID: target.id, file: staged,
                                            mimetype: mimetype ?? "application/octet-stream", size: UInt64(size))
            sendStates[key] = .shared
        } catch {
            try? FileManager.default.removeItem(at: folder)
            sendStates[key] = .failed
        }
    }

    /// Resume shares a previous run left in flight (sign-in, foreground).
    func resume() async { await sender.resume() }
}

extension EnvironmentValues {
    /// Non-nil only while the account advertises identity-forward/1.
    @Entry var driveShareHost: DriveShareHost?
}

/// Puts the host in the environment and owns the one Quick Look sheet a
/// card's Open presents. With no host (capability off) it changes nothing.
struct DriveShareHosting: ViewModifier {
    let host: DriveShareHost?

    func body(content: Content) -> some View {
        if let host {
            @Bindable var bindable = host
            content
                .environment(\.driveShareHost, host)
                .sheet(item: $bindable.preview, onDismiss: { host.closePreview() }) { preview in
                    DriveQuickLook(url: preview.url, name: preview.name)
                        .ignoresSafeArea(edges: .bottom)
                }
        } else {
            content
        }
    }
}
