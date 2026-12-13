@testable import AtumMobile
import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest

/// The inline name and photo editing at the top of Settings: what is written,
/// when, and what the person is told. The view only draws this state.
@MainActor
final class AccountProfileEditorTests: XCTestCase {
    private final class Recorder {
        var names = [String]()
        var photos = [AccountProfilePhoto?]()
        var result = AccountProfileSaveResult.saved
    }

    private func nameSaver(_ recorder: Recorder) -> @MainActor (String) async -> AccountProfileSaveResult {
        { name in
            recorder.names.append(name)
            return recorder.result
        }
    }

    private func photoSaver(_ recorder: Recorder)
        -> @MainActor (AccountProfilePhoto?) async -> AccountProfileSaveResult {
        { photo in
            recorder.photos.append(photo)
            return recorder.result
        }
    }

    private func scalars(_ count: Int) -> String {
        String(repeating: "ạ", count: count)
    }

    /// `XCTAssertEqual` cannot await, so the commit is awaited here.
    private func expectCommit(_ editor: AccountProfileEditor,
                              _ trigger: AccountProfileEditor.Trigger,
                              _ recorder: Recorder,
                              _ expected: AccountProfileEditor.Outcome,
                              file: StaticString = #filePath, line: UInt = #line) async {
        let outcome = await editor.commit(trigger, save: nameSaver(recorder))
        XCTAssertEqual(outcome, expected, file: file, line: line)
    }

    // MARK: Unchanged names are never written

