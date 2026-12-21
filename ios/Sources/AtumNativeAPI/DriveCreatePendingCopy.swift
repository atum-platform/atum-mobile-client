import AtumChat
import Foundation

/// Locked 5-locale copy table for Atum Mobile iOS Redesign `RD-9`
/// (Drive `+` creation, background uploads, and document scanning).
///
/// Prefix: `src.matrix.mobile-drive-create.copy.copies.*`
/// Covers all 43 net-new keys across `en`, `vi`, `ja`, `zh`, and `zh-Hant`
/// (215 strings total). Callers check the pinned design export first via
/// `exportLookup` and fall back to this NFC-normalized table until the
/// repository-wide design export pin carries `mobile-drive-create`.
public enum DriveCreatePendingCopy {
    public static let keyPrefix = "src.matrix.mobile-drive-create.copy.copies."
    public static let locales: [String] = ["en", "vi", "ja", "zh", "zh-Hant"]

    public enum Key: String, CaseIterable, Sendable {
        // 1. New Sheet & Action Rows (8 keys)
        case newButtonAccessibility
        case sheetTitle
        case destinationInFolder
        case newDocument
        case newSpreadsheet
        case uploadFiles
        case scanDocument
        case emptyRootCreateBody

        // 2. Name Prompt & Creation (8 keys)
        case namePlaceholder
        case untitledFolder
        case untitledDocument
        case untitledSpreadsheet
        case scannedDocument
        case errorNameEmpty
        case errorNameInvalid
        case errorCreateFailed

        // 3. Upload Queue, Live Progress & Error States (22 keys)
        case uploadsTitle
        case uploadingOne
        case uploadingCount
        case uploadByteProgress
        case uploadQueued
        case uploadCompleted
        case uploadPausedOffline
        case uploadPausedOfflineDetail
        case uploadFailed
        case uploadFailedBody
        case uploadFailedOne
        case uploadFailedCount
        case errorDriveFullBody
        case errorAlreadyExists
        case errorFileTooLarge
        case errorFileTooLargeWithLimit
        case errorWriteDenied
        case errorFileUnreadable
        case errorSessionExpired
        case cancelUpload
        case retryAllUploads
        case cancelAllUploads

        // 4. Camera & Document Scanner Permission (5 keys)
        case cameraUsage
        case cameraDeniedTitle
        case cameraDeniedBody
        case openSettingsAction
        case scanFailed

        /// Full design-export key (`src.matrix.mobile-drive-create.copy.copies.<key>`).
        public var exportKey: String {
            DriveCreatePendingCopy.keyPrefix + rawValue
        }

        /// Named placeholders expected in this key's template.
        public var placeholders: [String] {
            switch self {
            case .destinationInFolder: ["folder"]
            case .uploadingCount, .uploadFailedCount: ["count"]
            case .uploadByteProgress: ["sent", "total"]
            case .errorFileTooLargeWithLimit: ["limit"]
            default: []
            }
        }
    }

    private static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "DriveCreatePendingCopy", bundle: AtumCopyTable.nativeAPIBundle
    ).byLocale()

    /// Resolves `key` for `locale`, checking `exportLookup` first and falling
    /// back to the locked NFC-normalized table, then applying single-pass
    /// placeholder interpolation (`{folder}`, `{count}`, `{sent}`, `{total}`, `{limit}`, `{name}`, …).
    public static func text(
        _ key: Key,
        locale: String,
        exportLookup: ((String) -> String?)? = nil,
        replacements: [String: String] = [:]
    ) -> String {
        let rawTemplate: String
        if let exported = exportLookup?(key.exportKey), !exported.isEmpty {
            rawTemplate = exported
        } else {
            let resolvedLocale = normalizeLocale(locale)
            rawTemplate = tables[resolvedLocale]?[key] ?? tables["en"]?[key] ?? key.rawValue
        }
        let normalized = rawTemplate.precomposedStringWithCanonicalMapping
        guard !replacements.isEmpty else { return normalized }
        return interpolateSinglePass(normalized, replacements: replacements)
    }

    /// Maps every `DriveWriteFailure` case cleanly to a localized copy key.
    public static func key(for failure: DriveWriteFailure, isUpload: Bool = true) -> Key {
        switch failure {
        case .emptyName:
            return .errorNameEmpty
        case .invalidName:
            return .errorNameInvalid
        case .alreadyExists:
            return .errorAlreadyExists
        case .storageFull:
            return .errorDriveFullBody
        case let .fileTooLarge(limitBytes):
            return limitBytes != nil ? .errorFileTooLargeWithLimit : .errorFileTooLarge
        case .denied:
            return .errorWriteDenied
        case let .operationFailed(reason):
            if ["rollout_withdrawn", "grant_disabled", "write_denied", "not_owner"].contains(reason ?? "") {
                return .errorWriteDenied
            }
            return isUpload ? .uploadFailedBody : .errorCreateFailed
        case .unauthenticated:
            return .errorSessionExpired
        case .fileUnreadable:
            return .errorFileUnreadable
        case .offline:
            return isUpload ? .uploadPausedOfflineDetail : .errorCreateFailed
        case .parentNotFound, .uploadNotFound, .publicationUnconfirmed, .settlementPending,
             .rateLimited, .timedOut, .secureConnectionFailed, .redirectRefused,
             .serviceUnavailable, .lowDisk, .cancelled, .invalidRequest, .invalidResponse:
            return isUpload ? .uploadFailedBody : .errorCreateFailed
        }
    }

    /// Raw NFC-normalized fallback template for `key` in `locale` without interpolation.
    public static func fallbackTemplate(_ key: Key, locale: String) -> String {
        let resolvedLocale = normalizeLocale(locale)
        return (tables[resolvedLocale]?[key] ?? tables["en"]?[key] ?? key.rawValue).precomposedStringWithCanonicalMapping
    }

    /// Single-pass `{placeholder}` interpolation so replacement values are never re-scanned.
    public static func interpolateSinglePass(
        _ template: String,
        replacements: [String: String]
    ) -> String {
        guard !replacements.isEmpty else { return template }
        var output = String()
        output.reserveCapacity(template.count)
        var index = template.startIndex
        while index < template.endIndex {
            if template[index] == "{",
               let close = template[template.index(after: index)...].firstIndex(of: "}") {
                let tokenStart = template.index(after: index)
                let token = String(template[tokenStart..<close])
                if let value = replacements[token] {
                    output.append(value)
                    index = template.index(after: close)
                    continue
                }
            }
            output.append(template[index])
            index = template.index(after: index)
        }
        return output
    }

    private static func normalizeLocale(_ locale: String) -> String {
        if tables[locale] != nil { return locale }
        let lowered = locale.replacingOccurrences(of: "_", with: "-").lowercased()
        if let exact = tables.keys.first(where: { $0.lowercased() == lowered }) {
            return exact
        }
        if lowered.hasPrefix("zh-hant") || lowered.hasPrefix("zh-tw") || lowered.hasPrefix("zh-hk") || lowered.hasPrefix("zh-mo") {
            return "zh-Hant"
        }
        if lowered.hasPrefix("zh") {
            return "zh"
        }
        if lowered.hasPrefix("vi") { return "vi" }
        if lowered.hasPrefix("ja") { return "ja" }
        return "en"
    }
}
