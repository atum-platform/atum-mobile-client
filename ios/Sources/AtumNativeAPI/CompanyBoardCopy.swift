import AtumChat
import Foundation

/// Team Space › Board 1.1 words, locked by the copy owner (Gemini 4 Neon) for
/// en, vi, ja, zh-Hans and zh-Hant. Kept here, beside the contract, so the
/// package tests can check every locale; the app reads it with `design.locale`.
/// The page's own Board · List, Mine and unavailable words stay `TeamSpaceCopy`.
public enum CompanyBoardCopy {
    public enum Key: String, CaseIterable, Sendable {
        case columnSuggested, columnToDo, columnInProgress, columnBlocked, columnDone
        case priorityUrgent, priorityHigh, priorityNormal, priorityLow
        case newCard, cardTitlePlaceholder, descriptionPlaceholder
        case createAction, saveAction, acceptToDo, archiveAction
        case statusLabel, priorityLabel, checklistLabel, dueLabel, ownersLabel, attachmentsLabel
        case emptyBoard, emptyMine, emptyColumn
        case conflictRefreshed, actionFailed, loadingBoard
    }

    public static let locales = ["en", "vi", "ja", "zh-Hans", "zh-Hant"]

    /// The table's locale for the app's (`zh` is the export's Simplified Chinese).
    public static func tableLocale(_ locale: String) -> String {
        CompanyMarketplaceCopy.tableLocale(locale)
    }

    public static func text(_ key: Key, locale: String) -> String {
        let row = tables[key]
        return row?[tableLocale(locale)] ?? row?["en"] ?? key.rawValue
    }

    public static func column(_ column: CompanyBoardColumn, locale: String) -> String {
        switch column {
        case .suggested: text(.columnSuggested, locale: locale)
        case .toDo: text(.columnToDo, locale: locale)
        case .inProgress: text(.columnInProgress, locale: locale)
        case .blocked: text(.columnBlocked, locale: locale)
        case .done: text(.columnDone, locale: locale)
        }
    }

    public static func priority(_ priority: CompanyBoardPriority, locale: String) -> String {
        switch priority {
        case .urgent: text(.priorityUrgent, locale: locale)
        case .high: text(.priorityHigh, locale: locale)
        case .normal: text(.priorityNormal, locale: locale)
        case .low: text(.priorityLow, locale: locale)
        }
    }

    public static let tables: [Key: [String: String]] = AtumCopyTable.load(
        named: "CompanyBoardCopy", bundle: AtumCopyTable.nativeAPIBundle
    ).byKey()
}
