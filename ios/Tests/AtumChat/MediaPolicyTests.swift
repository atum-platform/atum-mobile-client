import XCTest
import UniformTypeIdentifiers
@testable import AtumChat

final class MediaPolicyTests: XCTestCase {
    func testMediaKindUsesMimetypeBeforeFilenameAndExposesDesignFacts() {
        let kind = MediaKind(mimetype: "application/pdf; charset=binary", filename: "notes.docx")
        XCTAssertEqual(kind, .pdf)
        XCTAssertEqual(kind.glyphAlias, "FileTypePdf")
        XCTAssertEqual(kind.copyKey, .mediaKindPDF)

        XCTAssertEqual(MediaKind(mimetype: "TEXT/CSV", filename: "notes.pdf"), .spreadsheet)
        XCTAssertEqual(MediaKind(mimetype: "video/mp4", filename: "notes.pdf"), .video)
        XCTAssertEqual(MediaKind(mimetype: "image/svg+xml", filename: "drawing.svg"), .image)
        XCTAssertFalse(MediaKind.usesImagePresentation(mimetype: "image/svg+xml", filename: "drawing.svg"),
                       "SVG is a file row even when Matrix carries it as m.image")
        XCTAssertTrue(MediaKind.usesImagePresentation(mimetype: "image/jpeg", filename: "photo.jpg"))
    }

    func testMediaKindFallsBackToCaseInsensitiveFilenameExtension() {
        let cases: [(String, MediaKind)] = [
            ("report.PDF", .pdf), ("notes.DOCX", .document), ("table.Numbers", .spreadsheet),
            ("slides.KEY", .presentation), ("archive.7Z", .archive)
        ]
        for (filename, expected) in cases {
            XCTAssertEqual(MediaKind(mimetype: "application/octet-stream", filename: filename), expected, filename)
        }
        XCTAssertEqual(MediaKind(mimetype: nil, filename: "untyped.bin"), .other)
        XCTAssertEqual(MediaKind.other.glyphAlias, "File")
        XCTAssertEqual(MediaKind.other.copyKey, .file)
        XCTAssertEqual(MediaKind.image.copyKey, .photo)
    }

    func testAttachmentPolicyKeepsTheValidSubsetAndNeverExposesTheLimit() {
        let decision = MediaAttachmentPolicy.decide(
            stagedCount: 0,
            candidates: [
                .init(kind: .file, byteSize: 2),
                .init(kind: .photo, byteSize: MediaAttachmentPolicy.fallbackUploadLimit + 1),
                .init(kind: .file, byteSize: 3)
            ],
            uploadLimit: nil
        )
        XCTAssertEqual(decision.acceptedIndices, [0, 2])
        XCTAssertEqual(decision.refusal, .tooLargePhoto)
        XCTAssertEqual(decision.refusal?.copyKey, .mediaTooLargePhoto)
        XCTAssertNil(decision.refusal?.numberArgument)
    }

    func testAttachmentPolicyUsesOneLinePriorityAndTheServerLimit() {
        let candidates = [
            MediaAttachmentCandidate(kind: .file, byteSize: 11),
            .init(kind: .file, byteSize: 0),
            .init(kind: .photo, byteSize: 12)
        ]
        XCTAssertEqual(MediaAttachmentPolicy.decide(stagedCount: 8, candidates: candidates, uploadLimit: 10),
                       .init(acceptedIndices: [], refusal: .tooMany(limit: 10)),
                       "too many wins over too large and unreadable")

        XCTAssertEqual(MediaAttachmentPolicy.decide(stagedCount: 0, candidates: candidates, uploadLimit: 10),
                       .init(acceptedIndices: [], refusal: .tooLargeSome(count: 2)),
                       "too large wins over unreadable")

        let unreadable = MediaAttachmentPolicy.decide(
            stagedCount: 0, candidates: [.init(kind: .file, byteSize: nil), .init(kind: .photo, byteSize: 0)],
            uploadLimit: 10
        )
        XCTAssertEqual(unreadable.refusal, .unreadable)
        XCTAssertEqual(unreadable.refusal?.copyKey, .mediaUnreadable)
    }

    func testAttachmentPolicyStopsAtTenAndKeepsSourceOrder() {
        let candidates = (0 ..< 4).map { _ in MediaAttachmentCandidate(kind: .file, byteSize: 1) }
        let decision = MediaAttachmentPolicy.decide(stagedCount: 8, candidates: candidates, uploadLimit: 1)
        XCTAssertEqual(decision.acceptedIndices, [0, 1])
        XCTAssertEqual(decision.refusal, .tooMany(limit: 10))
        XCTAssertEqual(decision.refusal?.numberArgument, 10)
    }

