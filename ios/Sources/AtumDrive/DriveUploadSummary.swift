import Foundation
import AtumNativeAPI

/// RD-9: the upload queue reduced to what the Drive banner and the Uploads
/// sheet draw. Pure, so the banner's "never an empty box" rule and its
/// counts and byte progress are unit-tested without SwiftUI.
public struct DriveUploadSummary: Equatable, Sendable {
    /// What the banner's one line says, in priority order: live uploads
    /// first, then failures, then a finished batch.
    public enum Headline: Equatable, Sendable {
        case uploading(count: Int)
        case failed(count: Int)
        case completed
    }

    /// Queued and uploading rows.
    public let activeCount: Int
    public let failedCount: Int
    public let completedCount: Int
    /// Bytes of the active rows only, so a finished batch never holds the bar.
    public let activeSentBytes: Int64
    public let activeTotalBytes: Int64
    /// Whether any failed row stopped because the device is offline.
    public let hasOfflineFailure: Bool

    public init(_ uploads: [DriveUploadTaskItem]) {
        var active = 0, failed = 0, completed = 0
        var sent: Int64 = 0, total: Int64 = 0
        var offline = false
        for item in uploads {
            switch item.state {
            case .queued, .uploading:
                active += 1
                let itemTotal = max(0, item.totalBytes)
                total += itemTotal
                sent += min(max(0, item.bytesSent), itemTotal)
            case let .failed(reason):
                failed += 1
                if reason == .offline { offline = true }
            case .completed:
                completed += 1
            }
        }
        activeCount = active
        failedCount = failed
        completedCount = completed
        activeSentBytes = sent
        activeTotalBytes = total
        hasOfflineFailure = offline
    }

    /// Zero rows means zero banner.
    public var isEmpty: Bool { activeCount == 0 && failedCount == 0 && completedCount == 0 }

    public var headline: Headline? {
        if activeCount > 0 { return .uploading(count: activeCount) }
        if failedCount > 0 { return .failed(count: failedCount) }
        if completedCount > 0 { return .completed }
        return nil
    }

    /// Determinate progress of the active rows (0…1), or nil when nothing is
    /// in flight or the sizes are unknown.
    public var activeFraction: Double? {
        guard activeCount > 0, activeTotalBytes > 0 else { return nil }
        return Self.clampedFraction(sent: activeSentBytes, total: activeTotalBytes)
    }

    /// One row's determinate progress (0…1), or nil when its size is unknown.
    public static func fraction(of item: DriveUploadTaskItem) -> Double? {
        guard item.totalBytes > 0 else { return nil }
        return clampedFraction(sent: item.bytesSent, total: item.totalBytes)
    }

    private static func clampedFraction(sent: Int64, total: Int64) -> Double {
        min(1, max(0, Double(sent) / Double(total)))
    }
}

/// RD-9: names for uploads the phone makes itself (a scan, a photo with no
/// usable name of its own). Dates are the camera roll's ASCII digits in the
/// person's own time zone, so no untranslated word is ever invented.
public enum DriveUploadNaming {
    /// "Scanned document 2026-12-13.pdf" (the model numbers it if taken).
    public static func scanFileName(base: String, date: Date, timeZone: TimeZone = .current) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = gregorianComponents(date, timeZone: timeZone)
        let stamp = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        return (trimmed.isEmpty ? stamp : trimmed + " " + stamp) + ".pdf"
    }

    /// The picker's own file name (IMG_0042.HEIC) when it is a valid Drive
    /// name with an extension; otherwise "IMG_20261213_142233" plus the
    /// type's extension.
    public static func photoFileName(_ received: String, fileExtension: String?, date: Date,
                                     timeZone: TimeZone = .current) -> String {
        let trimmed = received.trimmingCharacters(in: .whitespacesAndNewlines)
        if let dot = trimmed.lastIndex(of: "."), dot > trimmed.startIndex,
           trimmed.index(after: dot) < trimmed.endIndex,
           (try? DrivePathValidation.validateSegment(trimmed)) != nil {
            return trimmed
        }
        let c = gregorianComponents(date, timeZone: timeZone)
        let stamp = String(format: "IMG_%04d%02d%02d_%02d%02d%02d",
                           c.year ?? 0, c.month ?? 0, c.day ?? 0,
                           c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        guard let ext = fileExtension?.trimmingCharacters(in: CharacterSet(charactersIn: ". ")),
              !ext.isEmpty else { return stamp }
        return stamp + "." + ext
    }

    private static func gregorianComponents(_ date: Date, timeZone: TimeZone) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    }
}
