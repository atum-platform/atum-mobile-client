import AtumChat
import Contacts
import EventKit
import Foundation

// REQ-APPLE-INTEGRATIONS-01 Wave 3: the iPhone's Calendar, Reminders and
// Contacts, through the native frameworks only (audit F4 §1.1, plan §2.5).
//
// - `authorizationStatus` never prompts; `requestAccess` shows the OS dialog
//   (Calendar and Reminders `.fullAccess`, Contacts).
// - Authorization is checked before every read and write, so a missing grant
//   is never reported as an empty calendar.
// - Writes create or complete only: no attendees, no delete, no edits of
//   existing events (`calendar.update` is Wave 2+). The destination is the
//   owner's OS default; `verifiedPersonal` holds only for a local,
//   unsubscribed, writable calendar or list (audit G4: EventKit has no
//   public sharing API).
// - Contacts reads fixed keys only (names, organization, phone numbers,
//   email addresses) and never the notes key, so no notes entitlement.
//   iOS 18 limited access is honoured as is: search sees what was shared.
// - Nothing here logs: no titles, names, numbers, addresses or queries.

/// Where a write will land, resolved before OD-2 and the confirm sheet.
struct AppleWriteTarget: Equatable, Sendable {
    /// `EKCalendar.calendarIdentifier`; the save re-resolves it.
    var calendarID: String
    /// The calendar or list name, for the exact preview and the echo.
    var name: String
    var verifiedPersonal: Bool
    /// The existing item's title (`reminders.complete`), for the preview.
    var itemTitle: String? = nil

    var destination: AppleWriteDestination { AppleWriteDestination(verifiedPersonal: verifiedPersonal) }
}

struct AppleCalendarEventRow: Equatable, Sendable {
    var title: String
    var start: Date
    var end: Date
    var allDay: Bool
    var location: String?
    var calendarName: String
}

struct AppleReminderRow: Equatable, Sendable {
    var id: String
    var title: String
    var due: AppleReminderDue?
    var listName: String
}

struct ApplePage<Row: Equatable & Sendable>: Equatable, Sendable {
    var rows: [Row]
    var more: Bool
}

/// What a successful save echoes back to the assistant.
struct AppleSavedItem: Equatable, Sendable {
    var id: String
    var title: String
    var destinationName: String
    var start: Date?
    var end: Date?
    var allDay: Bool?
    var due: AppleReminderDue?
    var completed: Bool?
}

/// The bridge's synchronous, lock-backed authorization fence
/// (`AppleRequestFence.authorizer(for:)`): nil when the write may save, or
/// the status that refuses it. The service calls it on its own executor
/// immediately before `EKEventStore.save`, after the OS grant and the
/// destination's writability are checked (Sol R1 P1 #1).
typealias AppleWriteAuthorization = @Sendable () -> AppleDeviceStatus?

/// A Contacts search. `totalMatchCount` counts every matching contact
/// before any row limit, so the bridge never answers the first of several
/// people directly (Sol R1 P1 #5). `candidates` holds at most
/// `max(maxRows, pickerCandidateCap)` contacts for the local picker.
struct AppleContactsSearchResult: Equatable, Sendable {
    /// The most contacts the local picker offers.
    static let pickerCandidateCap = 25

    var candidates: [AppleContactCandidate]
    var totalMatchCount: Int

    static func candidateLimit(maxRows: Int) -> Int { max(maxRows, pickerCandidateCap) }
}

enum AppleSourcesServiceError: Error, Equatable {
    /// Nothing was saved, and that is certain (checked before any save):
    /// answer with this status and record a known outcome.
    case notSaved(AppleDeviceStatus)
    /// The save itself threw: the result cannot be known (`outcome_unknown`).
    case saveFailed
    /// A read failed.
    case readFailed
}

