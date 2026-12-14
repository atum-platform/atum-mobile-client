import AtumChat
import AtumNativeAPI
import Foundation

/// Team Space › Work words (Mobile `M1b`): the pinned export first, then the locked
/// five-locale PENDING-COPY (`CompanyWorkPendingCopy`), with no wording change when the
/// next pin carries `src.matrix.company-work-copy.copies.*`. Same seam as `RedesignCopy`
/// (`ios/App/Shell/RedesignCopy.swift:12`): arguments go to the export as words, so a
/// number stays a number where the export declares one (`LiveDesign.text(_:words:)`).
///
/// The export wins only when it carries the key with the arity the lock declares, so a
/// mismatched pin can never stop the app in `LiveDesign.text`'s precondition.
@MainActor
struct CompanyWorkCopyResolver {
    typealias Key = CompanyWorkPendingCopy.Key
    typealias Argument = CompanyWorkPendingCopy.Argument

    let design: LiveDesign

    func text(_ key: Key, _ arguments: Argument...) -> String {
        text(key, arguments: arguments)
    }

    func text(_ key: Key, arguments: [Argument]) -> String {
        let exportKey = key.exportKey
        if design.copy.contains(exportKey),
           design.copy.parameterKinds(exportKey)?.count == key.arguments.count,
           arguments.count == key.arguments.count {
            return design.text(exportKey, words: arguments.map(\.word))
        }
        return CompanyWorkPendingCopy.text(key, locale: design.locale, arguments: arguments)
    }

    // MARK: Composed phrases

    /// "1 thread" / "%1$lld threads": the `…One` key for exactly one, else the count key.
    func threadCount(_ count: Int) -> String {
        count == 1 ? text(.threadListCountOne) : text(.threadListCountMany, .number(Int64(count)))
    }

    func filesChanged(_ count: Int64) -> String {
        count == 1 ? text(.diffSummaryFilesOne) : text(.diffSummaryFilesCount, .number(count))
    }

    /// §6.6: a resolved name, "Former member" (removed or S10-erased) or "Unknown member"
    /// (roster read failed — never treated as a departure).
    func actorName(_ resolution: CompanyWorkActorResolution) -> String {
        switch resolution {
        case let .resolved(displayName, _): displayName
        case .formerMember: text(.actorFormerMember)
        case .unknownMember: text(.actorUnknownMember)
        }
    }

    func role(_ role: CompanyWorkRole) -> String {
        switch role {
        case .owner: text(.actorRoleOwner)
        case .admin: text(.actorRoleAdmin)
        case .member: text(.actorRoleMember)
        }
    }

    /// The caller's access on the host card (§5): owners and admins, else the member grant.
    func access(role: CompanyWorkRole, authority: CompanyWorkAuthority?) -> String? {
        switch role {
        case .owner, .admin:
            return text(.hostCardAccessOwnerAdmin)
        case .member:
            guard let authority else { return nil }
            return authority.canReplyOrDeny ? text(.hostCardAccessReply) : text(.hostCardAccessRead)
        }
    }

    func threadStatus(_ state: CompanyWorkThreadRowState) -> String {
        switch state {
        case .needsYou: text(.threadStatusWaiting)
        case .running: text(.threadStatusRunning)
        case .failed: text(.threadStatusFailed)
        case .idle: text(.threadStatusCompleted)
        }
    }

    func workStatus(_ status: CompanyWorkWorkItemStatus) -> String {
        switch status {
        case .running: text(.threadStatusRunning)
        case .done: text(.threadStatusCompleted)
        case .failed: text(.threadStatusFailed)
        }
    }

    // MARK: Locale-aware values for the positional arguments

    /// The app language as a Foundation locale (`zh` is Simplified).
    var locale: Locale {
        Locale(identifier: design.locale == "zh" ? "zh-Hans" : design.locale)
    }

    /// "4m 12s" in the app language, for `threadWorkedFor`.
    func duration(milliseconds: Int64) -> String {
        let formatter = DateComponentsFormatter()
        var calendar = Calendar.current
        calendar.locale = locale
        formatter.calendar = calendar
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = milliseconds >= 3_600_000 ? [.hour, .minute] : [.minute, .second]
        formatter.maximumUnitCount = 2
        return formatter.string(from: TimeInterval(milliseconds) / 1000) ?? ""
    }

    /// A relative time ("5 min ago") for an RFC 3339 wire timestamp, or nil if unreadable.
    func relative(_ rfc3339: String?, now: Date = Date()) -> String? {
        guard let date = Self.date(rfc3339) else { return nil }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .short
        return formatter.localizedString(for: min(date, now), relativeTo: now)
    }

    nonisolated static func date(_ rfc3339: String?) -> Date? {
        guard let rfc3339 else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: rfc3339) ?? ISO8601DateFormatter().date(from: rfc3339)
    }
}