    func testPasteAndDropEligibilityRejectsEachIndependentGuard() {
        let open = [false, false, false, false, false]
        func accepts(_ guards: [Bool]) -> Bool {
            MediaAttachmentIntakePolicy.canAcceptDroppedOrPastedMedia(
                attachmentsClosed: guards[0], isEditing: guards[1], aiConsentBlocked: guards[2],
                isCovered: guards[3], isVoiceNoteLedgeShown: guards[4]
            )
        }

        XCTAssertTrue(accepts(open))
        for index in open.indices {
            var blocked = open
            blocked[index] = true
            XCTAssertFalse(accepts(blocked), "Guard \(index) must block intake")
        }
        XCTAssertFalse(accepts(Array(repeating: true, count: open.count)))
    }

    /// Slice 2: a drop or paste closes exactly where the `+` offers no Photos
    /// or Files: a room whose capability stages nothing, a read-only room and
    /// a hidden composer. A photos-only room stays open (for photos).
    func testDropAndPasteAttachmentsCloseByThePlusButtonsRoomRules() {
        for kind in RoomKind.allCases {
            for scope: MediaAttachmentIntakeScope in [.all, .photosOnly] {
                XCTAssertFalse(MediaAttachmentIntakePolicy.attachmentsClosed(
                    kind: kind, scope: scope, isReadOnly: false, isComposerHidden: false), "\(kind) \(scope)")
                XCTAssertTrue(MediaAttachmentIntakePolicy.attachmentsClosed(
                    kind: kind, scope: scope, isReadOnly: true, isComposerHidden: false))
                XCTAssertTrue(MediaAttachmentIntakePolicy.attachmentsClosed(
                    kind: kind, scope: scope, isReadOnly: false, isComposerHidden: true))
            }
            XCTAssertTrue(MediaAttachmentIntakePolicy.attachmentsClosed(
                kind: kind, scope: .none, isReadOnly: false, isComposerHidden: false))
        }
    }

    // MARK: REQ-BOT-API-PHOTOS-ONLY-01

    /// The capability: a company conversation is closed for its own reason;
    /// a Bot API app reads text and photos; a legacy-turn app, or an app chat
    /// whose app has not resolved, reads text only (fail closed); people,
    /// groups and assistants take photos and files.
    func testAttachmentCapabilityResolvesByRoomAndAppTransport() {
        XCTAssertEqual(ChatAttachmentCapability.resolve(kind: .appBot, isConversation: false, appTransport: .botAPI),
                       ChatAttachmentCapability(scope: .photosOnly, reason: .appReadsTextAndPhotos))
        XCTAssertEqual(ChatAttachmentCapability.resolve(kind: .appBot, isConversation: false, appTransport: .legacyTurn),
                       ChatAttachmentCapability(scope: .none, reason: .appReadsTextOnly))
        XCTAssertEqual(ChatAttachmentCapability.resolve(kind: .appBot, isConversation: false, appTransport: nil),
                       ChatAttachmentCapability(scope: .none, reason: .appReadsTextOnly),
                       "an unresolved app chat must fail closed")
        for kind in RoomKind.allCases {
            for transport: AppChatTransport? in [nil, .botAPI, .legacyTurn] {
                XCTAssertEqual(ChatAttachmentCapability.resolve(kind: kind, isConversation: true, appTransport: transport),
                               ChatAttachmentCapability(scope: .none, reason: .conversation), "\(kind)")
            }
        }
        for kind: RoomKind in [.person, .group, .assistant] {
            XCTAssertEqual(ChatAttachmentCapability.resolve(kind: kind, isConversation: false, appTransport: nil),
                           .all, "\(kind)")
        }
        // Resolved app metadata alone marks an app chat, whatever the kind says.
        XCTAssertEqual(ChatAttachmentCapability.resolve(kind: .person, isConversation: false, appTransport: .legacyTurn).scope,
                       MediaAttachmentIntakeScope.none)
        XCTAssertEqual(ChatAttachmentCapability.resolve(kind: .person, isConversation: false, appTransport: .botAPI).scope,
                       .photosOnly)
    }

