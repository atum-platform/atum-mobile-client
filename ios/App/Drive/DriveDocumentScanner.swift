import PDFKit
import SwiftUI
import UIKit
#if canImport(VisionKit)
import VisionKit
#endif

/// RD-9 Scan document: VisionKit's own document camera (edge detection,
/// perspective fix, multi-page review), its pages rendered into one PDF off
/// the main actor so a ten-page scan never stalls the UI. It reports once:
/// the PDF, a failure, or a cancel. `DriveCreateFlow` queues the PDF.
struct DriveDocumentScanner: UIViewControllerRepresentable {
    enum Outcome {
        case scanned(Data)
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
        private var rendering: Task<Void, Never>?

        init(finish: @escaping @MainActor (Outcome) -> Void) {
            self.finish = finish
        }

        deinit { rendering?.cancel() }

        fileprivate func report(_ outcome: Outcome) {
            guard !reported else { return }
            reported = true
            finish(outcome)
        }

        /// Pages leave VisionKit as images on the main actor; the PDF is
        /// drawn on a background task and reported back here.
        fileprivate func render(_ pages: [UIImage]) {
            guard !pages.isEmpty else { return report(.cancelled) }
            rendering = Task { [weak self] in
                let pdf = await Task.detached(priority: .userInitiated) {
                    DriveScanPDF.render(pages)
                }.value
                guard let self, !Task.isCancelled else { return }
                self.report(pdf.map(Outcome.scanned) ?? .failed)
            }
        }
    }
}

#if canImport(VisionKit)
extension DriveDocumentScanner.Coordinator: VNDocumentCameraViewControllerDelegate {
    nonisolated func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                                  didFinishWith scan: VNDocumentCameraScan) {
        MainActor.assumeIsolated {
            render((0..<scan.pageCount).map { scan.imageOfPage(at: $0) })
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

/// Scanned pages into one PDF with PDFKit: each page at its own size, JPEG
/// compressed so a stack of pages stays a reasonable upload.
enum DriveScanPDF {
    static let compressionQuality = 0.8

    nonisolated static func render(_ pages: [UIImage]) -> Data? {
        let document = PDFDocument()
        for image in pages {
            let options: [PDFPage.ImageInitializationOption: Any] = [
                .compressionQuality: compressionQuality,
                .mediaBox: CGRect(origin: .zero, size: image.size),
            ]
            guard let page = PDFPage(image: image, options: options) else { return nil }
            document.insert(page, at: document.pageCount)
        }
        guard document.pageCount > 0 else { return nil }
        return document.dataRepresentation()
    }
}
