@testable import AtumMobile
import AtumChat
import Foundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest

final class S4S5StateTests: XCTestCase {
    @MainActor
    func testPickerTeardownCancellationAndReopening() async {
        func nextTurn() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        let presenter = ChatMediaPresenter()
        let state = ChatMediaComposerState()
        presenter.openPicker(.photos, for: state)
        presenter.dismissAll()
        await nextTurn()
        XCTAssertFalse(presenter.covers)
        XCTAssertNil(presenter.pickerRequest)

        presenter.openPicker(.photos, for: state)
        presenter.openPicker(.files, for: state)
        await nextTurn()
        let first = presenter.pickerRequest
        XCTAssertEqual(first?.owner, ObjectIdentifier(state))
        XCTAssertFalse(presenter.presentation(.photos, request: first).wrappedValue)
        let files = presenter.presentation(.files, request: first)
        XCTAssertTrue(files.wrappedValue)
        files.wrappedValue = false
        XCTAssertFalse(presenter.covers)

        for kind in [ChatMediaPresenter.Picker.files, .photos, .photos] {
            presenter.openPicker(kind, for: state)
            await nextTurn()
            let current = presenter.presentation(kind, request: presenter.pickerRequest)
            files.wrappedValue = false // a delayed dismissal of the old picker
            XCTAssertTrue(current.wrappedValue)
            current.wrappedValue = false
            XCTAssertFalse(presenter.covers)
        }
    }

    @MainActor
    func testPhotoPickerReservesWholeBatchBeforeLoading() {
        let presenter = ChatMediaPresenter()
        let state = ChatMediaComposerState()
        let host = ChatMediaPickers(presenter: presenter, mediaComposer: state, scope: .all)
        host.importPhotos([PhotosPickerItem(itemIdentifier: "first"), PhotosPickerItem(itemIdentifier: "second")])
        XCTAssertEqual(state.items.map(\.displayName), ["first", "second"])
        XCTAssertTrue(state.isPreparing)
        XCTAssertEqual(presenter.composerFocusRequest, 1)
        state.discardAll()
    }

    @MainActor
    func testExplicitDraftChangesSupersedeMarkedTextWithoutReplayingComposition() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        let field = ComposerTextView(frame: host.view.bounds)
        host.view.addSubview(field)
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        XCTAssertTrue(field.becomeFirstResponder())
        field.applyDraft("@")
        field.setMarkedText("an", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertNotNil(field.markedTextRange)
        field.applyDraft("@")
        XCTAssertEqual(field.text, "@an")
        field.synchronizedDraft = "@an"
        field.applyDraft("@Anh ")
        XCTAssertEqual(field.text, "@Anh ")
        field.setMarkedText("ơi", selectedRange: NSRange(location: 2, length: 0))
        field.synchronizedDraft = field.text
        field.applyDraft("")
        XCTAssertEqual(field.text, "")
        XCTAssertTrue(field.isFirstResponder)
    }

    @MainActor
    func testComposerPasteRoutesProvidersThroughPhotosOnlyRefusal() {
        let field = ComposerTextView()
        let state = ChatMediaComposerState()
        field.pasteHandler.scope = .photosOnly
        field.pasteHandler.accepts = true
        field.pasteHandler.claim = { state.importItemProviders($0, scope: .photosOnly) }
        field.pasteHandler.apply(to: field)
        let pdf = NSItemProvider()
        pdf.registerDataRepresentation(forTypeIdentifier: UTType.pdf.identifier, visibility: .all) { completion in
            XCTFail("a refused document must not be loaded")
            completion(nil, nil)
            return nil
        }
        XCTAssertTrue(field.canPaste([pdf]))
        XCTAssertNil(state.refusal)
        field.paste(itemProviders: [pdf])
        XCTAssertEqual(state.refusal, .photosOnly)
        XCTAssertTrue(state.items.isEmpty)
    }

    @MainActor
    func testMediaComposerRestoresAndTakesPreparedItemsInOrder() {
        let state = ChatMediaComposerState()
        let photo = OutgoingChatAttachment(
            id: "photo", kind: .image(width: 4, height: 3, isAnimated: false),
            filePath: "/tmp/photo.jpg", filename: "photo.jpg",
            mimetype: "image/jpeg", byteSize: 10
        )
        let file = OutgoingChatAttachment(
            id: "file", kind: .file, filePath: "/tmp/file.pdf",
            filename: "file.pdf", mimetype: "application/pdf", byteSize: 20
        )
        state.restore([photo, file])
        XCTAssertEqual(state.items.map(\.id), ["photo", "file"])
        XCTAssertTrue(state.canSend)
        XCTAssertEqual(state.takeReadyAttachments(), [photo, file])
        XCTAssertTrue(state.items.isEmpty)
    }

