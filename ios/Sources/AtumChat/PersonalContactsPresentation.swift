import Foundation

// REQ-CONTACT-MANAGEMENT-01 Slice 2: the pure, testable half of the Personal
// Contacts UI. Copy, list phases, local search and the editor's form diff
// live here so `swift test` covers them without SwiftUI or the SDK.
//
// AtumChat sits below AtumNativeAPI, so nothing here names a wire type. The
// thin adapter `PersonalContactsEditing` (AtumNativeAPI) feeds this file the
// canonical sanitizer and maps store failures onto `PersonalContactsNotice`.

/// Exported copy keys for Personal Contacts (Home, Start chat, the contact card
/// and a one-to-one chat's info panel), pinned in `AtumDesign`
/// (`src.matrix.contacts.copy.copies.*`, `atum-desktop@44097055`). Every key
/// resolves in all five export locales (`en`, `vi`, `ja`, `zh`, `zh-Hant`).
public enum PersonalContactsCopyKey: String, CaseIterable, Sendable {
    // 1. Navigation, entry points and list chrome
    case title
    case searchPlaceholder
    case addAction
    case saveAction
    case savedBadge
    case editAction
    case removeAction
    case messageAction
    case openCardAction
    case cancelAction
    case doneAction
    case retryAction
    case refreshAction
    case count
    case countOne
    // 2. Person card and editor fields
    case privateHint
    case aliasLabel
    case aliasPlaceholder
    case relationshipLabel
    case relationshipPlaceholder
    case relationshipHelper
    case noteLabel
    case notePlaceholder
    case clearFieldAction
    case findPersonTitle
    case findPersonPlaceholder
    case findPersonHint
    case alreadySavedNotice
    // 2.1 Relationship suggestion chips (prefill only, never an enum)
    case relationshipPresetFriend = "relationshipPreset.friend"
    case relationshipPresetFamily = "relationshipPreset.family"
    case relationshipPresetColleague = "relationshipPreset.colleague"
    case relationshipPresetPartner = "relationshipPreset.partner"
    case relationshipPresetClient = "relationshipPreset.client"
    case relationshipPresetAdvisor = "relationshipPreset.advisor"
    // 3. Empty, search, unavailable and stale states
    case emptyTitle
    case emptyBody
    case searchEmptyTitle
    case searchEmptyBody
    case loading
    case staleBanner
    case loadFailedTitle
    case loadFailedBody
    case subjectUnavailableBadge
    case subjectUnavailableDetail
    // 4. Confirmations, validation and errors
    case removeConfirmTitle
    case removeConfirmBody
    case errorAliasTooLong
    case errorRelationshipTooLong
    case errorNoteTooLong
    case errorInvalidCharacters
    case errorNoChanges
    case errorSubjectUnavailable
    case errorLimitReached
    case errorConflictUpdated
    case errorConflictRemoved
    case errorRateLimited
    case errorUnavailable
    case errorReauth
    // 5. Chat info (one-to-one personal chat)
    case chatInfoSectionTitle
    case chatInfoSavePrompt
    case chatInfoEditPrompt

    public static let namespace = "src.matrix.contacts.copy.copies."
    public var exportKey: String { Self.namespace + rawValue }

    /// Only `count` takes a single numeric argument (`%1$lld`).
    public var takesCount: Bool { self == .count }
}

// MARK: - Relationship suggestions

/// The suggestion chips under Relationship. A chip only fills the free-text
/// field with its localized word; the owner may edit it or type anything else.
public enum PersonalContactRelationshipPreset: String, CaseIterable, Sendable {
    case friend, family, colleague, partner, client, advisor

    public var copyKey: PersonalContactsCopyKey {
        switch self {
        case .friend: .relationshipPresetFriend
        case .family: .relationshipPresetFamily
        case .colleague: .relationshipPresetColleague
        case .partner: .relationshipPresetPartner
        case .client: .relationshipPresetClient
        case .advisor: .relationshipPresetAdvisor
        }
    }
}

// MARK: - List phase

