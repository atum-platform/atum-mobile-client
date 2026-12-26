import AtumExtensionCore
import AtumNativeAPI
import AtumVoiceNote
import CryptoKit
import Foundation
import MatrixRustSDK

struct CaptureReceiptContent: Codable, Equatable, Sendable {
    private(set) var v = 1
    let capture_id: String
    let revision: Int64
    let route: CaptureJob.Route
    let command: CaptureJob.Command.State?
    let path: String?
    let agent: String?

    func message(body: String, replyTo: String) throws -> String {
        let marker = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self))
        let content: [String: Any] = [
            "msgtype": "m.text", "body": body,
            "io.atum.capture_receipt": marker,
            "m.relates_to": ["m.in_reply_to": ["event_id": replyTo]]
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: content), as: UTF8.self)
    }
}

extension CaptureJob {
    var isTerminalForReceipts: Bool {
        if state == .done || state == .failed { return true }
        guard state == .command, let command else { return false }
        return [.replyPublished, .stopped, .failed, .uncertain].contains(command.state)
    }

    var roomReceipt: (content: CaptureReceiptContent, terminal: Bool, code: String)? {
        let result: (CaptureJob.Route, Command.State?, String?, String?, Bool, String)
        switch state {
        case .needsConfirmation:
            result = (.command, nil, nil, candidateAgentUserIds?.first, false, "R6")
        case .done:
            guard let receipt else { return nil }
            result = (receipt.route, receipt.code == "R9" ? .cancelled : nil, receipt.path, receipt.agentUserId,
                      true, receipt.code)
        case .failed:
            result = (.failed, nil, nil, nil, true, "R7")
        case .command:
            guard let command else { return nil }
            let code: String
            switch command.state {
            case .dispatched, .completed, .replyPublished: code = "R3"
            case .uncertain: code = "R8"
            case .stopped: code = "R10"
            case .failed: code = "R7"
            case .queued, .cancelled: return nil
            }
            result = (.command, code == "R3" ? .dispatched : command.state, nil, command.agentUserId,
                      isTerminalForReceipts, code)
        default:
            return nil
        }
        let (route, command, path, agent, terminal, code) = result
        return (.init(capture_id: captureId, revision: statusRevision, route: route, command: command,
                      path: path, agent: agent), terminal, code)
    }
}

/// One crash-safe attempt budget for both event kinds. A canceled request or
/// process death after the write has exactly the same recovery as a send error.
struct CaptureEventSend: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case pending, unconfirmed, posted }
    private(set) var state: State = .pending
    private(set) var eventID: String?
    private(set) var attemptAt: Date?
    private(set) var attempts = 0
    /// Local journal identity. The SDK's encrypted sendRaw chooses its own
    /// transaction ID, so ambiguous sends still require history reconciliation.
    private(set) var transactionID: String?

    static func transactionID(for captureID: UUID) -> String {
        "atum.capture." + captureID.uuidString.lowercased()
    }

    mutating func submitting(at date: Date, transactionID: String? = nil) throws {
        guard state == .pending, attempts < 2,
              self.transactionID == nil || self.transactionID == transactionID else {
            throw CaptureQueue.Failure.invalidState
        }
        attempts += 1
        attemptAt = date
        if let transactionID, !transactionID.isEmpty, self.transactionID == nil {
            self.transactionID = transactionID
        }
        state = .unconfirmed
    }

    mutating func posted(_ eventID: String) throws {
        guard state == .unconfirmed, CaptureRoom.isMatrixID(eventID, sigil: 36) else {
            throw CaptureQueue.Failure.invalidState
        }
        self.eventID = eventID
        state = .posted
    }

    func canReconcile(syncObservedAt: Date?) -> Bool {
        guard state == .unconfirmed, let attemptAt, let syncObservedAt else { return false }
        return syncObservedAt.timeIntervalSince(attemptAt) >= 120
    }

    mutating func reconcile(_ result: CaptureReconcile.Result) throws {
        guard state == .unconfirmed else { return }
        switch result {
        case let .found(id): try posted(id)
        case .absent where attempts < 2: state = .pending
        case .absent, .incomplete: break
        }
    }
}

enum CaptureReconcile {
    enum Result: Equatable, Sendable { case found(String), absent, incomplete }

    enum DecryptedEvent {
        case message(Data), nonMessage

