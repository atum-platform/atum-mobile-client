import AtumNativeAPI
import Foundation

/// The board's words. Each desktop word reads its export key first and the
/// desktop's own value (`CompanyBoardPendingCopy`, generated verbatim) until the
/// export carries it. Edit failures reuse exported words with the same meaning.
/// One word is phone-only ("Assign to me"): the desktop assigns through its
/// owner picker; it is proposed for the shared catalog in
/// `docs/implementation/board-iphone-min.md`.
@MainActor
struct CompanyBoardCopy {
    let design: LiveDesign

    private var locale: String { design.locale }
    private static let board = "shared.matrix-company-board-copy.copy."

    /// The exported value, else the pending desktop value, else English.
    func text(_ key: String) -> String {
        let full = Self.board + key
        if design.copy.contains(full) { return design.text(full) }
        let table = CompanyBoardPendingCopy.tables[full] ?? TeamSpacePendingCopy.tables[full]
        return table?[locale] ?? table?["en"] ?? key
    }

    func status(_ status: CompanyBoardStatus) -> String {
        switch status {
        case .suggested: text("suggested")
        case .toDo: text("toDo")
        case .inProgress: text("inProgress")
        case .blocked: text("blocked")
        case .done: text("done")
        }
    }

    func priority(_ priority: CompanyBoardPriority) -> String {
        switch priority {
        case .low: text("priorityLow")
        case .normal: text("priorityNormal")
        case .high: text("priorityHigh")
        case .urgent: text("priorityUrgent")
        }
    }

    var emptyBoard: String { text("emptyBoard") }
    var emptyMine: String { text("emptyMyTasks") }
    var unavailable: String { text("unavailable") }
    var retry: String { text("retry") }
    var checking: String { text("checking") }
    var stale: String { text("boardStale") }
    var changed: String { text("boardChanged") }
    var status: String { text("status") }
    var moveTask: String { text("moveTask") }
    var accept: String { text("accept") }
    var owner: String { text("owner") }
    var unassigned: String { text("unassigned") }
    var dueDate: String { text("dueDate") }
    var overdue: String { text("overdue") }
    var priorityLabel: String { text("priority") }
    var description: String { text("description") }
    var checklist: String { text("checklist") }
    var attachments: String { text("attachments") }
    var discussion: String { text("discussion") }
    var openDiscussion: String { text("openDiscussion") }
    var activity: String { text("activity") }
    var activityEmpty: String { text("activityEmpty") }
    var activityLoading: String { text("activityLoading") }
    var activityAdded: String { text("activityAdded") }
    var activityUpdated: String { text("activityUpdated") }
    var chiefOfStaff: String { text("changedByChief") }
    var teamMember: String { text("changedByMember") }
    var taskDetails: String { text("taskDetails") }
    var close: String { text("close") }
    var you: String { design.text("desktop.dm.you") }

    func showAllActivity(_ count: Int) -> String {
        design.text("src.matrix.team-space.revamp-copy.copy.showAllActivity", arguments: [.number(Int64(count))])
    }
    var showLessActivity: String { design.text("src.matrix.team-space.revamp-copy.copy.showLessActivity") }

    /// Exported words reused for the same meaning on the phone.
    var editNotSaved: String { design.text("desktop.atum.agents.editFailed") }
    var actionFailed: String { design.text("desktop.atum.workspace.capability.actionFailed") }
    var rateLimited: String { design.text("desktop.atum.appView.rateLimited") }
    var checkConnection: String { design.text("desktop.atum.browser.errorBody") }

    // PHONE-ONLY (proposed export key `shared.matrix-company-board-copy.copy.assignToMe`).
    var assignToMe: String {
        let key = Self.board + "assignToMe"
        if design.copy.contains(key) { return design.text(key) }
        return Self.phoneOnly["assignToMe"]?[locale] ?? Self.phoneOnly["assignToMe"]?["en"] ?? "Assign to me"
    }

    private static let phoneOnly: [String: [String: String]] = [
        "assignToMe": [
            "en": "Assign to me",
            "vi": "Giao cho tôi",
            "ja": "自分に割り当て",
            "zh": "分配给我",
            "zh-Hant": "指派給我",
        ],
    ]

    /// The line for an edit's notice.
    func notice(_ notice: CompanyBoardStore.Notice) -> String {
        switch notice {
        case .changed: changed
        // Changed elsewhere, and the latest version could not be read: the card is not up to date.
        case .changedUnread: stale
        case .offline: editNotSaved
        case .failed(.limited): rateLimited
        case .failed: actionFailed
        }
    }

    /// Try again helps when the edit's answer was lost or the latest card could not be read.
    func noticeRetries(_ notice: CompanyBoardStore.Notice) -> Bool {
        notice == .offline || notice == .changedUnread
    }

    /// Exported desktop word: continues a list past what is shown (board pages, older history).
    var showMore: String { design.text("shared.matrix-agent-desk-copy.matrixAgentDeskCopy.more") }

    // MARK: Formatting

    /// Month and day (and the time for an instant), in the due's own zone (desktop `dueText`).
    func due(_ due: CompanyBoardDue) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        switch due {
        case let .date(day, zone):
            formatter.timeZone = TimeZone(identifier: zone)
            formatter.setLocalizedDateFormatFromTemplate("MMMd")
            return CompanyBoardTime.day(day, timeZone: zone).map(formatter.string(from:)) ?? day
        case let .instant(at, zone):
            formatter.timeZone = TimeZone(identifier: zone)
            formatter.setLocalizedDateFormatFromTemplate("MMMdjmm")
            return formatter.string(from: at)
        }
    }

    /// Medium date and short time (desktop activity rows).
    func when(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
