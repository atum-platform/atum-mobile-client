import Foundation

/// The voice capture words (action-button-voice §5, r3 table; `rules.locked`
/// is gone). Each reads its K0 export key,
/// `shared.matrix-phone-capture-copy.copy.<suffix>`, first; until CA imports
/// the wave 5a export, the desktop's own value comes from
/// `CapturePendingCopy` (generated verbatim). The full key is assembled at
/// run time from `prefix`, so the pin check in `tests/test_copy_keys_in_pin.py`
/// treats it as a prefix and the export always wins once it carries the key.
///
/// Placeholders are named as in the desktop functions (`{agent}`, `{count}`,
/// `{title}`, `{month}`, `{file}`, `{excerpt}`). A `count` phrase reads
/// `<suffix>.one` for exactly one; an `agent | null` phrase reads
/// `<suffix>.none` when the owner has no assistant to name. No price, rate or
/// Proton word appears in any value.
@MainActor
struct CaptureCopy {
    let design: LiveDesign

    static let prefix = "shared.matrix-phone-capture-copy.copy."

    /// One phrase with its named arguments, export first.
    func text(_ suffix: String, _ arguments: KeyValuePairs<String, String> = [:]) -> String {
        let key = Self.prefix + suffix
        if design.copy.contains(key) {
            return design.text(key, words: arguments.map(\.value))
        }
        return CapturePendingCopy.text(suffix, locale: design.locale, arguments: arguments)
    }

    /// A `count` phrase: `.one` for exactly one when the table has it.
    func count(_ suffix: String, _ count: Int) -> String {
        if count == 1, CapturePendingCopy.has(suffix + ".one"),
           !design.copy.contains(Self.prefix + suffix) {
            return text(suffix + ".one")
        }
        return text(suffix, ["count": String(count)])
    }

    /// An `agent | null` phrase. K0 exports the null branch as
    /// `<suffix>.agent=null` (one empty argument, as the other `=null` keys);
    /// until it does, the desktop's `.none` value.
    func named(_ suffix: String, agent: String?) -> String {
        guard let agent else {
            let nullKey = Self.prefix + suffix + ".agent=null"
            if design.copy.contains(nullKey) { return design.text(nullKey, words: [""]) }
            return CapturePendingCopy.text(suffix + ".none", locale: design.locale)
        }
        return text(suffix, ["agent": agent])
    }

    // MARK: Settings › Voice capture (§3.5)

    var title: String { text("settings.title") }
    var statusOn: String { text("settings.statusOn") }
    var statusSetup: String { text("settings.statusSetup") }
    func statusWaiting(_ count: Int) -> String { self.count("settings.statusWaiting", count) }
    func statusConfirm(_ count: Int) -> String { self.count("settings.statusConfirm", count) }
    func intro(agent: String?) -> String { named("settings.intro", agent: agent) }

    var micTitle: String { text("setup.mic.title") }
    var micAllow: String { text("setup.mic.allow") }
    var micDenied: String { text("setup.mic.denied") }
    var consentTitle: String { text("setup.consent.title") }
    var consentBody: String { text("setup.consent.body") }
    var consentAllow: String { text("setup.consent.allow") }
    var roomTitle: String { text("setup.room.title") }
    var roomCreate: String { text("setup.room.create") }
    var roomDone: String { text("setup.room.done") }
    var roomUnavailable: String { text("setup.room.unavailable") }
    var buttonTitle: String { text("setup.button.title") }
    var buttonBody: String { text("setup.button.body") }
    var buttonOther: String { text("setup.button.other") }
    var liveActivitiesOff: String { text("setup.la.off") }
    var openSettings: String { text("openSettings") }
    var openChat: String { text("openChat") }
    var tryNow: String { text("tryNow") }

    func rulesAgent(agent: String?) -> String { named("rules.agent", agent: agent) }
    var rulesDrive: String { text("rules.drive") }
    var rulesInbox: String { text("rules.inbox") }
    var rulesQueued: String { text("rules.queued") }

    func statusQueued(_ agent: String) -> String { text("status.queued", ["agent": agent]) }
    func statusSent(_ agent: String) -> String { text("status.sent", ["agent": agent]) }
    var statusStop: String { text("status.stop") }
    func statusStopAgent(_ agent: String) -> String { text("status.stopAgent", ["agent": agent]) }
    var notifyStop: String { text("notify.stop") }

    var aliasesTitle: String { text("aliases.title") }
    var aliasesAdd: String { text("aliases.add") }
    var aliasesFooter: String { text("aliases.footer") }
    var aliasesConflict: String { text("aliases.conflict") }

    func recovered(_ count: Int) -> String { self.count("recovered", count) }
    var tooLarge: String { text("tooLarge") }
    var shareRecording: String { text("shareRecording") }
    var delete: String { text("delete") }
    var signedOut: String { text("signedOut") }
    var privacy: String { text("privacy") }

    // MARK: Overlay and Live Activity words (§3.3, §3.4)

    var recording: String { text("la.recording") }
    var stopSend: String { text("la.stopSend") }
    var saving: String { text("la.saving") }
    var sent: String { text("la.sent") }
    var sentDetail: String { text("la.sentDetail") }
    var savedOnPhone: String { text("la.savedOnPhone") }
    var savedOnPhoneDetail: String { text("la.originalAccountDetail") }
    var tooShort: String { text("la.tooShort") }
    var micBusy: String { text("la.micBusy") }
    var failed: String { text("la.failed") }
    var overlayInstruction: String { text("overlay.instruction") }
    var overlayLimit: String { text("overlay.limit") }

    // MARK: Confirmations (§3.6)

    func confirmBanner(_ count: Int) -> String { self.count("confirm.banner", count) }
    func confirmSend(_ agent: String) -> String { text("confirm.send", ["agent": agent]) }
    var confirmInbox: String { text("confirm.inbox") }
    var confirmShowAll: String { text("confirm.showAll") }

    // MARK: Outcomes shown in place after Stop (§2.7, receipts R9 and R10)

    func receiptCancelled(_ title: String) -> String { text("receipt.cancelled", ["title": title]) }
    func receiptStopped(_ agent: String) -> String { text("receipt.stopped", ["agent": agent]) }
    func receiptUncertain(_ agent: String) -> String { text("receipt.uncertain", ["agent": agent]) }
    /// "Couldn't file this recording. It's still here.": a held recording delivery won't retry.
    var receiptFailed: String { text("receipt.failed") }
    /// "Cancelled · saved to Inbox": what the assistant's queued message says once Stop wins.
    var noticeCancelled: String { text("notice.cancelled") }

    // MARK: Shared words from the pinned export

    var errorGeneric: String { design.text("src.matrix.chat-copy.copies.errorGeneric") }
    var dismiss: String { design.text("src.matrix.chat-copy.copies.dismiss") }
    var cancel: String { design.text("src.matrix.chat-copy.copies.cancel") }

    // MARK: Full-screen overlay guidance (5-locale local table until K0 export carries them)

    var overlayStarting: String { CaptureOverlayExtraCopy.text("overlay.starting", locale: design.locale) }
    var overlayActionButtonHint: String { CaptureOverlayExtraCopy.text("overlay.actionButtonHint", locale: design.locale) }
    var overlayDiscard: String { CaptureOverlayExtraCopy.text("overlay.discard", locale: design.locale) }
    var overlayDiscardTitle: String { CaptureOverlayExtraCopy.text("overlay.discard.title", locale: design.locale) }
    var overlayDiscardConfirm: String { CaptureOverlayExtraCopy.text("overlay.discard.confirm", locale: design.locale) }
    var overlayDiscardKeep: String { CaptureOverlayExtraCopy.text("overlay.discard.keep", locale: design.locale) }
    var overlayWarning: String { CaptureOverlayExtraCopy.text("overlay.warning", locale: design.locale) }
    var overlayGuideDrivePhrase: String { CaptureOverlayExtraCopy.text("overlay.guide.drive.phrase", locale: design.locale) }
    var overlayGuideDriveDest: String { CaptureOverlayExtraCopy.text("overlay.guide.drive.dest", locale: design.locale) }
    var overlayGuideInboxPhrase: String { CaptureOverlayExtraCopy.text("overlay.guide.inbox.phrase", locale: design.locale) }
    var overlayGuideInboxDest: String { CaptureOverlayExtraCopy.text("overlay.guide.inbox.dest", locale: design.locale) }
    var overlaySetupMicPrompt: String { CaptureOverlayExtraCopy.text("overlay.setup.micPrompt", locale: design.locale) }
    var overlaySetupAllowAndStart: String { CaptureOverlayExtraCopy.text("overlay.setup.allowAndStart", locale: design.locale) }
    var overlaySetupLiveActivities: String { CaptureOverlayExtraCopy.text("overlay.setup.liveActivities", locale: design.locale) }
    var overlaySetupRecordNow: String { CaptureOverlayExtraCopy.text("overlay.setup.recordNow", locale: design.locale) }
    var overlaySetupRoomUnavailable: String { CaptureOverlayExtraCopy.text("overlay.setup.roomUnavailable", locale: design.locale) }
    var overlayFailedStart: String { CaptureOverlayExtraCopy.text("overlay.failed.start", locale: design.locale) }
    var overlayFailedKept: String { CaptureOverlayExtraCopy.text("overlay.failed.kept", locale: design.locale) }
    var overlayFailedOpenVoiceCapture: String { CaptureOverlayExtraCopy.text("overlay.failed.openVoiceCapture", locale: design.locale) }
    var overlayTryAgain: String { CaptureOverlayExtraCopy.text("overlay.tryAgain", locale: design.locale) }
    var overlayAnnouncementThirtySeconds: String { CaptureOverlayExtraCopy.text("overlay.announcement.thirtySeconds", locale: design.locale) }
    // Unified first-time setup and recorder instruction (REQ-VOICE-CAPTURE-MOCKUP-UX-01, Neon-locked).
    var overlaySetupUnifiedTitle: String { CaptureOverlayExtraCopy.text("overlay.setup.unified.title", locale: design.locale) }
    var overlaySetupUnifiedBody: String { CaptureOverlayExtraCopy.text("overlay.setup.unified.body", locale: design.locale) }
    var overlaySetupUnifiedDisclosureGeneric: String {
        CaptureOverlayExtraCopy.text("overlay.setup.unified.disclosure.generic", locale: design.locale)
    }
    var overlaySetupUnifiedAllowAndRecord: String {
        CaptureOverlayExtraCopy.text("overlay.setup.unified.allowAndRecord", locale: design.locale)
    }
    var overlayInstructionTapAnywhere: String { CaptureOverlayExtraCopy.text("overlay.instruction.tapAnywhere", locale: design.locale) }
    var overlayInstructionWarning30: String { CaptureOverlayExtraCopy.text("overlay.instruction.warning30", locale: design.locale) }

