import AtumChat
import AtumNativeAPI
import Foundation
import MatrixRustSDK
import UniformTypeIdentifiers

/// One prepared handoff at a time. The native timeline owns encryption and the
/// persistent send queue; the App Group keeps the originals until acceptance.
@MainActor
final class ShareQueueDelivery {
    private var target: (Room, Timeline)?
    private var text: RoomMessageEventContentWithoutRelation?
    private var attachment: OutgoingChatAttachment?
    private let preparer = AttachmentPreparer.shared

    func prepare(job: ShareJob, delivery: ShareJob.Delivery, queue: ShareQueue,
                 session: LiveMatrixSession, eligible: () -> Bool,
                 admits: () async -> Bool = { true }) async throws {
        await clean()
        guard eligible() else { throw ShareQueueFailure.accountChanged }
        // REL-B2: the picker's consent check was made when the directory was
        // published; recheck it, with proven members, at delivery.
        guard await admits(), eligible() else { throw ShareQueueFailure.accountChanged }
        try session.runtime.requireCurrent()
        let room = try session.room(id: delivery.roomID)
        guard room.membership() == .joined, !room.isSpace(), room.successorRoom() == nil,
              let levels = try? await room.getPowerLevels(),
              try levels.canUserSendMessage(userId: room.ownUserId(), message: .roomMessage),
              await SDKTimelineSource.encryption(of: room) != nil else { throw ShareQueueFailure.unavailable }

        var configuration = SDKTimelineSource.configuration
        configuration.trackReadReceipts = .disabled
        let timeline = try await room.timelineWithConfiguration(configuration: configuration)
        let item = job.items[delivery.itemIndex]
        if item.file != nil {
            let url = try queue.fileURL(item, jobID: job.id)
            let limit = await session.maximumMediaUploadSize() ?? AttachmentPreparer.fallbackUploadLimit
            guard eligible() else { throw ShareQueueFailure.accountChanged }
            if item.kind == .image {
                attachment = try await preparer.preparePhoto(data: Data(contentsOf: url, options: .mappedIfSafe),
                                                            suggestedFilename: item.filename,
                                                            type: item.typeIdentifier.flatMap { UTType($0) },
                                                            uploadLimit: limit)
            } else {
                attachment = try await preparer.prepareFile(url: url, uploadLimit: limit,
                                                           suggestedFilename: item.filename,
                                                           type: item.typeIdentifier.flatMap { UTType($0) })
            }
        } else {
            guard let body = item.text else { throw ShareQueueFailure.invalid }
            text = try await RoomMentionMatrix.message(
                [body, Self.caption(job, delivery)].compactMap { $0 }.joined(separator: "\n\n"),
                mentions: .none, in: room)
        }
        guard eligible(), room.membership() == .joined, room.successorRoom() == nil else {
            throw ShareQueueFailure.accountChanged
        }
        try session.runtime.requireCurrent()
        target = (room, timeline)
    }

    func send(job: ShareJob, delivery: ShareJob.Delivery, session: LiveMatrixSession,
              eligible: () -> Bool) async throws {
        guard eligible(), let (room, timeline) = target,
              room.membership() == .joined, room.successorRoom() == nil else { throw ShareQueueFailure.accountChanged }
        try session.runtime.requireCurrent()
        // prepare() has awaited timeline creation, which registers the SDK's room queue.
        if !room.isSendQueueEnabled() { room.enableSendQueue(enable: true) }
        if let attachment {
            let handle = try Self.enqueue(attachment, caption: Self.caption(job, delivery), timeline: timeline)
            // From here the SDK may retain the staging paths for its own retry.
            // Use the same launch cleanup as the composer for an ambiguous join.
            self.attachment = nil
            try await handle.join()
            await preparer.remove(attachment)
        } else {
            guard let text else { throw ShareQueueFailure.invalid }
            _ = try await timeline.send(msg: text)
        }
    }

    func clean() async {
        if let attachment { await preparer.remove(attachment) }
        attachment = nil
        text = nil
        target = nil
    }

    private static func caption(_ job: ShareJob, _ delivery: ShareJob.Delivery) -> String? {
        delivery.itemIndex == 0 && !job.caption.isEmpty ? job.caption : nil
    }

    private static func enqueue(_ attachment: OutgoingChatAttachment, caption: String?,
                                timeline: Timeline) throws -> SendAttachmentJoinHandle {
        let source = UploadSource.file(filename: attachment.filePath)
        let parameters = UploadParameters(source: source,
                                          caption: caption,
                                          formattedCaption: nil,
                                          mentions: Mentions(userIds: [], room: false),
                                          inReplyTo: nil)
        let kind: AttachmentKind
        switch attachment.kind {
        case let .image(width, height, isAnimated):
            let thumbnailSource = attachment.thumbnailPath.map { UploadSource.file(filename: $0) }
            let thumbnailInfo = attachment.thumbnailPath.flatMap { path -> ThumbnailInfo? in
                guard let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber
                else { return nil }
                return ThumbnailInfo(height: nil, width: nil, mimetype: "image/jpeg",
                                     size: size.uint64Value)
            }
            kind = .image(
                imageInfo: ImageInfo(height: height, width: width,
                                     mimetype: attachment.mimetype, size: attachment.byteSize,
                                     thumbnailInfo: thumbnailInfo, thumbnailSource: nil,
                                     blurhash: nil, isAnimated: isAnimated),
                thumbnailSource: thumbnailSource
            )
        case .file:
            kind = .file(fileInfo: FileInfo(mimetype: attachment.mimetype,
                                            size: attachment.byteSize,
                                            thumbnailInfo: nil,
                                            thumbnailSource: nil))
        }
        return try timeline.sendAttachment(params: parameters, attachment: kind)
    }
}