protocol AppleSourcesProviding: Sendable {
    /// The OS grant, without prompting.
    func authorizationStatus(for source: AppleSource) -> AppleSourceAuthorization
    /// Shows the OS dialog when iOS has not asked yet; returns the new grant.
    func requestAccess(for source: AppleSource) async -> AppleSourceAuthorization
    func calendarEvents(from start: Date, to end: Date, maxRows: Int) async throws -> ApplePage<AppleCalendarEventRow>
    func remindersList(scope: AppleReminderScope, days: Int?, maxRows: Int,
                       now: Date) async throws -> ApplePage<AppleReminderRow>
    /// The OS default calendar (`calendar.create`), the default list
    /// (`reminders.create`) or the reminder's own list (`reminders.complete`).
    func writeTarget(for args: AppleDeviceArgs) async throws -> AppleWriteTarget
    /// The three writes call `authorize` right before `save` and, when it
    /// refuses, throw `notSaved(status)` without saving.
    func createCalendarEvent(_ args: AppleDeviceArgs.CalendarCreate, in target: AppleWriteTarget,
                             authorize: @escaping AppleWriteAuthorization) async throws -> AppleSavedItem
    func createReminder(_ args: AppleDeviceArgs.ReminderCreate, in target: AppleWriteTarget,
                        authorize: @escaping AppleWriteAuthorization) async throws -> AppleSavedItem
    func completeReminder(id: String, in target: AppleWriteTarget,
                          authorize: @escaping AppleWriteAuthorization) async throws -> AppleSavedItem
    func searchContacts(query: String, maxRows: Int) async throws -> AppleContactsSearchResult
}