    /// The setup step's disclosure naming the exact transcription provider shown before Allow.
    func overlaySetupUnifiedDisclosure(provider: String) -> String {
        CaptureOverlayExtraCopy.text("overlay.setup.unified.disclosure", locale: design.locale,
                                     arguments: ["provider": provider])
    }

    // MARK: Hermes-native destination chip, setup & settings copy (5 locales)

    func overlayDestinationGoesTo(_ agent: String) -> String {
        CaptureOverlayExtraCopy.text("overlay.destination.goesTo", locale: design.locale, arguments: ["agent": agent])
    }

    func overlaySentTo(_ agent: String) -> String {
        CaptureOverlayExtraCopy.text("overlay.sentTo", locale: design.locale, arguments: ["agent": agent])
    }

    func overlaySentToDetail(_ agent: String) -> String {
        CaptureOverlayExtraCopy.text("overlay.sentToDetail", locale: design.locale, arguments: ["agent": agent])
    }

    var overlaySetupTranscriptionTitle: String {
        CaptureOverlayExtraCopy.text("overlay.setup.transcriptionTitle", locale: design.locale)
    }

    var overlaySetupTranscriptionBody: String {
        CaptureOverlayExtraCopy.text("overlay.setup.transcriptionBody", locale: design.locale)
    }

    var overlaySetupNoCloudAssistant: String {
        CaptureOverlayExtraCopy.text("overlay.setup.noCloudAssistant", locale: design.locale)
    }

    func hermesIntro(agent: String?) -> String {
        if let agent, !agent.isEmpty {
            return CaptureOverlayExtraCopy.text("settings.hermes.intro", locale: design.locale, arguments: ["agent": agent])
        }
        return CaptureOverlayExtraCopy.text("settings.hermes.intro.none", locale: design.locale)
    }

    func hermesOpenChat(_ agent: String) -> String {
        CaptureOverlayExtraCopy.text("settings.hermes.openChat", locale: design.locale, arguments: ["agent": agent])
    }

    var hermesPrivacy: String {
        CaptureOverlayExtraCopy.text("settings.hermes.privacy", locale: design.locale)
    }

    var hermesHeldConsent: String {
        CaptureOverlayExtraCopy.text("settings.hermes.heldConsent", locale: design.locale)
    }

    var hermesAllowTranscription: String {
        CaptureOverlayExtraCopy.text("settings.hermes.allowTranscription", locale: design.locale)
    }

    // MARK: Held recording recovery (5 locales, pending Neon copy lock)

    var recoveryCheck: String { extra("settings.hermes.recovery.check") }
    func recoveryDestination(_ agent: String) -> String {
        extra("settings.hermes.recovery.destination", ["agent": agent])
    }
    func recoveryRoomChanged(_ agent: String) -> String {
        extra("settings.hermes.recovery.roomChanged", ["agent": agent])
    }
    var recoveryNotNow: String { extra("settings.hermes.recovery.notNow") }
    var recoveryChecking: String { extra("settings.hermes.recovery.checking") }
    var recoveryAssistantUnavailable: String { extra("settings.hermes.recovery.assistantUnavailable") }
    var recoveryAmbiguous: String { extra("settings.hermes.recovery.ambiguous") }
    var recoveryAIConsent: String { extra("settings.hermes.recovery.aiConsent") }
    func recoveryLastChecked(_ time: String) -> String {
        extra("settings.hermes.recovery.lastChecked", ["time": time])
    }

    // MARK: Per-recording delivery status (5 locales, pending copy lock)

    var overlaySending: String { extra("la.sending") }
    var overlayNeedsAction: String { extra("la.needsAction") }

    // MARK: Overlay status rail (REQ-VOICE-CAPTURE-VISUAL-STATUS-UX-01, Neon lock 2026-12-17)

    var overlayStepSaved: String { extra("overlay.step.saved") }
    var overlayStepSending: String { extra("overlay.step.sending") }
    var overlayStepSent: String { extra("overlay.step.sent") }
    var overlayStepPaused: String { extra("overlay.step.paused") }
    func overlaySendingTo(_ agent: String) -> String { extra("overlay.sendingTo", ["agent": agent]) }
    var overlayDone: String { extra("overlay.done") }
    var overlayReviewAndSend: String { extra("overlay.reviewAndSend") }
    func statusNeedsAction(_ count: Int) -> String { extra("settings.statusNeedsAction", ["count": String(count)]) }
    var recordingsTitle: String { extra("recordings.title") }
    var recordingSaving: String { extra("recordings.saving") }
    var recordingOnPhone: String { extra("recordings.onPhone") }
    var recordingSending: String { extra("recordings.sending") }
    var recordingRetrying: String { extra("recordings.retrying") }
    var recordingChecking: String { extra("recordings.checking") }
    func recordingDelivered(_ agent: String?) -> String {
        agent.map { extra("recordings.delivered", ["agent": $0]) } ?? extra("recordings.delivered.none")
    }
    var recordingProcessing: String { extra("recordings.processing") }
    var recordingProcessed: String { extra("recordings.processed") }
    var recordingProcessingFailed: String { extra("recordings.processingFailed") }
    var recordingNeedsConfirmation: String { extra("recordings.needsConfirmation") }

    // MARK: Recording history before delivery attaches (5 locales, pending copy lock)

    var recordingsOpen: String { extra("recordings.open") }
    var recordingsLocked: String { extra("recordings.locked") }
    var recordingsConnecting: String { extra("recordings.connecting") }
    var recordingsEmpty: String { extra("recordings.empty") }
    var statusConnecting: String { extra("settings.statusConnecting") }
    var statusUnavailable: String { extra("settings.statusUnavailable") }

    private func extra(_ suffix: String, _ arguments: KeyValuePairs<String, String> = [:]) -> String {
        CaptureOverlayExtraCopy.text(suffix, locale: design.locale, arguments: arguments)
    }

    func overlayGuideAgentPhrase(_ agent: String) -> String {
        CaptureOverlayExtraCopy.text("overlay.guide.agent.phrase", locale: design.locale, arguments: ["agent": agent])
    }

    func overlayGuideAgentDest(_ agent: String) -> String {
        CaptureOverlayExtraCopy.text("overlay.guide.agent.dest", locale: design.locale, arguments: ["agent": agent])
    }

    func overlayRoutingHint(agent: String?) -> String {
        if let agent, !agent.isEmpty {
            return CaptureOverlayExtraCopy.text("overlay.routingHint", locale: design.locale, arguments: ["agent": agent])
        }
        return CaptureOverlayExtraCopy.text("overlay.routingHint.none", locale: design.locale)
    }
}

// GENERATED from atum-desktop a5168b76 (`feat/phone-widget-capture-copy`,
// `apps/desktop/shared/matrix-phone-capture-copy.ts`, verbatim, five locales).
// PENDING-COPY: K0's wave 5a export is not imported yet (lanes doc §2 K0; CA
// runs the import). Keys are the export suffixes after `CaptureCopy.prefix`.
// Function values use `{name}` for the desktop parameter; `.one` is count 1;
// `.none` is the `agent === null` branch. `zh` is Simplified Chinese
// (`zh-Hans`). Never hand-edit a value; regenerate from the desktop source.
enum CapturePendingCopy {
    /// The table locale for any spelling of the five export locales.
    nonisolated static func tableLocale(_ locale: String) -> String {
        let code = locale.lowercased().replacingOccurrences(of: "_", with: "-")
        if code.hasPrefix("zh-hant") || code.hasPrefix("zh-tw") || code.hasPrefix("zh-hk") { return "zh-Hant" }
        if code.hasPrefix("zh") { return "zh" }
        let language = String(code.prefix(2))
        return ["en", "vi", "ja"].contains(language) ? language : "en"
    }

    nonisolated static func has(_ suffix: String) -> Bool { tables[suffix] != nil }

    /// The pending value in `locale` (English when a locale is missing), with
    /// each `{name}` replaced.
    nonisolated static func text(_ suffix: String, locale: String,
                                 arguments: KeyValuePairs<String, String> = [:]) -> String {
        let row = tables[suffix]
        var value = row?[tableLocale(locale)] ?? row?["en"] ?? suffix
        for (name, word) in arguments {
            value = value.replacingOccurrences(of: "{\(name)}", with: word)
        }
        return value
    }