    @MainActor
    func testEveryNoticeExceptRateLimitedUsesTheLocalizedNameFallback() throws {
        let design = try LiveDesign()
        let fallback = design.text("shared.matrix-app-chat-copy.matrixAppChatCopy.botFallbackName")
        for code in AppBotMessage.Code.allCases {
            for name: String? in [nil, "", " \t\n"] {
                let line = AppBotNoticeCopy.text(design, code: code, appName: name)
                XCTAssertEqual(line.contains(fallback), code != .rateLimited, code.rawValue)
            }
        }
        let consent = try XCTUnwrap(AppOnboardingCopy(catalog: design.copy, locale: design.locale,
            slug: "fixture", appName: " ", catalogTermsURL: URL(string: "https://example.org/terms")))
        XCTAssertTrue(consent.consent.contains(fallback))
        XCTAssertTrue(consent.fieldLabels.isEmpty)
        XCTAssertTrue(consent.genderLabels.isEmpty)
        XCTAssertNil(consent.birthTimeHelper)
        XCTAssertNil(consent.readings)
    }

    func testAuthenticatedNoticeProjectionUsesCatalogAndHidesSelfTarget() {
        let app = AppBotPresentation(
            appID: "00000000-0000-4000-8000-893af8437b12",
            slug: "moon", botUserID: "@app-moon:atum.test", name: "Moon",
            subtitle: "subtitle", avatarURL: URL(string: "https://example.test/moon.png")!,
            avatarSHA256: String(repeating: "0", count: 64), accentHex: "#D8612F",
            verification: .official, purchaseRouteID: "purchase", setupComplete: false
        )
        let metadata = #"{"action":{"app":"moon","kind":"open_setup"},"app_id":"00000000-0000-4000-8000-893af8437b12","code":"needs_setup","kind":"notice","turn_id":null,"v":1}"#
        let envelope = #"{"content":{"io.atum.app_bot":\#(metadata)},"sender":"@app-moon:atum.test"}"#
        let item = ChatItem(id: "notice", kind: .notice, sender: app.botUserID,
                            body: "fallback", appBotMeta: envelope)
        let row = ChatRow(item: item)
        let catalog = AppBotCatalogPresentation(appsByBotUserID: [app.botUserID: app],
                                                roomIDBySlug: [app.slug: "!moon:atum.test"])
        let displays = AppBotNoticeProjection.displays(
            .init(rows: [row], catalog: catalog, roomID: "!current:atum.test",
                  roomIsEncrypted: false)
        )
        XCTAssertEqual(displays["notice"]?.message.code, .needsSetup)
        XCTAssertEqual(displays["notice"]?.action, .openSetup(app: "moon"))

        XCTAssertTrue(AppBotNoticeProjection.displays(
            .init(rows: [row], catalog: catalog, roomID: "!current:atum.test",
                  roomIsEncrypted: true)
        ).isEmpty)

        var oldItem = item
        oldItem.id = "old"
        oldItem.timestamp = Date(timeIntervalSince1970: 1)
        var newItem = item
        newItem.id = "new"
        newItem.timestamp = Date(timeIntervalSince1970: 2)
        let reversed = AppBotNoticeProjection.displays(
            .init(rows: [ChatRow(item: newItem), ChatRow(item: oldItem)],
                  catalog: catalog, roomID: "!current:atum.test", roomIsEncrypted: false)
        )
        XCTAssertNil(reversed["old"]?.action)
        XCTAssertEqual(reversed["new"]?.action, .openSetup(app: "moon"))
    }