    /// The `+`'s two choices per scope: everything open, Files greyed out,
    /// or both greyed out.
    func testIntakeScopeOpensPhotosAndFilesByCapability() {
        XCTAssertTrue(MediaAttachmentIntakeScope.all.admitsPhotos)
        XCTAssertTrue(MediaAttachmentIntakeScope.all.admitsFiles)
        XCTAssertTrue(MediaAttachmentIntakeScope.photosOnly.admitsPhotos)
        XCTAssertFalse(MediaAttachmentIntakeScope.photosOnly.admitsFiles)
        XCTAssertFalse(MediaAttachmentIntakeScope.none.admitsPhotos)
        XCTAssertFalse(MediaAttachmentIntakeScope.none.admitsFiles)
    }

    /// A photos-only chat lights the drop target for photos and bare file
    /// URLs (resolved on load), never for a PDF, movie, audio, archive or
    /// generic file; a closed chat lights for nothing.
    func testDropTargetFollowsTheIntakeScope() {
        let photo = [[UTType.png.identifier]]
        let heic = [[UTType.heic.identifier, UTType.fileURL.identifier]]
        let bareFileURL = [[UTType.fileURL.identifier]]
        let refused: [[[String]]] = [
            [[UTType.pdf.identifier]],
            [[UTType.pdf.identifier, UTType.fileURL.identifier]],
            [[UTType.mpeg4Movie.identifier]],
            [[UTType.quickTimeMovie.identifier, UTType.fileURL.identifier]],
            [[UTType.mp3.identifier]],
            [[UTType.audio.identifier]],
            [[UTType.zip.identifier]],
            [[UTType.data.identifier]],
            [[UTType.svg.identifier]],
            [[UTType.plainText.identifier]],
        ]
        for items in [photo, heic, bareFileURL] {
            XCTAssertTrue(MediaAttachmentIntakePolicy.hasAttachableItem(items, scope: .all), "\(items)")
            XCTAssertTrue(MediaAttachmentIntakePolicy.hasAttachableItem(items, scope: .photosOnly), "\(items)")
            XCTAssertFalse(MediaAttachmentIntakePolicy.hasAttachableItem(items, scope: .none), "\(items)")
        }
        for items in refused {
            XCTAssertFalse(MediaAttachmentIntakePolicy.hasAttachableItem(items, scope: .photosOnly), "\(items)")
            XCTAssertFalse(MediaAttachmentIntakePolicy.hasAttachableItem(items, scope: .none), "\(items)")
        }
        XCTAssertTrue(MediaAttachmentIntakePolicy.hasAttachableItem([[UTType.pdf.identifier]], scope: .all))
        XCTAssertTrue(MediaAttachmentIntakePolicy.hasAttachableItem(
            [[UTType.pdf.identifier], [UTType.jpeg.identifier]], scope: .photosOnly),
                      "a mixed drag lights for its photo")
    }

    /// `admits` per classification: a photos-only chat admits photos and a
    /// bare file URL (to resolve), and refuses every typed document.
    func testIntakeScopeAdmitsClassifications() {
        let photo = MediaAttachmentIntakePolicy.Classification.photo(typeIdentifier: UTType.png.identifier)
        let fileURL = MediaAttachmentIntakePolicy.Classification.file(typeIdentifier: UTType.fileURL.identifier)
        let documents: [MediaAttachmentIntakePolicy.Classification] = [UTType.pdf, .mpeg4Movie, .mp3, .zip, .data]
            .map { .file(typeIdentifier: $0.identifier) }
        XCTAssertTrue(MediaAttachmentIntakeScope.photosOnly.admits(photo))
        XCTAssertTrue(MediaAttachmentIntakeScope.photosOnly.admits(fileURL))
        for document in documents {
            XCTAssertFalse(MediaAttachmentIntakeScope.photosOnly.admits(document), "\(document)")
            XCTAssertTrue(MediaAttachmentIntakeScope.all.admits(document), "\(document)")
            XCTAssertFalse(MediaAttachmentIntakeScope.none.admits(document), "\(document)")
        }
        XCTAssertFalse(MediaAttachmentIntakeScope.none.admits(photo))
        XCTAssertFalse(MediaAttachmentIntakeScope.none.admits(fileURL))
        for scope: MediaAttachmentIntakeScope in [.all, .photosOnly, .none] {
            XCTAssertFalse(scope.admits(.textOnly))
            XCTAssertFalse(scope.admits(.unsupported))
        }
        // A file URL that resolves to a non-photo is a file; the loader refuses it.
        XCTAssertEqual(MediaAttachmentIntakePolicy.classifyFileURL(contentType: .pdf, isRegularFile: true),
                       .file(typeIdentifier: UTType.pdf.identifier))
        XCTAssertEqual(MediaAttachmentIntakePolicy.classifyFileURL(contentType: .jpeg, isRegularFile: true),
                       .photo(typeIdentifier: UTType.jpeg.identifier))
    }

