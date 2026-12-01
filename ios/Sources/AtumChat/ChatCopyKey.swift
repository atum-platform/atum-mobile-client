/// Every exported copy key the S1 chat codes against. Keeping the key list in
/// the pure module lets package tests prove the immutable design pin contains
/// every locale and argument shape before the app can call `preconditionFailure`.
public enum ChatCopyKey: String, CaseIterable, Sendable {
    // Delivery (B7, B8)
    case pending = "src.matrix.copy.copies.pending"
    /// Desktop keeps it for the forward dialog's button; never a receipt
    /// (#89: a bubble says read only through its readers' faces).
    case sent = "src.matrix.chat-copy.copies.sent"
    case seen = "src.matrix.chat-copy.copies.seen"
    case seenBy = "src.matrix.chat-copy.copies.seenBy"
    case notSent = "src.matrix.chat-copy.copies.notSent"
    case retry = "src.matrix.chat-copy.copies.retry"
    case delete = "src.matrix.chat-copy.copies.delete"
    case cancel = "src.matrix.chat-copy.copies.cancel"
    // Signals (B10, B11)
    case typingOne = "src.matrix.chat-copy.copies.typingOne"
    case typingSome = "src.matrix.chat-copy.copies.typingSome"
    case typingMany = "src.matrix.chat-copy.copies.typingMany"
    case noAnswer = "src.matrix.mobile-copy.mobileChatCopy.noAnswer"
    // Position (B4, B15)
    case newMessages = "src.matrix.mobile-copy.mobileChatCopy.newMessages"
    case jumpToLatest = "src.matrix.mobile-copy.mobileChatCopy.jumpToLatest"
    case readMarker = "src.matrix.mobile-copy.mobileChatCopy.readMarker"
    // Content (B16–B19, B21)
    case edited = "src.matrix.mobile-copy.mobileChatCopy.edited"
    case redacted = "src.matrix.mobile-copy.mobileChatCopy.placeholder.redacted"
    case undecryptableOldHistory = "src.matrix.mobile-copy.mobileChatCopy.placeholder.undecryptableOldHistory"
    case undecryptable = "src.matrix.mobile-copy.mobileChatCopy.placeholder.undecryptable"
    case unsupported = "src.matrix.mobile-copy.mobileChatCopy.placeholder.unsupported"
    case photo = "src.matrix.mobile-copy.mobileChatCopy.photo"
    case file = "src.matrix.mobile-copy.mobileChatCopy.file"
    case you = "desktop.dm.you"
    case quoteUnavailable = "src.matrix.mobile-copy.mobileChatCopy.quoteUnavailable"
    case quoteJump = "src.matrix.chat-copy.copies.quoteJump"
    // Composer (B21, B25)
    case send = "desktop.common.send"
    case composerPlaceholder = "src.matrix.mobile-copy.mobileChatCopy.composerPlaceholder"
    case replyingTo = "src.matrix.chat-copy.copies.replyingTo"
    case cancelReply = "src.matrix.chat-copy.copies.cancelReply"
    case editing = "src.matrix.chat-copy.copies.editing"
    case cancelEdit = "src.matrix.chat-copy.copies.cancelEdit"
    case saveEdit = "src.matrix.chat-copy.copies.saveEdit"
    // Menu and sheets (B20, B22, §3.5)
    case copy = "src.matrix.chat-copy.copies.copy"
    case copied = "src.matrix.chat-copy.copies.copied"
    case selectText = "src.matrix.mobile-copy.mobileChatCopy.selectText"
    case reply = "src.matrix.chat-copy.copies.reply"
    case react = "src.matrix.chat-copy.copies.react"
    case reactWith = "src.matrix.chat-copy.copies.reactWith"
    case edit = "src.matrix.chat-copy.copies.edit"
    case deleteMessageTitle = "src.matrix.chat-copy.copies.deleteMessageTitle"
    case deleteMessageBody = "src.matrix.chat-copy.copies.deleteMessageBody"
    case deleteMessageAssistantNote = "src.matrix.chat-copy.copies.deleteMessageAssistantNote"
    case done = "desktop.common.done"
    // Empty chat (B2, U10)
    case greeting = "src.matrix.mobile-device-copy.mobileDeviceCopy.uiGreeting"
    // Empty chat (HC-4): desktop `greeting.tsx` (`matrixShell.greet*`, exported
    // as the phone's `mobileScreensCopy.greeting.*` with the same words),
    // `chat-copy.ts` `starters` and `copy.ts` `empty`.
    case greetingMorning = "src.matrix.mobile-copy.mobileScreensCopy.greeting.morning"
    case greetingAfternoon = "src.matrix.mobile-copy.mobileScreensCopy.greeting.afternoon"
    case greetingEvening = "src.matrix.mobile-copy.mobileScreensCopy.greeting.evening"
    case greetingPrompt = "src.matrix.mobile-copy.mobileScreensCopy.greeting.prompt"
    case starter0Label = "src.matrix.chat-copy.copies.starters.0.label"
    case starter0Text = "src.matrix.chat-copy.copies.starters.0.text"
    case starter1Label = "src.matrix.chat-copy.copies.starters.1.label"
    case starter1Text = "src.matrix.chat-copy.copies.starters.1.text"
    case starter2Label = "src.matrix.chat-copy.copies.starters.2.label"
    case starter2Text = "src.matrix.chat-copy.copies.starters.2.text"
    case noMessages = "src.matrix.copy.copies.empty"
    // Links (§4.2 item 6)
    case linkHeld = "src.matrix.mobile-copy.mobileChatCopy.linkHeld"
    case dismiss = "src.matrix.chat-copy.copies.dismiss"
    case errorGeneric = "src.matrix.chat-copy.copies.errorGeneric"
    // S2 chat title and info sheet
    case infoOpen = "src.matrix.mobile-copy.mobileChatCopy.info.open"
    case infoKindAssistant = "src.matrix.mobile-copy.mobileChatCopy.info.kindAssistant"
    case infoMemberCount = "src.matrix.mobile-copy.mobileChatCopy.info.memberCount"
    case infoAssistantAccessTitle = "src.matrix.mobile-copy.mobileChatCopy.info.assistantAccessTitle"
    case infoAssistantAccessPlain = "src.matrix.mobile-copy.mobileChatCopy.info.assistantAccessPlain"
    case infoAssistantAccessEncrypted = "src.matrix.mobile-copy.mobileChatCopy.info.assistantAccessEncrypted"
    case members = "src.matrix.chat-copy.copies.members"
    case pin = "src.matrix.chat-copy.copies.pin"
    case unpin = "src.matrix.chat-copy.copies.unpin"
    case mute = "src.matrix.chat-copy.copies.mute"
    case unmute = "src.matrix.chat-copy.copies.unmute"
    case deleteChat = "src.matrix.chat-copy.copies.deleteChat"
    case deleteChatTitle = "src.matrix.chat-copy.copies.deleteChatTitle"
    case deleteBotChatBody = "src.matrix.chat-copy.copies.deleteBotChatBody"
    // Report (HC-2, App Review 1.2): desktop `message-actions.tsx`,
    // `report-dialog.tsx`. Report person's own words are `ReportPendingCopy`.
    case report = "src.matrix.chat-copy.copies.report"
    case reportTitle = "src.matrix.chat-copy.copies.reportTitle"
    case reportBody = "src.matrix.chat-copy.copies.reportBody"
    case reportSent = "src.matrix.chat-copy.copies.reportSent"
    /// "Add details (optional)": the optional reason's stand-in until
    /// `ReportPendingCopy.reportReason` is exported.
    case reportNote = "desktop.dm.group.report.note"
    case pinLimit = "desktop.atum.roster.pinLimit"
    case firstPartyApp = "desktop.atum.roster.badgeFirstParty"
    case partnerApp = "desktop.atum.roster.badgePartner"
    // VoiceOver (B3)
    case incomingAnnouncement = "src.matrix.mobile-copy.mobileChatCopy.incomingAnnouncement"
    // Connection (B30)
    case connecting = "desktop.common.connecting"
    // Quiet recovery row (W4 E3, §3.8; Account)
    case recoverOldMessages = "src.matrix.mobile-copy.mobilePhoneCopy.recoverOldMessages"

