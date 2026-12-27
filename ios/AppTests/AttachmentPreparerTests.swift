@testable import AtumMobile
import AtumChat
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

final class AttachmentPreparerTests: XCTestCase {
    func testPreparePhotoBakesEXIFOrientationIntoJPEGPixels() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("attachment-preparer-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let preparer = AttachmentPreparer(folder: folder)

        let input = try orientationSixJPEG()
        let prepared = try await preparer.preparePhoto(
            data: input, suggestedFilename: "source.jpg", type: .jpeg,
            uploadLimit: AttachmentPreparer.fallbackUploadLimit
        )

        XCTAssertEqual(prepared.kind, .image(width: 90, height: 60, isAnimated: false))
        let output = try XCTUnwrap(Data(contentsOf: URL(fileURLWithPath: prepared.filePath)))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(output as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 90)
        XCTAssertEqual(image.height, 60)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let outputOrientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value
        XCTAssertTrue(outputOrientation == nil || outputOrientation == 1,
                      "re-encoded pixels must not retain a non-upright orientation")

        let rawSource = try XCTUnwrap(CGImageSourceCreateWithData(input as CFData, nil))
        let raw = try XCTUnwrap(CGImageSourceCreateImageAtIndex(rawSource, 0, nil))
        // EXIF 6 rotates the raw two-column image 90° clockwise:
        // [bottom-left, middle-left, top-left] / [bottom-right, middle-right, top-right].
        XCTAssertColor(pixel(image, x: 15, y: 15), near: pixel(raw, x: 15, y: 75))
        XCTAssertColor(pixel(image, x: 45, y: 15), near: pixel(raw, x: 15, y: 45))
        XCTAssertColor(pixel(image, x: 75, y: 15), near: pixel(raw, x: 15, y: 15))
        XCTAssertColor(pixel(image, x: 15, y: 45), near: pixel(raw, x: 45, y: 75))
        XCTAssertColor(pixel(image, x: 45, y: 45), near: pixel(raw, x: 45, y: 45))
        XCTAssertColor(pixel(image, x: 75, y: 45), near: pixel(raw, x: 45, y: 15))
    }

    func testPreparePhotoRejectsOversizedGIFBeforeReencodingFrames() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("attachment-preparer-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let preparer = AttachmentPreparer(folder: folder)
        let gif = try animatedGIF()

        do {
            _ = try await preparer.preparePhoto(data: gif, suggestedFilename: "loop.gif", type: .gif,
                                                 uploadLimit: UInt64(gif.count - 1))
            XCTFail("Expected an over-limit GIF to be rejected before frame re-encoding")
        } catch {
            XCTAssertEqual(error as? AttachmentPreparationFailure, .tooLargePhoto)
        }
    }

    func testAnimatedGIFFromFileKeepsItsFrames() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("loop.gif")
        try animatedGIF().write(to: source)
        let prepared = try await AttachmentPreparer(folder: folder).preparePhoto(
            url: source, suggestedFilename: nil, type: .gif, uploadLimit: AttachmentPreparer.fallbackUploadLimit)
        XCTAssertEqual(prepared.mimetype, "image/gif")
        let result = try XCTUnwrap(CGImageSourceCreateWithURL(URL(fileURLWithPath: prepared.filePath) as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(result), 2)
    }