    /// A photos-only chat's field advertises only images and file URLs for
    /// media; a closed chat advertises none; every chat keeps text paste.
    func testPasteTypesFollowTheIntakeScope() {
        XCTAssertEqual(MediaAttachmentIntakePolicy.pasteMediaTypeIdentifiers(for: .all),
                       MediaAttachmentIntakePolicy.pasteMediaTypeIdentifiers)
        XCTAssertEqual(MediaAttachmentIntakePolicy.pasteMediaTypeIdentifiers(for: .photosOnly),
                       [UTType.image.identifier, UTType.fileURL.identifier])
        XCTAssertEqual(MediaAttachmentIntakePolicy.pasteMediaTypeIdentifiers(for: .none), [])
        let photosOnly = Set(MediaAttachmentIntakePolicy.pasteMediaTypeIdentifiers(for: .photosOnly))
        for type: UTType in [.pdf, .movie, .audiovisualContent, .audio, .archive, .data] {
            XCTAssertFalse(photosOnly.contains(type.identifier), type.identifier)
        }
    }

    /// The photos-only and text-only refusals draw the app chat's own reason.
    func testPhotosOnlyRefusalDrawsThePendingReason() {
        XCTAssertEqual(MediaAttachmentRefusal.photosOnly.pendingCopyKey, .readsTextAndPhotos)
        XCTAssertEqual(MediaAttachmentRefusal.textOnly.pendingCopyKey, .readsTextOnly)
        XCTAssertNil(MediaAttachmentRefusal.conversationClosed.pendingCopyKey)
        XCTAssertNil(MediaAttachmentRefusal.photosOnly.numberArgument)
        XCTAssertNil(MediaAttachmentRefusal.textOnly.numberArgument)
        XCTAssertNil(MediaAttachmentRefusal.conversationClosed.numberArgument)
        for refusal: MediaAttachmentRefusal in [.tooMany(limit: 10), .tooLargePhoto, .tooLargeFile,
                                                .tooLargeSome(count: 2), .unreadable, .conversationClosed] {
            XCTAssertNil(refusal.pendingCopyKey, "\(refusal)")
        }
    }

    /// Send-time capability enforcement rejects unsupported prepared attachments
    /// after room reclassification (e.g., PDF staged before `.appBot` resolved).
    func testSendRefusalEnforcesCapabilityOverPreparedAttachments() {
        let photo = OutgoingChatAttachment(id: "img", kind: .image(width: 4, height: 4, isAnimated: false),
                                           filePath: "/tmp/p.png", filename: "p.png", mimetype: "image/png",
                                           byteSize: 64)
        let pdf = OutgoingChatAttachment(id: "pdf", kind: .file, filePath: "/tmp/r.pdf",
                                         filename: "r.pdf", mimetype: "application/pdf", byteSize: 128)

        XCTAssertNil(ChatAttachmentCapability.all.sendRefusal(for: [photo, pdf]))

        let photosOnly = ChatAttachmentCapability(scope: .photosOnly, reason: .appReadsTextAndPhotos)
        XCTAssertNil(photosOnly.sendRefusal(for: [photo]))
        XCTAssertEqual(photosOnly.sendRefusal(for: [pdf]), .photosOnly)
        XCTAssertEqual(photosOnly.sendRefusal(for: [photo, pdf]), .photosOnly)

        let textOnly = ChatAttachmentCapability(scope: .none, reason: .appReadsTextOnly)
        XCTAssertEqual(textOnly.sendRefusal(for: [photo]), .textOnly)
        XCTAssertEqual(textOnly.sendRefusal(for: [pdf]), .textOnly)

        let conversation = ChatAttachmentCapability(scope: .none, reason: .conversation)
        XCTAssertEqual(conversation.sendRefusal(for: [photo]), .conversationClosed)
        XCTAssertEqual(conversation.sendRefusal(for: [pdf]), .conversationClosed)
    }

