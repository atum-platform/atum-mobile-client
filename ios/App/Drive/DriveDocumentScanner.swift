import CoreGraphics
import SwiftUI
import UIKit
#if canImport(VisionKit)
import VisionKit
#endif

/// RD-9 Scan document: VisionKit's own document camera (edge detection,
/// perspective fix, multi-page review). It reports once: the finished scan,
/// a failure, or a cancel. The scan's pages are not read here; the PDF is
/// written later, one page at a time and off the main actor, by
/// `DriveScanPDF` inside `DriveCreateFlow`'s cancellable scan task.
struct DriveDocumentScanner: UIViewControllerRepresentable {
    enum Outcome {
        case scanned(DriveScannedPages)
        case failed
        case cancelled
    }

    let finish: @MainActor (Outcome) -> Void

    /// Whether this device has VisionKit's document camera (never on the
    /// simulator, or a Mac without one); the New sheet lists Scan only then.
    static var isSupported: Bool {
        #if canImport(VisionKit)
        VNDocumentCameraViewController.isSupported
        #else
        false
        #endif
    }

    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }

    #if canImport(VisionKit)
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let camera = VNDocumentCameraViewController()
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}
    #else
    func makeUIViewController(context: Context) -> UIViewController { UIViewController() }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
    #endif

    @MainActor
    final class Coordinator: NSObject {
        private let finish: @MainActor (Outcome) -> Void
        private var reported = false

        init(finish: @escaping @MainActor (Outcome) -> Void) {
            self.finish = finish
        }

        fileprivate func report(_ outcome: Outcome) {
            guard !reported else { return }
            reported = true
            finish(outcome)
        }
    }
}

#if canImport(VisionKit)
extension DriveDocumentScanner.Coordinator: VNDocumentCameraViewControllerDelegate {
    nonisolated func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                                  didFinishWith scan: VNDocumentCameraScan) {
        let pages = DriveScannedPages(scan)
        MainActor.assumeIsolated {
            report(pages.pageCount > 0 ? .scanned(pages) : .cancelled)
        }
    }

    nonisolated func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
        MainActor.assumeIsolated { report(.cancelled) }
    }

    nonisolated func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                                  didFailWithError error: any Error) {
        MainActor.assumeIsolated { report(.failed) }
    }
}
#endif

/// The finished scan handed from VisionKit to the PDF writer. VisionKit's
/// scan is an immutable result object whose `imageOfPage(at:)` may be read
/// off the main actor, one page at a time; this box only carries it across
/// that one hop and is never shared further.
final class DriveScannedPages: @unchecked Sendable {
    let pageCount: Int
    #if canImport(VisionKit)
    private let scan: VNDocumentCameraScan

    init(_ scan: VNDocumentCameraScan) {
        self.scan = scan
        pageCount = scan.pageCount
    }

    fileprivate func image(at index: Int) -> UIImage { scan.imageOfPage(at: index) }
    #else
    init() { pageCount = 0 }
    fileprivate func image(at index: Int) -> UIImage { UIImage() }
    #endif
}

/// Scanned pages into one PDF file on disk: each page read, JPEG-compressed
/// and written on its own (inside its own autorelease pool), so memory holds
/// one page at a time however long the scan. The JPEG stream is embedded as
/// is (`CGImage(jpegDataProviderSource:)`), keeping a stack of pages a
/// reasonable upload. Cancellation is checked before every page; a cancelled
/// or failed write removes its file.
enum DriveScanPDF {
    static let compressionQuality: CGFloat = 0.8

    enum Failure: Error {
        case unwritable
        case unreadablePage
    }

    /// Writes `pages` into a new private folder under the temporary
    /// directory and returns the PDF's URL. The caller deletes that folder
    /// (`discard(_:)`) once the model has staged its own copy.
    @concurrent nonisolated static func write(_ pages: DriveScannedPages) async throws -> URL {
        try Task.checkCancellation()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DriveScan-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("scan.pdf")
        do {
            guard let context = CGContext(url as CFURL, mediaBox: nil, nil) else {
                throw Failure.unwritable
            }
            var failure: (any Error)?
            for index in 0..<pages.pageCount {
                if Task.isCancelled {
                    failure = CancellationError()
                    break
                }
                let wrote = autoreleasepool { () -> Bool in
                    guard let page = jpegPage(pages.image(at: index)) else { return false }
                    var box = CGRect(origin: .zero, size: page.size)
                    context.beginPage(mediaBox: &box)
                    context.draw(page.image, in: box)
                    context.endPage()
                    return true
                }
                if !wrote {
                    failure = Failure.unreadablePage
                    break
                }
            }
            context.closePDF()
            if let failure { throw failure }
            try Task.checkCancellation()
            return url
        } catch {
            discard(url)
            throw error
        }
    }

    /// Removes the private folder `write` made for `url`.
    nonisolated static func discard(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    /// One page as a JPEG-backed image, upright, sized in points.
    private nonisolated static func jpegPage(_ image: UIImage) -> (image: CGImage, size: CGSize)? {
        let upright: UIImage
        if image.imageOrientation == .up {
            upright = image
        } else {
            let format = UIGraphicsImageRendererFormat()
            format.scale = image.scale
            upright = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: image.size))
            }
        }
        guard upright.size.width > 0, upright.size.height > 0,
              let jpeg = upright.jpegData(compressionQuality: compressionQuality),
              let provider = CGDataProvider(data: jpeg as CFData),
              let cgImage = CGImage(jpegDataProviderSource: provider, decode: nil,
                                    shouldInterpolate: true, intent: .defaultIntent) else {
            return nil
        }
        return (cgImage, upright.size)
    }
}