    func testBotAPISetupNoticeRequiresRegisteredProviderIntakeAndMatchingSender() {
        let appID = "00000000-0000-4000-8000-893af8437b12"
        let sender = "@app-fixture:atum.test"
        let metadata = #"{"action":{"app":"fixture","kind":"open_setup"},"app_id":"\#(appID)","code":"needs_intake","kind":"notice","turn_id":null,"v":1}"#
        let envelope = #"{"content":{"io.atum.app_bot":\#(metadata)},"sender":"\#(sender)"}"#
        let item = ChatItem(id: "notice", kind: .notice, sender: sender,
                            body: "Fixture needs intake", appBotMeta: envelope)
        let roomID = "!intake:atum.test"
        func app(registered: Bool) -> AppBotPresentation {
            AppBotPresentation(
                appID: appID, slug: "fixture", botUserID: sender, name: "Fixture", subtitle: nil,
                avatarURL: URL(string: "https://example.test/fixture.png")!,
                avatarSHA256: String(repeating: "0", count: 64), accentHex: nil,
                verification: nil, purchaseRouteID: "purchase", transportMode: .botAPI,
                hasProviderDirectIntake: registered, setupComplete: true
            )
        }
        func action(registered: Bool, item: ChatItem, room: String = "!intake:atum.test",
                    fulfilled: Set<AppBotSetupNotice> = []) -> AppBotMessage.Action? {
            let app = app(registered: registered)
            let catalog = AppBotCatalogPresentation(appsByBotUserID: [sender: app], roomIDBySlug: [:],
                                                    fulfilledSetupNotices: fulfilled)
            return AppBotNoticeProjection.displays(.init(rows: [ChatRow(item: item)], catalog: catalog,
                roomID: room, roomIsEncrypted: false))[item.id]?.action
        }
        for registered in [true, false] {
            let catalog = AppBotCatalogPresentation(appsByBotUserID: [sender: app(registered: registered)],
                                                    roomIDBySlug: [:])
            for code in ["groups_unavailable", "direct_only_leaving", "unknown_code"] {
                var notice = item
                notice.appBotMeta = envelope.replacingOccurrences(of: "needs_intake", with: code)
                let display = AppBotNoticeProjection.displays(.init(rows: [ChatRow(item: notice)], catalog: catalog,
                    roomID: roomID, roomIsEncrypted: false))[item.id]
                XCTAssertEqual(display?.message.code.rawValue, code == "unknown_code" ? nil : code)
                XCTAssertNil(display?.action)
                XCTAssertNil(display?.message.action)
            }
        }
        XCTAssertEqual(action(registered: true, item: item), .openSetup(app: "fixture"))
        XCTAssertNil(action(registered: false, item: item))
        var impostor = item
        impostor.appBotMeta = envelope.replacingOccurrences(of: sender, with: "@impostor:atum.test")
        XCTAssertNil(action(registered: true, item: impostor))
        var arbitraryDestination = item
        arbitraryDestination.appBotMeta = envelope.replacingOccurrences(
            of: #""kind":"open_setup""#, with: #""kind":"open_setup","url":"https://example.invalid/form""#
        )
        XCTAssertNil(action(registered: true, item: arbitraryDestination))
        let finished = AppBotNoticeProjection.knownSetupNotices(
            rows: [ChatRow(item: item), ChatRow(item: impostor)], app: app(registered: true),
            roomID: roomID, roomIsEncrypted: false
        )
        XCTAssertEqual(finished, [.init(appID: appID, roomID: roomID, rowID: item.id)])
        XCTAssertNil(action(registered: true, item: item, fulfilled: finished))
        XCTAssertEqual(action(registered: true, item: item, room: "!other:atum.test", fulfilled: finished),
                       .openSetup(app: "fixture"))
        var newNotice = item
        newNotice.id = "another-notice"
        XCTAssertEqual(action(registered: true, item: newNotice, fulfilled: finished), .openSetup(app: "fixture"))
    }

    func testDirectSetupCanBeDismissedWhileOpeningConnectAndWaitingForConfirmation() {
        XCTAssertTrue(AppOnboardingPresentation.Phase.providerAuthenticating.canDismiss)
        XCTAssertTrue(AppOnboardingPresentation.Phase.providerConnecting.canDismiss)
        XCTAssertFalse(AppOnboardingPresentation.Phase.authenticating.canDismiss)
    }

    @MainActor
    func testMediaComposerKeepsBatchRefusalPriority() {
        let state = ChatMediaComposerState()
        let existing = (0..<8).map { index in
            OutgoingChatAttachment(
                id: "existing-\(index)", kind: .file,
                filePath: "/tmp/existing-\(index)", filename: "existing-\(index).pdf",
                mimetype: "application/pdf", byteSize: 1
            )
        }
        state.restore(existing)

        state.beginSelection()
        state.showTooMany()
        XCTAssertNotNil(state.reserve(.photo, name: "one.jpg"))
        XCTAssertNotNil(state.reserve(.file, name: "two.pdf"))
        XCTAssertEqual(state.refusal, .tooMany(limit: MediaAttachmentPolicy.maximumItems))

        state.beginSelection()
        state.showScriptedRefusal(.tooLargePhoto)
        state.showScriptedRefusal(.unreadable)
        XCTAssertEqual(state.refusal, .tooLargePhoto)

        state.showScriptedRefusal(.tooMany(limit: MediaAttachmentPolicy.maximumItems))
        state.showScriptedRefusal(.tooLargeFile)
        XCTAssertEqual(state.refusal, .tooMany(limit: MediaAttachmentPolicy.maximumItems))
    }