    func testAnUntouchedNameNeverWritesWhateverEndsTheEdit() async {
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: "Minh")
        for trigger in [AccountProfileEditor.Trigger.focusLost, .submit, .disappear] {
            await expectCommit(editor, trigger, recorder, .unchanged)
        }
        XCTAssertEqual(recorder.names, [])
        XCTAssertEqual(editor.nameStatus, .idle)
        XCTAssertEqual(editor.draft, "Minh")
    }

    func testALongServerNameIsNeitherCutNorRewrittenWhenLeftAlone() async {
        // The server may hold a name longer than the desktop's rule (it
        // accepts up to 128 characters when reading). Focusing the field and
        // leaving it must not touch it.
        let long = scalars(80)
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: long)
        editor.seed(long, isEditing: false)

        XCTAssertEqual(editor.draft.unicodeScalars.count, 80)
        await expectCommit(editor, .focusLost, recorder, .unchanged)
        await expectCommit(editor, .disappear, recorder, .unchanged)
        XCTAssertEqual(recorder.names, [])
        XCTAssertEqual(editor.draft.unicodeScalars.count, 80, "the field was shortened")
        XCTAssertEqual(editor.nameStatus, .idle)
    }

    func testReturnOnTheUntouchedNameAsksForNothing() async {
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: "Minh")
        await expectCommit(editor, .submit, recorder, .unchanged)
        XCTAssertEqual(recorder.names, [])
        XCTAssertEqual(editor.nameStatus, .idle)
    }

    func testTypingAndRestoringTheSavedNameWritesNothing() async {
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: "Minh")
        editor.edit("Minhh")
        editor.edit("Minh")
        await expectCommit(editor, .focusLost, recorder, .unchanged)
        XCTAssertEqual(recorder.names, [])
    }

    // MARK: Names outside the rule are refused, never cut down

    func testAnOverLimitNameIsRejectedWithNothingWrittenAndNothingCut() async {
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: "Minh")
        let tooLong = scalars(AccountProfileName.maximumLength + 1)
        editor.edit(tooLong)

        for trigger in [AccountProfileEditor.Trigger.submit, .focusLost, .disappear] {
            await expectCommit(editor, trigger, recorder, .rejected)
            XCTAssertEqual(editor.nameStatus, .rejected)
            XCTAssertEqual(editor.draft, tooLong, "the typed name was shortened")
        }
        XCTAssertEqual(recorder.names, [])
        XCTAssertEqual(editor.savedName, "Minh")
    }

    func testEditingALongServerNameIsHeldToTheRuleToo() async {
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: scalars(80))
        editor.edit(scalars(79))
        await expectCommit(editor, .focusLost, recorder, .rejected)
        XCTAssertEqual(recorder.names, [])

        editor.edit(scalars(64))
        await expectCommit(editor, .focusLost, recorder, .saved)
        XCTAssertEqual(recorder.names, [scalars(64)])
    }

    func testANameAtTheLimitSaves() async {
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: "Minh")
        editor.edit(scalars(AccountProfileName.maximumLength))
        await expectCommit(editor, .submit, recorder, .saved)
        XCTAssertEqual(recorder.names.count, 1)
    }

    func testAControlCharacterIsRejected() async {
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: "Minh")
        editor.edit("Mi\u{0007}nh")
        await expectCommit(editor, .focusLost, recorder, .rejected)
        XCTAssertEqual(recorder.names, [])
    }

    func testTypingClearsAMessageAboutTheLastAttempt() async {
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: "Minh")
        editor.edit(scalars(65))
        _ = await editor.commit(.focusLost, save: nameSaver(recorder))
        XCTAssertEqual(editor.nameStatus, .rejected)
        editor.edit(scalars(60))
        XCTAssertEqual(editor.nameStatus, .idle)
    }

    // MARK: Empty names

    func testReturnOnAnEmptiedNameAsksForOneAndKeepsTheFieldEmpty() async {
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: "Minh")
        editor.edit("   ")
        await expectCommit(editor, .submit, recorder, .required)
        XCTAssertEqual(editor.nameStatus, .required)
        XCTAssertEqual(editor.draft, "   ")
        XCTAssertEqual(recorder.names, [])
    }

    func testLeavingAnEmptiedNameRestoresTheSavedOne() async {
        let recorder = Recorder()
        for trigger in [AccountProfileEditor.Trigger.focusLost, .disappear] {
            let editor = AccountProfileEditor(savedName: "Minh")
            editor.edit("")
            await expectCommit(editor, trigger, recorder, .unchanged)
            XCTAssertEqual(editor.draft, "Minh")
            XCTAssertEqual(editor.nameStatus, .idle)
        }
        XCTAssertEqual(recorder.names, [])
    }

    func testTheBlurThatFollowsReturnKeepsTheRequestForAName() async {
        // Return resigns the field, so a focus-lost commit arrives right after.
        // It must not undo the "Enter a name." the person was just shown.
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: "Minh")
        editor.edit("")
        _ = await editor.commit(.submit, save: nameSaver(recorder))
        await expectCommit(editor, .focusLost, recorder, .required)
        XCTAssertEqual(editor.nameStatus, .required)
        XCTAssertEqual(editor.draft, "")
        XCTAssertEqual(recorder.names, [])
    }

    func testReturnOnANameTheProfileNeverHadAsksForOne() async {
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: "")
        await expectCommit(editor, .submit, recorder, .required)
        // The blur that follows Return leaves the request standing.
        await expectCommit(editor, .focusLost, recorder, .unchanged)
        XCTAssertEqual(editor.nameStatus, .required)
        editor.edit("Binh")
        XCTAssertEqual(editor.nameStatus, .idle)
        XCTAssertEqual(recorder.names, [])
    }

    // MARK: Saving

    func testANameIsTrimmedAndCollapsedBeforeItIsWritten() async {
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: "Minh")
        editor.edit("  Binh \n  Nguyen  ")
        await expectCommit(editor, .focusLost, recorder, .saved)
        XCTAssertEqual(recorder.names, ["Binh Nguyen"])
        XCTAssertEqual(editor.draft, "Binh Nguyen")
        XCTAssertEqual(editor.savedName, "Binh Nguyen")
        XCTAssertEqual(editor.nameStatus, .idle)
    }

    func testAFailedWriteKeepsWhatWasTypedAndSaysSo() async {
        let recorder = Recorder()
        recorder.result = .failed
        let editor = AccountProfileEditor(savedName: "Minh")
        editor.edit("Binh")
        await expectCommit(editor, .focusLost, recorder, .failed)
        XCTAssertEqual(editor.nameStatus, .failed)
        XCTAssertEqual(editor.draft, "Binh")
        XCTAssertEqual(editor.savedName, "Minh")

        // Trying again is just committing again.
        recorder.result = .saved
        await expectCommit(editor, .submit, recorder, .saved)
        XCTAssertEqual(recorder.names, ["Binh", "Binh"])
        XCTAssertEqual(editor.savedName, "Binh")
    }

    // MARK: Leaving the screen

    func testLeavingTheScreenSavesAnEditThatNeverLostFocus() async {
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: "Minh")
        editor.edit("Binh")
        await expectCommit(editor, .disappear, recorder, .saved)
        XCTAssertEqual(recorder.names, ["Binh"])
    }

    func testReturnThenBlurThenLeavingWritesOnce() async {
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: "Minh")
        editor.edit("Binh")
        await expectCommit(editor, .submit, recorder, .saved)
        await expectCommit(editor, .focusLost, recorder, .unchanged)
        await expectCommit(editor, .disappear, recorder, .unchanged)
        XCTAssertEqual(recorder.names, ["Binh"])
    }

    func testACommitWhileAnotherIsInFlightWritesNothingMore() async {
        let recorder = Recorder()
        var release: CheckedContinuation<Void, Never>?
        let slow: @MainActor (String) async -> AccountProfileSaveResult = { name in
            recorder.names.append(name)
            await withCheckedContinuation { release = $0 }
            return .saved
        }
        let editor = AccountProfileEditor(savedName: "Minh")
        editor.edit("Binh")

        let first = Task { await editor.commit(.focusLost, save: slow) }
        for _ in 0..<20 where editor.nameStatus != .saving { await Task.yield() }
        XCTAssertEqual(editor.nameStatus, .saving)

        let second = await editor.commit(.disappear, save: slow)
        XCTAssertEqual(second, .busy)
        editor.edit("Other")
        XCTAssertEqual(editor.draft, "Binh", "the field is locked while the name is being saved")

        release?.resume()
        let firstOutcome = await first.value
        XCTAssertEqual(firstOutcome, .saved)
        XCTAssertEqual(recorder.names, ["Binh"])
        XCTAssertEqual(editor.nameStatus, .idle)
    }

    // MARK: Seeding

    func testTheSavedNameFillsTheFieldUnlessThePersonIsTyping() {
        let editor = AccountProfileEditor()
        editor.seed("An", isEditing: false)
        XCTAssertEqual(editor.draft, "An")

        editor.edit("Binh")
        editor.seed("Cuong", isEditing: true)
        XCTAssertEqual(editor.draft, "Binh")
        XCTAssertEqual(editor.savedName, "Cuong")

        editor.seed("Dung", isEditing: false)
        XCTAssertEqual(editor.draft, "Dung")
        XCTAssertEqual(editor.nameStatus, .idle)
    }

    // MARK: Photo

    func testRemovingThePhotoWritesNil() async {
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: "Minh")
        let result = await editor.savePhoto(nil, save: photoSaver(recorder))
        XCTAssertEqual(result, .saved)
        XCTAssertEqual(recorder.photos.count, 1)
        XCTAssertNil(recorder.photos[0])
        XCTAssertEqual(editor.photoStatus, .idle)
    }

    func testAPhotoIsWrittenAsPrepared() async {
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: "Minh")
        let photo = AccountProfilePhoto(mimeType: "image/jpeg", data: Data([1, 2, 3]))
        let result = await editor.savePhoto(photo, save: photoSaver(recorder))
        XCTAssertEqual(result, .saved)
        XCTAssertEqual(recorder.photos.first ?? nil, photo)
    }

    func testAFailedPhotoWriteIsReported() async {
        let recorder = Recorder()
        recorder.result = .failed
        let editor = AccountProfileEditor(savedName: "Minh")
        let result = await editor.savePhoto(nil, save: photoSaver(recorder))
        XCTAssertEqual(result, .failed)
        XCTAssertEqual(editor.photoStatus, .failed)
    }

    func testAPhotoThatCannotBeReadIsNotCalledTheWrongFormat() {
        let editor = AccountProfileEditor(savedName: "Minh")
        editor.photoUnreadable()
        XCTAssertEqual(editor.photoStatus, .unreadable)
        editor.photoTooLarge()
        XCTAssertEqual(editor.photoStatus, .tooLarge)
        editor.photoChoiceStarted()
        XCTAssertEqual(editor.photoStatus, .opening)
    }

    func testASecondPhotoWriteWhileOneIsInFlightStartsNothing() async {
        let recorder = Recorder()
        var release: CheckedContinuation<Void, Never>?
        let slow: @MainActor (AccountProfilePhoto?) async -> AccountProfileSaveResult = { photo in
            recorder.photos.append(photo)
            await withCheckedContinuation { release = $0 }
            return .saved
        }
        let editor = AccountProfileEditor(savedName: "Minh")
        let first = Task { await editor.savePhoto(nil, save: slow) }
        for _ in 0..<20 where editor.photoStatus != .uploading { await Task.yield() }
        XCTAssertEqual(editor.photoStatus, .uploading)

        let second = await editor.savePhoto(nil, save: slow)
        XCTAssertNil(second)
        release?.resume()
        let firstResult = await first.value
        XCTAssertEqual(firstResult, .saved)
        XCTAssertEqual(recorder.photos.count, 1)
    }

    // MARK: Choosing and framing a photo

    /// Regression (12 Dec 2026): with a photo already set, the avatar is a
    /// menu, and its "Change photo" was a `PhotosPicker` inside that menu. The
    /// picker went away with the menu, so the item did nothing. Both entries
    /// now ask the editor, and the header presents the library itself.
    func testChangePhotoWithAnExistingAvatarOpensTheLibraryFromTheHeader() throws {
        let editor = AccountProfileEditor(savedName: "Minh")
        XCTAssertFalse(editor.isChoosingPhoto)
        editor.choosePhoto()
        XCTAssertTrue(editor.isChoosingPhoto)

        let header = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/Account/AccountProfileHeader.swift"), encoding: .utf8)
        XCTAssertFalse(header.contains("PhotosPicker("),
                       "a PhotosPicker view inside the photo Menu is torn down with the menu")
        XCTAssertEqual(header.components(separatedBy: ".photosPicker(isPresented:").count - 1, 1)
        // The menu's Change photo and the bare avatar (no photo yet).
        XCTAssertEqual(header.components(separatedBy: "editor.choosePhoto()").count - 1, 2)
        XCTAssertTrue(header.contains("identifierPrefix + \".photo.change\""))
    }

    func testNothingOpensWhileAPhotoIsReadFramedOrWritten() async throws {
        let editor = AccountProfileEditor(savedName: "Minh")
        editor.photoChoiceStarted()
        editor.choosePhoto()
        XCTAssertFalse(editor.isChoosingPhoto, "opening")

        editor.photoOpened(try XCTUnwrap(AccountPhotoCrop.decode(try jpeg(width: 64, height: 64))))
        editor.choosePhoto()
        XCTAssertFalse(editor.isChoosingPhoto, "framing")
        editor.cancelCrop()

        var release: CheckedContinuation<Void, Never>?
        let slow: @MainActor (AccountProfilePhoto?) async -> AccountProfileSaveResult = { _ in
            await withCheckedContinuation { release = $0 }
            return .saved
        }
        let write = Task { await editor.savePhoto(nil, save: slow) }
        for _ in 0..<20 where editor.photoStatus != .uploading { await Task.yield() }
        editor.choosePhoto()
        XCTAssertFalse(editor.isChoosingPhoto, "uploading")
        release?.resume()
        _ = await write.value
        editor.choosePhoto()
        XCTAssertTrue(editor.isChoosingPhoto)
    }

    func testCancellingTheCropWritesNothingAndTheSamePhotoCanBeChosenAgain() throws {
        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: "Minh")
        let data = try jpeg(width: 300, height: 200)
        for _ in 0..<2 {
            editor.choosePhoto()
            XCTAssertTrue(editor.isChoosingPhoto)
            editor.isChoosingPhoto = false // the library closes on a pick
            editor.photoChoiceStarted()
            XCTAssertEqual(editor.photoStatus, .opening)
            editor.photoOpened(try XCTUnwrap(AccountPhotoCrop.decode(data)))
            XCTAssertNotNil(editor.crop)
            XCTAssertEqual(editor.photoStatus, .idle)
            editor.cancelCrop()
            XCTAssertNil(editor.crop)
        }
        XCTAssertTrue(recorder.photos.isEmpty)
        XCTAssertNil(editor.confirmCrop(CGRect(x: 0, y: 0, width: 10, height: 10)),
                     "nothing waits after Cancel")
    }

    func testUsePhotoWritesExactlyTheFramedSquare() async throws {
        // Left half red, right half blue; the circle is moved fully right.
        let data = try jpeg(width: 400, height: 200) { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
            UIColor.blue.setFill()
            context.fill(CGRect(x: 200, y: 0, width: 200, height: 200))
        }
        let crop = try XCTUnwrap(AccountPhotoCrop.decode(data))
        var geometry = AvatarCropGeometry(pixelSize: crop.pixelSize)
        geometry.pan(from: geometry.center, by: CGSize(width: -10_000, height: 0), viewport: 300)
        XCTAssertEqual(geometry.cropRect, CGRect(x: 200, y: 0, width: 200, height: 200))

        let recorder = Recorder()
        let editor = AccountProfileEditor(savedName: "Minh")
        editor.photoChoiceStarted()
        editor.photoOpened(crop)
        XCTAssertTrue(recorder.photos.isEmpty, "nothing is written before Use photo")
        let photo = try XCTUnwrap(editor.confirmCrop(geometry.cropRect))
        XCTAssertNil(editor.crop)
        XCTAssertEqual(photo.mimeType, "image/jpeg")
        let image = try XCTUnwrap(UIImage(data: photo.data)?.cgImage)
        XCTAssertEqual(image.width, image.height)
        XCTAssertEqual(image.width, 200)
        let centre = try pixel(of: image, x: image.width / 2, y: image.height / 2)
        XCTAssertGreaterThan(centre.blue, 200)
        XCTAssertLessThan(centre.red, 60)

        let result = await editor.savePhoto(photo, save: photoSaver(recorder))
        XCTAssertEqual(result, .saved)
        XCTAssertEqual(recorder.photos, [photo])
    }

    func testAFramingThatCannotBeEncodedSaysSoAndWritesNothing() throws {
        let editor = AccountProfileEditor(savedName: "Minh")
        editor.photoChoiceStarted()
        editor.photoOpened(try XCTUnwrap(AccountPhotoCrop.decode(try jpeg(width: 64, height: 64))))
        XCTAssertNil(editor.confirmCrop(CGRect(x: 0, y: 0, width: CGFloat.nan, height: 10)))
        XCTAssertEqual(editor.photoStatus, .unreadable)
        XCTAssertNil(editor.crop)
    }

    func testAPickedPhotoIsReadUprightBoundedAndUnreadableIsNil() throws {
        // Stored 300 x 100 with EXIF orientation 6 (rotate 90° clockwise): shown 100 x 300.
        let sideways = try jpeg(width: 300, height: 100, orientation: 6)
        let upright = try XCTUnwrap(AccountPhotoCrop.decode(sideways))
        XCTAssertEqual(upright.pixelSize, CGSize(width: 100, height: 300))

        let large = try XCTUnwrap(AccountPhotoCrop.decode(try jpeg(width: 1_200, height: 400),
                                                          maxPixelSide: 512))
        XCTAssertEqual(max(large.image.width, large.image.height), 512)
        XCTAssertEqual(AccountPhotoCrop.maxPixelSide, 2_048)

        XCTAssertNil(AccountPhotoCrop.decode(Data()))
        XCTAssertNil(AccountPhotoCrop.decode(Data("not a photo".utf8)))
    }

    func testTheCropCircleNeverLeavesThePhoto() {
        var geometry = AvatarCropGeometry(pixelSize: CGSize(width: 400, height: 200))
        XCTAssertEqual(geometry.cropRect, CGRect(x: 100, y: 0, width: 200, height: 200))

        // A 300 pt circle shows 200 px: 1.5 pt per pixel, so 150 pt is 100 px.
        geometry.pan(from: geometry.center, by: CGSize(width: 150, height: 40), viewport: 300)
        XCTAssertEqual(geometry.cropRect, CGRect(x: 0, y: 0, width: 200, height: 200))

        // Zoom stops where the circle would span fewer than 128 photo pixels.
        geometry.setZoom(10)
        XCTAssertEqual(geometry.zoom, 200 / 128, accuracy: 0.0001)
        geometry.setCenter(CGPoint(x: 10_000, y: -10_000))
        XCTAssertEqual(geometry.cropRect.maxX, 400, accuracy: 0.0001)
        XCTAssertEqual(geometry.cropRect.minY, 0, accuracy: 0.0001)
        geometry.setZoom(0.2)
        XCTAssertEqual(geometry.zoom, 1)
        XCTAssertEqual(geometry.cropRect, CGRect(x: 200, y: 0, width: 200, height: 200))

        // Too small to zoom into: the slider is hidden.
        XCTAssertEqual(AvatarCropGeometry(pixelSize: CGSize(width: 100, height: 90)).maximumZoom, 1)
    }

    func testAPinchKeepsThePhotoUnderTheFingers() {
        let start = AvatarCropGeometry(pixelSize: CGSize(width: 2_000, height: 1_000))
        var geometry = start
        // 60 pt right of the circle's centre at 0.3 pt per pixel is pixel 1,200.
        geometry.pinch(from: start, magnification: 2, anchor: CGSize(width: 60, height: 0), viewport: 300)
        XCTAssertEqual(geometry.zoom, 2)
        XCTAssertEqual(geometry.center.x, 1_100, accuracy: 0.0001)
        XCTAssertEqual(geometry.center.y, 500, accuracy: 0.0001)
        let frame = geometry.imageFrame(viewport: 300, around: CGPoint(x: 150, y: 150))
        XCTAssertEqual(frame.minX + 1_200 * geometry.scale(viewport: 300), 210, accuracy: 0.0001)
    }

    private func jpeg(width: Int, height: Int, orientation: Int? = nil,
                      draw: ((CGContext) -> Void)? = nil) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
            .image { context in
                if let draw {
                    draw(context.cgContext)
                } else {
                    UIColor.gray.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                }
            }
        let cgImage = try XCTUnwrap(image.cgImage)
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func pixel(of image: CGImage, x: Int, y: Int) throws -> (red: UInt8, green: UInt8, blue: UInt8) {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                              bytesPerRow: 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // Draw so the wanted pixel lands on the single-pixel canvas (CG's y is up).
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return (bytes[0], bytes[1], bytes[2])
    }

    // MARK: The rule itself

    func testTheNameRuleIsTheDesktops() {
        XCTAssertEqual(AccountProfileName.validate("  Minh  "), .valid("Minh"))
        XCTAssertEqual(AccountProfileName.validate("An Example"), .valid("An Example"))
        XCTAssertEqual(AccountProfileName.validate("Mi\nnh"), .valid("Mi nh"))
        XCTAssertEqual(AccountProfileName.validate("   "), .empty)
        XCTAssertEqual(AccountProfileName.validate(""), .empty)
        XCTAssertEqual(AccountProfileName.validate(scalars(64)), .valid(scalars(64)))
        XCTAssertEqual(AccountProfileName.validate(scalars(65)), .invalid)
        XCTAssertEqual(AccountProfileName.validate("Mi\u{0000}nh"), .invalid)
        // Length counts Unicode scalars, as the desktop counts code points: 33
        // letters written as a base and a combining dot are 66 scalars.
        XCTAssertEqual(AccountProfileName.validate(String(repeating: "a\u{0323}", count: 33)), .invalid)
        XCTAssertEqual(AccountProfileName.validate(String(repeating: "a\u{0323}", count: 32)),
                       .valid(String(repeating: "a\u{0323}", count: 32)))
    }
}
