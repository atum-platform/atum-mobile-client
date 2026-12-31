import Foundation
import XCTest
@testable import AtumChat

/// Focused regression coverage for receiving an encrypted owner document (`m.file`)
/// and owner reply (`m.text`) in a personal assistant room, binding the attachment
/// to its exact event, and fencing Quick Look opens against cross-media replacement.
final class OwnerDocumentReceiveTests: XCTestCase {
    private let owner = "@owner:example.test"
    private let agent = "@assistant:example.test"
    private let docAlphaName = "11111111-1111-4111-8111-111111111111.txt"
    private let docBetaName = "22222222-2222-4222-8222-222222222222.txt"

    private func assistantContext() -> RoomContext {
        RoomContext(kind: .assistant, ownUserID: owner, agentUserIDs: [agent])
    }

    private func encryptedFileContent(name: String, mxc: String, size: Int,
                                      digest: String = "synthetic-sha256-digest",
                                      iv: String = "synthetic-iv-value",
                                      key: String = "synthetic-jwk-secret") -> [String: Any] {
        [
            "msgtype": "m.file",
            "body": name,
            "info": ["mimetype": "application/octet-stream", "size": size],
            "file": [
                "v": "v2",
                "url": mxc,
                "iv": iv,
                "hashes": ["sha256": digest],
                "key": [
                    "kty": "oct",
                    "alg": "A256CTR",
                    "k": key,
                    "key_ops": ["encrypt", "decrypt"],
                    "ext": true,
                ],
            ],
        ]
    }