actor LiveAppleSourcesService: AppleSourcesProviding {
    /// Days a `due` reminder list covers when the request names none.
    static let defaultDueDays = 7

    // Created on first use, so an app with the bridge off never opens a store.
    private lazy var events = EKEventStore()
    private lazy var contacts = CNContactStore()

    init() {}

    // MARK: Authorization

    nonisolated func authorizationStatus(for source: AppleSource) -> AppleSourceAuthorization {
        switch source {
        case .calendar: Self.projection(EKEventStore.authorizationStatus(for: .event))
        case .reminders: Self.projection(EKEventStore.authorizationStatus(for: .reminder))
        case .contacts: Self.projection(CNContactStore.authorizationStatus(for: .contacts))
        }
    }

    func requestAccess(for source: AppleSource) async -> AppleSourceAuthorization {
        guard authorizationStatus(for: source) == .notDetermined else { return authorizationStatus(for: source) }
        switch source {
        case .calendar: _ = try? await events.requestFullAccessToEvents()
        case .reminders: _ = try? await events.requestFullAccessToReminders()
        case .contacts: _ = try? await contacts.requestAccess(for: .contacts)
        }
        return authorizationStatus(for: source)
    }

    static func projection(_ status: EKAuthorizationStatus) -> AppleSourceAuthorization {
        switch status {
        case .notDetermined: .notDetermined
        case .fullAccess: .fullAccess
        case .restricted: .restricted
        // Write-only access cannot read, and the bridge never asks for it.
        case .denied, .writeOnly: .denied
        @unknown default: .denied
        }
    }

    static func projection(_ status: CNAuthorizationStatus) -> AppleSourceAuthorization {
        switch status {
        case .notDetermined: .notDetermined
        case .authorized: .fullAccess
        case .limited: .limited
        case .restricted: .restricted
        case .denied: .denied
        @unknown default: .denied
        }
    }

    private func require(_ source: AppleSource) throws {
        guard authorizationStatus(for: source).permitsAccess else {
            throw AppleSourcesServiceError.notSaved(.needsPermission)
        }
    }

    // MARK: Reads

    func calendarEvents(from start: Date, to end: Date, maxRows: Int) async throws -> ApplePage<AppleCalendarEventRow> {
        try require(.calendar)
        let predicate = events.predicateForEvents(withStart: start, end: end, calendars: nil)
        let matches = events.events(matching: predicate).sorted { ($0.startDate, $0.title ?? "") < ($1.startDate, $1.title ?? "") }
        let rows = matches.prefix(maxRows).map {
            AppleCalendarEventRow(title: $0.title ?? "", start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay,
                                  location: ($0.location?.isEmpty == false) ? $0.location : nil,
                                  calendarName: $0.calendar?.title ?? "")
        }
        return ApplePage(rows: Array(rows), more: matches.count > maxRows)
    }

    func remindersList(scope: AppleReminderScope, days: Int?, maxRows: Int,
                       now: Date) async throws -> ApplePage<AppleReminderRow> {
        try require(.reminders)
        let ending: Date? = switch scope {
        case .open: days.map { now.addingTimeInterval(TimeInterval($0) * 86_400) }
        case .due: now.addingTimeInterval(TimeInterval(days ?? Self.defaultDueDays) * 86_400)
        }
        let predicate = events.predicateForIncompleteReminders(withDueDateStarting: nil, ending: ending, calendars: nil)
        let rows: [AppleReminderRow] = await withCheckedContinuation { continuation in
            events.fetchReminders(matching: predicate) { reminders in
                continuation.resume(returning: (reminders ?? []).map(Self.row))
            }
        }
        let sorted = rows.sorted { lhs, rhs in
            switch (Self.sortKey(lhs.due), Self.sortKey(rhs.due)) {
            case let (left?, right?) where left != right: left < right
            case (.some, nil): true
            case (nil, .some): false
            default: (lhs.title, lhs.id) < (rhs.title, rhs.id)
            }
        }
        return ApplePage(rows: Array(sorted.prefix(maxRows)), more: sorted.count > maxRows)
    }

    private static func row(_ reminder: EKReminder) -> AppleReminderRow {
        AppleReminderRow(id: reminder.calendarItemIdentifier, title: reminder.title ?? "",
                         due: reminder.dueDateComponents.flatMap(due), listName: reminder.calendar?.title ?? "")
    }

    private static func due(_ components: DateComponents) -> AppleReminderDue? {
        guard let year = components.year, let month = components.month, let day = components.day else { return nil }
        if components.hour == nil {
            return AppleLocalDate(year: year, month: month, day: day).map(AppleReminderDue.date)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = components.timeZone ?? .current
        return calendar.date(from: components).map(AppleReminderDue.timed)
    }

    private static func sortKey(_ due: AppleReminderDue?) -> Date? {
        switch due {
        case let .timed(date): date
        case let .date(day):
            Calendar(identifier: .gregorian).date(from: DateComponents(year: day.year, month: day.month, day: day.day))
        case nil: nil
        }
    }

    // MARK: Writes

    func writeTarget(for args: AppleDeviceArgs) async throws -> AppleWriteTarget {
        let calendar: EKCalendar?
        var itemTitle: String?
        switch args {
        case .calendarCreate:
            try require(.calendar)
            calendar = events.defaultCalendarForNewEvents
        case .remindersCreate:
            try require(.reminders)
            calendar = events.defaultCalendarForNewReminders()
        case let .remindersComplete(reminderID, _):
            try require(.reminders)
            let reminder = events.calendarItem(withIdentifier: reminderID) as? EKReminder
            calendar = reminder?.calendar
            itemTitle = reminder?.title
        case .calendarEvents, .remindersList, .contactsSearch, .status:
            throw AppleSourcesServiceError.notSaved(.unavailable)
        }
        guard let calendar, calendar.allowsContentModifications else {
            throw AppleSourcesServiceError.notSaved(.unavailable)
        }
        let personal = AppleWriteDestination.eventKit(isLocal: calendar.type == .local,
                                                      isSubscribed: calendar.isSubscribed).verifiedPersonal
        return AppleWriteTarget(calendarID: calendar.calendarIdentifier, name: calendar.title,
                                verifiedPersonal: personal && calendar.allowsContentModifications, itemTitle: itemTitle)
    }

    private func resolve(_ target: AppleWriteTarget, for source: AppleSource) throws -> EKCalendar {
        try require(source)
        guard let calendar = events.calendar(withIdentifier: target.calendarID), calendar.allowsContentModifications
        else { throw AppleSourcesServiceError.notSaved(.unavailable) }
        return calendar
    }

    /// The final authorization, on this actor's executor with no suspension
    /// before the `save` that follows it.
    private static func authorizeSave(_ authorize: AppleWriteAuthorization) throws {
        if let blocked = authorize() { throw AppleSourcesServiceError.notSaved(blocked) }
    }

    func createCalendarEvent(_ args: AppleDeviceArgs.CalendarCreate, in target: AppleWriteTarget,
                             authorize: @escaping AppleWriteAuthorization) async throws -> AppleSavedItem {
        let calendar = try resolve(target, for: .calendar)
        let event = EKEvent(eventStore: events)
        event.calendar = calendar
        event.title = args.title
        event.startDate = args.start
        event.endDate = args.end
        event.isAllDay = args.allDay
        event.location = args.location
        event.notes = args.notes
        try Self.authorizeSave(authorize)
        do { try events.save(event, span: .thisEvent, commit: true) } catch { throw AppleSourcesServiceError.saveFailed }
        return AppleSavedItem(id: event.eventIdentifier ?? event.calendarItemIdentifier, title: args.title,
                              destinationName: calendar.title, start: args.start, end: args.end, allDay: args.allDay)
    }

    func createReminder(_ args: AppleDeviceArgs.ReminderCreate, in target: AppleWriteTarget,
                        authorize: @escaping AppleWriteAuthorization) async throws -> AppleSavedItem {
        let calendar = try resolve(target, for: .reminders)
        let reminder = EKReminder(eventStore: events)
        reminder.calendar = calendar
        reminder.title = args.title
        reminder.notes = args.notes
        switch args.due {
        case let .timed(date):
            reminder.dueDateComponents = Calendar.current.dateComponents(
                [.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: date)
        case let .date(day):
            reminder.dueDateComponents = DateComponents(year: day.year, month: day.month, day: day.day)
        case nil:
            break
        }
        if let rule = args.repeatRule {
            let frequency: EKRecurrenceFrequency = switch rule {
            case .daily: .daily
            case .weekly: .weekly
            case .monthly: .monthly
            case .yearly: .yearly
            }
            reminder.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: frequency, interval: 1, end: nil))
        }
        try Self.authorizeSave(authorize)
        do { try events.save(reminder, commit: true) } catch { throw AppleSourcesServiceError.saveFailed }
        return AppleSavedItem(id: reminder.calendarItemIdentifier, title: args.title, destinationName: calendar.title,
                              due: args.due)
    }

    func completeReminder(id: String, in target: AppleWriteTarget,
                          authorize: @escaping AppleWriteAuthorization) async throws -> AppleSavedItem {
        let calendar = try resolve(target, for: .reminders)
        guard let reminder = events.calendarItem(withIdentifier: id) as? EKReminder,
              reminder.calendar?.calendarIdentifier == calendar.calendarIdentifier else {
            throw AppleSourcesServiceError.notSaved(.unavailable)
        }
        try Self.authorizeSave(authorize)
        reminder.isCompleted = true
        do { try events.save(reminder, commit: true) } catch { throw AppleSourcesServiceError.saveFailed }
        return AppleSavedItem(id: id, title: reminder.title ?? "", destinationName: calendar.title, completed: true)
    }

    // MARK: Contacts

    /// Fixed keys only; never `CNContactNoteKey`.
    static let contactKeyNames = [
        CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey,
        CNContactPhoneNumbersKey, CNContactEmailAddressesKey
    ]

    /// Counts every unified match before any limit (Sol R1 P1 #5); returns
    /// up to `AppleContactsSearchResult.candidateLimit(maxRows:)` of them.
    func searchContacts(query: String, maxRows: Int) async throws -> AppleContactsSearchResult {
        guard authorizationStatus(for: .contacts).permitsAccess else {
            throw AppleSourcesServiceError.notSaved(.needsPermission)
        }
        let predicate = CNContact.predicateForContacts(matchingName: query)
        let matches: [CNContact]
        do { matches = try contacts.unifiedContacts(matching: predicate, keysToFetch: Self.contactKeyNames.map { $0 as CNKeyDescriptor }) } catch {
            throw AppleSourcesServiceError.readFailed
        }
        let candidates = matches.prefix(AppleContactsSearchResult.candidateLimit(maxRows: maxRows)).map { contact in
            AppleContactCandidate(
                id: contact.identifier, givenName: contact.givenName, familyName: contact.familyName,
                organization: contact.organizationName,
                phones: contact.phoneNumbers.enumerated().map { index, labeled in
                    AppleContactValue(id: "\(contact.identifier)#p\(index)", kind: .phone,
                                      label: Self.label(labeled.label), value: labeled.value.stringValue)
                },
                emails: contact.emailAddresses.enumerated().map { index, labeled in
                    AppleContactValue(id: "\(contact.identifier)#e\(index)", kind: .email,
                                      label: Self.label(labeled.label), value: labeled.value as String)
                })
        }
        return AppleContactsSearchResult(candidates: Array(candidates), totalMatchCount: matches.count)
    }

    private static func label(_ raw: String?) -> String {
        raw.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? ""
    }
}
