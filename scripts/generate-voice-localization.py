#!/usr/bin/env python3
"""Project the voice intent, control, and Live Activity copy from the phone export."""

from pathlib import Path
import runpy

# Share the projection and validation with the WidgetKit copy generator.
widget_localization = runpy.run_path(str(Path(__file__).with_name("generate-widget-localization.py")))
ROOT = widget_localization["ROOT"]
VENDOR = widget_localization["VENDOR"]
OUTPUT = ROOT / "ios/Shared/AtumIntents/CaptureLocalizable.xcstrings"
PREFIX = "shared.matrix-phone-capture-copy.copy."
PLACEHOLDERS = {
    "intent.title": ("Voice capture", "Ghi âm nhanh"),
    "control.name": ("Voice capture", "Ghi âm nhanh"),
    "la.recording": ("Recording", "Đang ghi âm"),
    "la.tapToSend": ("Tap to stop and send", "Chạm để dừng và gửi"),
    "la.tapToSendUnlock": ("Tap and unlock to stop and send", "Chạm và mở khóa để dừng và gửi"),
    "la.stopSend": ("Stop and send", "Dừng và gửi"),
    "la.saving": ("Saving…", "Đang lưu…"),
    "la.sent": ("Sent", "Đã gửi"),
    "la.sentDetail": ("Results appear in Voice capture", "Kết quả hiện trong Voice capture"),
    "la.savedOnPhone": ("Saved on iPhone", "Đã lưu trên iPhone"),
    "la.originalAccountDetail": ("Open Voice capture in the original account", "Mở Ghi âm nhanh trong tài khoản ban đầu"),
    # Locked by Neon 2026-12-17 (REQ-VOICE-CAPTURE-VISUAL-STATUS-UX-01).
    "la.sending": ("Sending…", "Đang gửi…"),
    "la.sendingDetail": ("Saved on iPhone", "Đã lưu trên iPhone"),
    "la.needsAction": ("Couldn't send", "Chưa gửi được"),
    "la.needsActionDetail": ("Tap to review", "Chạm để xem"),
    "la.tooShort": ("Too short — nothing sent", "Quá ngắn — chưa gửi gì"),
    "la.micBusy": ("Microphone is busy", "Micrô đang được dùng"),
    "la.failed": ("Couldn't save that recording", "Không lưu được bản ghi"),
}


def generate(vendor=VENDOR):
    keys = dict.fromkeys((PREFIX + key for key in PLACEHOLDERS), ())
    placeholders = {PREFIX + key: value for key, value in PLACEHOLDERS.items()}
    return widget_localization["generate_catalog"](
        vendor, keys, placeholders, output_key=lambda key: "capture." + key.removeprefix(PREFIX)
    )


if __name__ == "__main__":
    widget_localization["run_generator"](__doc__, OUTPUT, generate)