    // S4 media
    case addFiles = "src.matrix.mobile-device-copy.mobileDeviceCopy.uiAddFiles"
    case photoLibrary = "src.matrix.mobile-device-copy.mobileDeviceCopy.attachmentsRows0Label"
    case chooseFile = "src.matrix.mobile-device-copy.mobileDeviceCopy.attachmentsRows1Label"
    case attachmentsTitle = "src.matrix.mobile-device-copy.mobileDeviceCopy.attachmentsTitle"
    case removeFile = "src.matrix.chat-copy.copies.removeFile"
    case mediaPhotoNumber = "src.matrix.mobile-copy.mobileChatCopy.media.photoNumber"
    case mediaRemovePhoto = "src.matrix.mobile-copy.mobileChatCopy.media.removePhoto"
    case mediaPreviewHint = "src.matrix.mobile-copy.mobileChatCopy.media.previewHint"
    case mediaOpenPhotoHint = "src.matrix.mobile-copy.mobileChatCopy.media.openPhotoHint"
    case mediaOpenFileHint = "src.matrix.mobile-copy.mobileChatCopy.media.openFileHint"
    case mediaShare = "src.matrix.mobile-copy.mobileChatCopy.media.share"
    case mediaCancelUpload = "src.matrix.mobile-copy.mobileChatCopy.media.cancelUpload"
    case mediaUploadProgress = "src.matrix.mobile-copy.mobileChatCopy.media.uploadProgress"
    case mediaLoadFailed = "src.matrix.mobile-copy.mobileChatCopy.media.loadFailed"
    case mediaOriginalFailed = "src.matrix.mobile-copy.mobileChatCopy.media.originalFailed"
    case mediaTooLargePhoto = "src.matrix.mobile-copy.mobileChatCopy.media.tooLargePhoto"
    case mediaTooLargeFile = "src.matrix.mobile-copy.mobileChatCopy.media.tooLargeFile"
    case mediaTooLargeSome = "src.matrix.mobile-copy.mobileChatCopy.media.tooLargeSome"
    case mediaTooMany = "src.matrix.mobile-copy.mobileChatCopy.media.tooMany"
    case mediaUnreadable = "src.matrix.mobile-copy.mobileChatCopy.media.unreadable"
    case mediaKindPDF = "src.matrix.mobile-copy.mobileChatCopy.media.kind.pdf"
    case mediaKindDocument = "src.matrix.mobile-copy.mobileChatCopy.media.kind.document"
    case mediaKindSpreadsheet = "src.matrix.mobile-copy.mobileChatCopy.media.kind.spreadsheet"
    case mediaKindPresentation = "src.matrix.mobile-copy.mobileChatCopy.media.kind.presentation"
    case mediaKindArchive = "src.matrix.mobile-copy.mobileChatCopy.media.kind.archive"
    case mediaKindVideo = "src.matrix.mobile-copy.mobileChatCopy.media.kind.video"
    case mediaKindAudio = "src.matrix.mobile-copy.mobileChatCopy.media.kind.audio"

