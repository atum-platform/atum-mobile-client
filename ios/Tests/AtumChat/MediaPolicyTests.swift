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
    /// or Files: a closed-files room, a read-only room, a hidden composer and
    /// an app chat (its `+` holds the app's own actions).
    func testDropAndPasteAttachmentsCloseByThePlusButtonsRoomRules() {
        for kind: RoomKind in [.person, .group, .assistant] {
            XCTAssertFalse(MediaAttachmentIntakePolicy.attachmentsClosed(
                kind: kind, hasClosedReason: false, isReadOnly: false, isComposerHidden: false), "\(kind)")
            XCTAssertTrue(MediaAttachmentIntakePolicy.attachmentsClosed(
                kind: kind, hasClosedReason: true, isReadOnly: false, isComposerHidden: false))
            XCTAssertTrue(MediaAttachmentIntakePolicy.attachmentsClosed(
                kind: kind, hasClosedReason: false, isReadOnly: true, isComposerHidden: false))
            XCTAssertTrue(MediaAttachmentIntakePolicy.attachmentsClosed(
                kind: kind, hasClosedReason: false, isReadOnly: false, isComposerHidden: true))
        }
        XCTAssertTrue(MediaAttachmentIntakePolicy.attachmentsClosed(
            kind: .appBot, hasClosedReason: false, isReadOnly: false, isComposerHidden: false))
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
    }

    private func classify(_ types: [UTType]) -> MediaAttachmentIntakePolicy.Classification {
        MediaAttachmentIntakePolicy.classify(typeIdentifiers: types.map(\.identifier))
    }
}