    private func jsonString(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    func testEncryptedOwnerDocumentWireShapeMapsToDocumentFileRowWithExactName() throws {
        // The wire event carries the filename in `body` (no top-level `filename` or `url`)
        // and declares `application/octet-stream`; the SDK supplies `body` as `filename`.
        let content = ContentRules.content(.file(name: docAlphaName, caption: nil))
        XCTAssertEqual(content, RowContent(kind: .file(name: docAlphaName), body: "", isEdited: false))

        let media = ChatMedia(
            sourceHandle: #"{"Encrypted":{"url":"mxc://example.test/doc-alpha"}}"#,
            mimetype: "application/octet-stream",
            filename: docAlphaName,
            byteSize: 32
        )
        XCTAssertEqual(MediaKind(mimetype: media.mimetype, filename: media.filename), .document)
        XCTAssertEqual(media.presentationKind(fallbackFilename: docAlphaName), .document)

        let eventJSON = try jsonString([
            "type": "m.room.message",
            "content": encryptedFileContent(name: docAlphaName, mxc: "mxc://example.test/doc-alpha", size: 32),
        ])
        let forwarded = try ForwardContent(originalEvent: eventJSON, latestEvent: eventJSON)
        XCTAssertEqual(forwarded.kind, .file)
        XCTAssertEqual(forwarded.body, docAlphaName)
        XCTAssertNil(forwarded.filename)
        XCTAssertNil(forwarded.plainMediaURI)
        XCTAssertTrue(forwarded.isEncryptedAttachment)
        XCTAssertEqual(forwarded.mimetype, "application/octet-stream")
        XCTAssertEqual(forwarded.byteSize, 32)
        XCTAssertEqual(try forwarded.transfer(sourceEncrypted: true, destinationEncrypted: true), .reuse)
        XCTAssertThrowsError(try forwarded.transfer(sourceEncrypted: true, destinationEncrypted: false)) { error in
            XCTAssertEqual(error as? ForwardFailure, .encryptedAttachment)
        }
    }

    func testOwnerReplyAndEncryptedDocumentProjectWithExactPerEventMediaBinding() throws {
        let context = assistantContext()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let ownerPrompt = ChatItem(
            id: "$owner-turn",
            kind: .message,
            sender: owner,
            isOwn: true,
            timestamp: t0,
            delivery: .remote,
            eventOrTransactionId: .event("$owner-turn"),
            body: "Create one document"
        )
        let workingLine = ChatItem(
            id: "$working",
            kind: .notice,
            sender: agent,
            timestamp: t0.addingTimeInterval(1),
            eventOrTransactionId: .event("$working"),
            body: "Working…",
            replyTo: "$owner-turn",
            progress: ChatProgress(phase: .working)
        )
        let agentReply = ChatItem(
            id: "$agent-reply",
            kind: .message,
            sender: agent,
            timestamp: t0.addingTimeInterval(2),
            eventOrTransactionId: .event("$agent-reply"),
            body: "Document ready.",
            replyTo: "$owner-turn",
            resultFor: ChatItem.resultFor(kind: .message, sender: agent, replyTo: "$owner-turn",
                                          agentUserIDs: context.agentUserIDs)
        )
        let alphaMedia = ChatMedia(
            sourceHandle: #"{"Encrypted":{"url":"mxc://example.test/doc-alpha"}}"#,
            mimetype: "application/octet-stream",
            filename: docAlphaName,
            byteSize: 32
        )
        let betaMedia = ChatMedia(
            sourceHandle: #"{"Encrypted":{"url":"mxc://example.test/doc-beta"}}"#,
            mimetype: "application/octet-stream",
            filename: docBetaName,
            byteSize: 48
        )
        let alphaUndecrypted = ChatItem(
            id: "$doc-alpha",
            kind: .placeholder(.undecryptable),
            sender: agent,
            timestamp: t0.addingTimeInterval(3),
            eventOrTransactionId: .event("$doc-alpha")
        )
        let otherMedia = ChatItem(
            id: "$doc-beta",
            kind: .file(name: docBetaName),
            sender: agent,
            timestamp: t0.addingTimeInterval(4),
            eventOrTransactionId: .event("$doc-beta"),
            media: betaMedia
        )

        var projector = TimelineProjector(generation: 1, context: context, options: .s1)
        let initial = try projector.apply(
            [.reset([ownerPrompt, workingLine, agentReply, alphaUndecrypted, otherMedia])],
            now: t0.addingTimeInterval(5)
        )
        XCTAssertEqual(initial.snapshot.rows.map(\.id), ["$owner-turn", "$agent-reply", "$doc-alpha", "$doc-beta"])
        XCTAssertNil(initial.snapshot.rows.first { $0.id == "$doc-alpha" }?.item.media)

        // Late Megolm decryption replaces only `$doc-alpha` with its exact encrypted attachment.
        let alphaDecrypted = ChatItem(
            id: "$doc-alpha",
            kind: .file(name: docAlphaName),
            sender: agent,
            timestamp: t0.addingTimeInterval(3),
            eventOrTransactionId: .event("$doc-alpha"),
            media: alphaMedia
        )
        let decrypted = try projector.apply(
            [.set(index: 3, item: alphaDecrypted)],
            now: t0.addingTimeInterval(6)
        )
        let rows = decrypted.snapshot.rows
        XCTAssertEqual(rows.map(\.id), ["$owner-turn", "$agent-reply", "$doc-alpha", "$doc-beta"])

        let replyRow = try XCTUnwrap(rows.first { $0.id == "$agent-reply" })
        XCTAssertEqual(replyRow.item.replyTo, "$owner-turn")
        XCTAssertEqual(replyRow.item.resultFor, "$owner-turn")
        XCTAssertFalse(replyRow.showsQuote, "agent reply directly under owner prompt suppresses duplicate quote")

        let alphaRow = try XCTUnwrap(rows.first { $0.id == "$doc-alpha" })
        XCTAssertEqual(alphaRow.item.kind, .file(name: docAlphaName))
        XCTAssertEqual(alphaRow.item.media, alphaMedia)

        let betaRow = try XCTUnwrap(rows.first { $0.id == "$doc-beta" })
        XCTAssertEqual(betaRow.item.kind, .file(name: docBetaName))
        XCTAssertEqual(betaRow.item.media, betaMedia)

        // Encrypted document alone also settles an owner turn (no-answer timer + Stop target).
        let fileOnlyRows = Projection.rows([ownerPrompt, workingLine, alphaDecrypted], context: context,
                                           options: .s1, now: t0.addingTimeInterval(600))
        XCTAssertEqual(fileOnlyRows.map(\.id), ["$owner-turn", "$doc-alpha"])
        XCTAssertNil(Delivery.noAnswerItemID([ownerPrompt, alphaDecrypted], context: context,
                                             now: t0.addingTimeInterval(600)))
        let signal = AssistantTurnSignal.read(fileOnlyRows, kind: .assistant)
        XCTAssertNil(signal.unanswered)
        XCTAssertEqual(signal.latestReply?.eventID, "$doc-alpha")
    }

    func testSharedFilesCollectionBindsEncryptedFilesByEventAndRejectsPlaintextDowngrade() throws {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let alphaMedia = ChatMedia(
            sourceHandle: #"{"Encrypted":{"url":"mxc://example.test/doc-alpha"}}"#,
            mimetype: "application/octet-stream",
            filename: docAlphaName,
            byteSize: 32
        )
        let betaMedia = ChatMedia(
            sourceHandle: #"{"Encrypted":{"url":"mxc://example.test/doc-beta"}}"#,
            mimetype: "application/octet-stream",
            filename: docBetaName,
            byteSize: 48
        )
        let alphaItem = ChatItem(
            id: "$doc-alpha",
            kind: .file(name: docAlphaName),
            sender: agent,
            timestamp: t0,
            eventOrTransactionId: .event("$doc-alpha"),
            media: alphaMedia
        )
        let betaItem = ChatItem(
            id: "$doc-beta",
            kind: .file(name: docBetaName),
            sender: agent,
            timestamp: t0.addingTimeInterval(1),
            eventOrTransactionId: .event("$doc-beta"),
            media: betaMedia
        )
        let alphaJSON = try jsonString(encryptedFileContent(name: docAlphaName, mxc: "mxc://example.test/doc-alpha", size: 32))
        let betaJSON = try jsonString(encryptedFileContent(name: docBetaName, mxc: "mxc://example.test/doc-beta", size: 48))
        let plainJSON = try jsonString([
            "msgtype": "m.file",
            "body": docAlphaName,
            "url": "mxc://example.test/plain-downgrade",
            "info": ["mimetype": "application/octet-stream", "size": 32],
        ])

        XCTAssertEqual(SharedCollectionsPolicy.items(section: .files, item: alphaItem,
                                                     latestContentJSON: plainJSON, encrypted: true), [],
                       "plaintext m.file URL must be refused in an encrypted room")

        var projection = SharedCollectionsProjection()
        let collected = try projection.apply(
            [.reset([alphaItem, betaItem])],
            contentJSON: ["$doc-alpha": alphaJSON, "$doc-beta": betaJSON],
            section: .files,
            encrypted: true
        )
        XCTAssertEqual(collected.map(\.eventID), ["$doc-beta", "$doc-alpha"])
        XCTAssertEqual(collected.map(\.name), [docBetaName, docAlphaName])
        XCTAssertEqual(collected.map { $0.media?.filename }, [docBetaName, docAlphaName])
        XCTAssertEqual(collected.map { $0.media?.sourceHandle }, [betaMedia.sourceHandle, alphaMedia.sourceHandle])
    }

    func testMediaFileOpenGatePreventsStaleOrOtherMediaFromReplacingOpenedFile() throws {
        var gate = MediaFileOpenGate()
        let alpha = ChatMedia(sourceHandle: "encrypted:alpha", mimetype: "application/octet-stream", filename: docAlphaName)
        let beta = ChatMedia(sourceHandle: "encrypted:beta", mimetype: "application/octet-stream", filename: docBetaName)

        // Tap A (slow download), then tap B before A finishes.
        let reqA = try XCTUnwrap(gate.begin(rowID: "$doc-alpha", media: alpha, isCovered: false))
        let reqB = try XCTUnwrap(gate.begin(rowID: "$doc-beta", media: beta, isCovered: false))
        XCTAssertEqual(gate.pending, reqB)

        // Cancelling superseded row A must not cancel B's open.
        gate.cancel(reqA)
        XCTAssertEqual(gate.pending, reqB)

        // B completes first and opens Quick Look; late A cannot replace B even after B closes.
        XCTAssertTrue(gate.complete(reqB, isCovered: false))
        XCTAssertNil(gate.pending)
        XCTAssertFalse(gate.complete(reqA, isCovered: true))
        XCTAssertFalse(gate.complete(reqA, isCovered: false))

        // While a cover is already open, new open attempts are refused.
        XCTAssertNil(gate.begin(rowID: "$doc-alpha", media: alpha, isCovered: true))

        // Opening another cover (photo viewer, picker, local preview) or dismissing invalidates an in-flight file open.
        let reqC = try XCTUnwrap(gate.begin(rowID: "$doc-alpha", media: alpha, isCovered: false))
        gate.invalidate()
        XCTAssertFalse(gate.complete(reqC, isCovered: false))
    }
}