    /// The Neon-locked words, verbatim, in every pinned locale.
    func testAppChatMediaPendingCopyIsVerbatimInEveryPinnedLocale() {
        XCTAssertEqual(Set(AppChatMediaPendingCopy.locales), ["en", "vi", "ja", "zh", "zh-Hant"])
        let expected: [String: [AppChatMediaPendingCopy.Key: String]] = [
            "en": [.readsTextAndPhotos: "This app can only read text and photos.",
                   .readsTextOnly: "This app can only read text messages."],
            "vi": [.readsTextAndPhotos: "Ứng dụng này chỉ đọc được tin nhắn văn bản và ảnh.",
                   .readsTextOnly: "Ứng dụng này chỉ đọc được tin nhắn văn bản."],
            "ja": [.readsTextAndPhotos: "このアプリはテキストと写真のみ読み取れます。",
                   .readsTextOnly: "このアプリはテキストメッセージのみ読み取れます。"],
            "zh": [.readsTextAndPhotos: "此应用仅支持阅读文字和照片。",
                   .readsTextOnly: "此应用仅支持阅读文字消息。"],
            "zh-Hant": [.readsTextAndPhotos: "此應用程式僅支援閱讀文字與照片。",
                        .readsTextOnly: "此應用程式僅支援閱讀文字訊息。"],
        ]
        for locale in AppChatMediaPendingCopy.locales {
            for key in AppChatMediaPendingCopy.Key.allCases {
                XCTAssertEqual(AppChatMediaPendingCopy.text(key, locale: locale), expected[locale]?[key],
                               "\(locale) \(key)")
            }
        }
        XCTAssertEqual(AppChatMediaPendingCopy.text(.readsTextOnly, locale: "zh_TW"), expected["zh-Hant"]?[.readsTextOnly])
        XCTAssertEqual(AppChatMediaPendingCopy.text(.readsTextAndPhotos, locale: "fr"),
                       expected["en"]?[.readsTextAndPhotos])
    }

    /// Slice 2: the drop target lights for a drag with one attachable item,
    /// never for text, links or web clips alone.
    func testDropTargetLightsOnlyForAttachableItems() {
        XCTAssertTrue(MediaAttachmentIntakePolicy.hasAttachableItem([[UTType.png.identifier]]))
        XCTAssertTrue(MediaAttachmentIntakePolicy.hasAttachableItem([[UTType.fileURL.identifier]]))
        XCTAssertTrue(MediaAttachmentIntakePolicy.hasAttachableItem(
            [[UTType.plainText.identifier], [UTType.pdf.identifier]]))
        XCTAssertFalse(MediaAttachmentIntakePolicy.hasAttachableItem([]))
        XCTAssertFalse(MediaAttachmentIntakePolicy.hasAttachableItem(
            [[UTType.plainText.identifier, UTType.url.identifier], [UTType.utf8PlainText.identifier]]))
        XCTAssertFalse(MediaAttachmentIntakePolicy.hasAttachableItem([[UTType.folder.identifier]]))
    }

    /// Slice 2: the field's media paste configuration keeps every text type
    /// a text view pastes and adds photos, file URLs and documents; each
    /// media type it adds is one `classify` can stage.
    func testComposerPasteTypesKeepTextAndAddStageableMedia() {
        let text = Set(MediaAttachmentIntakePolicy.pasteTextTypeIdentifiers)
        for type: UTType in [.text, .plainText, .utf8PlainText, .url, .rtf, .html] {
            XCTAssertTrue(text.contains(type.identifier), type.identifier)
        }
        let media = MediaAttachmentIntakePolicy.pasteMediaTypeIdentifiers
        for type: UTType in [.image, .fileURL, .pdf] {
            XCTAssertTrue(media.contains(type.identifier), type.identifier)
        }
        XCTAssertTrue(text.isDisjoint(with: media))
        for identifier in media where identifier != UTType.data.identifier {
            XCTAssertNotEqual(MediaAttachmentIntakePolicy.classify(typeIdentifiers: [identifier]), .textOnly,
                              identifier)
            XCTAssertNotEqual(MediaAttachmentIntakePolicy.classify(typeIdentifiers: [identifier]), .unsupported,
                              identifier)
        }
    }

