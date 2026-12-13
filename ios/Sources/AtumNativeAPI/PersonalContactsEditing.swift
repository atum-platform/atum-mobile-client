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

extension PersonalContactsEditorField {
    var textKind: PersonalContactTextKind {
        switch self {
        case .alias: .alias
        case .relationship: .relationship
        case .note: .note
        }
    }
}
