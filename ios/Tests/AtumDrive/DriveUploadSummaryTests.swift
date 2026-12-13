import Foundation
import XCTest
@testable import AtumDrive
@testable import AtumNativeAPI

final class DriveUploadSummaryTests: XCTestCase {
    private func item(_ state: DriveUploadState, sent: Int64 = 0, total: Int64 = 100) -> DriveUploadTaskItem {
        DriveUploadTaskItem(
            fileName: "a.pdf",
            contentType: "application/pdf",
            stagedURL: URL(fileURLWithPath: "/tmp/a.pdf"),
            parentDriveID: "drive",
            parentID: "root",
            parentPath: [],
            totalBytes: total,
            bytesSent: sent,
            state: state
        )
    }

    func testEmptyQueueHasNoBanner() {
        let summary = DriveUploadSummary([])
        XCTAssertTrue(summary.isEmpty)
        XCTAssertNil(summary.headline)
        XCTAssertNil(summary.activeFraction)
    }

    func testActiveRowsWinTheHeadlineAndCarryOnlyTheirBytes() {
        let summary = DriveUploadSummary([
            item(.uploading, sent: 50, total: 100),
            item(.queued, sent: 0, total: 300),
            item(.failed(.storageFull)),
            item(.completed, sent: 900, total: 900),
        ])
        XCTAssertEqual(summary.headline, .uploading(count: 2))
        XCTAssertEqual(summary.activeSentBytes, 50)
        XCTAssertEqual(summary.activeTotalBytes, 400)
        XCTAssertEqual(summary.activeFraction ?? -1, 0.125, accuracy: 0.0001)
        XCTAssertEqual(summary.failedCount, 1)
        XCTAssertEqual(summary.completedCount, 1)
        XCTAssertFalse(summary.hasOfflineFailure)
    }

    func testFailuresThenCompletedHeadlines() {
        XCTAssertEqual(DriveUploadSummary([item(.failed(.offline)), item(.completed)]).headline,
                       .failed(count: 1))
        XCTAssertTrue(DriveUploadSummary([item(.failed(.offline))]).hasOfflineFailure)
        XCTAssertEqual(DriveUploadSummary([item(.completed)]).headline, .completed)
    }

    func testFractionsClampAndUnknownSizesStayIndeterminate() {
        XCTAssertEqual(DriveUploadSummary.fraction(of: item(.uploading, sent: 150, total: 100)), 1)
        XCTAssertEqual(DriveUploadSummary.fraction(of: item(.uploading, sent: -5, total: 100)), 0)
        XCTAssertNil(DriveUploadSummary.fraction(of: item(.uploading, sent: 0, total: 0)))
        XCTAssertNil(DriveUploadSummary([item(.queued, sent: 0, total: 0)]).activeFraction)
    }

    // MARK: Naming

    private let utc = TimeZone(identifier: "UTC")!
    /// 2026-12-13 14:22:33 UTC.
    private let date = Date(timeIntervalSince1970: 1_797_171_753)

    func testScanNameCarriesTheLocalizedBaseAndISODate() {
        XCTAssertEqual(DriveUploadNaming.scanFileName(base: "Scanned document", date: date, timeZone: utc),
                       "Scanned document 2026-12-13.pdf")
        XCTAssertEqual(DriveUploadNaming.scanFileName(base: "  ", date: date, timeZone: utc), "2026-12-13.pdf")
    }

    func testPhotoKeepsItsOwnNameOrGetsANeutralStamp() {
        XCTAssertEqual(DriveUploadNaming.photoFileName("IMG_0042.HEIC", fileExtension: "heic", date: date, timeZone: utc),
                       "IMG_0042.HEIC")
        XCTAssertEqual(DriveUploadNaming.photoFileName("", fileExtension: "mov", date: date, timeZone: utc),
                       "IMG_20261213_142233.mov")
        XCTAssertEqual(DriveUploadNaming.photoFileName("noextension", fileExtension: ".jpeg", date: date, timeZone: utc),
                       "IMG_20261213_142233.jpeg")
        XCTAssertEqual(DriveUploadNaming.photoFileName("a/b.jpg", fileExtension: nil, date: date, timeZone: utc),
                       "IMG_20261213_142233")
    }
}
