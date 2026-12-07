import Foundation
import AtumNativeAPI

/// What a file is to the person who owns it, as the desktop draws it
/// (atum-app `src/matrix/file-glyph.tsx` at 050ede8edf5): a document, a sheet,
/// slides, a photo, a sound, a film or an archive, by its extension alone.
/// Shapes, not lettering: a PDF is a document, never a "PDF" stamp.
public enum DriveFileFamily: String, CaseIterable, Sendable {
    case folder
    case document
    case spreadsheet
    case presentation
    case image
    case audio
    case video
    case archive
    case other

    public static func of(_ item: DriveItem) -> DriveFileFamily {
        item.kind == .folder ? .folder : of(name: item.name)
    }

    public static func of(name: String) -> DriveFileFamily {
        guard let dot = name.lastIndex(of: "."), dot > name.startIndex else { return .other }
        let ext = name[name.index(after: dot)...].lowercased()
        return extensions.first { $0.1.contains(ext) }?.0 ?? .other
    }

    private static let extensions: [(DriveFileFamily, Set<String>)] = [
        (.document, ["doc", "docx", "odt", "rtf", "pages", "pdf", "txt", "md", "markdown", "text"]),
        (.spreadsheet, ["xls", "xlsx", "ods", "numbers", "csv", "tsv"]),
        (.presentation, ["ppt", "pptx", "odp", "key"]),
        (.image, ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "svg"]),
        (.audio, ["mp3", "m4a", "wav", "aac", "flac", "ogg", "aif", "aiff"]),
        (.video, ["mp4", "mov", "m4v", "avi", "mkv", "webm"]),
        (.archive, ["zip", "rar", "7z", "tar", "gz", "tgz"]),
    ]
}

/// The desktop Drive's two places (`MatrixDriveDestination`): Recents and
/// All files. The phone opens on All files ("Atum Drive"), first in its
/// underline tab strip, as Google Drive's iPhone app opens on My Drive
/// (owner, 7 Dec 2026, REQ-MOBILE-DRIVE-GDRIVE-01).
public enum DriveDestination: String, CaseIterable, Identifiable, Sendable {
    case recents
    case all

    public var id: String { rawValue }
}

/// Desktop's Drive times (`formatDriveSyncTime`, `formatModified`): the time
/// today, the date (and for a sync, the time) before today.
public enum DriveTimeFormat {
    /// "Up to date · 14:32": when this listing last came from the server.
    public static func syncTime(_ at: Date, now: Date, locale: Locale,
                                timeZone: TimeZone = .current) -> String {
        formatter(locale: locale, timeZone: timeZone,
                  date: sameDay(at, now, timeZone: timeZone) ? .none : .medium,
                  time: .short).string(from: at)
    }

    /// A file's modified time as Finder lists it.
    public static func modified(_ at: Date, now: Date, locale: Locale,
                                timeZone: TimeZone = .current) -> String {
        let today = sameDay(at, now, timeZone: timeZone)
        return formatter(locale: locale, timeZone: timeZone,
                         date: today ? .none : .medium,
                         time: today ? .short : .none).string(from: at)
    }

    private static func sameDay(_ a: Date, _ b: Date, timeZone: TimeZone) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.isDate(a, inSameDayAs: b)
    }

    private static func formatter(locale: Locale, timeZone: TimeZone,
                                  date: DateFormatter.Style,
                                  time: DateFormatter.Style) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = date
        formatter.timeStyle = time
        return formatter
    }
}

/// The quiet status line over a listing (desktop `driveStatus`): "Up to date"
/// with when the listing last came from the server, only while nothing else
/// needs saying.
public enum DriveStatusLine: Equatable, Sendable {
    case none
    case upToDate(Date)

    public static func decide(connection: DriveConnectionState,
                              directory: DriveDirectoryPresentation) -> DriveStatusLine {
        guard connection == .ready, directory.condition == .fresh,
              let at = directory.refreshedAt else { return .none }
        return .upToDate(at)
    }
}

/// A Drive row's one quiet line under its name, as Google Drive's iPhone list
/// draws it: "Modified 25 Apr" for a folder, "Modified 25 Apr · 2.4 MB" for a
/// file. The app supplies the words, the formatted date and the formatted
/// size; a part the listing lacks is left out, never invented.
public enum DriveRowDetail {
    public static func line(isFolder: Bool, modifiedLabel: String,
                            modified: String?, size: String?) -> String? {
        var parts = [String]()
        if let modified, !modified.isEmpty { parts.append(modifiedLabel + " " + modified) }
        if !isFolder, let size, !size.isEmpty { parts.append(size) }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }
}
