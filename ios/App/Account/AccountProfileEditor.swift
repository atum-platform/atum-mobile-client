import Foundation
import ImageIO
import Observation
import UIKit

/// What the inline profile editing decides, apart from drawing it. The header
/// view owns focus, the photo picker and the picture; whether a name or a photo
/// is written, and what the person is told, lives here so it can be tested.
///
/// The rules, in short:
/// - A name nobody changed is never written, however the server spells it (it
///   may be longer than the rule below allows).
/// - A name outside the desktop's rule is refused with the existing error and
///   never cut down to fit.
/// - Return on an empty name asks for one; leaving the field empty restores the
///   saved name.
/// - A failed write keeps what was typed and says so.
/// - Committing is idempotent: Return, the field losing focus and the screen
///   going away may all commit the same edit, and it is written at most once.
/// - A chosen photo is framed in the crop screen first; nothing is written
///   until "Use photo", and Cancel writes nothing.
@MainActor
@Observable
final class AccountProfileEditor {
    enum NameStatus: Equatable {
        case idle
        case saving
        /// Return on an empty name: "Enter a name."
        case required
        /// The name as typed cannot be saved (over the limit, or a control
        /// character). Nothing was written; the draft stays so it can be fixed.
        case rejected
        /// The server or the network refused the write. The draft stays.
        case failed
    }

    enum PhotoStatus: Equatable {
        case idle
        /// The chosen photo is being read for the crop screen.
        case opening
        case uploading
        /// The chosen photo could not be read or opened as an image.
        case unreadable
        /// Still over 2 MB after the phone shrank it.
        case tooLarge
        /// The write did not go through.
        case failed
    }

    /// What ended the edit.
    enum Trigger: Equatable {
        /// Return on the keyboard.
        case submit
        /// The field lost focus.
        case focusLost
        /// The header went away (Back, Close, a pushed page).
        case disappear
    }

    enum Outcome: Equatable {
        /// Nothing to write: the field holds the saved name.
        case unchanged
        case saved
        case failed
        /// Not written. After Return the keyboard should stay up so the name
        /// can be fixed.
        case required
        case rejected
        /// A write is already in flight.
        case busy
    }

    /// What the field shows.
    private(set) var draft: String
    /// The name the profile holds.
    private(set) var savedName: String
    private(set) var nameStatus = NameStatus.idle
    private(set) var photoStatus = PhotoStatus.idle
    /// The photo library is open. The header presents it from itself, never
    /// from inside the photo menu: a `PhotosPicker` inside a `Menu` goes away
    /// with the menu, so "Change photo" on an existing avatar did nothing
    /// (12 Dec 2026).
    var isChoosingPhoto = false
    /// The photo waiting in the crop screen. Nothing has been written.
    private(set) var crop: AccountPhotoCrop?

    init(savedName: String = "") {
        self.savedName = savedName
        draft = savedName
    }

    // MARK: Name

    /// The profile's saved name arrived (the header appeared, or the name
    /// changed under it). It becomes the field's text unless the person is in
    /// the middle of typing or a write is in flight.
    func seed(_ name: String, isEditing: Bool) {
        savedName = name
        guard !isEditing, nameStatus != .saving else { return }
        draft = name
        nameStatus = .idle
    }

    /// The person typed. Typing clears whatever the last attempt said.
    func edit(_ text: String) {
        guard nameStatus != .saving, text != draft else { return }
        draft = text
        nameStatus = .idle
    }

