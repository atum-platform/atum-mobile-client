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

    private static let tables: [String: [Key: String]] = [
        "en": [
            .newButtonAccessibility: "New",
            .sheetTitle: "New in Drive",
            .destinationInFolder: "In {folder}",
            .newDocument: "New document",
            .newSpreadsheet: "New spreadsheet",
            .uploadFiles: "Upload files",
            .scanDocument: "Scan document",
            .emptyRootCreateBody: "Tap + to add folders, documents, or files.",
            .namePlaceholder: "Enter a name",
            .untitledFolder: "Untitled folder",
            .untitledDocument: "Untitled document",
            .untitledSpreadsheet: "Untitled spreadsheet",
            .scannedDocument: "Scanned document",
            .errorNameEmpty: "Enter a name to continue.",
            .errorNameInvalid: "Use a name without slashes or unsupported characters.",
            .errorCreateFailed: "Couldn’t create this item. Try again.",
            .uploadsTitle: "Uploads",
            .uploadingOne: "Uploading 1 item…",
            .uploadingCount: "Uploading {count} items…",
            .uploadByteProgress: "{sent} of {total}",
            .uploadQueued: "Waiting to upload",
            .uploadCompleted: "Uploaded",
            .uploadPausedOffline: "Waiting for connection",
            .uploadPausedOfflineDetail: "You’re offline. Uploads will resume automatically when you reconnect.",
            .uploadFailed: "Upload failed",
            .uploadFailedBody: "This file couldn’t be uploaded. Try again.",
            .uploadFailedOne: "1 upload failed",
            .uploadFailedCount: "{count} uploads failed",
            .errorDriveFullBody: "Your Atum Drive storage is full. Free up space and try again.",
            .errorAlreadyExists: "An item with this name already exists here. Choose another name.",
            .errorFileTooLarge: "This file is too large to upload to Atum Drive.",
            .errorFileTooLargeWithLimit: "This file exceeds the {limit} upload limit.",
            .errorWriteDenied: "You don’t have permission to add items to this folder.",
            .errorFileUnreadable: "Couldn’t read this file. Try choosing it again.",
            .errorSessionExpired: "Sign in again to finish uploading to Atum Drive.",
            .cancelUpload: "Cancel upload",
            .retryAllUploads: "Retry all",
            .cancelAllUploads: "Cancel all",
            .cameraUsage: "Atum uses the camera to scan documents and save them to Atum Drive.",
            .cameraDeniedTitle: "Camera access is off",
            .cameraDeniedBody: "Allow camera access for Atum in Settings to scan documents into Atum Drive.",
            .openSettingsAction: "Open Settings",
            .scanFailed: "Couldn’t scan the document. Try again.",
        ],
        "vi": [
            .newButtonAccessibility: "Tạo mới",
            .sheetTitle: "Tạo mới trong Drive",
            .destinationInFolder: "Trong {folder}",
            .newDocument: "Tài liệu mới",
            .newSpreadsheet: "Bảng tính mới",
            .uploadFiles: "Tải tệp lên",
            .scanDocument: "Quét tài liệu",
            .emptyRootCreateBody: "Chạm + để thêm thư mục, tài liệu hoặc tệp.",
            .namePlaceholder: "Nhập tên",
            .untitledFolder: "Thư mục chưa đặt tên",
            .untitledDocument: "Tài liệu chưa đặt tên",
            .untitledSpreadsheet: "Bảng tính chưa đặt tên",
            .scannedDocument: "Tài liệu đã quét",
            .errorNameEmpty: "Hãy nhập tên để tiếp tục.",
            .errorNameInvalid: "Hãy dùng tên không chứa dấu gạch chéo hoặc ký tự không hợp lệ.",
            .errorCreateFailed: "Không tạo được mục này. Hãy thử lại.",
            .uploadsTitle: "Tải lên",
            .uploadingOne: "Đang tải lên 1 mục…",
            .uploadingCount: "Đang tải lên {count} mục…",
            .uploadByteProgress: "{sent} / {total}",
            .uploadQueued: "Đang chờ tải lên",
            .uploadCompleted: "Đã tải lên",
            .uploadPausedOffline: "Đang chờ kết nối mạng",
            .uploadPausedOfflineDetail: "Bạn đang ngoại tuyến. Tải lên sẽ tự động tiếp tục khi có mạng lại.",
            .uploadFailed: "Tải lên thất bại",
            .uploadFailedBody: "Không tải tệp này lên được. Hãy thử lại.",
            .uploadFailedOne: "1 mục tải lên thất bại",
            .uploadFailedCount: "{count} mục tải lên thất bại",
            .errorDriveFullBody: "Dung lượng Atum Drive của bạn đã đầy. Hãy giải phóng bớt rồi thử lại.",
            .errorAlreadyExists: "Đã có mục cùng tên ở đây. Hãy chọn tên khác.",
            .errorFileTooLarge: "Tệp này quá lớn để tải lên Atum Drive.",
            .errorFileTooLargeWithLimit: "Tệp này vượt quá giới hạn tải lên {limit}.",
            .errorWriteDenied: "Bạn không có quyền thêm mục vào thư mục này.",
            .errorFileUnreadable: "Không đọc được tệp này. Hãy thử chọn lại.",
            .errorSessionExpired: "Hãy đăng nhập lại để tiếp tục tải lên Atum Drive.",
            .cancelUpload: "Hủy tải lên",
            .retryAllUploads: "Thử lại tất cả",
            .cancelAllUploads: "Hủy tất cả",
            .cameraUsage: "Atum dùng camera để quét tài liệu và lưu vào Atum Drive.",
            .cameraDeniedTitle: "Chưa bật quyền dùng camera",
            .cameraDeniedBody: "Hãy cho phép Atum dùng camera trong Cài đặt để quét tài liệu lưu vào Atum Drive.",
            .openSettingsAction: "Mở Cài đặt",
            .scanFailed: "Không quét được tài liệu. Hãy thử lại.",
        ],
        "ja": [
            .newButtonAccessibility: "新規作成",
            .sheetTitle: "Drive に新規作成",
            .destinationInFolder: "保存先：{folder}",
            .newDocument: "新規書類",
            .newSpreadsheet: "新規スプレッドシート",
            .uploadFiles: "ファイルをアップロード",
            .scanDocument: "書類をスキャン",
            .emptyRootCreateBody: "「+」をタップしてフォルダ、書類、ファイルを追加できます。",
            .namePlaceholder: "名前を入力",
            .untitledFolder: "名称未設定フォルダ",
            .untitledDocument: "名称未設定書類",
            .untitledSpreadsheet: "名称未設定スプレッドシート",
            .scannedDocument: "スキャンした書類",
            .errorNameEmpty: "続行するには名前を入力してください。",
            .errorNameInvalid: "スラッシュや使用できない文字を含まない名前を入力してください。",
            .errorCreateFailed: "この項目を作成できませんでした。もう一度お試しください。",
            .uploadsTitle: "アップロード",
            .uploadingOne: "1件をアップロード中…",
            .uploadingCount: "{count}件をアップロード中…",
            .uploadByteProgress: "{sent} / {total}",
            .uploadQueued: "アップロード待機中",
            .uploadCompleted: "アップロード済み",
            .uploadPausedOffline: "接続を待機中",
            .uploadPausedOfflineDetail: "オフラインです。再接続するとアップロードが自動的に再開されます。",
            .uploadFailed: "アップロード失敗",
            .uploadFailedBody: "このファイルをアップロードできませんでした。もう一度お試しください。",
            .uploadFailedOne: "1件のアップロードに失敗",
            .uploadFailedCount: "{count}件のアップロードに失敗",
            .errorDriveFullBody: "Atum Drive の空き容量が不足しています。空き容量を増やしてからもう一度お試しください。",
            .errorAlreadyExists: "同じ名前の項目がすでにあります。別の名前を選んでください。",
            .errorFileTooLarge: "このファイルは大きすぎるため、Atum Drive にアップロードできません。",
            .errorFileTooLargeWithLimit: "このファイルはアップロード上限（{limit}）を超えています。",
            .errorWriteDenied: "このフォルダに項目を追加する権限がありません。",
            .errorFileUnreadable: "このファイルを読み込めませんでした。もう一度選び直してください。",
            .errorSessionExpired: "Atum Drive へのアップロードを続けるには、もう一度サインインしてください。",
            .cancelUpload: "アップロードをキャンセル",
            .retryAllUploads: "すべて再試行",
            .cancelAllUploads: "すべてキャンセル",
            .cameraUsage: "Atum は、書類をスキャンして Atum Drive に保存するためにカメラを使用します。",
            .cameraDeniedTitle: "カメラへのアクセスがオフです",
            .cameraDeniedBody: "書類をスキャンして Atum Drive に保存するには、設定で Atum にカメラへのアクセスを許可してください。",
            .openSettingsAction: "設定を開く",
            .scanFailed: "書類をスキャンできませんでした。もう一度お試しください。",
        ],
        "zh": [
            .newButtonAccessibility: "新建",
            .sheetTitle: "在 Drive 中新建",
            .destinationInFolder: "位置：{folder}",
            .newDocument: "新建文档",
            .newSpreadsheet: "新建电子表格",
            .uploadFiles: "上传文件",
            .scanDocument: "扫描文档",
            .emptyRootCreateBody: "轻点“+”以添加文件夹、文档或文件。",
            .namePlaceholder: "输入名称",
            .untitledFolder: "未命名文件夹",
            .untitledDocument: "未命名文档",
            .untitledSpreadsheet: "未命名电子表格",
            .scannedDocument: "扫描文档",
            .errorNameEmpty: "请输入名称以继续。",
            .errorNameInvalid: "请使用不含斜杠或不支持字符的名称。",
            .errorCreateFailed: "无法创建此项目，请重试。",
            .uploadsTitle: "上传",
            .uploadingOne: "正在上传 1 个项目…",
            .uploadingCount: "正在上传 {count} 个项目…",
            .uploadByteProgress: "{sent} / {total}",
            .uploadQueued: "等待上传",
            .uploadCompleted: "已上传",
            .uploadPausedOffline: "等待网络连接",
            .uploadPausedOfflineDetail: "当前处于离线状态。重新连接后将自动继续上传。",
            .uploadFailed: "上传失败",
            .uploadFailedBody: "无法上传此文件，请重试。",
            .uploadFailedOne: "1 个项目上传失败",
            .uploadFailedCount: "{count} 个项目上传失败",
            .errorDriveFullBody: "你的 Atum Drive 存储空间已满。请释放空间后重试。",
            .errorAlreadyExists: "此处已存在同名项目，请换一个名称。",
            .errorFileTooLarge: "此文件太大，无法上传到 Atum Drive。",
            .errorFileTooLargeWithLimit: "此文件超过了 {limit} 的上传大小限制。",
            .errorWriteDenied: "你没有权限向此文件夹添加项目。",
            .errorFileUnreadable: "无法读取此文件，请重新选择。",
            .errorSessionExpired: "请重新登录以继续上传到 Atum Drive。",
            .cancelUpload: "取消上传",
            .retryAllUploads: "全部重试",
            .cancelAllUploads: "全部取消",
            .cameraUsage: "Atum 会使用相机扫描文档并将其保存到 Atum Drive。",
            .cameraDeniedTitle: "未开启相机权限",
            .cameraDeniedBody: "请在“设置”中允许 Atum 使用相机，以便扫描文档并保存到 Atum Drive。",
            .openSettingsAction: "打开设置",
            .scanFailed: "无法扫描文档，请重试。",
        ],
        "zh-Hant": [
            .newButtonAccessibility: "新增",
            .sheetTitle: "在 Drive 中新增",
            .destinationInFolder: "位置：{folder}",
            .newDocument: "新增文件",
            .newSpreadsheet: "新增試算表",
            .uploadFiles: "上傳檔案",
            .scanDocument: "掃描文件",
            .emptyRootCreateBody: "點一下「+」即可新增資料夾、文件或檔案。",
            .namePlaceholder: "輸入名稱",
            .untitledFolder: "未命名資料夾",
            .untitledDocument: "未命名文件",
            .untitledSpreadsheet: "未命名試算表",
            .scannedDocument: "掃描文件",
            .errorNameEmpty: "請輸入名稱以繼續。",
            .errorNameInvalid: "請使用不含斜線或不支援字元的名稱。",
            .errorCreateFailed: "無法建立此項目，請再試一次。",
            .uploadsTitle: "上傳",
            .uploadingOne: "正在上傳 1 個項目…",
            .uploadingCount: "正在上傳 {count} 個項目…",
            .uploadByteProgress: "{sent} / {total}",
            .uploadQueued: "等待上傳",
            .uploadCompleted: "已上傳",
            .uploadPausedOffline: "等待網路連線",
            .uploadPausedOfflineDetail: "目前處於離線狀態。重新連線後將自動繼續上傳。",
            .uploadFailed: "上傳失敗",
            .uploadFailedBody: "無法上傳此檔案，請再試一次。",
            .uploadFailedOne: "1 個項目上傳失敗",
            .uploadFailedCount: "{count} 個項目上傳失敗",
            .errorDriveFullBody: "你的 Atum Drive 儲存空間已滿。請釋放空間後再試一次。",
            .errorAlreadyExists: "此處已存在同名項目，請換一個名稱。",
            .errorFileTooLarge: "此檔案太大，無法上傳到 Atum Drive。",
            .errorFileTooLargeWithLimit: "此檔案超過了 {limit} 的上傳大小限制。",
            .errorWriteDenied: "你沒有權限將項目新增至此資料夾。",
            .errorFileUnreadable: "無法讀取此檔案，請重新選擇。",
            .errorSessionExpired: "請重新登入以繼續上傳到 Atum Drive。",
            .cancelUpload: "取消上傳",
            .retryAllUploads: "全部重試",
            .cancelAllUploads: "全部取消",
            .cameraUsage: "Atum 會使用相機掃描文件並將其儲存到 Atum Drive。",
            .cameraDeniedTitle: "尚未開啟相機權限",
            .cameraDeniedBody: "請在「設定」中允許 Atum 使用相機，以便掃描文件並儲存到 Atum Drive。",
            .openSettingsAction: "開啟設定",
            .scanFailed: "無法掃描文件，請再試一次。",
        ],
    ]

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
            rawTemplate = tables[resolvedLocale]?[key] ?? tables["en"]![key]!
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
        return (tables[resolvedLocale]?[key] ?? tables["en"]![key]!).precomposedStringWithCanonicalMapping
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
