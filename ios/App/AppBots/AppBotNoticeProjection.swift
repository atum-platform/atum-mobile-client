import AtumChat
import AtumDesign
import Foundation

struct AppBotNoticeDisplay: Equatable, Sendable {
    let app: AppBotPresentation
    let message: AppBotMessage
    let action: AppBotMessage.Action?
    let setupNotice: AppBotSetupNotice
}

struct AppBotNoticeProjectionInput: Equatable, Sendable {
    let rows: [ChatRow]
    let catalog: AppBotCatalogPresentation
    let roomID: String
    let roomIsEncrypted: Bool?
}

/// Synchronous per-transcript cache for `AppBotNoticeProjection.displays(_:)`.
/// Filters strictly to catalog-bot notice rows carrying `appBotMeta`, memoizing
/// the projected map by input equality so streaming tokens, receipts, and
/// non-notice rows skip re-parsing and notice action buttons paint cleanly on
/// the first frame with zero post-render `Task.detached` pop-in.
@MainActor
final class AppBotNoticeProjectionCache {
    private let maximumCachedNotices = 256
    private var lastInput: AppBotNoticeProjectionInput?
    private var lastDisplays = [String: AppBotNoticeDisplay]()

    func displays(rows: [ChatRow], catalog: AppBotCatalogPresentation,
                  roomID: String, roomIsEncrypted: Bool?) -> [String: AppBotNoticeDisplay] {
        guard roomIsEncrypted == false, !catalog.appsByBotUserID.isEmpty else {
            lastInput = nil
            if !lastDisplays.isEmpty { lastDisplays = [:] }
            return [:]
        }
        let noticeRows = rows.filter { row in
            guard case .notice = row.item.kind, row.item.appBotMeta != nil else { return false }
            return catalog.appsByBotUserID[row.item.sender] != nil
        }
        guard !noticeRows.isEmpty else {
            lastInput = nil
            if !lastDisplays.isEmpty { lastDisplays = [:] }
            return [:]
        }
        let input = AppBotNoticeProjectionInput(
            rows: noticeRows, catalog: catalog, roomID: roomID, roomIsEncrypted: roomIsEncrypted
        )
        if input == lastInput { return lastDisplays }
        let projected = AppBotNoticeProjection.displays(input)
        // Project all notices together for newest-action-wins semantics.
        // A very long history must not be retained by the memo.
        if noticeRows.count <= maximumCachedNotices {
            lastInput = input
            lastDisplays = projected
        } else {
            lastInput = nil
            lastDisplays = [:]
        }
        return projected
    }
}

enum AppBotNoticeProjection {
    /// Parse and project the authenticated notices. Input rows are immutable
    /// values, so a later snapshot simply replaces this result by row ID.
    static func displays(_ input: AppBotNoticeProjectionInput) -> [String: AppBotNoticeDisplay] {
        guard !input.catalog.appsByBotUserID.isEmpty else { return [:] }
        var parsedByID = [String: (app: AppBotPresentation, message: AppBotMessage)]()
        for row in input.rows {
            guard let app = input.catalog.appsByBotUserID[row.item.sender],
                  let message = parse(row, app: app, roomIsEncrypted: input.roomIsEncrypted) else { continue }
            parsedByID[row.id] = (app, message)
        }

        guard !parsedByID.isEmpty else { return [:] }
        var visibleActions = [String: AppBotMessage.Action]()
        let orderedRows = input.rows.lazy.filter { parsedByID[$0.id] != nil }.sorted { left, right in
            if left.item.timestamp != right.item.timestamp {
                return left.item.timestamp < right.item.timestamp
            }
            return left.id < right.id
        }
        let byApp = Dictionary(grouping: orderedRows.compactMap { row -> AppBotNoticeButtons.Notice? in
            guard let parsed = parsedByID[row.id] else { return nil }
            return AppBotNoticeButtons.Notice(id: row.id, message: parsed.message)
        }) { notice in
            parsedByID[notice.id]?.app.slug ?? ""
        }
        for (slug, notices) in byApp where !slug.isEmpty {
            guard let app = notices.first.flatMap({ parsedByID[$0.id]?.app }) else { continue }
            let context = AppBotNoticeButtons.Context(
                currentRoomID: input.roomID,
                // Link state alone cannot establish completion of a
                // provider-owned form reported by an authenticated bot.
                botIsSetUp: app.setupComplete && !app.hasProviderDirectIntake,
                purchaseRouteID: app.purchaseRouteID,
                botRoomIDByApp: input.catalog.roomIDBySlug
            )
            visibleActions.merge(AppBotNoticeButtons.actions(for: notices, context: context)) {
                _, latest in latest
            }
        }

        var output = [String: AppBotNoticeDisplay]()
        for (id, value) in parsedByID {
            let notice = AppBotSetupNotice(appID: value.app.appID, roomID: input.roomID, rowID: id)
            var action = visibleActions[id]
            if case .openSetup? = action, input.catalog.fulfilledSetupNotices.contains(notice) {
                action = nil
            }
            output[id] = AppBotNoticeDisplay(app: value.app, message: value.message,
                                             action: action, setupNotice: notice)
        }
        return output
    }