    /// REQ-COMPOSER-ATTACH-PASTE-FIX-01: a pasteboard holding only a photo
    /// (a screenshot, a photo copied in Photos) or only a file (a Files item)
    /// takes the media route, so the field offers Paste and the items reach
    /// the tray, in a photos-and-files chat and in a photos-only one.
    func testPasteRouteSendsImageOnlyAndFileOnlyPasteboardsToTheTray() {
        let images: [[[String]]] = [
            [[UTType.png.identifier]],
            [[UTType.jpeg.identifier, UTType.heic.identifier]],
            [["public.heic"]],
            [[UTType.tiff.identifier, UTType.utf8PlainText.identifier]],
        ]
        let files: [[[String]]] = [
            [[UTType.pdf.identifier]],
            [[UTType.fileURL.identifier]],
            [["org.xiph.ogg-audio", UTType.data.identifier]],
            [[UTType.data.identifier]],
            [[UTType.zip.identifier]],
        ]
        for scope: MediaAttachmentIntakeScope in [.all, .photosOnly] {
            for items in images + files {
                XCTAssertEqual(MediaAttachmentIntakePolicy.pasteRoute(itemTypes: items, accepts: true, scope: scope),
                               .media, "\(scope) \(items)")
            }
            // `types(forItemSet:)` listed nothing or only a private UIKit image type,
            // but UIKit says the pasteboard carries an image.
            XCTAssertEqual(MediaAttachmentIntakePolicy.pasteRoute(itemTypes: [], hasImages: true, accepts: true,
                                                                  scope: scope), .media)
            XCTAssertEqual(MediaAttachmentIntakePolicy.pasteRoute(itemTypes: [["com.apple.uikit.image"]],
                                                                  hasImages: true, accepts: true,
                                                                  scope: scope), .media)
            XCTAssertEqual(MediaAttachmentIntakePolicy.pasteRoute(itemTypes: [[UTType.utf8PlainText.identifier]],
                                                                  hasImages: true, accepts: true,
                                                                  scope: scope), .text)
            XCTAssertEqual(MediaAttachmentIntakePolicy.pasteRoute(itemTypes: [], accepts: true, scope: scope), .text)
        }
        // Staging follows the scope: every photo is admitted; a file only in
        // a photos-and-files chat. A photos-only chat refuses a document
        // (the tray's honest "photos only" line) and resolves a bare file URL.
        for items in images {
            let item = MediaAttachmentIntakePolicy.classify(typeIdentifiers: items[0])
            XCTAssertTrue(MediaAttachmentIntakeScope.all.admits(item), "\(items)")
            XCTAssertTrue(MediaAttachmentIntakeScope.photosOnly.admits(item), "\(items)")
        }
        for items in files {
            let item = MediaAttachmentIntakePolicy.classify(typeIdentifiers: items[0])
            XCTAssertTrue(MediaAttachmentIntakeScope.all.admits(item), "\(items)")
            XCTAssertEqual(MediaAttachmentIntakeScope.photosOnly.admits(item),
                           items[0] == [UTType.fileURL.identifier], "\(items)")
        }
    }

    /// REQ-COMPOSER-ATTACH-PASTE-FIX-01: text, links and web clips paste into
    /// the draft as before, and a mixed pasteboard with a photo goes to the tray.
    func testPasteRouteLeavesTextOnlyPasteboardsToTheDraft() {
        let texts: [[[String]]] = [
            [[UTType.utf8PlainText.identifier]],
            [[UTType.url.identifier, UTType.utf8PlainText.identifier]],
            [[UTType.html.identifier, UTType.utf8PlainText.identifier]],
            [[UTType.rtf.identifier], [UTType.plainText.identifier]],
            [["com.apple.flat-rtfd", UTType.utf8PlainText.identifier]],
        ]
        for scope: MediaAttachmentIntakeScope in [.all, .photosOnly] {
            for items in texts {
                XCTAssertEqual(MediaAttachmentIntakePolicy.pasteRoute(itemTypes: items, hasImages: false,
                                                                      accepts: true, scope: scope),
                               .text, "\(scope) \(items)")
            }
            XCTAssertEqual(MediaAttachmentIntakePolicy.pasteRoute(
                itemTypes: [[UTType.utf8PlainText.identifier], [UTType.png.identifier]], accepts: true, scope: scope),
                           .media)
        }
    }

    /// REQ-COMPOSER-ATTACH-PASTE-FIX-01: a closed chat, an edit, a picker or
    /// sheet over the chat and the voice-note ledge each close the media
    /// route (the `+`'s own gate), and a text-only room never opens it.
    func testPasteRouteRefusesMediaWhileTheGateIsClosed() {
        let photo = [[UTType.png.identifier]]
        let file = [[UTType.pdf.identifier]]
        let open = [false, false, false, false, false]
        for index in open.indices {
            var blocked = open
            blocked[index] = true
            let accepts = MediaAttachmentIntakePolicy.canAcceptDroppedOrPastedMedia(
                attachmentsClosed: blocked[0], isEditing: blocked[1], aiConsentBlocked: blocked[2],
                isCovered: blocked[3], isVoiceNoteLedgeShown: blocked[4])
            for items in [photo, file] {
                XCTAssertEqual(MediaAttachmentIntakePolicy.pasteRoute(itemTypes: items, hasImages: true,
                                                                      accepts: accepts, scope: .all),
                               .text, "guard \(index) \(items)")
            }
        }
        XCTAssertTrue(MediaAttachmentIntakePolicy.attachmentsClosed(kind: .person, scope: .none,
                                                                    isReadOnly: false, isComposerHidden: false))
        for items in [photo, file] {
            XCTAssertEqual(MediaAttachmentIntakePolicy.pasteRoute(itemTypes: items, hasImages: true,
                                                                  accepts: true, scope: .none), .text)
        }
    }