    nonisolated static let tables: [String: [String: String]] = [
        "aliases.add": [
            "en": "Add a name",
            "vi": "Thêm tên",
            "ja": "名前を追加",
            "zh": "添加名字",
            "zh-Hant": "新增名字",
        ],
        "aliases.conflict": [
            "en": "Another assistant already uses this name.",
            "vi": "Trợ lý khác đã dùng tên này.",
            "ja": "この名前は別のアシスタントが使っています。",
            "zh": "其他助手已在使用这个名字。",
            "zh-Hant": "其他助理已在使用這個名字。",
        ],
        "aliases.footer": [
            "en": "Atum acts without asking only when a recording starts with an assistant’s exact name or one of these names.",
            "vi": "Atum chỉ tự thực hiện khi bản ghi bắt đầu bằng đúng tên trợ lý hoặc một trong các tên này.",
            "ja": "録音がアシスタントの正確な名前か、ここにある名前で始まるときだけ、Atumは確認なしで実行します。",
            "zh": "只有当录音以助手的准确名字或这里的名字开头时，Atum 才会直接执行，不再询问。",
            "zh-Hant": "只有當錄音以助理的正確名字或這裡的名字開頭時，Atum 才會直接執行，不再詢問。",
        ],
        "aliases.title": [
            "en": "Spoken names",
            "vi": "Tên gọi khi nói",
            "ja": "呼び名",
            "zh": "称呼",
            "zh-Hant": "稱呼",
        ],
        "confirm.banner": [
            "en": "{count} voice requests need your OK",
            "vi": "{count} yêu cầu bằng giọng nói cần bạn xác nhận",
            "ja": "音声での依頼 {count} 件が確認待ちです",
            "zh": "{count} 条语音请求待你确认",
            "zh-Hant": "{count} 則語音請求待你確認",
        ],
        "confirm.banner.one": [
            "en": "1 voice request needs your OK",
            "vi": "1 yêu cầu bằng giọng nói cần bạn xác nhận",
            "ja": "音声での依頼 1 件が確認待ちです",
            "zh": "1 条语音请求待你确认",
            "zh-Hant": "1 則語音請求待你確認",
        ],
        "confirm.inbox": [
            "en": "Save to Inbox",
            "vi": "Lưu vào Inbox",
            "ja": "Inboxに保存",
            "zh": "保存到 Inbox",
            "zh-Hant": "儲存到 Inbox",
        ],
        "confirm.send": [
            "en": "Send to {agent}",
            "vi": "Gửi cho {agent}",
            "ja": "{agent}に送信",
            "zh": "发送给 {agent}",
            "zh-Hant": "傳送給 {agent}",
        ],
        "confirm.showAll": [
            "en": "Show all",
            "vi": "Xem tất cả",
            "ja": "すべて表示",
            "zh": "显示全部",
            "zh-Hant": "顯示全部",
        ],
        "control.name": [
            "en": "Voice capture",
            "vi": "Ghi âm nhanh",
            "ja": "クイック録音",
            "zh": "快速录音",
            "zh-Hant": "快速錄音",
        ],
        "delete": [
            "en": "Delete",
            "vi": "Xóa",
            "ja": "削除",
            "zh": "删除",
            "zh-Hant": "刪除",
        ],
        "intent.title": [
            "en": "Voice capture",
            "vi": "Ghi âm nhanh",
            "ja": "クイック録音",
            "zh": "快速录音",
            "zh-Hant": "快速錄音",
        ],
        "la.failed": [
            "en": "Couldn’t save that recording",
            "vi": "Không lưu được bản ghi",
            "ja": "録音を保存できませんでした",
            "zh": "无法保存这条录音",
            "zh-Hant": "無法儲存這則錄音",
        ],
        "la.micBusy": [
            "en": "Microphone is busy",
            "vi": "Micrô đang được dùng",
            "ja": "マイクは使用中です",
            "zh": "麦克风正在使用中",
            "zh-Hant": "麥克風正在使用中",
        ],
        "la.recording": [
            "en": "Recording",
            "vi": "Đang ghi âm",
            "ja": "録音中",
            "zh": "正在录音",
            "zh-Hant": "正在錄音",
        ],
        "la.savedOnPhone": [
            "en": "Saved on iPhone",
            "vi": "Đã lưu trên iPhone",
            "ja": "iPhoneに保存しました",
            "zh": "已存储在 iPhone 上",
            "zh-Hant": "已儲存在 iPhone 上",
        ],
        "la.originalAccountDetail": [
            "en": "Open Voice capture in the original account",
            "vi": "Mở Ghi âm nhanh trong tài khoản ban đầu",
            "ja": "元のアカウントで音声キャプチャを開いてください",
            "zh": "请在原账户中打开语音录制",
            "zh-Hant": "請在原帳號中開啟語音錄製",
        ],
        "la.saving": [
            "en": "Saving…",
            "vi": "Đang lưu…",
            "ja": "保存中…",
            "zh": "正在保存…",
            "zh-Hant": "正在儲存…",
        ],
        "la.sent": [
            "en": "Sent",
            "vi": "Đã gửi",
            "ja": "送信済み",
            "zh": "已发送",
            "zh-Hant": "已傳送",
        ],
        "la.sentDetail": [
            "en": "Results appear in Voice capture",
            "vi": "Kết quả hiện trong Voice capture",
            "ja": "結果はVoice captureに表示されます",
            "zh": "结果会显示在 Voice capture 中",
            "zh-Hant": "結果會顯示在 Voice capture 中",
        ],
        "la.stopSend": [
            "en": "Stop and send",
            "vi": "Dừng và gửi",
            "ja": "停止して送信",
            "zh": "停止并发送",
            "zh-Hant": "停止並傳送",
        ],
        "la.tapToSend": [
            "en": "Tap to stop and send",
            "vi": "Chạm để dừng và gửi",
            "ja": "タップで停止して送信",
            "zh": "轻点即可停止并发送",
            "zh-Hant": "輕點即可停止並傳送",
        ],
        "la.tapToSendUnlock": [
            "en": "Tap and unlock to stop and send",
            "vi": "Chạm và mở khóa để dừng và gửi",
            "ja": "タップしてロックを解除すると停止して送信",
            "zh": "轻点并解锁即可停止并发送",
            "zh-Hant": "輕點並解鎖即可停止並傳送",
        ],
        "la.tooShort": [
            "en": "Too short — nothing sent",
            "vi": "Quá ngắn — chưa gửi gì",
            "ja": "短すぎるため送信していません",
            "zh": "太短，未发送",
            "zh-Hant": "太短，未傳送",
        ],
        "notice.cancelled": [
            "en": "Cancelled · saved to Inbox",
            "vi": "Đã hủy · đã lưu vào Inbox",
            "ja": "キャンセルしました · Inboxに保存しました",
            "zh": "已取消 · 已保存到 Inbox",
            "zh-Hant": "已取消 · 已儲存到 Inbox",
        ],
        "notice.queued": [
            "en": "🎙 Queued: “{excerpt}” · Starts in 10 s",
            "vi": "🎙 Đang chờ: “{excerpt}” · Bắt đầu sau 10 giây",
            "ja": "🎙 待機中：「{excerpt}」· 10秒後に開始",
            "zh": "🎙 已排队：“{excerpt}” · 10 秒后开始",
            "zh-Hant": "🎙 已排入：「{excerpt}」· 10 秒後開始",
        ],
        "notify.stop": [
            "en": "Stop",
            "vi": "Dừng",
            "ja": "停止",
            "zh": "停止",
            "zh-Hant": "停止",
        ],
        "openChat": [
            "en": "Open Voice capture chat",
            "vi": "Mở cuộc trò chuyện Voice capture",
            "ja": "Voice captureチャットを開く",
            "zh": "打开 Voice capture 聊天",
            "zh-Hant": "開啟 Voice capture 聊天",
        ],
        "openSettings": [
            "en": "Open Settings",
            "vi": "Mở Cài đặt",
            "ja": "設定を開く",
            "zh": "打开设置",
            "zh-Hant": "開啟設定",
        ],
        "overlay.instruction": [
            "en": "Tap anywhere to stop and send",
            "vi": "Chạm vào bất kỳ đâu để dừng và gửi",
            "ja": "どこかをタップすると停止して送信",
            "zh": "轻点任意位置即可停止并发送",
            "zh-Hant": "輕點任意位置即可停止並傳送",
        ],
        "overlay.limit": [
            "en": "Recording · max 30:00",
            "vi": "Đang ghi âm · tối đa 30:00",
            "ja": "録音中 · 最大 30:00",
            "zh": "正在录音 · 最长 30:00",
            "zh-Hant": "正在錄音 · 最長 30:00",
        ],
        "privacy": [
            "en": "Recordings are end-to-end encrypted in your Voice capture chat. To route one, your iPhone shares that recording’s key with Atum’s servers for that recording only, and the key is deleted once it’s filed. Turning sharing off later can’t undo a transcript or note that already exists. Notes keep the text; the audio isn’t copied to Drive.",
            "vi": "Bản ghi được mã hóa đầu-cuối trong cuộc trò chuyện Voice capture. Để định tuyến, iPhone chia sẻ khóa của riêng bản ghi đó với máy chủ Atum, và khóa bị xóa sau khi lưu xong. Tắt chia sẻ sau đó không xóa được văn bản hay ghi chú đã tạo. Ghi chú chỉ giữ phần chữ; bản ghi âm không được sao chép vào Drive.",
            "ja": "録音はVoice captureチャットでエンドツーエンド暗号化されています。振り分けのため、iPhoneはその録音の鍵だけをAtumのサーバーと共有し、保存が終わると鍵は削除されます。あとから共有をオフにしても、作成済みの文字起こしやメモは消えません。メモに残るのは文字だけで、音声はDriveにコピーされません。",
            "zh": "录音在你的 Voice capture 聊天中端到端加密。为分发录音，iPhone 只会将这一条录音的密钥分享给 Atum 的服务器，归档完成后密钥即被删除。之后关闭分享，也无法撤销已生成的文字稿或笔记。笔记只保留文字，音频不会复制到 Drive。",
            "zh-Hant": "錄音在你的 Voice capture 聊天中端對端加密。為了分派錄音，iPhone 只會將這則錄音的金鑰分享給 Atum 的伺服器，歸檔完成後金鑰即被刪除。之後關閉分享，也無法撤銷已產生的逐字稿或筆記。筆記只保留文字，音訊不會複製到 Drive。",
        ],
        "receipt.agentUnavailable": [
            "en": "{agent} isn’t available, so this was saved to Inbox.",
            "vi": "{agent} hiện không khả dụng nên đã lưu vào Inbox.",
            "ja": "{agent}は利用できないため、Inboxに保存しました。",
            "zh": "{agent} 目前不可用，已保存到 Inbox。",
            "zh-Hant": "{agent} 目前無法使用，已儲存到 Inbox。",
        ],
        "receipt.cancelled": [
            "en": "Cancelled. Saved to Inbox · {title}",
            "vi": "Đã hủy. Đã lưu vào Inbox · {title}",
            "ja": "キャンセルしました。Inboxに保存しました · {title}",
            "zh": "已取消。已保存到 Inbox · {title}",
            "zh-Hant": "已取消。已儲存到 Inbox · {title}",
        ],
        "receipt.command": [
            "en": "Sent to {agent}. They’ll reply in their chat.",
            "vi": "Đã gửi cho {agent}. Trợ lý sẽ trả lời trong cuộc trò chuyện riêng.",
            "ja": "{agent}に送信しました。返信はそのアシスタントのチャットに届きます。",
            "zh": "已发送给 {agent}。助手会在自己的聊天中回复。",
            "zh-Hant": "已傳送給 {agent}。助理會在自己的聊天中回覆。",
        ],
        "receipt.confirm": [
            "en": "Waiting for your OK to send to {agent}.",
            "vi": "Đang chờ bạn xác nhận để gửi cho {agent}.",
            "ja": "{agent}に送信してよいか、確認を待っています。",
            "zh": "正在等待你确认是否发送给 {agent}。",
            "zh-Hant": "正在等待你確認是否傳送給 {agent}。",
        ],
        "receipt.drive": [
            "en": "Saved to Drive · Voice notes/{month}/{file}",
            "vi": "Đã lưu vào Drive · Voice notes/{month}/{file}",
            "ja": "Driveに保存しました · Voice notes/{month}/{file}",
            "zh": "已保存到 Drive · Voice notes/{month}/{file}",
            "zh-Hant": "已儲存到 Drive · Voice notes/{month}/{file}",
        ],
        "receipt.failed": [
            "en": "Couldn’t file this recording. It’s still here.",
            "vi": "Không lưu được bản ghi này. Bản ghi vẫn ở đây.",
            "ja": "この録音を保存できませんでした。録音はここに残っています。",
            "zh": "无法归档这条录音，录音仍保留在这里。",
            "zh-Hant": "無法歸檔這則錄音，錄音仍保留在這裡。",
        ],
        "receipt.inbox": [
            "en": "Saved to Inbox · {title}",
            "vi": "Đã lưu vào Inbox · {title}",
            "ja": "Inboxに保存しました · {title}",
            "zh": "已保存到 Inbox · {title}",
            "zh-Hant": "已儲存到 Inbox · {title}",
        ],
        "receipt.inboxHint": [
            "en": "Saved to Inbox · {title}. This sounds like a job for {agent}; you can send it from Voice capture.",
            "vi": "Đã lưu vào Inbox · {title}. Có vẻ đây là việc cho {agent}; bạn có thể gửi từ Voice capture.",
            "ja": "Inboxに保存しました · {title}。{agent}への依頼のようです。Voice captureから送信できます。",
            "zh": "已保存到 Inbox · {title}。这似乎是交给 {agent} 的任务，你可以在 Voice capture 中发送。",
            "zh-Hant": "已儲存到 Inbox · {title}。這似乎是交給 {agent} 的任務，你可以在 Voice capture 中傳送。",
        ],
        "receipt.inboxJevDown": [
            "en": "Saved to Inbox. Couldn’t check it was for {agent}; you can send it from Voice capture.",
            "vi": "Đã lưu vào Inbox. Chưa xác định được đây là việc cho {agent}; bạn có thể gửi từ Voice capture.",
            "ja": "Inboxに保存しました。{agent}への依頼か確認できませんでした。Voice captureから送信できます。",
            "zh": "已保存到 Inbox。无法确认这是否是给 {agent} 的任务，你可以在 Voice capture 中发送。",
            "zh-Hant": "已儲存到 Inbox。無法確認這是否是給 {agent} 的任務，你可以在 Voice capture 中傳送。",
        ],
        "receipt.stopped": [
            "en": "Stopped {agent}.",
            "vi": "Đã dừng {agent}.",
            "ja": "{agent}を停止しました。",
            "zh": "已停止 {agent}。",
            "zh-Hant": "已停止 {agent}。",
        ],
        "receipt.uncertain": [
            "en": "{agent} may have started this before it stopped. Check their chat.",
            "vi": "{agent} có thể đã bắt đầu việc này trước khi dừng. Hãy xem cuộc trò chuyện của trợ lý.",
            "ja": "{agent}は停止する前にこの作業を始めた可能性があります。チャットを確認してください。",
            "zh": "{agent} 可能在停止前已开始处理。请查看该助手的聊天。",
            "zh-Hant": "{agent} 可能在停止前已開始處理。請查看該助理的聊天。",
        ],
        "receipt.untranscribed": [
            "en": "Couldn’t transcribe this one. A note is in Inbox, and the recording stays here.",
            "vi": "Không chuyển được thành chữ. Đã có ghi chú trong Inbox, bản ghi vẫn ở đây.",
            "ja": "文字起こしできませんでした。Inboxにメモがあり、録音はここに残っています。",
            "zh": "这条录音无法转成文字。Inbox 中已有一条笔记，录音仍保留在这里。",
            "zh-Hant": "這則錄音無法轉成文字。Inbox 中已有一則筆記，錄音仍保留在這裡。",
        ],
        "recovered": [
            "en": "{count} recordings recovered after Atum closed",
            "vi": "Đã khôi phục {count} bản ghi sau khi Atum bị đóng",
            "ja": "Atumが終了したあと、録音を {count} 件復元しました",
            "zh": "Atum 关闭后已恢复 {count} 条录音",
            "zh-Hant": "Atum 關閉後已復原 {count} 則錄音",
        ],
        "recovered.one": [
            "en": "1 recording recovered after Atum closed",
            "vi": "Đã khôi phục 1 bản ghi sau khi Atum bị đóng",
            "ja": "Atumが終了したあと、録音を 1 件復元しました",
            "zh": "Atum 关闭后已恢复 1 条录音",
            "zh-Hant": "Atum 關閉後已復原 1 則錄音",
        ],
        "room.name": [
            "en": "Voice capture",
            "vi": "Voice capture",
            "ja": "Voice capture",
            "zh": "Voice capture",
            "zh-Hant": "Voice capture",
        ],
        "room.topic": [
            "en": "Your voice notes from the Action button.",
            "vi": "Ghi âm từ nút Tác vụ của bạn.",
            "ja": "アクションボタンからの録音。",
            "zh": "来自操作按钮的录音。",
            "zh-Hant": "來自動作按鈕的錄音。",
        ],
        "rules.agent": [
            "en": "Start with an assistant’s name, like “{agent}, …”, to give them a task. They reply in their chat.",
            "vi": "Bắt đầu bằng tên trợ lý, như “{agent}, …”, để giao việc. Trợ lý sẽ trả lời trong cuộc trò chuyện riêng.",
            "ja": "「{agent}、…」のようにアシスタントの名前から話し始めると、作業を依頼できます。返信はそのアシスタントのチャットに届きます。",
            "zh": "以助手名字开头，例如“{agent}，…”，即可交代任务。助手会在自己的聊天中回复。",
            "zh-Hant": "以助理名字開頭，例如「{agent}，…」，即可交辦任務。助理會在自己的聊天中回覆。",
        ],
        "rules.agent.none": [
            "en": "Start with an assistant’s name to give them a task. They reply in their chat.",
            "vi": "Bắt đầu bằng tên trợ lý để giao việc. Trợ lý sẽ trả lời trong cuộc trò chuyện riêng.",
            "ja": "アシスタントの名前から話し始めると、作業を依頼できます。返信はそのアシスタントのチャットに届きます。",
            "zh": "以助手名字开头即可交代任务。助手会在自己的聊天中回复。",
            "zh-Hant": "以助理名字開頭即可交辦任務。助理會在自己的聊天中回覆。",
        ],
        "rules.drive": [
            "en": "Start with “Drive,” to save the transcript to Drive › Voice notes.",
            "vi": "Bắt đầu bằng “Drive,” để lưu văn bản vào Drive › Voice notes.",
            "ja": "「Drive、」から話し始めると、文字起こしをDrive › Voice notesに保存します。",
            "zh": "以“Drive，”开头，会将文字稿保存到 Drive › Voice notes。",
            "zh-Hant": "以「Drive，」開頭，會將逐字稿儲存到 Drive › Voice notes。",
        ],
        "rules.inbox": [
            "en": "Anything else becomes a note in Brain › 0. Inbox.",
            "vi": "Mọi thứ khác thành ghi chú trong Brain › 0. Inbox.",
            "ja": "それ以外はBrain › 0. Inboxのメモになります。",
            "zh": "其他内容都会成为 Brain › 0. Inbox 中的笔记。",
            "zh-Hant": "其他內容都會成為 Brain › 0. Inbox 中的筆記。",
        ],
        "rules.queued": [
            "en": "Tasks wait 10 seconds before they start, so you can stop them.",
            "vi": "Việc được giao sẽ chờ 10 giây trước khi bắt đầu để bạn có thể dừng lại.",
            "ja": "依頼は始まるまで10秒待つので、その間に止められます。",
            "zh": "任务开始前会等待 10 秒，方便你随时停止。",
            "zh-Hant": "任務開始前會等待 10 秒，方便你隨時停止。",
        ],
        "settings.intro": [
            "en": "Hold the Action button to record up to 30 minutes. Hold it again, or tap the screen, to send. Ideas go to your Brain Inbox, “Drive, …” saves to Drive, and “{agent}, …” asks that assistant.",
            "vi": "Nhấn giữ nút Tác vụ để ghi âm tối đa 30 phút. Nhấn giữ lần nữa hoặc chạm màn hình để gửi. Ý tưởng vào Inbox trong Brain, “Drive, …” lưu vào Drive, còn “{agent}, …” giao việc cho trợ lý đó.",
            "ja": "アクションボタンを長押しすると、最長30分まで録音できます。もう一度長押しするか、画面をタップすると送信します。アイデアはBrainのInboxへ、「Drive、…」はDriveに保存、「{agent}、…」はそのアシスタントに依頼します。",
            "zh": "按住操作按钮即可录音，最长 30 分钟。再次按住或轻点屏幕即可发送。想法会进入 Brain 的 Inbox，“Drive，…”会保存到 Drive，“{agent}，…”会交给该助手处理。",
            "zh-Hant": "按住動作按鈕即可錄音，最長 30 分鐘。再次按住或輕點螢幕即可傳送。想法會進入 Brain 的 Inbox，「Drive，…」會儲存到 Drive，「{agent}，…」會交給該助理處理。",
        ],
        "settings.intro.none": [
            "en": "Hold the Action button to record up to 30 minutes. Hold it again, or tap the screen, to send. Ideas go to your Brain Inbox, “Drive, …” saves to Drive, and starting with an assistant’s name asks that assistant.",
            "vi": "Nhấn giữ nút Tác vụ để ghi âm tối đa 30 phút. Nhấn giữ lần nữa hoặc chạm màn hình để gửi. Ý tưởng vào Inbox trong Brain, “Drive, …” lưu vào Drive, còn bắt đầu bằng tên một trợ lý sẽ giao việc cho trợ lý đó.",
            "ja": "アクションボタンを長押しすると、最長30分まで録音できます。もう一度長押しするか、画面をタップすると送信します。アイデアはBrainのInboxへ、「Drive、…」はDriveに保存、アシスタントの名前から話し始めるとそのアシスタントに依頼します。",
            "zh": "按住操作按钮即可录音，最长 30 分钟。再次按住或轻点屏幕即可发送。想法会进入 Brain 的 Inbox，“Drive，…”会保存到 Drive，以助手名字开头则会交给该助手处理。",
            "zh-Hant": "按住動作按鈕即可錄音，最長 30 分鐘。再次按住或輕點螢幕即可傳送。想法會進入 Brain 的 Inbox，「Drive，…」會儲存到 Drive，以助理名字開頭則會交給該助理處理。",
        ],
        "settings.statusConfirm": [
            "en": "{count} need your OK",
            "vi": "{count} cần bạn xác nhận",
            "ja": "確認待ち {count} 件",
            "zh": "{count} 条待你确认",
            "zh-Hant": "{count} 則待你確認",
        ],
        "settings.statusConfirm.one": [
            "en": "1 needs your OK",
            "vi": "1 cần bạn xác nhận",
            "ja": "確認待ち 1 件",
            "zh": "1 条待你确认",
            "zh-Hant": "1 則待你確認",
        ],
        "settings.statusOn": [
            "en": "On",
            "vi": "Đang bật",
            "ja": "オン",
            "zh": "已开启",
            "zh-Hant": "已開啟",
        ],
        "settings.statusSetup": [
            "en": "Set up",
            "vi": "Thiết lập",
            "ja": "未設定",
            "zh": "待设置",
            "zh-Hant": "待設定",
        ],
        "settings.statusWaiting": [
            "en": "{count} waiting to send",
            "vi": "{count} đang chờ gửi",
            "ja": "送信待ち {count} 件",
            "zh": "{count} 条待发送",
            "zh-Hant": "{count} 則待傳送",
        ],
        "settings.title": [
            "en": "Voice capture",
            "vi": "Ghi âm nhanh",
            "ja": "クイック録音",
            "zh": "快速录音",
            "zh-Hant": "快速錄音",
        ],
        "setup.button.body": [
            "en": "Open the Settings app › Action Button. Swipe to Controls, tap Choose a Control, then pick Atum › Voice capture.",
            "vi": "Mở ứng dụng Cài đặt › Nút Tác vụ. Vuốt đến Điều khiển, chạm Chọn điều khiển, rồi chọn Atum › Ghi âm nhanh.",
            "ja": "設定アプリ › アクションボタン を開きます。「コントロール」までスワイプし、「コントロールを選択」をタップして、Atum › クイック録音 を選びます。",
            "zh": "打开“设置”App › 操作按钮。滑动到“控制”，轻点“选择控制”，然后选择 Atum › 快速录音。",
            "zh-Hant": "打開「設定」App › 動作按鈕。滑動到「控制項目」，點一下「選擇控制項目」，然後選擇 Atum › 快速錄音。",
        ],
        "setup.button.other": [
            "en": "No Action button? Add Voice capture to Control Center or the Lock Screen.",
            "vi": "Không có nút Tác vụ? Hãy thêm Ghi âm nhanh vào Trung tâm điều khiển hoặc Màn hình khóa.",
            "ja": "アクションボタンがない場合は、クイック録音をコントロールセンターかロック画面に追加してください。",
            "zh": "没有操作按钮？可以将快速录音添加到控制中心或锁定屏幕。",
            "zh-Hant": "沒有動作按鈕？可以將快速錄音加入控制中心或鎖定畫面。",
        ],
        "setup.button.title": [
            "en": "Put it on the Action button",
            "vi": "Gán vào nút Tác vụ",
            "ja": "アクションボタンに割り当てる",
            "zh": "设为操作按钮",
            "zh-Hant": "設為動作按鈕",
        ],
        "setup.consent.allow": [
            "en": "Allow",
            "vi": "Cho phép",
            "ja": "許可",
            "zh": "允许",
            "zh-Hant": "允許",
        ],
        "setup.consent.body": [
            "en": "Atum transcribes each recording on Atum’s servers. Jev, Atum’s router run through OpenRouter, reads the transcript to decide where it goes. The recording itself stays in your encrypted Voice capture chat.",
            "vi": "Atum chuyển giọng nói thành chữ trên máy chủ của Atum. Jev, bộ định tuyến của Atum chạy qua OpenRouter, đọc văn bản để quyết định nơi lưu. Bản ghi âm vẫn nằm trong cuộc trò chuyện Voice capture được mã hóa của bạn.",
            "ja": "Atumは各録音をAtumのサーバーで文字起こしします。OpenRouter経由で動くAtumの振り分け役Jevが、文字起こしを読んで保存先を決めます。録音そのものは、暗号化されたVoice captureチャットに残ります。",
            "zh": "Atum 会在 Atum 的服务器上将每条录音转成文字。Atum 的路由服务 Jev 通过 OpenRouter 运行，会读取文字稿来决定保存位置。录音本身仍保留在你已加密的 Voice capture 聊天中。",
            "zh-Hant": "Atum 會在 Atum 的伺服器上將每則錄音轉成文字。Atum 的路由服務 Jev 透過 OpenRouter 執行，會讀取逐字稿來決定儲存位置。錄音本身仍保留在你已加密的 Voice capture 聊天中。",
        ],
        "setup.consent.title": [
            "en": "Let Atum route your recordings",
            "vi": "Cho phép Atum định tuyến bản ghi",
            "ja": "録音の振り分けをAtumに許可",
            "zh": "允许 Atum 分发你的录音",
            "zh-Hant": "允許 Atum 分派你的錄音",
        ],
        "setup.la.off": [
            "en": "Live Activities are off for Atum, so recording can’t start from the Action button. Turn them on in Settings › Atum › Live Activities.",
            "vi": "Hoạt động trực tiếp của Atum đang tắt nên không thể ghi âm từ nút Tác vụ. Hãy bật trong Cài đặt › Atum › Hoạt động trực tiếp.",
            "ja": "Atumのライブアクティビティがオフのため、アクションボタンから録音を始められません。設定 › Atum › ライブアクティビティ でオンにしてください。",
            "zh": "Atum 的实时活动已关闭，因此无法通过操作按钮开始录音。请在“设置 › Atum › 实时活动”中开启。",
            "zh-Hant": "Atum 的即時動態已關閉，因此無法透過動作按鈕開始錄音。請在「設定 › Atum › 即時動態」中開啟。",
        ],
        "setup.mic.allow": [
            "en": "Allow",
            "vi": "Cho phép",
            "ja": "許可",
            "zh": "允许",
            "zh-Hant": "允許",
        ],
        "setup.mic.denied": [
            "en": "Microphone access is off for Atum. Turn it on in Settings › Atum.",
            "vi": "Atum chưa được dùng micrô. Hãy bật trong Cài đặt › Atum.",
            "ja": "Atumのマイクへのアクセスがオフです。設定 › Atum でオンにしてください。",
            "zh": "Atum 的麦克风权限已关闭。请在“设置 › Atum”中开启。",
            "zh-Hant": "Atum 的麥克風權限已關閉。請在「設定 › Atum」中開啟。",
        ],
        "setup.mic.title": [
            "en": "Allow the microphone",
            "vi": "Cho phép micrô",
            "ja": "マイクを許可",
            "zh": "允许使用麦克风",
            "zh-Hant": "允許使用麥克風",
        ],
        "setup.room.create": [
            "en": "Turn on",
            "vi": "Bật",
            "ja": "オンにする",
            "zh": "开启",
            "zh-Hant": "開啟",
        ],
        "setup.room.done": [
            "en": "Your recordings and their results appear in this chat.",
            "vi": "Bản ghi và kết quả sẽ hiện trong cuộc trò chuyện này.",
            "ja": "録音とその結果はこのチャットに表示されます。",
            "zh": "录音及其结果会显示在这个聊天中。",
            "zh-Hant": "錄音及其結果會顯示在這個聊天中。",
        ],
        "setup.room.title": [
            "en": "Create your Voice capture chat",
            "vi": "Tạo cuộc trò chuyện Voice capture",
            "ja": "Voice captureチャットを作成",
            "zh": "创建 Voice capture 聊天",
            "zh-Hant": "建立 Voice capture 聊天",
        ],
        "setup.room.unavailable": [
            "en": "Not available yet",
            "vi": "Chưa khả dụng",
            "ja": "まだ利用できません",
            "zh": "暂不可用",
            "zh-Hant": "暫時無法使用",
        ],
        "shareRecording": [
            "en": "Share recording",
            "vi": "Chia sẻ bản ghi",
            "ja": "録音を共有",
            "zh": "分享录音",
            "zh-Hant": "分享錄音",
        ],
        "signedOut": [
            "en": "Sign in to use voice capture.",
            "vi": "Đăng nhập để dùng ghi âm nhanh.",
            "ja": "クイック録音を使うにはログインしてください。",
            "zh": "登录后即可使用快速录音。",
            "zh-Hant": "登入後即可使用快速錄音。",
        ],
        "status.queued": [
            "en": "Queued for {agent}",
            "vi": "Đang chờ gửi cho {agent}",
            "ja": "{agent}への依頼を待機中",
            "zh": "等待发送给 {agent}",
            "zh-Hant": "等待傳送給 {agent}",
        ],
        "status.sent": [
            "en": "Sent to {agent}",
            "vi": "Đã gửi cho {agent}",
            "ja": "{agent}に送信しました",
            "zh": "已发送给 {agent}",
            "zh-Hant": "已傳送給 {agent}",
        ],
        "status.stop": [
            "en": "Stop",
            "vi": "Dừng",
            "ja": "停止",
            "zh": "停止",
            "zh-Hant": "停止",
        ],
        "status.stopAgent": [
            "en": "Stop {agent}",
            "vi": "Dừng {agent}",
            "ja": "{agent}を停止",
            "zh": "停止 {agent}",
            "zh-Hant": "停止 {agent}",
        ],
        "tooLarge": [
            "en": "Too large to send",
            "vi": "Quá lớn để gửi",
            "ja": "大きすぎて送信できません",
            "zh": "文件太大，无法发送",
            "zh-Hant": "檔案太大，無法傳送",
        ],
        "tryNow": [
            "en": "Try now",
            "vi": "Thử lại",
            "ja": "今すぐ試す",
            "zh": "立即重试",
            "zh-Hant": "立即重試",
        ],
    ]
}