/// The store's state reduced to what the list needs (no wire payload).
public enum PersonalContactsStoreStatus: Equatable, Sendable {
    case idle
    case loading
    case loaded
    /// The feature is off for this account (`404 not_found`): every entry hides.
    case unavailable
    case failed
}

/// Which one thing the Contacts list draws. A failed first read is never the
/// empty book, and the empty book is never "no matches".
public enum PersonalContactsListPhase: Equatable, Sendable {
    /// Contacts is off: the sheet closes and no entry point is drawn.
    case hidden
    case loading
    case failed
    case empty
    case searchEmpty
    case list
}

public enum PersonalContactsListProjection {
    public static func phase(status: PersonalContactsStoreStatus, contactCount: Int,
                             matchCount: Int, query: String) -> PersonalContactsListPhase {
        switch status {
        case .unavailable: return .hidden
        case .idle, .loading: return contactCount > 0 ? listPhase(matchCount: matchCount, query: query) : .loading
        case .failed: return contactCount > 0 ? listPhase(matchCount: matchCount, query: query) : .failed
        case .loaded:
            guard contactCount > 0 else { return .empty }
            return listPhase(matchCount: matchCount, query: query)
        }
    }

    /// The stale line shows over a book that is drawn (never over the failed
    /// or loading state, which say so themselves).
    public static func showsStaleBanner(phase: PersonalContactsListPhase, isStale: Bool) -> Bool {
        guard isStale else { return false }
        switch phase {
        case .list, .empty, .searchEmpty: return true
        case .hidden, .loading, .failed: return false
        }
    }

    /// Entry points (Home, Start chat, Chat info) appear only once the
    /// Contacts service itself has answered this account with something
    /// other than "off" (`PersonalContactsStore.hasConfirmedAvailability`).
    /// An offline first launch therefore stays hidden (fail closed); once
    /// confirmed, a later offline or `503` read keeps them, and the list says
    /// it could not refresh. "Off" (`404`) always hides them.
    public static func entryVisible(status: PersonalContactsStoreStatus, availabilityConfirmed: Bool) -> Bool {
        status != .unavailable && availabilityConfirmed
    }

    private static func listPhase(matchCount: Int, query: String) -> PersonalContactsListPhase {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && matchCount == 0 ? .searchEmpty : .list
    }
}

// MARK: - Local search

/// One saved contact as the list sees it. `id` is the contact's `contactId`;
/// `subject` is the permanent Matrix user ID. Names and handles are display
/// decoration only, never keys.
public struct PersonalContactsListEntry: Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let subject: String
    public let alias: String?
    public let relationship: String?
    public let note: String?
    public let displayName: String?
    public let handle: String?
    public let isSubjectUnavailable: Bool
    /// The app's word for someone with no readable name.
    public let unnamed: String

    public init(id: String, subject: String, alias: String?, relationship: String?, note: String?,
                displayName: String?, handle: String?, isSubjectUnavailable: Bool, unnamed: String = "") {
        self.id = id
        self.subject = subject
        self.alias = alias
        self.relationship = relationship
        self.note = note
        self.displayName = displayName
        self.handle = handle
        self.isSubjectUnavailable = isSubjectUnavailable
        self.unnamed = unnamed
    }

    /// The row's name: your own name for them, else their profile name, else
    /// their @handle, else a readable localpart or the unnamed word (never
    /// a Matrix ID, `MatrixPersonName`).
    public var primaryName: String {
        if let alias = nonEmpty(alias) { return alias }
        if let displayName = nonEmpty(displayName) { return displayName }
        if let handle = nonEmpty(handle) { return "@" + handle }
        return MatrixPersonName.shown(nil, userID: subject, unnamed: unnamed)
    }

    /// The profile name under your own alias, when it adds something.
    public var secondaryName: String? {
        guard nonEmpty(alias) != nil, let displayName = nonEmpty(displayName),
              displayName != primaryName else { return nil }
        return displayName
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

public enum PersonalContactsFilter {
    /// Case- and diacritic-insensitive matching on your alias, relationship,
    /// private note, their profile name and their verified @handle. A leading
    /// "@" on the query matches handles only by their text.
    public static func filter(_ entries: [PersonalContactsListEntry], query: String,
                              locale: Locale = .current) -> [PersonalContactsListEntry] {
        let needle = fold(query, locale: locale)
        guard !needle.isEmpty else { return entries }
        return entries.filter { matches($0, needle: needle, locale: locale) }
    }

    public static func matches(_ entry: PersonalContactsListEntry, query: String,
                               locale: Locale = .current) -> Bool {
        let needle = fold(query, locale: locale)
        return needle.isEmpty || matches(entry, needle: needle, locale: locale)
    }

    /// Alphabetical by the row's name in `locale`, then by `contactId` so two
    /// people with the same name never swap places between renders.
    public static func sorted(_ entries: [PersonalContactsListEntry],
                              locale: Locale = .current) -> [PersonalContactsListEntry] {
        entries.sorted { left, right in
            let order = left.primaryName.compare(right.primaryName,
                                                 options: [.caseInsensitive, .diacriticInsensitive],
                                                 range: nil, locale: locale)
            if order != .orderedSame { return order == .orderedAscending }
            return left.id < right.id
        }
    }

    static func fold(_ text: String, locale: Locale) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
    }

    private static func matches(_ entry: PersonalContactsListEntry, needle: String, locale: Locale) -> Bool {
        let fields = [entry.alias, entry.relationship, entry.note, entry.displayName]
        if fields.contains(where: { field in
            guard let field else { return false }
            return fold(field, locale: locale).contains(needle)
        }) { return true }
        guard let handle = entry.handle, !handle.isEmpty else { return false }
        let stripped = needle.hasPrefix("@") ? String(needle.dropFirst()) : needle
        return !stripped.isEmpty && fold(handle, locale: locale).contains(stripped)
    }
}