    func commit(_ trigger: Trigger,
                save: @MainActor (String) async -> AccountProfileSaveResult) async -> Outcome {
        guard nameStatus != .saving else { return .busy }

        // The field still holds exactly what the profile holds. Never write it.
        if draft == savedName {
            if draft.isEmpty, trigger == .submit {
                nameStatus = .required
                return .required
            }
            // The blur that follows Return keeps "Enter a name." on screen.
            if nameStatus != .required { nameStatus = .idle }
            return .unchanged
        }

        switch AccountProfileName.validate(draft) {
        case .empty:
            if trigger != .submit, nameStatus != .required {
                // Cleared, then left: the saved name comes back.
                draft = savedName
                nameStatus = .idle
                return .unchanged
            }
            nameStatus = .required
            return .required
        case .invalid:
            nameStatus = .rejected
            return .rejected
        case let .valid(name):
            draft = name
            if name == savedName {
                nameStatus = .idle
                return .unchanged
            }
            nameStatus = .saving
            switch await save(name) {
            case .saved:
                savedName = name
                nameStatus = .idle
                return .saved
            case .failed:
                nameStatus = .failed
                return .failed
            }
        }
    }

    // MARK: Photo

    /// The photo, or Change photo in its menu: both open the library the
    /// same way. Nothing opens while a photo is being read, framed or written.
    func choosePhoto() {
        guard photoStatus != .uploading, photoStatus != .opening, crop == nil else { return }
        isChoosingPhoto = true
    }

    /// A photo was picked; a new choice starts clean while it is read.
    func photoChoiceStarted() {
        if photoStatus != .uploading { photoStatus = .opening }
    }

    /// The picked photo is readable: the crop screen shows it.
    func photoOpened(_ crop: AccountPhotoCrop) {
        guard photoStatus == .opening else { return }
        photoStatus = .idle
        self.crop = crop
    }

    /// Cancel in the crop screen: the photo is dropped and nothing is written.
    func cancelCrop() {
        crop = nil
    }

    /// "Use photo": the framed square, re-encoded for upload. Nil when it could
    /// not be encoded (the status says why) or nothing was waiting.
    func confirmCrop(_ rect: CGRect) -> AccountProfilePhoto? {
        guard let crop else { return nil }
        self.crop = nil
        do {
            let prepared = try AssistantAvatarPhoto.prepare(UIImage(cgImage: crop.image), crop: rect)
            guard let bytes = Data(base64Encoded: prepared.base64) else {
                photoUnreadable()
                return nil
            }
            return AccountProfilePhoto(mimeType: prepared.type.rawValue, data: bytes)
        } catch AssistantAvatarPhoto.Failure.tooLarge {
            photoTooLarge()
        } catch {
            photoUnreadable()
        }
        return nil
    }

    func photoUnreadable() { photoStatus = .unreadable }

    func photoTooLarge() { photoStatus = .tooLarge }

    /// Writes a photo, or removes it with nil. Nil result: a write was already
    /// in flight, so nothing was started.
    func savePhoto(_ photo: AccountProfilePhoto?,
                   save: @MainActor (AccountProfilePhoto?) async -> AccountProfileSaveResult)
        async -> AccountProfileSaveResult? {
        guard photoStatus != .uploading else { return nil }
        photoStatus = .uploading
        let result = await save(photo)
        photoStatus = result == .saved ? .idle : .failed
        return result
    }
}

/// A picked photo, upright and bounded, waiting in the crop screen.
///
/// ImageIO decodes it straight to at most `maxPixelSide` on its long side, so
/// a 48 MP library photo never sits in memory at full size, and bakes in its
/// EXIF orientation, so a portrait taken sideways is framed upright. The
/// options are the ones `DecodedAvatar.decode` uses for every avatar.
struct AccountPhotoCrop: Identifiable, @unchecked Sendable {
    /// Twice the 1,024 px upload, so the photo stays sharp when zoomed in.
    static let maxPixelSide = 2_048

    let id = UUID()
    /// Immutable once made, so it may cross actors.
    let image: CGImage

    var pixelSize: CGSize { CGSize(width: image.width, height: image.height) }

    /// What the header calls: the decode runs off the main actor.
    static func open(_ data: Data) async -> AccountPhotoCrop? {
        await Task.detached(priority: .userInitiated) { decode(data) }.value
    }