        init?(json: String) throws {
            guard let event = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                  let type = event["type"] as? String, !type.isEmpty, type != "m.room.encrypted"
            else { return nil }
            if type == "m.room.message" {
                guard let content = event["content"] as? [String: Any] else { return nil }
                self = .message(try JSONSerialization.data(withJSONObject: content))
            } else {
                self = .nonMessage
            }
        }
    }

    enum Match: Equatable, Sendable {
        case capture(UUID)
        case receipt(UUID, revision: Int64)
        /// REQ-VOICE-RETRY-LOST-ACK-01: a composer voice note's
        /// `io.atum.voice_note` marker (`VoiceNoteSendMarker`).
        case voiceNote(UUID)

        func matches(_ data: Data) throws -> Bool {
            if case let .voiceNote(id) = self { return try VoiceNoteSendMarker.matches(messageContent: data, id: id) }
            struct Message: Decodable {
                struct Capture: Decodable { let v: Int; let id: String }
                struct Receipt: Decodable { let v: Int; let capture_id: String; let revision: Int64 }
                let msgtype: String?
                let capture: Capture?
                let receipt: Receipt?

                enum CodingKeys: String, CodingKey {
                    case msgtype
                    case capture = "io.atum.capture"
                    case receipt = "io.atum.capture_receipt"
                }
            }
            let message = try JSONDecoder().decode(Message.self, from: data)
            switch self {
            case let .capture(id):
                return message.msgtype == "m.audio" && message.capture?.v == 1
                    && message.capture?.id == id.uuidString.lowercased()
            case let .receipt(id, revision):
                return message.msgtype == "m.text" && message.receipt?.v == 1
                    && message.receipt?.capture_id == id.uuidString.lowercased() && message.receipt?.revision == revision
            case .voiceNote:
                return false
            }
        }

        func matchesPlaintext(_ message: Entry.PlaintextContent) -> Bool {
            switch self {
            case let .capture(id):
                return message.msgtype == "m.audio" && message.capture?.v == 1
                    && message.capture?.id == id.uuidString.lowercased()
            case let .receipt(id, revision):
                return message.msgtype == "m.text" && message.receipt?.v == 1
                    && message.receipt?.capture_id == id.uuidString.lowercased() && message.receipt?.revision == revision
            case let .voiceNote(id):
                return VoiceNoteSendMarker.matches(msgtype: message.msgtype, marker: message.voiceNote, id: id)
            }
        }
    }

    struct Entry: Decodable, Sendable {
        struct PlaintextContent: Decodable, Sendable {
            struct Capture: Decodable, Sendable { let v: Int; let id: String }
            struct Receipt: Decodable, Sendable { let v: Int; let capture_id: String; let revision: Int64 }
            let msgtype: String?
            let capture: Capture?
            let receipt: Receipt?
            let voiceNote: VoiceNoteSendMarker.Content?

            enum CodingKeys: String, CodingKey {
                case msgtype
                case capture = "io.atum.capture"
                case receipt = "io.atum.capture_receipt"
                case voiceNote = "io.atum.voice_note"
            }

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                msgtype = try fields.decodeIfPresent(String.self, forKey: .msgtype)
                capture = try fields.decodeIfPresent(Capture.self, forKey: .capture)
                receipt = try fields.decodeIfPresent(Receipt.self, forKey: .receipt)
                // Additive: a malformed composer marker never hides a capture.
                voiceNote = try? fields.decodeIfPresent(VoiceNoteSendMarker.Content.self, forKey: .voiceNote)
            }
        }

        let event_id: String
        let sender: String
        let type: String
        let plaintextContent: PlaintextContent?

        enum CodingKeys: String, CodingKey { case event_id, sender, type, content }