// MARK: - Editor

public enum PersonalContactsEditorField: String, CaseIterable, Sendable {
    case alias, relationship, note
}

/// The three text boxes as typed (never sanitized in place: the person sees
/// what they wrote until the save succeeds).
public struct PersonalContactsEditorFields: Equatable, Sendable {
    public var alias: String
    public var relationship: String
    public var note: String

    public init(alias: String = "", relationship: String = "", note: String = "") {
        self.alias = alias
        self.relationship = relationship
        self.note = note
    }

    /// The form filled from a saved contact's values.
    public init(savedAlias: String?, savedRelationship: String?, savedNote: String?) {
        self.init(alias: savedAlias ?? "", relationship: savedRelationship ?? "", note: savedNote ?? "")
    }

    public subscript(field: PersonalContactsEditorField) -> String {
        get {
            switch field {
            case .alias: alias
            case .relationship: relationship
            case .note: note
            }
        }
        set {
            switch field {
            case .alias: alias = newValue
            case .relationship: relationship = newValue
            case .note: note = newValue
            }
        }
    }
}

/// A saved contact's current values, the editor's baseline.
public struct PersonalContactsEditorBaseline: Equatable, Sendable {
    public let alias: String?
    public let relationship: String?
    public let note: String?

    public init(alias: String?, relationship: String?, note: String?) {
        self.alias = alias
        self.relationship = relationship
        self.note = note
    }

    public subscript(field: PersonalContactsEditorField) -> String? {
        switch field {
        case .alias: alias
        case .relationship: relationship
        case .note: note
        }
    }
}

/// What one box does to a saved value: left alone, replaced, or cleared.
public enum PersonalContactsFieldEdit: Equatable, Sendable {
    case unchanged
    case set(String)
    case clear
}

/// The canonical sanitizer's answer for one box (`PersonalContactText` on the
/// wire side). `value(nil)` means the box is blank: no value / clear.
public enum PersonalContactsSanitized: Equatable, Sendable {
    case value(String?)
    case tooLong
    case invalidCharacters
}

public typealias PersonalContactsSanitizer = (String, PersonalContactsEditorField) -> PersonalContactsSanitized

/// One line the card shows: a validation stop under a field, or the answer
/// to a save, update or remove.
public enum PersonalContactsNotice: Error, Equatable, Sendable {
    case aliasTooLong
    case relationshipTooLong
    case noteTooLong
    case invalidCharacters(PersonalContactsEditorField)
    case noChanges
    case alreadySaved
    case subjectUnavailable
    case limitReached
    case conflictUpdated
    case conflictRemoved
    case rateLimited
    case reauth
    case unavailable