    @MainActor
    func testLocalMediaDraftMatchesOutOfOrderEchoesAndSurvivesAStoreReplacement() {
        let first = OutgoingChatAttachment(
            id: "first", kind: .image(width: 4, height: 3, isAnimated: false),
            filePath: "/tmp/first.jpg", filename: "first.jpg",
            mimetype: "image/jpeg", byteSize: 11
        )
        let second = OutgoingChatAttachment(
            id: "second", kind: .image(width: 4, height: 3, isAnimated: false),
            filePath: "/tmp/second.jpg", filename: "second.jpg",
            mimetype: "image/jpeg", byteSize: 22
        )
        let draft = ConversationLocalMediaDraft()
        draft.append([first, second])

        let secondRow = localEcho(id: "local.second", attachment: second)
        let firstRow = localEcho(id: "local.first", attachment: first)
        let matched = draft.match(rows: [secondRow, firstRow])
        XCTAssertEqual(matched[secondRow.id]?.path, second.filePath)
        XCTAssertEqual(matched[firstRow.id]?.path, first.filePath)

        let info = ConversationRoomInfo(
            roomID: "!room:atum.test", title: "Lan",
            context: RoomContext(kind: .person, ownUserID: "@me:atum.test"),
            knownNames: [:], catalogBotUserIDs: [], languageCode: "vi",
            roomIsEncrypted: true
        )
        let replacement = LiveConversationStore(info: info, localMediaDraft: draft)
        XCTAssertEqual(replacement.localMediaFiles, matched)
        XCTAssertEqual(draft.match(rows: [secondRow, firstRow]), matched)

        var remote = secondRow
        remote.item.isLocalEcho = false
        XCTAssertEqual(draft.match(rows: [remote, firstRow]), matched, "join is still pending")
        draft.didJoin(second)
        XCTAssertEqual(draft.match(rows: [remote, firstRow]), [firstRow.id: URL(fileURLWithPath: first.filePath)])
        draft.removePending(ids: [first.id])
        XCTAssertTrue(draft.filesByDisplayID.isEmpty)
    }

    @MainActor
    func testLocalVoiceMediaDraftMatchesVoiceEchoAndRetiresAfterJoin() {
        let voice = OutgoingChatAttachment(
            id: "voice-1",
            kind: .voice(durationMilliseconds: 500, waveform: [20, 240, 35], extraContentJSON: nil),
            filePath: "/tmp/voice-1/Voice note.ogg",
            filename: "Voice note.ogg",
            mimetype: "audio/ogg",
            byteSize: 48
        )
        let pdf = OutgoingChatAttachment(
            id: "file-1", kind: .file,
            filePath: "/tmp/file-1/spec.pdf", filename: "spec.pdf",
            mimetype: "application/pdf", byteSize: 48
        )
        let draft = ConversationLocalMediaDraft()
        draft.append([pdf, voice])

        let voiceRow = localEcho(id: "local.voice-1", attachment: voice)
        let matched = draft.match(rows: [voiceRow])
        XCTAssertEqual(matched[voiceRow.id]?.path, voice.filePath)

        var remote = voiceRow
        remote.item.isLocalEcho = false
        XCTAssertEqual(draft.match(rows: [remote]), matched, "join is still pending")
        draft.didJoin(voice)
        XCTAssertTrue(draft.match(rows: [remote]).isEmpty, "remote voice echo retires staged file")
        draft.removePending(ids: [pdf.id])
        XCTAssertTrue(draft.filesByDisplayID.isEmpty)
    }