        init(event_id: String, sender: String, type: String, plaintextContent: PlaintextContent? = nil) {
            self.event_id = event_id
            self.sender = sender
            self.type = type
            self.plaintextContent = plaintextContent
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            event_id = try container.decode(String.self, forKey: .event_id)
            sender = try container.decode(String.self, forKey: .sender)
            type = try container.decode(String.self, forKey: .type)
            plaintextContent = type == "m.room.message"
                ? try? container.decodeIfPresent(PlaintextContent.self, forKey: .content)
                : nil
        }
    }

    struct Page: Decodable, Sendable {
        let chunk: [Entry]
        let end: String?
    }

    /// The server supplies the gapless history and the SDK supplies decrypted
    /// content. An unknown encrypted event from the sender keeps absence
    /// unproven. Neither a failed page nor an unreachable anchor permits retry.
    @MainActor
    static func scan(sender: String, match: Match, boundary: String?,
                     read: @MainActor (String?) async throws -> Page,
                     decrypt: @MainActor (String) async throws -> DecryptedEvent?) async throws -> Result {
        var token: String?
        var visited = Set<String>()
        var unresolved = false
        repeat {
            try Task.checkCancellation()
            let page = try await read(token)
            for entry in page.chunk {
                if case .voiceNote = match, !CaptureRoom.isMatrixID(entry.event_id, sigil: 36) { return .incomplete }
                if entry.event_id == boundary { return unresolved ? .incomplete : .absent }
                guard entry.sender == sender,
                      entry.type == "m.room.encrypted" || entry.type == "m.room.message" else { continue }
                if entry.type == "m.room.message", let content = entry.plaintextContent {
                    if match.matchesPlaintext(content) { return .found(entry.event_id) }
                    continue
                }
                switch try await decrypt(entry.event_id) {
                case .message(let content):
                    if try match.matches(content) { return .found(entry.event_id) }
                case .nonMessage: break
                case nil: unresolved = true
                }
            }
            token = page.end
            if let token, !visited.insert(token).inserted { return .incomplete }
        } while token != nil
        return unresolved || boundary != nil ? .incomplete : .absent
    }
}

extension LiveMatrixSession {
    func captureHistory(roomID: String, from: String?, limit: Int = 50,
                        isCurrent: NativeDispatchGate = { true }) async throws -> CaptureReconcile.Page {
        var query = [URLQueryItem(name: "dir", value: "b"), URLQueryItem(name: "limit", value: String(limit))]
        if let from { query.append(URLQueryItem(name: "from", value: from)) }
        let response = try await homeserverRequest(path: captureRoomPath(roomID) + "/messages",
                                                    queryItems: query, timeout: 10, isCurrent: isCurrent)
        guard response.status == 200 else { throw CaptureRoomFailure.unavailable }
        return try JSONDecoder().decode(CaptureReconcile.Page.self, from: response.body)
    }

    func captureReconcile(roomID: String, sender: String, match: CaptureReconcile.Match,
                          boundary: String?, isCurrent: NativeDispatchGate = { true }) async throws -> CaptureReconcile.Result {
        func checkScope() throws {
            try Task.checkCancellation()
            guard isCurrent() else { throw CaptureRoomFailure.unavailable }
        }
        try checkScope()
        let room = try room(id: roomID)
        return try await CaptureReconcile.scan(sender: sender, match: match, boundary: boundary,
                                               read: { token in
            try checkScope()
            let page = try await self.captureHistory(roomID: roomID, from: token, isCurrent: isCurrent)
            try checkScope()
            return page
        }, decrypt: { id in
            try checkScope()
            var configuration = SDKTimelineSource.configuration
            configuration.focus = .event(eventId: id, numContextEvents: 0,
                                         threadMode: .automatic(hideThreadedEvents: false))
            configuration.trackReadReceipts = .disabled
            configuration.filter = .all
            let timeline = try? await room.timelineWithConfiguration(configuration: configuration)
            try checkScope()
            if let event = try? await timeline?.getEventTimelineItemByEventId(eventId: id) {
                try checkScope()
                guard event.isRemote, event.sender == sender else { return nil }
                for json in [event.lazyProvider.debugInfo().originalJson, event.lazyProvider.latestJson()].compactMap({ $0 }) {
                    if let decrypted = try? CaptureReconcile.DecryptedEvent(json: json) { return decrypted }
                }
            }
            // Reactions and redactions can be folded into other timeline items.
            try checkScope()
            let loaded = try? await room.loadOrFetchEvent(eventId: id)
            try checkScope()
            guard let event = loaded, event.eventId() == id, event.senderId() == sender, let content = try? event.content() else { return nil }
            switch content {
            case .messageLike(.roomEncrypted), .messageLike(.roomMessage): return nil
            default: return .nonMessage
            }
        })
    }
}

@MainActor
final class CaptureStatusStore {
    struct Receipt: Codable, Equatable, Sendable {
        let content: CaptureReceiptContent
        let terminal: Bool
        let code: String
        let title: String?
        let mentionedAgent: String?
        var send = CaptureEventSend()
    }

    struct Record: Codable, Sendable {
        let job: CaptureJob
        var receipts: [Receipt]
        var expiresAt: Date?
    }

    private let accountDirectory: URL
    private let root: URL
    private let owner: CaptureQueue.Owner
    private let now: @MainActor () -> Date

