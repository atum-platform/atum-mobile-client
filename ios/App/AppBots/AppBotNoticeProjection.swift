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

/// Synchronous per-transcript memo cache for `AppBotNoticeProjection.displays(_:)`.
@MainActor
final class AppBotNoticeProjectionCache {
    private let maximumCachedNotices = 256
    private var lastInput: AppBotNoticeProjectionInput?
    private var lastDisplays = [String: AppBotNoticeDisplay]()

    func displays(rows: [ChatRow], catalog: AppBotCatalogPresentation,
                  roomID: String, roomIsEncrypted: Bool?) -> [String: AppBotNoticeDisplay] {
        guard roomIsEncrypted == false, !catalog.appsByBotUserID.isEmpty else {
            lastInput = nil; if !lastDisplays.isEmpty { lastDisplays = [:] }; return [:]
        }
        let noticeRows = rows.filter { row in
            guard case .notice = row.item.kind, row.item.appBotMeta != nil else { return false }
            return catalog.appsByBotUserID[row.item.sender] != nil
        }
        guard !noticeRows.isEmpty else {
            lastInput = nil; if !lastDisplays.isEmpty { lastDisplays = [:] }; return [:]
        }
        let input = AppBotNoticeProjectionInput(rows: noticeRows, catalog: catalog,
                                                roomID: roomID, roomIsEncrypted: roomIsEncrypted)
        if input == lastInput { return lastDisplays }
        let projected = AppBotNoticeProjection.displays(input)
        if noticeRows.count <= maximumCachedNotices {
            lastInput = input; lastDisplays = projected
        } else {
            lastInput = nil; lastDisplays = [:]
        }
        return projected
    }
}

enum AppBotNoticeProjection {
    static func displays(_ input: AppBotNoticeProjectionInput) -> [String: AppBotNoticeDisplay] {
        guard !input.catalog.appsByBotUserID.isEmpty else { return [:] }
        var parsedByID = [String: (app: AppBotPresentation, message: AppBotMessage)]()
        for row in input.rows {
            guard let app = input.catalog.appsByBotUserID[row.item.sender],
                  let message = parse(row, app: app, roomIsEncrypted: input.roomIsEncrypted) else { continue }
            parsedByID[row.id] = (app, message)
        }
        guard !parsedByID.isEmpty else { return [:] }

        let orderedRows = input.rows.lazy.filter { parsedByID[$0.id] != nil }.sorted {
            $0.item.timestamp != $1.item.timestamp ? $0.item.timestamp < $1.item.timestamp : $0.id < $1.id
        }
        let byApp = Dictionary(grouping: orderedRows.compactMap { row -> AppBotNoticeButtons.Notice? in
            parsedByID[row.id].map { AppBotNoticeButtons.Notice(id: row.id, message: $0.message) }
        }) { parsedByID[$0.id]?.app.slug ?? "" }

        var visibleActions = [String: AppBotMessage.Action]()
        for (slug, notices) in byApp where !slug.isEmpty {
            guard let app = notices.first.flatMap({ parsedByID[$0.id]?.app }) else { continue }
            let context = AppBotNoticeButtons.Context(
                currentRoomID: input.roomID,
                botIsSetUp: app.setupComplete && !app.hasProviderDirectIntake,
                purchaseRouteID: app.purchaseRouteID,
                botRoomIDByApp: input.catalog.roomIDBySlug
            )
            visibleActions.merge(AppBotNoticeButtons.actions(for: notices, context: context)) { _, latest in latest }
        }

        return parsedByID.mapValuesWithKey { id, value in
            let notice = AppBotSetupNotice(appID: value.app.appID, roomID: input.roomID, rowID: id)
            var action = visibleActions[id]
            if case .openSetup? = action, input.catalog.fulfilledSetupNotices.contains(notice) { action = nil }
            return AppBotNoticeDisplay(app: value.app, message: value.message, action: action, setupNotice: notice)
        }
    }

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
            expectedCatalogAppID: app.appID, expectedCatalogAppSlug: app.slug,
            expectedCatalogBotUserID: app.botUserID, itemSender: row.item.sender,
            roomIsEncrypted: roomIsEncrypted != false
        )
        guard let message = AppBotMessage.parse(latestJSON: raw, authorization: authorization) else { return nil }
        if app.transportMode == .botAPI {
            if message.code == .groupsUnavailable || message.code == .directOnlyLeaving {
                return AppBotMessage(code: message.code, action: nil)
            }
            guard app.hasProviderDirectIntake, case .openSetup? = message.action,
                  message.code == .needsIntake || message.code == .needsSetup else { return nil }
        }
        return message
    }
}

private extension Dictionary {
    func mapValuesWithKey<T>(_ transform: (Key, Value) -> T) -> [Key: T] {
        var result = [Key: T](minimumCapacity: count)
        for (key, value) in self { result[key] = transform(key, value) }
        return result
    }
}

extension AppBotMessage.Code {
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

    var usesAppArgument: Bool { self != .rateLimited }
}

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