    // S5 P0 app-bot notices and the continue-on-computer sheet
    case appBotNoticeNeedsSetup = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.needs_setup"
    case appBotNoticeNeedsIntake = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.needs_intake"
    case appBotNoticeAllowanceExhausted = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.allowance_exhausted"
    case appBotNoticeUnverifiedSender = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.unverified_sender"
    case appBotNoticeLinkPending = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.link_pending"
    case appBotNoticeBusy = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.busy"
    case appBotNoticeRateLimited = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.rate_limited"
    case appBotNoticeUnavailable = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.app_unavailable"
    case appBotNoticeTimeout = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.app_timeout"
    case appBotNoticeOutcomeUnknown = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.outcome_unknown"
    case appBotNoticeMissedOffline = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.missed_while_offline"
    case appBotNoticeSentBeforeLink = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.sent_before_link"
    case appBotNoticeUnsupported = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.unsupported_content"
    case appBotNoticeTooLong = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.message_too_long"
    case appBotNoticeCannotRead = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.cannot_read"
    case appBotNoticeAndyGroupDeclined = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.andy_group_declined"
    case appBotNoticeJoined = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.joined"
    case appBotNoticeNowGroup = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.now_group"
    case appBotNoticeAndyLeaving = "src.matrix.mobile-copy.mobileChatCopy.appBot.notice.andy_leaving"
    case appBotStart = "shared.matrix-app-chat-copy.matrixAppChatCopy.startBot"
    case appBotOpen = "shared.matrix-app-chat-copy.matrixAppChatCopy.openBot"
    case appBotFillIn = "src.matrix.mobile-copy.mobileChatCopy.appBot.fillIn"
    case appBotContinueTitle = "src.matrix.mobile-copy.mobileChatCopy.appBot.continueOnMac.title"
    case appBotContinueSetupBody = "src.matrix.mobile-copy.mobileChatCopy.appBot.continueOnMac.setupBody"
    case appBotContinueRouteBody = "src.matrix.mobile-copy.mobileChatCopy.appBot.continueOnMac.routeBody"
    case appBotGotIt = "src.matrix.mobile-copy.mobileChatCopy.appBot.gotIt"
    case appBotRoomFailed = "src.matrix.mobile-copy.mobileChatCopy.appBot.roomFailed"