    init(root: URL, owner: CaptureQueue.Owner, now: @escaping @MainActor () -> Date = Date.init) {
        accountDirectory = Self.accountDirectory(root: root, userID: owner.account.userID)
        self.root = accountDirectory.appendingPathComponent(Self.scope(owner.deviceID), isDirectory: true)
        self.owner = owner
        self.now = now
    }

    /// Everything kept for one account, across its devices and generations.
    /// `CaptureQueue.deleteAccount` removes it with the account.
    nonisolated static func accountDirectory(root: URL, userID: String) -> URL {
        root.appendingPathComponent("Status", isDirectory: true)
            .appendingPathComponent(scope(userID), isDirectory: true)
    }

    private nonisolated static func scope(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    var cursor: Int64 {
        get throws {
            do { return try JSONDecoder().decode(Int64.self, from: Data(contentsOf: cursorURL)) }
            catch CocoaError.fileReadNoSuchFile { return 0 }
        }
    }

    private var cursorURL: URL { root.appendingPathComponent("status-cursor.json") }
    private func url(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString.lowercased() + ".json") }

    func record(_ id: UUID) throws -> Record? {
        do { return try JSONDecoder().decode(Record.self, from: Data(contentsOf: url(id))) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    func records() throws -> [Record] {
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        return try files.compactMap { file in
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { return nil }
            return try record(id)
        }
    }

    /// Commit the whole ordered page before moving the cursor. A crash after
    /// any per-job write just replays that revision without duplicating a receipt.
    func persistPage(_ jobs: [CaptureJob]) throws {
        guard jobs.count <= 50 else { throw NativeDomainClientFailure.invalidResponse }
        var revision = try cursor
        for job in jobs {
            guard job.statusRevision > revision else { throw NativeDomainClientFailure.invalidResponse }
            revision = job.statusRevision
            try persist(job)
        }
        if !jobs.isEmpty { try write(revision, at: cursorURL) }
    }

    func persist(_ job: CaptureJob) throws {
        guard let id = job.captureID, (1...9_007_199_254_740_991).contains(job.statusRevision),
              CaptureRoom.isRoomID(job.roomId), CaptureRoom.isMatrixID(job.eventId, sigil: 36) else {
            throw NativeDomainClientFailure.invalidResponse
        }
        let previous = try record(id)
        guard job.statusRevision > (previous?.job.statusRevision ?? 0) else { return }
        var receipts = previous?.receipts ?? []
        if job.postingDeviceId == owner.deviceID, let receipt = job.roomReceipt,
           receipt.code != "R3" || !receipts.contains(where: { $0.code == "R3" }) {
            receipts.append(.init(content: receipt.content, terminal: receipt.terminal, code: receipt.code,
                                  title: job.receipt?.title, mentionedAgent: job.receipt?.offer?.agentUserId ?? receipt.content.agent))
        }
        try persistRecord(Record(job: job, receipts: receipts), id: id)
    }

    func save(_ record: Record) throws {
        guard let id = record.job.captureID, record.job.postingDeviceId == owner.deviceID else {
            throw CaptureQueue.Failure.accountChanged
        }
        try persistRecord(record, id: id)
    }

    private func persistRecord(_ snapshot: Record, id: UUID) throws {
        var record = snapshot
        if record.expiresAt == nil, record.job.isTerminalForReceipts,
           record.receipts.allSatisfy({ $0.send.state == .posted }) {
            record.expiresAt = now().addingTimeInterval(7 * 24 * 60 * 60)
        }
        try write(record, at: url(id))
    }

    func pruneExpired() throws {
        let date = now()
        for record in try records() {
            guard let expiry = record.expiresAt, expiry <= date, record.job.statusRevision <= (try cursor),
                  let id = record.job.captureID else { continue }
            try FileManager.default.removeItem(at: url(id))
        }
    }

    func delete() throws {
        do { try FileManager.default.removeItem(at: accountDirectory) }
        catch CocoaError.fileNoSuchFile {}
    }

    private func write(_ value: some Encodable, at url: URL) throws {
        try CaptureProtectedFiles.prepare(root)
        try CaptureProtectedFiles.write(value, at: url)
    }
}

extension CaptureStatusStore.Receipt {
    func localizedBody(bundle: Bundle = .main, agentName: String? = nil) -> String {
        let copy: (String, String)
        switch code {
        case "R1": copy = ("receipt.inbox", "Saved to Inbox · {title}")
        case "R1b": copy = ("receipt.inboxHint", "Saved to Inbox · {title}. This sounds like a job for {agent}.")
        case "R1c": copy = ("receipt.inboxJevDown", "Saved to Inbox. Couldn't check it was for {agent}.")
        case "R2": copy = ("receipt.drive", "Saved to Drive · {path}")
        case "R3": copy = ("receipt.command", "Sent to {agent}. They'll reply in their chat.")
        case "R4": copy = ("receipt.untranscribed", "Couldn't transcribe this one. A note is in Inbox, and the recording stays here.")
        case "R5": copy = ("receipt.agentUnavailable", "{agent} isn't available, so this was saved to Inbox.")
        case "R6": copy = ("receipt.confirm", "Waiting for your OK to send to {agent}.")
        case "R8": copy = ("receipt.uncertain", "{agent} may have started this before it stopped. Check their chat.")
        case "R9": copy = ("receipt.cancelled", "Cancelled. Saved to Inbox · {title}")
        case "R10": copy = ("receipt.stopped", "Stopped {agent}.")
        default: copy = ("receipt.failed", "Couldn't file this recording. It's still here.")
        }
        var template = bundle.localizedString(forKey: copy.0, value: copy.1, table: "CaptureLocalizable")
        if code == "R2" {
            let components = content.path?.split(separator: "/", maxSplits: 2) ?? []
            if components.count == 3, components[0] == "Voice notes" {
                template = template.replacingOccurrences(of: "{month}", with: components[1])
                    .replacingOccurrences(of: "{file}", with: components[2])
            } else {
                template = template.replacingOccurrences(of: "Voice notes/{month}/{file}", with: "{path}")
            }
        }
        return template
            .replacingOccurrences(of: "{title}", with: title ?? "")
            .replacingOccurrences(of: "{path}", with: content.path ?? "")
            .replacingOccurrences(of: "{agent}", with: agentName ?? mentionedAgent ?? "")
    }
}

/// Account-scoped proof that the homeserver acknowledged a capture's Matrix
/// event. Direct Hermes delivery has no `capture_jobs` row, so once the queue
/// drops the media this is the phone's only record of the network ACK. It
/// records delivery only and never claims the recording was processed.
struct CaptureDeliveryEvidence: Codable, Equatable, Sendable {
    enum Route: String, Codable, Sendable { case assistant, intake }
    /// How the event ID was learned: the send's own response, or a history
    /// check after an interrupted send.
    enum Acknowledgement: String, Codable, Sendable { case sendResponse, historyCheck }

    var v = 1
    let captureID: UUID
    let recordedAt: Date
    let tz: String
    let source: CaptureSource
    let route: Route
    let assistantUserID: String?
    let roomID: String
    let eventID: String
    let submittedAt: Date?
    let acknowledgedAt: Date
    let acknowledgement: Acknowledgement
    let recovered: Bool
}

@MainActor
final class CaptureDeliveryEvidenceStore {
    static let retention: TimeInterval = 7 * 24 * 60 * 60
    private let directory: URL

    init(root: URL, userID: String) {
        directory = CaptureStatusStore.accountDirectory(root: root, userID: userID)
            .appendingPathComponent("Evidence", isDirectory: true)
    }

    private func url(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString.lowercased() + ".json") }

    func record(_ id: UUID) throws -> CaptureDeliveryEvidence? {
        do { return try JSONDecoder().decode(CaptureDeliveryEvidence.self, from: Data(contentsOf: url(id))) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    func records() throws -> [CaptureDeliveryEvidence] {
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        return files.compactMap { file in
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { return nil }
            return try? record(id)
        }
    }

    /// First write wins, so a replay after a crash or retry keeps the
    /// original acknowledgement time and event.
    @discardableResult
    func persist(_ evidence: CaptureDeliveryEvidence) throws -> CaptureDeliveryEvidence {
        if let existing = try record(evidence.captureID) { return existing }
        try CaptureProtectedFiles.prepare(directory)
        try CaptureProtectedFiles.write(evidence, at: url(evidence.captureID))
        return evidence
    }

    func pruneExpired(now: Date) throws {
        for evidence in try records() where now.timeIntervalSince(evidence.acknowledgedAt) >= Self.retention {
            do { try FileManager.default.removeItem(at: url(evidence.captureID)) }
            catch CocoaError.fileNoSuchFile {}
        }
    }
}