    public var copyKey: PersonalContactsCopyKey {
        switch self {
        case .aliasTooLong: .errorAliasTooLong
        case .relationshipTooLong: .errorRelationshipTooLong
        case .noteTooLong: .errorNoteTooLong
        case .invalidCharacters: .errorInvalidCharacters
        case .noChanges: .errorNoChanges
        case .alreadySaved: .alreadySavedNotice
        case .subjectUnavailable: .errorSubjectUnavailable
        case .limitReached: .errorLimitReached
        case .conflictUpdated: .errorConflictUpdated
        case .conflictRemoved: .errorConflictRemoved
        case .rateLimited: .errorRateLimited
        case .reauth: .errorReauth
        case .unavailable: .errorUnavailable
        }
    }

    /// The field the line belongs under, or nil for the card's banner.
    public var field: PersonalContactsEditorField? {
        switch self {
        case .aliasTooLong: .alias
        case .relationshipTooLong: .relationship
        case .noteTooLong: .note
        case let .invalidCharacters(field): field
        default: nil
        }
    }

    /// An informational line (not drawn in the danger colour).
    public var isInformational: Bool {
        switch self {
        case .alreadySaved, .conflictUpdated: true
        default: false
        }
    }

    static func tooLong(_ field: PersonalContactsEditorField) -> PersonalContactsNotice {
        switch field {
        case .alias: .aliasTooLong
        case .relationship: .relationshipTooLong
        case .note: .noteTooLong
        }
    }
}

/// What Save sends: a new contact's values, or a tri-state patch.
public enum PersonalContactsEditorPlan: Equatable, Sendable {
    case create(alias: String?, relationship: String?, note: String?)
    case update(alias: PersonalContactsFieldEdit, relationship: PersonalContactsFieldEdit,
                note: PersonalContactsFieldEdit)
}

public enum PersonalContactsEditor {
    /// Turns the typed boxes into a create (no baseline) or a patch against
    /// the saved contact. The first failing box, in form order, stops it.
    /// Saving a new contact with every box blank is allowed (the person
    /// alone is worth saving); an update with nothing changed is not.
    public static func plan(_ fields: PersonalContactsEditorFields,
                            baseline: PersonalContactsEditorBaseline?,
                            sanitize: PersonalContactsSanitizer) -> Result<PersonalContactsEditorPlan, PersonalContactsNotice> {
        var values = [PersonalContactsEditorField: String?]()
        for field in PersonalContactsEditorField.allCases {
            switch sanitize(fields[field], field) {
            case let .value(value): values[field] = value
            case .tooLong: return .failure(.tooLong(field))
            case .invalidCharacters: return .failure(.invalidCharacters(field))
            }
        }
        let alias = values[.alias] ?? nil
        let relationship = values[.relationship] ?? nil
        let note = values[.note] ?? nil
        guard let baseline else {
            return .success(.create(alias: alias, relationship: relationship, note: note))
        }
        let edits = (edit(alias, baseline.alias), edit(relationship, baseline.relationship), edit(note, baseline.note))
        guard edits.0 != .unchanged || edits.1 != .unchanged || edits.2 != .unchanged else {
            return .failure(.noChanges)
        }
        return .success(.update(alias: edits.0, relationship: edits.1, note: edits.2))
    }

    /// Whether the boxes differ from the saved values as typed (for enabling
    /// Save). Whitespace-only edits still enable it; `plan` then says
    /// "Make a change before saving." when they sanitize to the same value.
    public static func isDirty(_ fields: PersonalContactsEditorFields,
                               baseline: PersonalContactsEditorBaseline?) -> Bool {
        guard let baseline else { return true }
        return PersonalContactsEditorField.allCases.contains { fields[$0] != (baseline[$0] ?? "") }
    }

    static func edit(_ value: String?, _ saved: String?) -> PersonalContactsFieldEdit {
        if value == saved { return .unchanged }
        guard let value else { return .clear }
        return .set(value)
    }
}
