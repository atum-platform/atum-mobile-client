/// Pinned roster filter and message search words used by Home.
public enum ChatSearchCopyKey: String, CaseIterable, Sendable {
    case filterMenu = "src.matrix.roster-create-copy.copies.filterMenu"
    case filterAll = "src.matrix.roster-create-copy.copies.filterAll"
    case filterUnread = "src.matrix.roster-create-copy.copies.filterUnread"
    case filterFavourites = "src.matrix.roster-create-copy.copies.filterFavourites"
    case plain = "src.matrix.roster-message-results-copy.copy.plain"
    case device = "src.matrix.roster-message-results-copy.copy.device"
    /// The menu group heading (desktop `rosterSearchCopy.searchIn`).
    case searchIn = "src.matrix.mobile-copy.mobileScreensCopy.search.searchIn"
    case latest = "src.matrix.roster-message-results-copy.copy.latest"
    case company = "src.matrix.roster-message-results-copy.copy.company"
    case searched = "src.matrix.roster-message-results-copy.copy.searched"
    case skipped = "src.matrix.roster-message-results-copy.copy.skipped"
    case partial = "src.matrix.roster-message-results-copy.copy.partial"
    case phonePrivatePlaceholder = "src.matrix.roster-message-results-copy.copy.phone.privatePlaceholder"
    case phoneDeviceChats = "src.matrix.roster-message-results-copy.copy.phone.deviceChats"
    case phoneEarliestMatch = "src.matrix.roster-message-results-copy.copy.phone.earliestMatch"
    case phoneHistoryIncomplete = "src.matrix.roster-message-results-copy.copy.phone.historyIncomplete"
    case phoneDeviceUnavailable = "src.matrix.roster-message-results-copy.copy.phone.deviceUnavailable"
    case phonePlainFailed = "src.matrix.roster-message-results-copy.copy.phone.plainFailed"
}

extension ChatSearchCoverageLine {
    /// Joins the coverage segments. `word` resolves a pinned key with its
    /// arguments, and `day` formats a match timestamp in the reader's locale.
    public func text(word: (ChatSearchCopyKey, [String]) throws -> String,
                     day: (Int64) -> String) rethrows -> String {
        var parts = [String]()
        switch self {
        case let .plain(searched, skipped, partial):
            parts.append(try word(.searched, [String(searched)]))
            if skipped > 0 { parts.append(try word(.skipped, [String(skipped)])) }
            if partial { parts.append(try word(.partial, [])) }
        case let .plainFailed(searched):
            if searched > 0 { parts.append(try word(.searched, [String(searched)])) }
            parts.append(try word(.phonePlainFailed, []))
        case let .device(chats, earliest, partial):
            parts.append(try word(.phoneDeviceChats, [String(chats)]))
            if let earliest { parts.append(try word(.phoneEarliestMatch, [day(earliest)])) }
            // The index watermark is unknown at this SDK pin: always disclose.
            parts.append(try word(.phoneHistoryIncomplete, []))
            if partial { parts.append(try word(.partial, [])) }
        case .deviceUnavailable:
            parts.append(try word(.phoneDeviceUnavailable, []))
        }
        return parts.joined(separator: " · ")
    }
}
