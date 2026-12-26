import Foundation
@testable import AtumChat

final class StubChatTimelineSource: ChatTimelineSource, @unchecked Sendable {
    struct Sent { let text: String; let mentions: OutgoingMentions }

    private let lock = NSLock()
    private var _calls = [String]()
    private var _sent = [Sent]()
    private var _queueEnabled: Bool
    let outputs: AsyncStream<ChatTimelineOutput>

    init(queueEnabled: Bool = true) {
        _queueEnabled = queueEnabled
        outputs = AsyncStream { $0.finish() }
    }

    var calls: [String] { lock.withLock { _calls } }
    var sent: [Sent] { lock.withLock { _sent } }
    var queueEnabled: Bool { lock.withLock { _queueEnabled } }

    private func record(_ call: String) { lock.withLock { _calls.append(call) } }

    func start() async {}
    func stop() async {}

    func send(text: String, replyTo eventID: String?) async throws {
        lock.withLock {
            _sent.append(Sent(text: text, mentions: .none))
            _calls.append(eventID.map { "sendReply(\(text),\($0))" } ?? "send(\(text))")
        }
    }

    func send(text: String, replyTo eventID: String?, mentions: OutgoingMentions) async throws {
        lock.withLock {
            _sent.append(Sent(text: text, mentions: mentions))
            _calls.append(eventID.map { "sendReply(\(text),\($0))" } ?? "send(\(text))")
        }
    }

    func send(attachment: OutgoingChatAttachment, caption: String?, replyTo eventID: String?) async throws {
        record("sendAttachment(\(attachment.filename),\(caption ?? "nil"),\(eventID ?? "nil"))")
    }

    func edit(_ item: ChatEventRef, text: String) async throws { record("edit") }
    func redact(_ item: ChatEventRef) async throws { record("redact") }
    func toggleReaction(_ item: ChatEventRef, key: String) async throws { record("react") }
    func isSendQueueEnabled() async -> Bool { queueEnabled }
    func enableSendQueue() async { lock.withLock { _calls.append("enableSendQueue"); _queueEnabled = true } }
    func retrySend(_ item: ChatEventRef) async throws { record("retrySend(\(item))") }
    func abortSend(_ item: ChatEventRef) async throws { record("abortSend(\(item))") }
    func paginateBackwards(numEvents: UInt16) async throws -> Bool { false }
    func sendReceipt(_ receipt: ChatReceipt) async throws {}
    func fetchReplyDetails(eventID: String) async {}
}