    func testRemovalNeverTouchesPathsOutsideStagingAndNamesStayVisible() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let other = folder.appendingPathComponent("keep.pdf")
        let bytes = Data("keep".utf8)
        try bytes.write(to: other)
        let preparer = AttachmentPreparer(folder: folder.appendingPathComponent("staging", isDirectory: true))
        let external = OutgoingChatAttachment(id: UUID().uuidString.lowercased(), kind: .file,
                                              filePath: other.path, thumbnailPath: other.path,
                                              filename: "keep.pdf", mimetype: "application/pdf", byteSize: 4)
        await preparer.remove(external)
        XCTAssertEqual(try Data(contentsOf: other), bytes)
        for name in ["..", ".hidden.pdf", "file.p\0df", "../.."] {
            let staged = try await preparer.prepareFile(data: bytes, suggestedFilename: name,
                                                        type: .pdf, uploadLimit: 100)
            XCTAssertFalse(staged.filename.hasPrefix("."))
            XCTAssertFalse(staged.filename.contains("\0"))
            XCTAssertEqual(URL(fileURLWithPath: staged.filePath).lastPathComponent, staged.filename)
            await preparer.remove(staged)
        }
    }

    func testPreparePhotoKeepsAProposedNameInsideItsStagingDirectory() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("attachment-preparer-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let preparer = AttachmentPreparer(folder: folder)

        let prepared = try await preparer.preparePhoto(
            data: orientationSixJPEG(), suggestedFilename: "../../private/portrait.jpg", type: .jpeg,
            uploadLimit: AttachmentPreparer.fallbackUploadLimit
        )

        XCTAssertEqual((prepared.filename as NSString).lastPathComponent, prepared.filename)
        XCTAssertTrue(prepared.filename.hasPrefix("portrait."))
        let stagedURL = URL(fileURLWithPath: prepared.filePath).standardizedFileURL
        XCTAssertEqual(stagedURL.lastPathComponent, prepared.filename,
                       "MatrixRustSDK Timeline.sendAttachment derives the event filename from Path::file_name")
        XCTAssertEqual(stagedURL.deletingLastPathComponent().deletingLastPathComponent(),
                       folder.standardizedFileURL,
                       "staged attachment must stay inside its UUID subdirectory under the staging root")
        XCTAssertTrue(FileManager.default.fileExists(atPath: prepared.filePath))
        XCTAssertNotNil(prepared.thumbnailWidth)
        XCTAssertNotNil(prepared.thumbnailHeight)

        await preparer.remove(prepared)
        XCTAssertFalse(FileManager.default.fileExists(atPath: prepared.filePath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedURL.deletingLastPathComponent().path))
        if let thumb = prepared.thumbnailPath {
            XCTAssertFalse(FileManager.default.fileExists(atPath: thumb))
        }
    }

    func testPrepareVoiceNoteStagesInOwnedUUIDFolderAndCleansUp() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("attachment-preparer-voice-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let preparer = AttachmentPreparer(folder: folder)

        var bytes = Data(repeating: 0, count: 48)
        bytes.replaceSubrange(0..<4, with: "OggS".utf8)
        bytes[26] = 1
        bytes.replaceSubrange(28..<36, with: "OpusHead".utf8)
        let metadata = try XCTUnwrap(VoiceNoteMetadata(duration: 500, waveform: [20, 240, 35]))
        let note = try XCTUnwrap(OutgoingVoiceNote(bytes: bytes, metadata: metadata, filename: "Voice note.ogg"))
        let extra = try OutgoingChatAttachment.voiceExtraContentJSON(
            provider: .groq, encrypted: true, filename: note.filename
        )
        let prepared = try await preparer.prepareVoiceNote(note, extraContentJSON: extra)

        XCTAssertEqual(prepared.filename, "Voice note.ogg")
        XCTAssertEqual(prepared.mimetype, "audio/ogg")
        XCTAssertEqual(prepared.byteSize, UInt64(bytes.count))
        XCTAssertEqual(prepared.kind, .voice(durationMilliseconds: 500, waveform: [20, 240, 35], extraContentJSON: extra))
        XCTAssertEqual(URL(fileURLWithPath: prepared.filePath).lastPathComponent, "Voice note.ogg")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: prepared.filePath)), bytes)

        await preparer.remove(prepared)
        XCTAssertFalse(FileManager.default.fileExists(atPath: prepared.filePath))
    }

    func testPreparePhotoFromURLStreamsEXIFAndThumbnailDimensions() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("attachment-preparer-url-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sourceURL = folder.appendingPathComponent("IMG_4821.jpg")
        try orientationSixJPEG().write(to: sourceURL)

        let staging = folder.appendingPathComponent("staging", isDirectory: true)
        let preparer = AttachmentPreparer(folder: staging)
        let prepared = try await preparer.preparePhoto(
            url: sourceURL, suggestedFilename: nil, type: .jpeg,
            uploadLimit: AttachmentPreparer.fallbackUploadLimit
        )
        XCTAssertEqual(prepared.kind, .image(width: 90, height: 60, isAnimated: false))
        XCTAssertEqual(prepared.filename, "IMG_4821.jpg")
        XCTAssertEqual(URL(fileURLWithPath: prepared.filePath).lastPathComponent, "IMG_4821.jpg")
        XCTAssertEqual(prepared.thumbnailWidth, 90)
        XCTAssertEqual(prepared.thumbnailHeight, 60)
    }

    func testOpaquePNGScreenshotCompressesToJPEGWhileTransparentPNGStaysPNG() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("attachment-preparer-alpha-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let preparer = AttachmentPreparer(folder: folder)

        let opaquePNG = try pngData(alpha: 1.0)
        let opaquePrepared = try await preparer.preparePhoto(
            data: opaquePNG, suggestedFilename: "screenshot.png", type: .png,
            uploadLimit: AttachmentPreparer.fallbackUploadLimit
        )
        XCTAssertEqual(opaquePrepared.mimetype, "image/jpeg")
        XCTAssertEqual(opaquePrepared.filename, "screenshot.jpg")

        let transparentPNG = try pngData(alpha: 0.4)
        let transparentPrepared = try await preparer.preparePhoto(
            data: transparentPNG, suggestedFilename: "sticker.png", type: .png,
            uploadLimit: AttachmentPreparer.fallbackUploadLimit
        )
        XCTAssertEqual(transparentPrepared.mimetype, "image/png")
        XCTAssertEqual(transparentPrepared.filename, "sticker.png")
    }

    func testPrepareFilePreservesCleanFilenameAndMIMEUnderSubdirectory() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("attachment-preparer-file-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sourceURL = folder.appendingPathComponent("Quarterly Report.pdf")
        try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: sourceURL)

        let staging = folder.appendingPathComponent("staging", isDirectory: true)
        let preparer = AttachmentPreparer(folder: staging)
        let prepared = try await preparer.prepareFile(
            url: sourceURL, uploadLimit: AttachmentPreparer.fallbackUploadLimit
        )
        XCTAssertEqual(prepared.kind, .file)
        XCTAssertEqual(prepared.filename, "Quarterly Report.pdf")
        XCTAssertEqual(prepared.mimetype, "application/pdf")
        XCTAssertEqual(URL(fileURLWithPath: prepared.filePath).lastPathComponent, "Quarterly Report.pdf")
    }

    private func pngData(alpha: CGFloat) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: alpha))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            output, UTType.png.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func orientationSixJPEG() throws -> Data {
        let image = try colorGridImage()
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func animatedGIF() throws -> Data {
        let image = try colorGridImage()
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            output, UTType.gif.identifier as CFString, 2, nil
        ))
        for _ in 0..<2 {
            CGImageDestinationAddImage(destination, image, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1],
            ] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func colorGridImage() throws -> CGImage {
        let width = 60
        let height = 90
        let colors: [CGColor] = [
            .init(red: 1, green: 0, blue: 0, alpha: 1), .init(red: 0, green: 1, blue: 0, alpha: 1),
            .init(red: 0, green: 0, blue: 1, alpha: 1), .init(red: 1, green: 1, blue: 0, alpha: 1),
            .init(red: 0, green: 1, blue: 1, alpha: 1), .init(red: 1, green: 0, blue: 1, alpha: 1),
        ]
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        for row in 0..<3 {
            for column in 0..<2 {
                context.setFillColor(colors[row * 2 + column])
                context.fill(CGRect(x: column * 30, y: (2 - row) * 30, width: 30, height: 30))
            }
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) -> (Int, Int, Int) {
        let data = NSMutableData(length: 4)!
        let context = CGContext(
            data: data.mutableBytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.translateBy(x: -CGFloat(x), y: CGFloat(y) - CGFloat(image.height) + 1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = data.mutableBytes.assumingMemoryBound(to: UInt8.self)
        return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]))
    }

    private func XCTAssertColor(_ actual: (Int, Int, Int), near expected: (Int, Int, Int),
                                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThanOrEqual(abs(actual.0 - expected.0), 40, file: file, line: line)
        XCTAssertLessThanOrEqual(abs(actual.1 - expected.1), 40, file: file, line: line)
        XCTAssertLessThanOrEqual(abs(actual.2 - expected.2), 40, file: file, line: line)
    }
}
