import AtumChat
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

enum AppBotNoticeProjection {
    /// Parse and project outside the main actor. Input rows are immutable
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
                botRoomIDByApp: input.catalog.roomIDBySlug,
                launchableRouteIDs: app.launchableRouteIDs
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
        guard case .notice = row.item.kind,
              let raw = row.item.appBotMeta,
              app.transportMode == .legacyTurn || app.hasProviderDirectIntake else { return nil }
        let authorization = AppBotMessage.Authorization(
            expectedCatalogAppID: app.appID,
            expectedCatalogAppSlug: app.slug,
            expectedCatalogBotUserID: app.botUserID,
            itemSender: row.item.sender,
            roomIsEncrypted: roomIsEncrypted != false
        )
        guard let message = AppBotMessage.parse(latestJSON: raw, authorization: authorization) else { return nil }
        if app.transportMode == .botAPI {
            guard case .openSetup? = message.action,
                  message.code == .needsIntake || message.code == .needsSetup else { return nil }
        }
        return message
    }
}

extension AppBotMessage.Code {
    var copyKey: ChatCopyKey {
        switch self {
        case .needsSetup: .appBotNoticeNeedsSetup
        case .needsIntake: .appBotNoticeNeedsIntake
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
        case .andyGroupDeclined: .appBotNoticeAndyGroupDeclined
        case .joined: .appBotNoticeJoined
        case .nowGroup: .appBotNoticeNowGroup
        case .andyLeaving: .appBotNoticeAndyLeaving
        }
    }

    var usesAppArgument: Bool {
        switch self {
        case .rateLimited, .andyGroupDeclined, .nowGroup, .andyLeaving: false
        default: true
        }
    }
}