    // The composer's working state and Stop (review C1, Wave 4 E5). Every
    // word is the desktop composer's own (`app.tsx` MatrixComposer, #46,
    // #87): "Stop" on the glyph, "Stopping…" while unconfirmed, the refused
    // band, and "Stopped." for a confirmed exact scheduled Stop. The pill's
    // working value is the exported phone chat state.
    case stopTurn = "shared.matrix-action-copy.matrixActionCopy.cancelHermes"
    case turnRunning = "src.matrix.mobile-device-copy.mobileDeviceCopy.chatStatesTurnRunningText"
    case turnStopping = "src.matrix.mobile-copy.mobileScreensCopy.cloud.stopping"
    case turnStopRefused = "src.matrix.mobile-copy.mobileScreensCopy.cloud.stopRefused"
    case scheduledStopped = "shared.matrix-agent-status-copy.matrixAgentStatusCopy.stopped"
    /// The disabled Stop's tooltip when no exact turn or scheduled run can be
    /// named (`app.tsx` inline, copied into `mobileScreensCopy.cloud`).
    case stopTargetUnavailable = "src.matrix.mobile-copy.mobileScreensCopy.cloud.stopTargetUnavailable"

    // In-chat search (HC-6): desktop `chat-search-copy.ts`.
    case searchChat = "src.matrix.chat-search-copy.copies.search"
    case searchOlder = "src.matrix.chat-search-copy.copies.older"
    case searchNewer = "src.matrix.chat-search-copy.copies.newer"
    case searchClose = "src.matrix.chat-search-copy.copies.close"
    case searchNoResults = "src.matrix.chat-search-copy.copies.noResults"
    case searchResult = "src.matrix.chat-search-copy.copies.result"
    case searchSearching = "src.matrix.chat-search-copy.copies.searching"
    case searchSearched = "src.matrix.chat-search-copy.copies.searched"

    // Row and chat menus (HC-7): desktop `roster-context-menu.tsx`,
    // `conversation-menu.tsx`, `person-info-panel.tsx`, `group-details.tsx`.
    case markRead = "src.matrix.chat-copy.copies.markRead"
    case markUnread = "src.matrix.chat-copy.copies.markUnread"
    case rename = "src.matrix.chat-copy.copies.rename"
    case renameTitle = "src.matrix.chat-copy.copies.renameTitle"
    case renameHelp = "src.matrix.chat-copy.copies.renameHelp"
    case renameLabel = "src.matrix.chat-copy.copies.renameLabel"
    case save = "src.matrix.chat-copy.copies.save"
    case lowPriority = "src.matrix.person-info-copy.copy.lowPriority"
    case blockPerson = "src.matrix.chat-copy.copies.blockPerson"
    case blockPersonTitle = "src.matrix.chat-copy.copies.blockPersonTitle"
    case blockPersonBody = "src.matrix.chat-copy.copies.blockPersonBody"
    case unblockPerson = "src.matrix.chat-copy.copies.unblockPerson"
    case addMembers = "src.matrix.group-picker-copy.copies.addMembers"

    // Look packs (W4-AH2): desktop `look/look-picker.tsx` and the
    // conversation menu's "Background" (`conversation-menu.tsx`).
    case conversationOptions = "src.matrix.chat-copy.copies.conversationOptions"
    case background = "src.matrix.chat-copy.copies.background"
    case backgroundDefault = "src.matrix.chat-copy.copies.backgroundDefault"
    case backgroundAtum = "src.matrix.chat-copy.copies.backgroundAtum"
    case backgroundApps = "src.matrix.chat-copy.copies.backgroundApps"
    case backgroundPrivate = "src.matrix.chat-copy.copies.backgroundPrivate"
    case backgroundSaveFailed = "src.matrix.chat-copy.copies.backgroundSaveFailed"
    case close = "desktop.common.close"
}