/// Additional 5-locale copy for the full-screen voice capture experience
/// (`REQ-W5A-ACTION-BUTTON-FULLSCREEN-01`). Kept separate from the generated
/// `CapturePendingCopy` table so desktop export checks remain exact.
enum CaptureOverlayExtraCopy {
    nonisolated static func text(_ suffix: String, locale: String,
                                 arguments: KeyValuePairs<String, String> = [:]) -> String {
        let row = tables[suffix]
        var value = row?[CapturePendingCopy.tableLocale(locale)] ?? row?["en"] ?? suffix
        for (name, word) in arguments {
            value = value.replacingOccurrences(of: "{\(name)}", with: word)
        }
        return value
    }

    nonisolated static let tables: [String: [String: String]] = [
        "overlay.starting": [
            "en": "Starting…",
            "vi": "Đang bắt đầu…",
            "ja": "開始中…",
            "zh": "正在开始…",
            "zh-Hant": "正在開始…",
        ],
        "overlay.actionButtonHint": [
            "en": "or press and hold the Action Button again",
            "vi": "hoặc nhấn giữ nút Tác vụ lần nữa",
            "ja": "またはアクションボタンをもう一度長押し",
            "zh": "或再次按住操作按钮",
            "zh-Hant": "或再次按住動作按鈕",
        ],
        "overlay.routingHint": [
            "en": "“{agent}, …” · “Drive, …” · or speak for Inbox",
            "vi": "“{agent}, …” · “Drive, …” · hoặc nói để lưu Inbox",
            "ja": "「{agent}、…」·「Drive、…」· その他はInboxへ",
            "zh": "“{agent}，…” · “Drive，…” · 或直接说存入 Inbox",
            "zh-Hant": "「{agent}，…」·「Drive，…」· 或直接說存入 Inbox",
        ],
        "overlay.routingHint.none": [
            "en": "“Drive, …” · or speak for Inbox",
            "vi": "“Drive, …” · hoặc nói để lưu Inbox",
            "ja": "「Drive、…」· その他はInboxへ",
            "zh": "“Drive，…” · 或直接说存入 Inbox",
            "zh-Hant": "「Drive，…」· 或直接說存入 Inbox",
        ],
        "overlay.discard": [
            "en": "Discard",
            "vi": "Hủy",
            "ja": "破棄",
            "zh": "丢弃",
            "zh-Hant": "捨棄",
        ],
        "overlay.discard.title": [
            "en": "Discard recording?",
            "vi": "Hủy bản ghi này?",
            "ja": "録音を破棄しますか？",
            "zh": "丢弃这条录音？",
            "zh-Hant": "捨棄這則錄音？",
        ],
        "overlay.discard.confirm": [
            "en": "Discard",
            "vi": "Hủy bản ghi",
            "ja": "破棄",
            "zh": "丢弃",
            "zh-Hant": "捨棄",
        ],
        "overlay.discard.keep": [
            "en": "Keep recording",
            "vi": "Tiếp tục ghi",
            "ja": "録音を続ける",
            "zh": "继续录音",
            "zh-Hant": "繼續錄音",
        ],
        "overlay.warning": [
            "en": "Stops and sends at 30:00",
            "vi": "Tự dừng và gửi ở 30:00",
            "ja": "30:00で自動停止して送信します",
            "zh": "将在 30:00 自动停止并发送",
            "zh-Hant": "將在 30:00 自動停止並傳送",
        ],
        "overlay.guide.agent.phrase": [
            "en": "“{agent}, …”",
            "vi": "“{agent}, …”",
            "ja": "「{agent}、…」",
            "zh": "“{agent}，…”",
            "zh-Hant": "「{agent}，…」",
        ],
        "overlay.guide.agent.dest": [
            "en": "asks {agent}",
            "vi": "hỏi {agent}",
            "ja": "{agent}に依頼",
            "zh": "发给 {agent}",
            "zh-Hant": "交給 {agent}",
        ],
        "overlay.guide.drive.phrase": [
            "en": "“Drive, …”",
            "vi": "“Drive, …”",
            "ja": "「Drive、…」",
            "zh": "“Drive，…”",
            "zh-Hant": "「Drive，…」",
        ],
        "overlay.guide.drive.dest": [
            "en": "saves to Drive",
            "vi": "lưu vào Drive",
            "ja": "Driveに保存",
            "zh": "保存到 Drive",
            "zh-Hant": "儲存到 Drive",
        ],
        "overlay.guide.inbox.phrase": [
            "en": "Just talk",
            "vi": "Chỉ cần nói",
            "ja": "そのまま話す",
            "zh": "直接开口说",
            "zh-Hant": "直接開口說",
        ],
        "overlay.guide.inbox.dest": [
            "en": "Brain Inbox",
            "vi": "Brain Inbox",
            "ja": "Brain Inbox",
            "zh": "Brain Inbox",
            "zh-Hant": "Brain Inbox",
        ],
        "overlay.setup.micPrompt": [
            "en": "Atum needs the microphone to record.",
            "vi": "Atum cần quyền micro để ghi âm.",
            "ja": "録音するにはAtumのマイクへのアクセスが必要です。",
            "zh": "Atum 需要麦克风权限才能录音。",
            "zh-Hant": "Atum 需要麥克風權限才能錄音。",
        ],
        "overlay.setup.allowAndStart": [
            "en": "Allow and start",
            "vi": "Cho phép và bắt đầu",
            "ja": "許可して開始",
            "zh": "允许并开始",
            "zh-Hant": "允許並開始",
        ],
        "overlay.setup.unified.title": [
            "en": "Set up voice capture",
            "vi": "Thiết lập ghi âm nhanh",
            "ja": "音声キャプチャを設定",
            "zh": "设置语音速记",
            "zh-Hant": "設定語音速記",
        ],
        "overlay.setup.unified.body": [
            "en": "Record a voice note to your assistant with one tap. Your audio is transcribed and sent to your assistant so it can reply.",
            "vi": "Ghi âm gửi trợ lý chỉ với một chạm. Giọng nói của bạn được chuyển thành văn bản và gửi đến trợ lý để phản hồi.",
            "ja": "ワンタップでアシスタントに音声メモを録音できます。音声は文字起こしされ、返信のためにアシスタントへ送信されます。",
            "zh": "轻点一下即可给助手录制语音速记。你的语音会被转成文字并发送给助手，以便为你回复。",
            "zh-Hant": "輕點一下即可向助理錄製語音速記。你的語音會轉成文字並傳送給助理，以便為你回覆。",
        ],
        "overlay.setup.unified.disclosure": [
            "en": "Uses your microphone. Audio is transcribed via {provider} and shared with your assistant’s AI provider. You can change this anytime in Settings.",
            "vi": "Cần quyền micro. Âm thanh được chuyển thành văn bản qua {provider} và gửi đến nhà cung cấp AI của trợ lý. Bạn có thể thay đổi bất cứ lúc nào trong Cài đặt.",
            "ja": "マイクを使用します。音声は{provider}で文字起こしされ、アシスタントのAIプロバイダーに共有されます。設定からいつでも変更できます。",
            "zh": "需要使用麦克风。语音会通过 {provider} 转成文字，并共享给助手的 AI 提供商。你可以随时在“设置”中更改。",
            "zh-Hant": "需要使用麥克風。語音會透過 {provider} 轉成文字，並與助理的 AI 供應商共享。你可以隨時在「設定」中更改。",
        ],
        "overlay.setup.unified.disclosure.generic": [
            "en": "Uses your microphone. Audio is transcribed and shared with your assistant’s AI provider. You can change this anytime in Settings.",
            "vi": "Cần quyền micro. Âm thanh được chuyển thành văn bản và gửi đến nhà cung cấp AI của trợ lý. Bạn có thể thay đổi bất cứ lúc nào trong Cài đặt.",
            "ja": "マイクを使用します。音声は文字起こしされ、アシスタントのAIプロバイダーに共有されます。設定からいつでも変更できます。",
            "zh": "需要使用麦克风。语音会被转成文字并共享给助手的 AI 提供商。你可以随时在“设置”中更改。",
            "zh-Hant": "需要使用麥克風。語音會轉成文字並與助理的 AI 供應商共享。你可以隨時在「設定」中更改。",
        ],
        "overlay.setup.unified.allowAndRecord": [
            "en": "Allow and start recording",
            "vi": "Cho phép và bắt đầu ghi âm",
            "ja": "許可して録音を開始",
            "zh": "允许并开始录音",
            "zh-Hant": "允許並開始錄音",
        ],
        "overlay.instruction.tapAnywhere": [
            "en": "Tap anywhere to stop and send",
            "vi": "Chạm bất kỳ đâu để dừng và gửi",
            "ja": "画面のどこかをタップして停止・送信",
            "zh": "轻点任意位置停止并发送",
            "zh-Hant": "輕點任意位置停止並傳送",
        ],
        "overlay.instruction.warning30": [
            "en": "Stops and sends at 30:00",
            "vi": "Tự động dừng và gửi ở 30:00",
            "ja": "30:00で自動的に停止・送信されます",
            "zh": "将在 30:00 自动停止并发送",
            "zh-Hant": "將於 30:00 自動停止並傳送",
        ],
        "overlay.setup.liveActivities": [
            "en": "Turn on Live Activities to record from the Action button or Lock Screen.",
            "vi": "Bật Hoạt động trực tiếp để ghi âm từ nút Tác vụ hoặc Màn hình khóa.",
            "ja": "アクションボタンやロック画面から録音するにはライブアクティビティをオンにしてください。",
            "zh": "开启实时活动后，即可通过操作按钮或锁定屏幕录音。",
            "zh-Hant": "開啟即時動態後，即可透過動作按鈕或鎖定畫面錄音。",
        ],
        "overlay.setup.recordNow": [
            "en": "Record now",
            "vi": "Ghi âm ngay",
            "ja": "今すぐ録音",
            "zh": "立即录音",
            "zh-Hant": "立即錄音",
        ],
        "overlay.setup.roomUnavailable": [
            "en": "Voice capture isn’t available on this account yet.",
            "vi": "Tính năng ghi âm nhanh chưa khả dụng trên tài khoản này.",
            "ja": "このアカウントではまだクイック録音を利用できません。",
            "zh": "此账号暂不可使用快速录音。",
            "zh-Hant": "此帳號暫時無法使用快速錄音。",
        ],
        "overlay.failed.start": [
            "en": "Couldn’t start recording.",
            "vi": "Không thể bắt đầu ghi âm.",
            "ja": "録音を開始できませんでした。",
            "zh": "无法开始录音。",
            "zh-Hant": "無法開始錄音。",
        ],
        "overlay.failed.kept": [
            "en": "Saved on this iPhone.",
            "vi": "Đã lưu trên iPhone này.",
            "ja": "このiPhoneに保存されています。",
            "zh": "已保存在这台 iPhone 上。",
            "zh-Hant": "已儲存在這台 iPhone 上。",
        ],
        "overlay.failed.openVoiceCapture": [
            "en": "Open Voice capture",
            "vi": "Mở Ghi âm nhanh",
            "ja": "クイック録音を開く",
            "zh": "打开快速录音",
            "zh-Hant": "開啟快速錄音",
        ],
        "overlay.tryAgain": [
            "en": "Try again",
            "vi": "Thử lại",
            "ja": "もう一度試す",
            "zh": "重试",
            "zh-Hant": "再試一次",
        ],
        "overlay.announcement.thirtySeconds": [
            "en": "30 seconds left",
            "vi": "Còn 30 giây",
            "ja": "残り30秒",
            "zh": "还剩 30 秒",
            "zh-Hant": "還剩 30 秒",
        ],
        "overlay.destination.goesTo": [
            "en": "Goes to {agent}",
            "vi": "Gửi tới {agent}",
            "ja": "{agent}に送信",
            "zh": "发送给 {agent}",
            "zh-Hant": "傳送給 {agent}",
        ],
        "overlay.sentTo": [
            "en": "Sent to {agent}",
            "vi": "Đã gửi tới {agent}",
            "ja": "{agent}に送信しました",
            "zh": "已发送给 {agent}",
            "zh-Hant": "已傳送給 {agent}",
        ],
        "overlay.sentToDetail": [
            "en": "Replies appear in {agent}’s chat",
            "vi": "Phản hồi hiện trong cuộc trò chuyện với {agent}",
            "ja": "返信は{agent}のチャットに届きます",
            "zh": "回复会显示在 {agent} 的聊天中",
            "zh-Hant": "回覆會顯示在 {agent} 的聊天中",
        ],
        "overlay.setup.transcriptionTitle": [
            "en": "Allow voice transcription",
            "vi": "Cho phép chép lời giọng nói",
            "ja": "音声の文字起こしを許可",
            "zh": "允许语音转文字",
            "zh-Hant": "允許語音轉文字",
        ],
        "overlay.setup.transcriptionBody": [
            "en": "Voice captures are sent directly to your cloud assistant and transcribed so they can read and reply.",
            "vi": "Bản ghi âm được gửi trực tiếp cho trợ lý đám mây của bạn và chuyển thành chữ để trợ lý đọc và trả lời.",
            "ja": "録音はクラウドのアシスタントに直接送信され、内容を読んで返信できるよう文字起こしされます。",
            "zh": "语音录音会直接发送给你的云端助手并转成文字，以便助手阅读和回复。",
            "zh-Hant": "語音錄音會直接傳送給你的雲端助理並轉成文字，以便助理閱讀與回覆。",
        ],
        "overlay.setup.noCloudAssistant": [
            "en": "Voice capture needs an active cloud assistant on this account.",
            "vi": "Ghi âm nhanh cần một trợ lý đám mây đang hoạt động trên tài khoản này.",
            "ja": "クイック録音を使うには、このアカウントに有効なクラウドのアシスタントが必要です。",
            "zh": "快速录音需要此账号上有一个启用中的云端助手。",
            "zh-Hant": "快速錄音需要此帳號上有一個啟用中的雲端助理。",
        ],
        "settings.hermes.intro": [
            "en": "Hold the Action button or tap the mic to record up to 30 minutes. Tap anywhere to stop and send directly to {agent}.",
            "vi": "Nhấn giữ nút Tác vụ hoặc chạm micrô để ghi âm tối đa 30 phút. Chạm bất kỳ đâu để dừng và gửi thẳng cho {agent}.",
            "ja": "アクションボタンを長押しするかマイクをタップして最長30分まで録音できます。どこかをタップすると停止して{agent}に直接送信します。",
            "zh": "按住操作按钮或轻点麦克风即可录音，最长 30 分钟。轻点任意位置即可停止并直接发送给 {agent}。",
            "zh-Hant": "按住動作按鈕或輕點麥克風即可錄音，最長 30 分鐘。輕點任意位置即可停止並直接傳送給 {agent}。",
        ],
        "settings.hermes.intro.none": [
            "en": "Hold the Action button or tap the mic to record up to 30 minutes. Tap anywhere to stop and send directly to your cloud assistant.",
            "vi": "Nhấn giữ nút Tác vụ hoặc chạm micrô để ghi âm tối đa 30 phút. Chạm bất kỳ đâu để dừng và gửi thẳng cho trợ lý đám mây của bạn.",
            "ja": "アクションボタンを長押しするかマイクをタップして最長30分まで録音できます。どこかをタップすると停止してクラウドのアシスタントに直接送信します。",
            "zh": "按住操作按钮或轻点麦克风即可录音，最长 30 分钟。轻点任意位置即可停止并直接发送给你的云端助手。",
            "zh-Hant": "按住動作按鈕或輕點麥克風即可錄音，最長 30 分鐘。輕點任意位置即可停止並直接傳送給你的雲端助理。",
        ],
        "settings.hermes.openChat": [
            "en": "Open {agent} chat",
            "vi": "Mở trò chuyện với {agent}",
            "ja": "{agent}のチャットを開く",
            "zh": "打开 {agent} 聊天",
            "zh-Hant": "開啟 {agent} 聊天",
        ],
        "settings.hermes.privacy": [
            "en": "Voice captures are sent directly to your chosen cloud assistant’s private chat. Audio is transcribed only after you allow transcription for that assistant.",
            "vi": "Bản ghi âm được gửi trực tiếp vào cuộc trò chuyện riêng với trợ lý đám mây bạn chọn. Âm thanh chỉ được chuyển thành chữ sau khi bạn cho phép với trợ lý đó.",
            "ja": "録音は選択したクラウドのアシスタントとのプライベートチャットに直接送信されます。音声は、そのアシスタントの文字起こしを許可したあとにのみ文字起こしされます。",
            "zh": "语音录音会直接发送到你选择的云端助手的私密聊天中。只有在你允许该助手进行转写后，音频才会被转成文字。",
            "zh-Hant": "語音錄音會直接傳送到你選擇的雲端助理的私密聊天中。只有在你允許該助理進行轉寫後，音訊才會被轉成文字。",
        ],
        "settings.hermes.heldConsent": [
            "en": "Allow voice transcription to send this recording.",
            "vi": "Cho phép chép lời giọng nói để gửi bản ghi này.",
            "ja": "この録音を送信するには音声の文字起こしを許可してください。",
            "zh": "允许语音转文字以发送这条录音。",
            "zh-Hant": "允許語音轉文字以傳送這則錄音。",
        ],
        "settings.hermes.allowTranscription": [
            "en": "Allow transcription",
            "vi": "Cho phép chép lời",
            "ja": "文字起こしを許可",
            "zh": "允许转写",
            "zh-Hant": "允許轉寫",
        ],
        // LOCKED (Gemini 4 Neon, 2026-12-17): REQ-VOICE-CAPTURE-VISUAL-STATUS-UX-01
        // overlay step rail, sending title, Done and Review & send.
        "overlay.step.saved": [
            "en": "Saved",
            "vi": "Đã lưu",
            "ja": "保存",
            "zh": "已保存",
            "zh-Hant": "已儲存",
        ],
        "overlay.step.sending": [
            "en": "Sending",
            "vi": "Đang gửi",
            "ja": "送信中",
            "zh": "发送中",
            "zh-Hant": "傳送中",
        ],
        "overlay.step.sent": [
            "en": "Sent",
            "vi": "Đã gửi",
            "ja": "送信済み",
            "zh": "已发送",
            "zh-Hant": "已傳送",
        ],
        "overlay.step.paused": [
            "en": "Paused",
            "vi": "Tạm dừng",
            "ja": "一時停止",
            "zh": "已暂停",
            "zh-Hant": "已暫停",
        ],
        "overlay.sendingTo": [
            "en": "Sending to {agent}…",
            "vi": "Đang gửi tới {agent}…",
            "ja": "{agent}に送信中…",
            "zh": "正在发送给 {agent}…",
            "zh-Hant": "正在傳送給 {agent}…",
        ],
        "overlay.done": [
            "en": "Done",
            "vi": "Xong",
            "ja": "完了",
            "zh": "完成",
            "zh-Hant": "完成",
        ],
        "overlay.reviewAndSend": [
            "en": "Review & send",
            "vi": "Xem & gửi lại",
            "ja": "確認して送信",
            "zh": "查看并发送",
            "zh-Hant": "查看並傳送",
        ],
        // Per-recording delivery status (2026-12-11; Neon lock revised 2026-12-17).
        "la.sending": [
            "en": "Sending…",
            "vi": "Đang gửi…",
            "ja": "送信中…",
            "zh": "正在发送…",
            "zh-Hant": "正在傳送…",
        ],
        "la.needsAction": [
            "en": "Couldn’t send",
            "vi": "Chưa gửi được",
            "ja": "送信できませんでした",
            "zh": "未能发送",
            "zh-Hant": "未能傳送",
        ],
        "settings.statusNeedsAction": [
            "en": "Action needed · {count}",
            "vi": "Cần xử lý · {count}",
            "ja": "対応が必要 · {count}",
            "zh": "需要处理 · {count}",
            "zh-Hant": "需要處理 · {count}",
        ],
        "recordings.title": [
            "en": "Recordings",
            "vi": "Bản ghi",
            "ja": "録音",
            "zh": "录音",
            "zh-Hant": "錄音",
        ],
        "recordings.saving": [
            "en": "Saving…",
            "vi": "Đang lưu…",
            "ja": "保存中…",
            "zh": "正在保存…",
            "zh-Hant": "正在儲存…",
        ],
        "recordings.onPhone": [
            "en": "Waiting to send",
            "vi": "Đang chờ gửi",
            "ja": "送信待ち",
            "zh": "等待发送",
            "zh-Hant": "等待傳送",
        ],
        "recordings.sending": [
            "en": "Sending…",
            "vi": "Đang gửi…",
            "ja": "送信中…",
            "zh": "正在发送…",
            "zh-Hant": "正在傳送…",
        ],
        "recordings.retrying": [
            "en": "Retrying…",
            "vi": "Đang thử lại…",
            "ja": "再試行中…",
            "zh": "正在重试…",
            "zh-Hant": "正在重試…",
        ],
        "recordings.checking": [
            "en": "Confirming delivery…",
            "vi": "Đang xác nhận…",
            "ja": "送信を確認中…",
            "zh": "正在确认送达…",
            "zh-Hant": "正在確認送達…",
        ],
        "recordings.delivered": [
            "en": "Sent to {agent}",
            "vi": "Đã gửi tới {agent}",
            "ja": "{agent}に送信済み",
            "zh": "已发送给 {agent}",
            "zh-Hant": "已傳送給 {agent}",
        ],
        "recordings.delivered.none": [
            "en": "Sent",
            "vi": "Đã gửi",
            "ja": "送信済み",
            "zh": "已发送",
            "zh-Hant": "已傳送",
        ],
        "recordings.processing": [
            "en": "Processing…",
            "vi": "Đang xử lý…",
            "ja": "処理中…",
            "zh": "正在处理…",
            "zh-Hant": "正在處理…",
        ],
        "recordings.processed": [
            "en": "Processed",
            "vi": "Đã xử lý",
            "ja": "処理済み",
            "zh": "已处理",
            "zh-Hant": "已處理",
        ],
        "recordings.processingFailed": [
            "en": "Processing failed",
            "vi": "Xử lý không thành công",
            "ja": "処理できませんでした",
            "zh": "处理失败",
            "zh-Hant": "處理失敗",
        ],
        "recordings.needsConfirmation": [
            "en": "Needs your OK",
            "vi": "Cần bạn xác nhận",
            "ja": "確認待ち",
            "zh": "待你确认",
            "zh-Hant": "待你確認",
        ],
        // PENDING-COPY: held-recording recovery, for Neon to lock.
        "settings.hermes.recovery.check": [
            "en": "Check and send",
            "vi": "Kiểm tra và gửi",
            "ja": "確認して送信",
            "zh": "检查并发送",
            "zh-Hant": "檢查並傳送",
        ],
        "settings.hermes.recovery.destination": [
            "en": "Send this recording to {agent}?",
            "vi": "Gửi bản ghi này cho {agent}?",
            "ja": "この録音を{agent}に送信しますか？",
            "zh": "将这条录音发送给 {agent}？",
            "zh-Hant": "將這則錄音傳送給 {agent}？",
        ],
        "settings.hermes.recovery.roomChanged": [
            "en": "Your chat with {agent} changed after you recorded this. It will go to your current chat with {agent}.",
            "vi": "Cuộc trò chuyện với {agent} đã thay đổi sau khi bạn ghi âm. Bản ghi sẽ được gửi vào cuộc trò chuyện hiện tại với {agent}.",
            "ja": "録音後に{agent}とのチャットが変わりました。現在の{agent}とのチャットに送信されます。",
            "zh": "录音后，你与 {agent} 的聊天已更换。录音将发送到你与 {agent} 的当前聊天。",
            "zh-Hant": "錄音後，你與 {agent} 的聊天已更換。錄音將傳送到你與 {agent} 的目前聊天。",
        ],
        "settings.hermes.recovery.notNow": [
            "en": "Not now",
            "vi": "Để sau",
            "ja": "今はしない",
            "zh": "暂不",
            "zh-Hant": "暫不",
        ],
        "settings.hermes.recovery.checking": [
            "en": "Couldn’t check right now. Try again in a moment.",
            "vi": "Chưa kiểm tra được lúc này. Hãy thử lại sau giây lát.",
            "ja": "今は確認できませんでした。しばらくしてからもう一度お試しください。",
            "zh": "暂时无法检查，请稍后再试。",
            "zh-Hant": "暫時無法檢查，請稍後再試。",
        ],
        "settings.hermes.recovery.assistantUnavailable": [
            "en": "The assistant this was recorded for isn’t available. You can share or delete it.",
            "vi": "Trợ lý nhận bản ghi này hiện không khả dụng. Bạn có thể chia sẻ hoặc xóa bản ghi.",
            "ja": "この録音の送信先のアシスタントは利用できません。共有または削除できます。",
            "zh": "这条录音对应的助手目前不可用。你可以分享或删除它。",
            "zh-Hant": "這則錄音對應的助理目前無法使用。你可以分享或刪除它。",
        ],
        "settings.hermes.recovery.ambiguous": [
            "en": "Atum can’t confirm where this should go, so it won’t send it. You can share or delete it.",
            "vi": "Atum không xác nhận được nơi cần gửi nên sẽ không gửi bản ghi này. Bạn có thể chia sẻ hoặc xóa bản ghi.",
            "ja": "送信先を確認できないため、Atumはこの録音を送信しません。共有または削除できます。",
            "zh": "Atum 无法确认这条录音应发送到哪里，因此不会发送。你可以分享或删除它。",
            "zh-Hant": "Atum 無法確認這則錄音應傳送到哪裡，因此不會傳送。你可以分享或刪除它。",
        ],
        "settings.hermes.recovery.aiConsent": [
            "en": "Turn on AI features to send this recording.",
            "vi": "Bật tính năng AI để gửi bản ghi này.",
            "ja": "この録音を送信するには、AI機能をオンにしてください。",
            "zh": "开启 AI 功能以发送这条录音。",
            "zh-Hant": "開啟 AI 功能以傳送這則錄音。",
        ],
        // PENDING-COPY (1.0.19): a held check that still can't resolve says when it last tried.
        "settings.hermes.recovery.lastChecked": [
            "en": "Last checked at {time}.",
            "vi": "Kiểm tra lần cuối lúc {time}.",
            "ja": "最終確認：{time}",
            "zh": "上次检查时间：{time}",
            "zh-Hant": "上次檢查時間：{time}",
        ],
        "recordings.open": [
            "en": "See recordings",
            "vi": "Xem bản ghi",
            "ja": "録音を見る",
            "zh": "查看录音",
            "zh-Hant": "查看錄音",
        ],
        "recordings.locked": [
            "en": "Recordings can’t be shown right now. Unlock your iPhone and make sure you’re signed in to Atum, then try again.",
            "vi": "Hiện chưa thể hiển thị bản ghi. Hãy mở khóa iPhone và đảm bảo bạn đã đăng nhập Atum, rồi thử lại.",
            "ja": "現在、録音を表示できません。iPhoneのロックを解除し、Atumにログインしていることを確認してから、もう一度お試しください。",
            "zh": "暂时无法显示录音。请解锁 iPhone 并确认已登录 Atum，然后重试。",
            "zh-Hant": "暫時無法顯示錄音。請解鎖 iPhone 並確認已登入 Atum，然後再試一次。",
        ],
        "recordings.connecting": [
            "en": "Showing recordings saved on this iPhone. Sending and setup continue once Atum finishes connecting.",
            "vi": "Đang hiển thị các bản ghi lưu trên iPhone này. Việc gửi và thiết lập sẽ tiếp tục khi Atum kết nối xong.",
            "ja": "このiPhoneに保存された録音を表示しています。Atumの接続が完了すると、送信と設定が再開されます。",
            "zh": "正在显示保存在这台 iPhone 上的录音。Atum 连接完成后将继续发送和设置。",
            "zh-Hant": "正在顯示儲存在這台 iPhone 上的錄音。Atum 連線完成後將繼續傳送和設定。",
        ],
        "recordings.empty": [
            "en": "No recordings on this iPhone.",
            "vi": "Không có bản ghi nào trên iPhone này.",
            "ja": "このiPhoneに録音はありません。",
            "zh": "这台 iPhone 上没有录音。",
            "zh-Hant": "這台 iPhone 上沒有錄音。",
        ],
        "settings.statusConnecting": [
            "en": "Connecting…",
            "vi": "Đang kết nối…",
            "ja": "接続中…",
            "zh": "正在连接…",
            "zh-Hant": "正在連線…",
        ],
        "settings.statusUnavailable": [
            "en": "Unavailable",
            "vi": "Không khả dụng",
            "ja": "利用できません",
            "zh": "不可用",
            "zh-Hant": "無法使用",
        ],
    ]
}
