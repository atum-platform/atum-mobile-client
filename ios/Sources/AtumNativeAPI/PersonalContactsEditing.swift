import AtumChat
import Foundation

/// REQ-CONTACT-MANAGEMENT-01 Slice 2: the seam between the pure editor
/// (`PersonalContactsEditor`, AtumChat) and the `atum.contacts/1` wire.
/// It only adapts: the canonical sanitizer is `PersonalContactText`, the
/// patch is `PersonalContactFieldPatch`, and the store's typed failures map
/// onto the locked copy keys.
public enum PersonalContactsEditing {
    /// What the card was doing when a failure came back.
    public enum Operation: Equatable, Sendable {
        case create
        case update
        case remove
    }

    /// `PersonalContactText.sanitize` as the editor's sanitizer.
    public static func sanitize(_ raw: String, field: PersonalContactsEditorField) -> PersonalContactsSanitized {
        do {
            return .value(try PersonalContactText.sanitize(raw, kind: field.textKind))
        } catch let error as PersonalContactTextError {
            switch error {
            case .tooLong, .tooManyUTF8Bytes: return .tooLong
            case .disallowedCharacters: return .invalidCharacters
            }
        } catch {
            return .invalidCharacters
        }
    }

    /// The form against a saved contact (nil: a new contact).
    public static func plan(_ fields: PersonalContactsEditorFields,
                            contact: PersonalContact?) -> Result<PersonalContactsEditorPlan, PersonalContactsNotice> {
        PersonalContactsEditor.plan(fields, baseline: contact.map(baseline(for:)), sanitize: sanitize)
    }

    public static func baseline(for contact: PersonalContact) -> PersonalContactsEditorBaseline {
        PersonalContactsEditorBaseline(alias: contact.alias, relationship: contact.relationship, note: contact.note)
    }

    public static func fields(for contact: PersonalContact) -> PersonalContactsEditorFields {
        PersonalContactsEditorFields(savedAlias: contact.alias, savedRelationship: contact.relationship,
                                     savedNote: contact.note)
    }

    public static func patch(_ edit: PersonalContactsFieldEdit) -> PersonalContactFieldPatch {
        switch edit {
        case .unchanged: .unchanged
        case let .set(value): .set(value)
        case .clear: .clear
        }
    }

    /// The `POST` body a create plan becomes (used by tests to prove every
    /// plan is canonical on the wire; the store builds its own).
    public static func saveRequest(_ plan: PersonalContactsEditorPlan, subject: NativeMatrixUser,
                                   expectedBookRevision: Int) throws -> PersonalContactSaveRequest {
        guard case let .create(alias, relationship, note) = plan else { throw PersonalContactsFailure.invalid }
        return try PersonalContactSaveRequest(expectedBookRevision: expectedBookRevision, subjectMatrixUser: subject,
                                              alias: alias, relationship: relationship, note: note)
    }

    /// The `PATCH` body an update plan becomes.
    public static func updateRequest(_ plan: PersonalContactsEditorPlan,
                                     expectedRevision: Int) throws -> PersonalContactUpdateRequest {
        guard case let .update(alias, relationship, note) = plan else { throw PersonalContactsFailure.invalid }
        return try PersonalContactUpdateRequest(expectedRevision: expectedRevision, alias: patch(alias),
                                                relationship: patch(relationship), note: patch(note))
    }

    /// The card's line for a failed save, update or remove. Nil for a
    /// cancelled request (the card was closed or the account changed).
    ///
    /// - `409 conflict` with the latest contact: "updated on another device"
    ///   (the store has adopted it; the card reloads its boxes from it).
    /// - `409 conflict` without one on an update or remove, or an item `404`:
    ///   "removed on another device". On a create it only moved the book's
    ///   revision: "try again" (the card first retries once by itself).
    /// - A collection `404` on create is Contacts switching off: the store
    ///   goes `.unavailable` and the card closes; the line is never seen.
    public static func notice(for failure: PersonalContactsFailure, operation: Operation) -> PersonalContactsNotice? {
        switch failure {
        case .cancelled:
            return nil
        case let .conflict(conflict):
            if conflict.current != nil { return .conflictUpdated }
            // A create raced only the book's revision (the store adopted the
            // new one): the same Save now goes through.
            return operation == .create ? .unavailable : .conflictRemoved
        case .notFound:
            return operation == .create ? .unavailable : .conflictRemoved
        case .limitReached:
            return .limitReached
        case .subjectUnavailable:
            return .subjectUnavailable
        case .rateLimited:
            return .rateLimited
        case .unauthenticated:
            return .reauth
        case .invalid, .denied, .tooLarge, .unavailable, .transportUnavailable, .invalidResponse, .unbound:
            return .unavailable
        }
    }