    /// Slice 2: the drop overlay's pending words in every pinned locale.
    func testDropOverlayPendingCopyCoversEveryPinnedLocale() {
        XCTAssertEqual(Set(MediaDropPendingCopy.locales), ["en", "vi", "ja", "zh", "zh-Hant"])
        for locale in MediaDropPendingCopy.locales {
            for key in MediaDropPendingCopy.Key.allCases {
                XCTAssertNotNil(MediaDropPendingCopy.tables[locale]?[key], "\(locale) \(key)")
                XCTAssertFalse(MediaDropPendingCopy.text(key, locale: locale).isEmpty)
            }
            if locale != "en" {
                XCTAssertNotEqual(MediaDropPendingCopy.text(.dropToAttach, locale: locale),
                                  MediaDropPendingCopy.text(.dropToAttach, locale: "en"), locale)
            }
        }
        XCTAssertEqual(MediaDropPendingCopy.text(.dropToAttach, locale: "zh-Hans"),
                       MediaDropPendingCopy.text(.dropToAttach, locale: "zh"))
        XCTAssertEqual(MediaDropPendingCopy.text(.dropToAttach, locale: "zh-Hant-TW"),
                       MediaDropPendingCopy.text(.dropToAttach, locale: "zh-Hant"))
        XCTAssertEqual(MediaDropPendingCopy.text(.dropToAttach, locale: "fr"), "Drop to attach")
    }

    func testIntakePrefersSpecificImagesOverGenericAndTextRepresentations() {
        for type: UTType in [.png, .jpeg, .heic, .gif, .webP, .tiff] {
            XCTAssertEqual(classify([.item, .data, .fileURL, .plainText, .image, type]),
                           .photo(typeIdentifier: type.identifier))
        }
        let privateImage = MediaAttachmentIntakePolicy.uiKitImageIdentifier
        XCTAssertEqual(MediaAttachmentIntakePolicy.classify(typeIdentifiers: [privateImage, UTType.data.identifier]),
                       .photo(typeIdentifier: privateImage))
        XCTAssertEqual(classify([.png, .gif]), .photo(typeIdentifier: UTType.gif.identifier))
        XCTAssertEqual(classify([.jpeg, .png]), .photo(typeIdentifier: UTType.jpeg.identifier))
        XCTAssertEqual(classify([.data, .image]), .photo(typeIdentifier: UTType.image.identifier))
        XCTAssertEqual(classify([.plainText, .image]), .textOnly)
    }

    func testIntakeRecognizesFilesAndKeepsExplicitDocumentsAboveTextFallbacks() {
        for type: UTType in [.pdf, .zip, .commaSeparatedText, .json, .mp3, .mpeg4Movie, .fileURL] {
            XCTAssertEqual(classify([.item, .data, .plainText, type]), .file(typeIdentifier: type.identifier))
        }
        for type: UTType in [.data, .content, .item] {
            XCTAssertEqual(classify([type]), .file(typeIdentifier: type.identifier))
        }
        XCTAssertEqual(classify([.fileURL, .pdf]), .file(typeIdentifier: UTType.pdf.identifier))
        XCTAssertEqual(classify([.item, .webArchive]), .file(typeIdentifier: UTType.webArchive.identifier))
    }

    func testIntakeKeepsClipboardTextAndLinksOutOfTheAttachmentTray() {
        for type: UTType in [.plainText, .utf8PlainText, .utf16PlainText, .text, .rtf, .flatRTFD, .html, .url] {
            XCTAssertEqual(classify([.data, .item, .content, type]), .textOnly)
        }
        XCTAssertEqual(classify([.url, .plainText, .html, .rtf]), .textOnly)
        XCTAssertEqual(classify([.url, .plainText, .fileURL]), .file(typeIdentifier: UTType.fileURL.identifier))
    }

    func testIntakeIgnoresSafariAndAppleNotesClipboardMetadata() {
        let textPayloads = [
            ["com.apple.webarchive", "public.html", "public.utf8-plain-text"],
            ["public.url", "public.url-name", "com.apple.linkpresentation.metadata", "public.utf8-plain-text"],
            ["com.apple.notes.richtext", "public.rtf", "public.utf8-plain-text"]
        ]
        for identifiers in textPayloads {
            XCTAssertEqual(MediaAttachmentIntakePolicy.classify(typeIdentifiers: identifiers), .textOnly)
        }
        XCTAssertEqual(classify([.sourceCode, .xml, .utf8PlainText]), .textOnly)
        XCTAssertEqual(MediaAttachmentIntakePolicy.classify(typeIdentifiers: ["com.adobe.pdf", "public.utf8-plain-text"]),
                       .file(typeIdentifier: "com.adobe.pdf"))
    }

