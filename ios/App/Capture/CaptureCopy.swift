import AtumChat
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

    nonisolated static let tables: [String: [String: String]] = AtumCopyTable.load(
        named: "CapturePendingCopy", bundle: AtumCopyTable.resourceBundle
    ).entries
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

    nonisolated static let tables: [String: [String: String]] = AtumCopyTable.load(
        named: "CaptureOverlayExtraCopy", bundle: AtumCopyTable.resourceBundle
    ).entries
}