    /// Snapshot authenticated requests already known when setup opens,
    /// including older requests whose button was superseded in the timeline.
    static func knownSetupNotices(rows: [ChatRow], app: AppBotPresentation,
                                 roomID: String, roomIsEncrypted: Bool?) -> Set<AppBotSetupNotice> {
        Set(rows.compactMap { row in
            guard let message = parse(row, app: app, roomIsEncrypted: roomIsEncrypted),
                  case .openSetup? = message.action,
                  message.code == .needsIntake || message.code == .needsSetup else { return nil }
            return AppBotSetupNotice(appID: app.appID, roomID: roomID, rowID: row.id)
        })
    }

    private static func parse(_ row: ChatRow, app: AppBotPresentation, roomIsEncrypted: Bool?) -> AppBotMessage? {
        guard case .notice = row.item.kind, let raw = row.item.appBotMeta else { return nil }
        let authorization = AppBotMessage.Authorization(
            expectedCatalogAppID: app.appID,
            expectedCatalogAppSlug: app.slug,
            expectedCatalogBotUserID: app.botUserID,
            itemSender: row.item.sender,
            roomIsEncrypted: roomIsEncrypted != false
        )
        guard let message = AppBotMessage.parse(latestJSON: raw, authorization: authorization) else { return nil }
        if app.transportMode == .botAPI {
            // Authenticated group notices are display-only for Bot API apps.
            // They cannot grant a legacy action or opt a provider into setup.
            if message.code == .groupsUnavailable || message.code == .directOnlyLeaving {
                return AppBotMessage(code: message.code, action: nil)
            }
            guard app.hasProviderDirectIntake, case .openSetup? = message.action,
                  message.code == .needsIntake || message.code == .needsSetup else { return nil }
        }
        return message
    }
}

extension AppBotMessage.Code {
    /// The exported copy for a notice the copy lock did not change; nil for
    /// the lock's codes, which read `AppBotNoticeCopy` instead.
    var copyKey: ChatCopyKey? {
        switch self {
        case .needsSetup: .appBotNoticeNeedsSetup
        case .allowanceExhausted: .appBotNoticeAllowanceExhausted
        case .unverifiedSender: .appBotNoticeUnverifiedSender
        case .linkPending: .appBotNoticeLinkPending
        case .busy: .appBotNoticeBusy
        case .rateLimited: .appBotNoticeRateLimited
        case .appUnavailable: .appBotNoticeUnavailable
        case .appTimeout: .appBotNoticeTimeout
        case .outcomeUnknown: .appBotNoticeOutcomeUnknown
        case .missedWhileOffline: .appBotNoticeMissedOffline
        case .sentBeforeLink: .appBotNoticeSentBeforeLink
        case .unsupportedContent: .appBotNoticeUnsupported
        case .messageTooLong: .appBotNoticeTooLong
        case .cannotRead: .appBotNoticeCannotRead
        case .joined: .appBotNoticeJoined
        case .needsIntake, .andyGroupDeclined, .nowGroup, .andyLeaving,
             .groupsUnavailable, .directOnlyLeaving: nil
        }
    }

    /// Every notice but `rate_limited` names the app (copy lock §3.4).
    var usesAppArgument: Bool { self != .rateLimited }
}

/// A notice's line: the lock's codes from `AppBotNoticePendingCopy` (the
/// export once it carries the lock), every other code from its export key.
/// The app's display name is always a parameter; no app is named in Swift.
@MainActor
enum AppBotNoticeCopy {
    static func text(_ design: LiveDesign, code: AppBotMessage.Code, appName rawName: String?) -> String {
        let appName = AppBotNoticePendingCopy.displayName(rawName, locale: design.locale)
        if let pending = AppBotNoticePendingCopy.Key(code) {
            // PENDING-COPY: src.matrix.mobile-copy.mobileChatCopy.appBot.notice.{now_group,needs_intake,
            // groups_unavailable,direct_only_leaving,andy_group_declined,andy_leaving}
            if AppBotNoticePendingCopy.exportIsCurrent(pending, contains: design.copy.contains,
                                                       parameterKinds: design.copy.parameterKinds),
               let line = try? design.copy.text(pending.exportKey, locale: design.locale, arguments: [.text(appName)]) {
                return line.precomposedStringWithCanonicalMapping
            }
            return AppBotNoticePendingCopy.text(pending, locale: design.locale, app: appName)
        }
        guard let key = code.copyKey else { return appName }
        return ChatCopy.text(design, key, code.usesAppArgument ? [.text(appName)] : [])
    }
}