    static func decode(_ data: Data, maxPixelSide: Int = AccountPhotoCrop.maxPixelSide) -> AccountPhotoCrop? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, [
                kCGImageSourceShouldCache: false,
              ] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSide,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary),
              image.width > 0, image.height > 0 else { return nil }
        return AccountPhotoCrop(image: image)
    }
}

/// Where the crop circle sits on the photo. Kept in the photo's own pixels,
/// so it does not move when the screen turns or the circle changes size. At
/// zoom 1 the circle spans the photo's short side; the circle never leaves
/// the photo.
struct AvatarCropGeometry: Equatable {
    /// Never zoom in past this many photo pixels across the circle.
    static let smallestCropSide: CGFloat = 128
    static let mostZoom: CGFloat = 4

    let pixelSize: CGSize
    private(set) var zoom: CGFloat = 1
    /// The circle's centre, in photo pixels.
    private(set) var center: CGPoint

    init(pixelSize: CGSize) {
        self.pixelSize = pixelSize
        center = CGPoint(x: pixelSize.width / 2, y: pixelSize.height / 2)
    }

    private var shortSide: CGFloat { min(pixelSize.width, pixelSize.height) }

    var maximumZoom: CGFloat { max(1, min(Self.mostZoom, shortSide / Self.smallestCropSide)) }

    var cropSide: CGFloat { shortSide / zoom }

    /// The square under the circle, in photo pixels: what is uploaded.
    var cropRect: CGRect {
        CGRect(x: center.x - cropSide / 2, y: center.y - cropSide / 2, width: cropSide, height: cropSide)
    }

    /// Screen points per photo pixel for a circle `viewport` points across.
    func scale(viewport: CGFloat) -> CGFloat {
        cropSide > 0 ? viewport / cropSide : 0
    }

    /// The photo's frame on screen when the circle is centred on `centre`.
    func imageFrame(viewport: CGFloat, around centre: CGPoint) -> CGRect {
        let scale = scale(viewport: viewport)
        return CGRect(x: centre.x - center.x * scale, y: centre.y - center.y * scale,
                      width: pixelSize.width * scale, height: pixelSize.height * scale)
    }

    /// The slider and double tap: zooms about the circle's centre.
    mutating func setZoom(_ value: CGFloat) {
        guard value.isFinite else { return }
        zoom = min(max(value, 1), maximumZoom)
        setCenter(center)
    }

    mutating func setCenter(_ point: CGPoint) {
        guard point.x.isFinite, point.y.isFinite else { return }
        let half = cropSide / 2
        center = CGPoint(x: min(max(point.x, half), pixelSize.width - half),
                         y: min(max(point.y, half), pixelSize.height - half))
    }

    /// Drag: the photo follows the finger, so the circle moves the other way.
    mutating func pan(from start: CGPoint, by translation: CGSize, viewport: CGFloat) {
        let scale = scale(viewport: viewport)
        guard scale > 0 else { return }
        setCenter(CGPoint(x: start.x - translation.width / scale, y: start.y - translation.height / scale))
    }

    /// Pinch: zooms about the point between the fingers (`anchor`, in points
    /// from the circle's centre), which stays under them.
    mutating func pinch(from start: AvatarCropGeometry, magnification: CGFloat, anchor: CGSize,
                        viewport: CGFloat) {
        let before = start.scale(viewport: viewport)
        guard before > 0, magnification.isFinite else { return }
        let pixel = CGPoint(x: start.center.x + anchor.width / before,
                            y: start.center.y + anchor.height / before)
        zoom = min(max(start.zoom * magnification, 1), maximumZoom)
        let after = scale(viewport: viewport)
        setCenter(CGPoint(x: pixel.x - anchor.width / after, y: pixel.y - anchor.height / after))
    }

    /// VoiceOver's three-finger scroll: a tenth of the circle at a time.
    mutating func nudge(dx: CGFloat, dy: CGFloat) {
        setCenter(CGPoint(x: center.x + dx * cropSide / 10, y: center.y + dy * cropSide / 10))
    }
}
