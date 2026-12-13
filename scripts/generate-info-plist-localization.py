#!/usr/bin/env python3
"""Project the exported permission explanations into InfoPlist.xcstrings."""

import json
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "ios/Vendor/AtumDesign/Localizable.xcstrings"
OUTPUT = ROOT / "ios/App/InfoPlist.xcstrings"
COPY_KEY = "src.matrix.mobile-copy.mobilePhoneCopy.photoLibraryAddUsage"
PLIST_KEY = "NSPhotoLibraryAddUsageDescription"
# Composer dictation (2026-10-24): exported with the phone copy; projected when
# present in the export.
PENDING_COPY_KEYS = {
    "NSMicrophoneUsageDescription": "src.matrix.mobile-copy.mobilePhoneCopy.microphoneUsage",
    "NSSpeechRecognitionUsageDescription": "src.matrix.mobile-copy.mobilePhoneCopy.speechRecognitionUsage",
}

# Phone approvals slice 2b (docs/ports/phone-approvals-2b.md): PENDING-COPY.
# The export key is proposed; until the export carries it, the phone's five
# locales below (en and vi from the UX document, the rest phone-written,
# mirrored in PhoneApprovalPendingCopy.faceIDUsage) are projected instead.
FACE_ID_COPY_KEY = "src.matrix.mobile-device-copy.mobileDeviceCopy.approvalFaceIDUsage"
FACE_ID_PENDING = {
    "en": "Atum uses Face ID so only you can approve what your assistants ask to do.",
    "ja": "アシスタントが求める操作をあなただけが許可できるよう、Atum は Face ID を使用します。",
    "vi": "Atum dùng Face ID để chỉ bạn mới có thể cho phép những việc trợ lý xin làm.",
    "zh": "Atum 使用面容 ID，确保只有你能批准助手请求执行的操作。",
    "zh-Hant": "Atum 使用 Face ID，確保只有你能核准助理請求執行的操作。",
}

# RD-9 Drive scan (copy lock 2026-12-13, Neon): PENDING-COPY. The export key is
# locked but not pinned yet; until the export carries it, the locked five
# locales below are projected. They mirror `DriveCreatePendingCopy.cameraUsage`
# (tests/test_info_plist_localization.py keeps the two byte for byte equal).
CAMERA_COPY_KEY = "src.matrix.mobile-drive-create.copy.copies.cameraUsage"
CAMERA_PENDING = {
    "en": "Atum uses the camera to scan documents and save them to Atum Drive.",
    "ja": "Atum は、書類をスキャンして Atum Drive に保存するためにカメラを使用します。",
    "vi": "Atum dùng camera để quét tài liệu và lưu vào Atum Drive.",
    "zh": "Atum 会使用相机扫描文档并将其保存到 Atum Drive。",
    "zh-Hant": "Atum 會使用相機掃描文件並將其儲存到 Atum Drive。",
}

# REQ-APPLE-INTEGRATIONS-01 Wave 3 (S4u): PENDING-COPY. Neon's locked C0
# section A purpose strings (2026-12-13), mirrored in
# AppleSourcesPendingCopy.purposeStrings. Each export key wins once the export
# carries it; until then the five locales below are projected.
APPLE_PENDING = {
    "NSCalendarsFullAccessUsageDescription": (
        "src.matrix.mobile-copy.mobilePhoneCopy.calendarsFullAccessUsage",
        {
            "en": "Atum lets your assistant check your calendar and add events only when you ask from this iPhone.",
            "ja": "この iPhone から頼んだときだけ、Atum のアシスタントがカレンダーを確認し、予定を追加できるようにします。",
            "vi": "Atum cho phép trợ lý xem lịch và thêm sự kiện chỉ khi bạn nhờ từ iPhone này.",
            "zh": "仅当你在这台 iPhone 上提问时，Atum 才允许助手查看你的日历并添加日程。",
            "zh-Hant": "僅當你在這台 iPhone 上提問時，Atum 才允許助理查看你的行事曆並新增活動。",
        },
    ),
    "NSRemindersFullAccessUsageDescription": (
        "src.matrix.mobile-copy.mobilePhoneCopy.remindersFullAccessUsage",
        {
            "en": "Atum lets your assistant check, add, and complete reminders only when you ask from this iPhone.",
            "ja": "この iPhone から頼んだときだけ、Atum のアシスタントがリマインダーを確認・追加・完了できるようにします。",
            "vi": "Atum cho phép trợ lý xem, thêm và đánh dấu xong lời nhắc chỉ khi bạn nhờ từ iPhone này.",
            "zh": "仅当你在这台 iPhone 上提问时，Atum 才允许助手查看、添加和完成提醒事项。",
            "zh-Hant": "僅當你在這台 iPhone 上提問時，Atum 才允許助理查看、新增和完成提醒事項。",
        },
    ),
    "NSContactsUsageDescription": (
        "src.matrix.mobile-copy.mobilePhoneCopy.contactsUsage",
        {
            "en": "Atum lets your assistant look up a person’s phone number or email in your contacts only when you ask from this iPhone.",
            "ja": "この iPhone から頼んだときだけ、Atum のアシスタントが連絡先から相手の電話番号やメールアドレスを探せるようにします。",
            "vi": "Atum cho phép trợ lý tìm số điện thoại hoặc email của một người trong Danh bạ chỉ khi bạn nhờ từ iPhone này.",
            "zh": "仅当你在这台 iPhone 上提问时，Atum 才允许助手在通讯录中查找对方的电话号码或电子邮件。",
            "zh-Hant": "僅當你在這台 iPhone 上提問時，Atum 才允許助理在聯絡人中查找對方的電話號碼或電子郵件。",
        },
    ),
}


def pending_entry(values: dict) -> dict:
    return {"localizations": {locale: {"stringUnit": {"state": "translated", "value": value}}
                              for locale, value in values.items()}}


def projected_catalog(source: dict) -> dict:
    strings = {PLIST_KEY: source["strings"][COPY_KEY]}
    for plist_key, copy_key in PENDING_COPY_KEYS.items():
        if copy_key in source["strings"]:
            strings[plist_key] = source["strings"][copy_key]
    strings["NSFaceIDUsageDescription"] = source["strings"].get(FACE_ID_COPY_KEY) or pending_entry(FACE_ID_PENDING)
    strings["NSCameraUsageDescription"] = source["strings"].get(CAMERA_COPY_KEY) or pending_entry(CAMERA_PENDING)
    for plist_key, (copy_key, pending) in APPLE_PENDING.items():
        strings[plist_key] = source["strings"].get(copy_key) or pending_entry(pending)
    return {
        "sourceLanguage": source["sourceLanguage"],
        "strings": strings,
        "version": "1.0",
    }


def main() -> None:
    source = json.loads(SOURCE.read_text())
    value = projected_catalog(source)
    OUTPUT.write_text(json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n")


if __name__ == "__main__":
    main()