    func testIntakeRoutesSVGAsAFileInsteadOfAPhoto() {
        let expected = MediaAttachmentIntakePolicy.Classification.file(typeIdentifier: UTType.svg.identifier)
        XCTAssertEqual(classify([.svg]), expected)
        XCTAssertEqual(classify([.image, .svg, .plainText]), expected)
        XCTAssertEqual(MediaAttachmentIntakePolicy.classifyFileURL(contentType: .svg, isRegularFile: true), expected)
    }

    func testIntakeRejectsDirectoriesEvenWhenProvidersAdvertiseFallbacks() {
        for type: UTType in [.folder, .directory, .volume, .package] {
            XCTAssertEqual(classify([.item, .data, .fileURL, .png, type]), .unsupported)
        }
        XCTAssertEqual(classify([]), .unsupported)
        XCTAssertEqual(MediaAttachmentIntakePolicy.classify(typeIdentifiers: ["com.example.unknown-type"]), .unsupported)
    }

    func testFileURLRoutingUsesRegularFileMetadata() {
        XCTAssertEqual(MediaAttachmentIntakePolicy.classifyFileURL(contentType: .heic, isRegularFile: true),
                       .photo(typeIdentifier: UTType.heic.identifier))
        for type: UTType in [.pdf, .plainText, .package] {
            XCTAssertEqual(MediaAttachmentIntakePolicy.classifyFileURL(contentType: type, isRegularFile: true),
                           .file(typeIdentifier: type.identifier))
        }
        XCTAssertEqual(MediaAttachmentIntakePolicy.classifyFileURL(contentType: nil, isRegularFile: true),
                       .file(typeIdentifier: UTType.data.identifier))
        for type: UTType in [.png, .package, .directory] {
            XCTAssertEqual(MediaAttachmentIntakePolicy.classifyFileURL(contentType: type, isRegularFile: false),
                           .unsupported)
        }
    }

    func testIntakeBatchRespectsExistingItemsAndReportsOverflow() {
        let exact = MediaAttachmentIntakePolicy.planBatch(incomingCount: 2, existingCount: 8)
        XCTAssertEqual(exact.admittedCount, 2)
        XCTAssertNil(exact.refusal)
        let excess = MediaAttachmentIntakePolicy.planBatch(incomingCount: 3, existingCount: 8)
        XCTAssertEqual(excess.admittedCount, 2)
        XCTAssertEqual(excess.refusal, .tooMany(limit: 10))
        let full = MediaAttachmentIntakePolicy.planBatch(incomingCount: 2, existingCount: 10)
        XCTAssertEqual(full.admittedCount, 0)
        XCTAssertEqual(full.refusal, .tooMany(limit: 10))
        let empty = MediaAttachmentIntakePolicy.planBatch(incomingCount: 0, existingCount: 11)
        XCTAssertEqual(empty.admittedCount, 0)
        XCTAssertNil(empty.refusal)
        let custom = MediaAttachmentIntakePolicy.planBatch(incomingCount: 3, existingCount: -1, maximumItems: 2)
        XCTAssertEqual(custom.admittedCount, 2)
        XCTAssertEqual(custom.refusal, .tooMany(limit: 2))
        XCTAssertEqual(MediaAttachmentIntakePolicy.pasteRoute(itemTypes: [[UTType.utf8PlainText.identifier]],
                                                              hasImages: false, accepts: true, scope: .all), .text)
        let withThumb = OutgoingChatAttachment(
            id: "thumb-1", kind: .image(width: 1200, height: 800, isAnimated: false),
            filePath: "/tmp/thumb-1/photo.jpg", thumbnailPath: "/tmp/thumb-1-thumbnail.jpg",
            thumbnailWidth: 800, thumbnailHeight: 533,
            filename: "photo.jpg", mimetype: "image/jpeg", byteSize: 42_000
        )
        XCTAssertEqual(withThumb.thumbnailWidth, 800)
        XCTAssertEqual(withThumb.thumbnailHeight, 533)
    }

    private func classify(_ types: [UTType]) -> MediaAttachmentIntakePolicy.Classification {
        MediaAttachmentIntakePolicy.classify(typeIdentifiers: types.map(\.identifier))
    }
}