    @MainActor
    func testVoiceAbortDropsPlaybackMappingButWaitsForSDKIngestionBeforeUnlinking() async throws {
        var bytes = Data(repeating: 0, count: 48)
        bytes.replaceSubrange(0..<4, with: "OggS".utf8)
        bytes[26] = 1
        bytes.replaceSubrange(28..<36, with: "OpusHead".utf8)
        let metadata = try XCTUnwrap(VoiceNoteMetadata(duration: 500, waveform: [20]))
        let note = try XCTUnwrap(OutgoingVoiceNote(bytes: bytes, metadata: metadata, filename: "Voice note.ogg"))
        let voice = try await AttachmentPreparer.shared.prepareVoiceNote(note, extraContentJSON: nil)
        defer { Task { await AttachmentPreparer.shared.remove(voice) } }
        let draft = ConversationLocalMediaDraft()
        draft.append([voice])
        let row = localEcho(id: "local.abort", attachment: voice)
        XCTAssertEqual(draft.match(rows: [row])[row.id]?.path, voice.filePath)
        draft.didAbortVoice(rowID: row.id)
        XCTAssertTrue(draft.filesByDisplayID.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: voice.filePath))
        draft.didJoin(voice)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while FileManager.default.fileExists(atPath: voice.filePath), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: voice.filePath))
    }

    private func localEcho(id: String, attachment: OutgoingChatAttachment) -> ChatRow {
        let kind: ChatItem.Kind = switch attachment.kind {
        case let .image(width, height, _): .image(width: Double(width), height: Double(height))
        case .file, .voice: .file(name: attachment.filename)
        }
        let voiceDetails: (isVoice: Bool, duration: Int?, waveform: [UInt16]) = switch attachment.kind {
        case let .voice(duration, waveform, _): (true, duration, waveform)
        case .image, .file: (false, nil, [])
        }
        let media = ChatMedia(sourceHandle: "source:" + id,
                              mimetype: attachment.mimetype,
                              filename: attachment.filename,
                              byteSize: attachment.byteSize,
                              nativeKind: voiceDetails.isVoice ? .audio : nil,
                              isVoice: voiceDetails.isVoice,
                              voiceDurationMilliseconds: voiceDetails.duration,
                              voiceWaveform: voiceDetails.waveform)
        return ChatRow(item: ChatItem(id: id, kind: kind, sender: "@me:atum.test",
                                     isOwn: true, isLocalEcho: true,
                                     eventOrTransactionId: .transaction("txn-" + id),
                                     media: media))
    }

    @MainActor
    func testViewerKeepsImageIdentityUntilBytesOrMotionChange() async throws {
        let decoder = ViewerImageDecoder()
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4))
        func photo(_ color: UIColor) -> Data {
            renderer.pngData { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
            }
        }
        let bytes = photo(.red)
        let initial = await decoder.image(for: bytes, animated: false)
        let first = try XCTUnwrap(initial)
        let repeated = await decoder.image(for: bytes, animated: false)
        XCTAssertTrue(first === repeated)
        let motion = await decoder.image(for: bytes, animated: true)
        let animated = try XCTUnwrap(motion)
        XCTAssertFalse(first === animated)
        let replacement = await decoder.image(for: photo(.blue), animated: true)
        let next = try XCTUnwrap(replacement)
        XCTAssertFalse(animated === next)
        let invalid = await decoder.image(for: Data(), animated: false)
        XCTAssertNil(invalid)
    }

    @MainActor
    func testViewerShareCopyOutlivesTheUploadStagingFile() async throws {
        let sourceDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("atum-viewer-test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        let source = sourceDirectory.appendingPathComponent("photo.jpg")
        let bytes = Data([1, 2, 3, 4])
        try bytes.write(to: source)
        defer { try? FileManager.default.removeItem(at: sourceDirectory) }

        let retainedValue = await MediaViewer.retainedShareFile(data: bytes, sourceURL: source)
        let retained = try XCTUnwrap(retainedValue)
        defer { try? FileManager.default.removeItem(at: retained.directory) }
        try FileManager.default.removeItem(at: source)

        XCTAssertEqual(try Data(contentsOf: retained.file), bytes)
    }

    @MainActor
    func testImportItemProvidersStartsProviderLoadsSynchronouslyBeforeReturning() {
        final class RecordingProvider: NSItemProvider {
            let lock = NSLock()
            var startedFileRepresentation = false
            var startedFileURLItem = false

            override func loadFileRepresentation(
                forTypeIdentifier typeIdentifier: String,
                completionHandler: @escaping @Sendable (URL?, (any Error)?) -> Void
            ) -> Progress {
                lock.withLock { startedFileRepresentation = true }
                completionHandler(nil, nil)
                return Progress()
            }

            override func loadItem(
                forTypeIdentifier typeIdentifier: String,
                options: [AnyHashable: Any]? = nil,
                completionHandler: NSItemProvider.CompletionHandler? = nil
            ) {
                lock.withLock { startedFileURLItem = true }
                completionHandler?(nil, nil)
            }
        }

        let pdfProvider = RecordingProvider()
        pdfProvider.registerFileRepresentation(
            forTypeIdentifier: UTType.pdf.identifier,
            fileOptions: [],
            visibility: .all
        ) { completion in
            completion(nil, false, nil)
            return nil
        }

        let fileURLProvider = RecordingProvider()
        fileURLProvider.registerItem(
            forTypeIdentifier: UTType.fileURL.identifier,
            loadHandler: { completion, _, _ in completion?(nil, nil) }
        )

        let state = ChatMediaComposerState()
        XCTAssertTrue(state.importItemProviders([pdfProvider, fileURLProvider], acceptsMedia: true))
        XCTAssertTrue(pdfProvider.lock.withLock { pdfProvider.startedFileRepresentation },
                      "DropDelegate.performDrop requires loadFileRepresentation to start synchronously")
        XCTAssertTrue(fileURLProvider.lock.withLock { fileURLProvider.startedFileURLItem },
                      "DropDelegate.performDrop requires loadItem for fileURL to start synchronously")
        state.discardAll()
    }

    // MARK: REQ-BOT-API-PHOTOS-ONLY-01

    /// A photos-only chat (Bot API app) refuses a typed document without
    /// staging it or starting a load, and a closed chat claims nothing.
    @MainActor
    func testPhotosOnlyRefusesATypedDocumentAndAClosedChatClaimsNothing() {
        let pdf = NSItemProvider()
        pdf.registerDataRepresentation(forTypeIdentifier: UTType.pdf.identifier, visibility: .all) { completion in
            XCTFail("a refused document must not be loaded")
            completion(Data("%PDF".utf8), nil)
            return nil
        }
        let state = ChatMediaComposerState()
        XCTAssertTrue(state.importItemProviders([pdf], acceptsMedia: true, scope: .photosOnly),
                      "the refusal claims the paste")
        XCTAssertTrue(state.items.isEmpty)
        XCTAssertEqual(state.refusal, .photosOnly)
        XCTAssertEqual(state.refusal?.pendingCopyKey, .readsTextAndPhotos)

        let closed = ChatMediaComposerState()
        XCTAssertFalse(closed.importItemProviders([pdf], acceptsMedia: true, scope: .none))
        XCTAssertTrue(closed.items.isEmpty)
        XCTAssertNil(closed.refusal)
    }

    /// A bare file URL in a photos-only chat is staged only if the file on
    /// disk is a photo: a PDF behind the URL is removed with the refusal,
    /// and a PNG is staged as a photo.
    @MainActor
    func testPhotosOnlyResolvesABareFileURLAndStagesOnlyAPhoto() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("photos-only-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        func fileURLProvider(_ url: URL) -> NSItemProvider {
            let provider = NSItemProvider()
            provider.registerItem(forTypeIdentifier: UTType.fileURL.identifier) { completion, _, _ in
                completion?(url as NSURL, nil)
            }
            return provider
        }
        func settle(_ state: ChatMediaComposerState, until done: () -> Bool) async throws {
            for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(25)) }
        }

        let pdfURL = directory.appendingPathComponent("report.pdf")
        try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: pdfURL)
        let refused = ChatMediaComposerState()
        XCTAssertTrue(refused.importItemProviders([fileURLProvider(pdfURL)], acceptsMedia: true, scope: .photosOnly))
        try await settle(refused) { refused.items.isEmpty }
        XCTAssertTrue(refused.items.isEmpty, "a PDF behind a file URL was staged in a photos-only chat")
        XCTAssertEqual(refused.refusal, .photosOnly)

        let pngURL = directory.appendingPathComponent("photo.png")
        let png = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        try png.write(to: pngURL)
        let staged = ChatMediaComposerState()
        XCTAssertTrue(staged.importItemProviders([fileURLProvider(pngURL)], acceptsMedia: true, scope: .photosOnly))
        try await settle(staged) { staged.canSend || staged.items.isEmpty }
        XCTAssertEqual(staged.items.count, 1)
        XCTAssertEqual(staged.items.first?.hint, .photo)
        let stagedAttachment = try XCTUnwrap(staged.items.first?.outgoing)
        if case .image = stagedAttachment.kind {
            // expected
        } else {
            XCTFail("expected .image attachment, got \(stagedAttachment.kind)")
        }
        XCTAssertNil(staged.refusal)
        staged.discardAll()
    }

    /// Sol R1 P1 #2: a PDF staged before catalog refresh reclassifies a room as
    /// `.appBot` must be refused at send admission while preserving both the
    /// draft text and the staged tray.
    @MainActor
    func testSendRefusesStagedUnsupportedMediaAfterRoomReclassificationAndPreservesDraft() {
        let media = ChatMediaComposerState()
        let pdf = OutgoingChatAttachment(id: "pdf-1", kind: .file, filePath: "/tmp/atum-test-report.pdf",
                                         filename: "report.pdf", mimetype: "application/pdf", byteSize: 512)
        let photo = OutgoingChatAttachment(id: "img-1", kind: .image(width: 4, height: 4, isAnimated: false),
                                           filePath: "/tmp/atum-test-photo.png", filename: "photo.png",
                                           mimetype: "image/png", byteSize: 256)
        media.restore([pdf])
        let info = ConversationRoomInfo(
            roomID: "!room:example.test", title: "App",
            context: RoomContext(kind: .person, ownUserID: "@me:example.test"),
            knownNames: [:], catalogBotUserIDs: [], languageCode: "en",
            roomIsEncrypted: true
        )
        let store = LiveConversationStore(info: info, draft: "Please read this", mediaComposer: media)

        // Room reclassifies to Bot API app chat (.photosOnly): PDF send must be refused, draft & tray kept.
        var capability = ChatAttachmentCapability(scope: .photosOnly, reason: .appReadsTextAndPhotos)
        store.attachmentCapability = { capability }
        store.updateRoomInfo(ConversationRoomInfo(
            roomID: "!room:example.test", title: "App",
            context: RoomContext(kind: .appBot, ownUserID: "@me:example.test",
                                 agentUserIDs: ["@app:example.test"]),
            knownNames: [:], catalogBotUserIDs: ["@app:example.test"], languageCode: "en",
            roomIsEncrypted: true
        ))
        store.send()
        XCTAssertEqual(store.draft, "Please read this")
        XCTAssertEqual(media.items.map(\.id), ["pdf-1"])
        XCTAssertEqual(media.refusal, .photosOnly)

        // Room resolves as legacy-turn text-only (.none): even a photo must be refused, draft & tray kept.
        media.discardAll()
        media.restore([photo])
        capability = ChatAttachmentCapability(scope: .none, reason: .appReadsTextOnly)
        store.send()
        XCTAssertEqual(store.draft, "Please read this")
        XCTAssertEqual(media.items.map(\.id), ["img-1"])
        XCTAssertEqual(media.refusal, .textOnly)
    }

    @MainActor
    func testImportImagesFallbackStagesPastedUIImagesAndRespectsScope() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 18), format: format).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 24, height: 18))
        }
        let closed = ChatMediaComposerState()
        XCTAssertFalse(closed.importImages([image], acceptsMedia: true, scope: .none))
        XCTAssertTrue(closed.items.isEmpty)

        let state = ChatMediaComposerState()
        XCTAssertTrue(state.importImages([image], acceptsMedia: true, scope: .photosOnly))
        for _ in 0..<200 where !state.canSend { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(state.items.count, 1)
        let outgoing = try XCTUnwrap(state.items.first?.outgoing)
        XCTAssertEqual(outgoing.kind, .image(width: 24, height: 18, isAnimated: false))
        XCTAssertEqual(outgoing.mimetype, "image/jpeg")
        state.discardAll()
    }

    @MainActor
    func testImportItemProvidersDownsamplesRawPhotoExceedingUploadLimit() async throws {
        // Make the source larger than the limit independently of display
        // scale and PNG compression. ImageIO ignores bytes after IEND.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let png = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 150), format: format).pngData { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 150))
        }
        let tightLimit: UInt64 = 64 * 1_024
        let largeImage = png + Data(count: Int(tightLimit))
        XCTAssertGreaterThan(UInt64(largeImage.count), tightLimit)
        let state = ChatMediaComposerState()
        state.setUploadLimit(tightLimit)
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
            completion(largeImage, nil)
            return nil
        }
        XCTAssertTrue(state.importItemProviders([provider], acceptsMedia: true, scope: .all))
        for _ in 0..<200 where state.isPreparing { try await Task.sleep(for: .milliseconds(25)) }
        let outgoing = try XCTUnwrap(state.items.first?.outgoing,
                                     "raw PNG exceeding uploadLimit should be downsampled to JPEG instead of pre-rejected")
        XCTAssertLessThanOrEqual(outgoing.byteSize, tightLimit)
        XCTAssertEqual(outgoing.mimetype, "image/jpeg")
        XCTAssertNil(state.refusal)
        state.discardAll()
    }

    @MainActor
    func testFailedBatchRestorationNeverTruncatesTheNewDraft() {
        let state = ChatMediaComposerState()
        let batch = (0...MediaAttachmentPolicy.maximumItems).map { index in
            OutgoingChatAttachment(id: String(index), kind: .file, filePath: "/tmp/fixture-\(index)",
                                   filename: "fixture", mimetype: "text/plain", byteSize: 1)
        }
        state.restore(Array(batch.dropFirst()))
        state.restore([batch[0], batch[0]])
        XCTAssertEqual(state.items.compactMap(\.outgoing), batch)
        XCTAssertEqual(state.refusal, .tooMany(limit: MediaAttachmentPolicy.maximumItems))
    }

    @MainActor
    func testMultiItemImportPreservesEarlierRefusalWhenClearExistingRefusalIsFalse() {
        let state = ChatMediaComposerState()
        let pdf = NSItemProvider()
        pdf.registerDataRepresentation(forTypeIdentifier: UTType.pdf.identifier, visibility: .all) { completion in
            completion(nil, nil)
            return nil
        }
        let png = NSItemProvider()
        png.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
            completion(nil, nil)
            return nil
        }
        XCTAssertTrue(state.importItemProviders([pdf], acceptsMedia: true, scope: .photosOnly,
                                                clearExistingRefusal: true))
        XCTAssertEqual(state.refusal, .photosOnly)
        XCTAssertTrue(state.importItemProviders([png], acceptsMedia: true, scope: .photosOnly,
                                                clearExistingRefusal: false))
        XCTAssertEqual(state.refusal, .photosOnly,
                       "subsequent items in the same paste/drop batch must not erase earlier refusals")
        state.discardAll()
    }

    @MainActor
    func testQuickLookFencePreventsStaleFileDownloadFromReplacingAnotherMedia() throws {
        let presenter = ChatMediaPresenter()
        let alphaMedia = ChatMedia(
            sourceHandle: #"{"Encrypted":{"url":"mxc://example.test/doc-alpha"}}"#,
            mimetype: "application/octet-stream",
            filename: "11111111-1111-4111-8111-111111111111.txt",
            byteSize: 32
        )
        let betaMedia = ChatMedia(
            sourceHandle: #"{"Encrypted":{"url":"mxc://example.test/doc-beta"}}"#,
            mimetype: "application/octet-stream",
            filename: "22222222-2222-4222-8222-222222222222.txt",
            byteSize: 48
        )
        let alphaFile = LiveMediaFile(scriptedURL: URL(fileURLWithPath: "/tmp/11111111-1111-4111-8111-111111111111.txt"))
        let betaFile = LiveMediaFile(scriptedURL: URL(fileURLWithPath: "/tmp/22222222-2222-4222-8222-222222222222.txt"))

        // Tap A (slow decrypt/download), then tap B before A returns.
        let reqA = try XCTUnwrap(presenter.beginQuickLook(rowID: "$doc-alpha", media: alphaMedia))
        let reqB = try XCTUnwrap(presenter.beginQuickLook(rowID: "$doc-beta", media: betaMedia))
        XCTAssertTrue(presenter.finishQuickLook(betaFile, for: reqB))
        XCTAssertEqual(presenter.quickLookFile?.url.lastPathComponent, betaMedia.filename)
        XCTAssertFalse(presenter.finishQuickLook(alphaFile, for: reqA),
                       "a slower earlier download must not replace the opened file")
        XCTAssertEqual(presenter.quickLookFile?.url, betaFile.url)

        // Closing Quick Look still blocks the superseded earlier download from popping up.
        presenter.quickLookFile = nil
        XCTAssertFalse(presenter.finishQuickLook(alphaFile, for: reqA))
        XCTAssertNil(presenter.quickLookFile)

        // Opening a photo viewer invalidates an in-flight file open.
        let reqAfterPhoto = try XCTUnwrap(presenter.beginQuickLook(rowID: "$doc-alpha", media: alphaMedia))
        presenter.viewer = MediaViewerRequest(
            rowID: "$photo",
            media: ChatMedia(sourceHandle: #"{"Encrypted":{"url":"mxc://example.test/photo"}}"#,
                             mimetype: "image/jpeg", filename: "photo.jpg"),
            sender: "Assistant",
            timestamp: Date(timeIntervalSince1970: 1),
            caption: "",
            localFileURL: nil,
            initialImageData: nil
        )
        XCTAssertFalse(presenter.finishQuickLook(alphaFile, for: reqAfterPhoto))
        XCTAssertNil(presenter.quickLookFile)
        presenter.dismissAll()

        // Synchronous local/tray preview invalidates an earlier async request.
        let reqBeforeLocal = try XCTUnwrap(presenter.beginQuickLook(rowID: "$doc-alpha", media: alphaMedia))
        XCTAssertTrue(presenter.presentQuickLook(betaFile))
        XCTAssertFalse(presenter.finishQuickLook(alphaFile, for: reqBeforeLocal))
        XCTAssertEqual(presenter.quickLookFile?.url, betaFile.url)
        presenter.dismissAll()

        // Chat info can open and close without the file row disappearing.
        let beforeSheet = try XCTUnwrap(presenter.beginQuickLook(rowID: "$doc-alpha", media: alphaMedia))
        presenter.cancelPendingQuickLook()
        XCTAssertFalse(presenter.finishQuickLook(alphaFile, for: beforeSheet))
        XCTAssertNil(presenter.quickLookFile)
        let retry = try XCTUnwrap(presenter.beginQuickLook(rowID: "$doc-alpha", media: alphaMedia))
        presenter.cancelQuickLook(beforeSheet)
        XCTAssertTrue(presenter.finishQuickLook(alphaFile, for: retry))
        presenter.cancelPendingQuickLook()
        XCTAssertEqual(presenter.quickLookFile?.url, alphaFile.url)
        presenter.quickLookFile = nil
        XCTAssertFalse(presenter.finishQuickLook(alphaFile, for: retry))
    }

    @MainActor
    func testLocalMediaDraftNeverReplacesRemoteEncryptedAgentFileWithSameName() {
        let filename = "11111111-1111-4111-8111-111111111111.txt"
        let outgoing = OutgoingChatAttachment(
            id: "local-draft",
            kind: .file,
            filePath: "/tmp/local-draft/\(filename)",
            filename: filename,
            mimetype: "application/octet-stream",
            byteSize: 32
        )
        let draft = ConversationLocalMediaDraft()
        draft.append([outgoing])

        let remoteMedia = ChatMedia(
            sourceHandle: #"{"Encrypted":{"url":"mxc://example.test/doc-alpha"}}"#,
            mimetype: "application/octet-stream",
            filename: filename,
            byteSize: 32
        )
        let remoteRow = ChatRow(item: ChatItem(
            id: "$doc-alpha",
            kind: .file(name: filename),
            sender: "@assistant:example.test",
            isOwn: false,
            isLocalEcho: false,
            delivery: .remote,
            eventOrTransactionId: .event("$doc-alpha"),
            media: remoteMedia
        ))

        let matched = draft.match(rows: [remoteRow])
        XCTAssertNil(matched[remoteRow.id],
                     "a pending local upload draft must never bind to a remote agent m.file row")
        draft.removePending(ids: [outgoing.id])
    }
}