    /// `PersonalContactsStore.State` reduced for the list projection.
    @available(macOS 14.0, *)
    public static func status(_ state: PersonalContactsStore.State) -> PersonalContactsStoreStatus {
        switch state {
        case .idle: .idle
        case .loading: .loading
        case .loaded: .loaded
        case .unavailable: .unavailable
        case .failed: .failed
        }
    }
}

/// One contact card's editing session (REQ-CONTACT-MANAGEMENT-01 review R1).
///
/// `base` is the contact exactly as the person last loaded it into the form:
/// on open, after a `409 conflict` reload, or after a save. The diff and the
/// `expectedRevision` of an update or remove are taken from `base`, never
/// from the store's newer copy, so a background refresh can never be
/// silently overwritten or deleted: the server answers `409` with the newer
/// version instead, and the card reloads it. An item `404` (or a conflict
/// with no current contact) detaches the card into create mode with the
/// typed draft intact; it never re-adopts a cached row for that subject.
public struct PersonalContactCardSession: Equatable, Sendable {
    public enum Submission: Equatable, Sendable {
        case create(alias: String?, relationship: String?, note: String?)
        case update(contactId: NativeID, expectedRevision: Int, alias: PersonalContactFieldPatch,
                    relationship: PersonalContactFieldPatch, note: PersonalContactFieldPatch)
    }

    /// The subject's Matrix ID (the card's one key).
    public let subject: String
    public private(set) var base: PersonalContact?
    public var fields: PersonalContactsEditorFields
    public var notice: PersonalContactsNotice?

    public init(subject: String, opening existing: PersonalContact?, fromSearch: Bool = false) {
        self.subject = subject
        let matching = existing?.subject.matrixUser.rawValue == subject ? existing : nil
        base = matching
        fields = matching.map(PersonalContactsEditing.fields(for:)) ?? PersonalContactsEditorFields()
        // Found again from Add contact: say they are already saved.
        notice = matching != nil && fromSearch ? .alreadySaved : nil
    }

    public var isCreating: Bool { base == nil }

    public var baseline: PersonalContactsEditorBaseline? { base.map(PersonalContactsEditing.baseline(for:)) }

    /// Save: a create, or a patch fenced on the loaded revision.
    public func submission() -> Result<Submission, PersonalContactsNotice> {
        switch PersonalContactsEditing.plan(fields, contact: base) {
        case let .failure(notice):
            return .failure(notice)
        case let .success(.create(alias, relationship, note)):
            return .success(.create(alias: alias, relationship: relationship, note: note))
        case let .success(.update(alias, relationship, note)):
            guard let base else { return .failure(.unavailable) }
            return .success(.update(contactId: base.contactId, expectedRevision: base.revision,
                                    alias: PersonalContactsEditing.patch(alias),
                                    relationship: PersonalContactsEditing.patch(relationship),
                                    note: PersonalContactsEditing.patch(note)))
        }
    }

    /// Remove: the loaded contact and its revision (nil in create mode).
    public var removal: (contactId: NativeID, expectedRevision: Int)? {
        base.map { ($0.contactId, $0.revision) }
    }

    /// The person loaded an authoritative contact into the form (a save's
    /// answer). The draft becomes its values.
    public mutating func load(_ contact: PersonalContact) {
        guard contact.subject.matrixUser.rawValue == subject else { return }
        base = contact
        fields = PersonalContactsEditing.fields(for: contact)
        notice = nil
    }

    /// A refused create, update or remove.
    public mutating func settle(_ failure: PersonalContactsFailure, operation: PersonalContactsEditing.Operation) {
        notice = PersonalContactsEditing.notice(for: failure, operation: operation)
        switch failure {
        case let .conflict(conflict):
            if let current = conflict.current {
                if current.subject.matrixUser.rawValue == subject {
                    // Someone changed it elsewhere: show theirs, fenced anew.
                    base = current
                    fields = PersonalContactsEditing.fields(for: current)
                    notice = .conflictUpdated
                } else {
                    // Never adopt another person's record into this card.
                    notice = .unavailable
                }
            } else if operation != .create {
                base = nil
            }
        case .notFound where operation != .create:
            base = nil
        default:
            break
        }
    }

    /// A create retries by itself only when the conflict moved nothing but
    /// the book's revision (`scope == .book`, no current contact).
    public static func shouldRetryCreate(after failure: PersonalContactsFailure) -> Bool {
        guard case let .conflict(conflict) = failure else { return false }
        return conflict.scope == .book && conflict.current == nil
    }
}

extension PersonalContactsEditorField {
    var textKind: PersonalContactTextKind {
        switch self {
        case .alias: .alias
        case .relationship: .relationship
        case .note: .note
        }
    }
}
