import AtumChat
import Foundation
import XCTest
@testable import AtumNativeAPI

/// REQ-CONTACT-MANAGEMENT-01 Slice 2: the editor's seam to `atum.contacts/1`
/// (canonical sanitizer, tri-state patches and the store failure copy).
final class NativePersonalContactsPresentationTests: XCTestCase {
    private func contact(alias: String? = "Bình", relationship: String? = "Friend", note: String? = "Hanoi",
                         state: PersonalContactSubjectState = .active, revision: Int = 3) throws -> PersonalContact {
        try PersonalContact(contactId: NativeID("0b6f1a20-0000-4000-8000-000000000001"),
                            subject: PersonalContactSubject(matrixUser: NativeMatrixUser("@binh:chat.example"),
                                                            state: state),
                            alias: alias, relationship: relationship, note: note, revision: revision,
                            createdAt: "2026-12-13T02:00:00Z", updatedAt: "2026-12-13T02:00:00Z")
    }

    // MARK: - Sanitizer

    func testRealSanitizerNormalizesWhitespaceAndClearsBlank() {
        XCTAssertEqual(PersonalContactsEditing.sanitize("  Lan\u{00A0}\u{00A0}Anh ", field: .alias), .value("Lan Anh"))
        XCTAssertEqual(PersonalContactsEditing.sanitize("   ", field: .relationship), .value(nil))
        XCTAssertEqual(PersonalContactsEditing.sanitize(" line one \n\n  line two \n", field: .note),
                       .value("line one\n\nline two"))
    }

    func testRealSanitizerRefusesFormattingAndOverLength() {
        XCTAssertEqual(PersonalContactsEditing.sanitize("Lan\u{202E}", field: .alias), .invalidCharacters)
        XCTAssertEqual(PersonalContactsEditing.sanitize("two\nlines", field: .alias), .invalidCharacters)
        XCTAssertEqual(PersonalContactsEditing.sanitize(String(repeating: "a", count: 121), field: .alias), .tooLong)
        XCTAssertEqual(PersonalContactsEditing.sanitize(String(repeating: "a", count: 120), field: .alias),
                       .value(String(repeating: "a", count: 120)))
        XCTAssertEqual(PersonalContactsEditing.sanitize(String(repeating: "r", count: 65), field: .relationship), .tooLong)
        XCTAssertEqual(PersonalContactsEditing.sanitize(String(repeating: "n", count: 1_001), field: .note), .tooLong)
        // 1,000 four-byte scalars are exactly the note's 4,000-byte ceiling.
        XCTAssertEqual(PersonalContactsEditing.sanitize(String(repeating: "😀", count: 1_000), field: .note),
                       .value(String(repeating: "😀", count: 1_000)))
    }

    func testInvalidInputMapsToTheLockedCopy() {
        let plan = PersonalContactsEditing.plan(.init(alias: "Lan", relationship: "Bad\u{200F}", note: ""), contact: nil)
        XCTAssertEqual(plan, .failure(.invalidCharacters(.relationship)))
        if case let .failure(notice) = plan {
            XCTAssertEqual(ContactsPendingCopy.text(notice.copyKey, locale: "en"),
                           "Remove unsupported special or formatting characters and try again.")
        }
        let tooLong = PersonalContactsEditing.plan(.init(note: String(repeating: "n", count: 1_001)), contact: nil)
        XCTAssertEqual(tooLong, .failure(.noteTooLong))
    }

    // MARK: - Plans become canonical wire bodies

    func testCreatePlanBecomesACanonicalSaveRequest() throws {
        let plan = try PersonalContactsEditing.plan(.init(alias: " Lan ", relationship: "Co-founder", note: ""),
                                                    contact: nil).get()
        XCTAssertEqual(plan, .create(alias: "Lan", relationship: "Co-founder", note: nil))
        let request = try PersonalContactsEditing.saveRequest(plan, subject: NativeMatrixUser("@lan:chat.example"),
                                                              expectedBookRevision: 7)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: PersonalContactsWire.encode(request)) as? [String: Any])
        XCTAssertEqual(json["alias"] as? String, "Lan")
        XCTAssertEqual(json["relationship"] as? String, "Co-founder")
        XCTAssertNil(json["note"], "a blank box is omitted on create")
        XCTAssertEqual(json["expectedBookRevision"] as? Int, 7)
    }

    func testUpdatePlanIsATriStatePatch() throws {
        let saved = try contact()
        var fields = PersonalContactsEditing.fields(for: saved)
        XCTAssertEqual(fields, .init(alias: "Bình", relationship: "Friend", note: "Hanoi"))
        fields.relationship = ""
        fields.note = "Hanoi meetup"
        let plan = try PersonalContactsEditing.plan(fields, contact: saved).get()
        XCTAssertEqual(plan, .update(alias: .unchanged, relationship: .clear, note: .set("Hanoi meetup")))
        let request = try PersonalContactsEditing.updateRequest(plan, expectedRevision: saved.revision)
        XCTAssertEqual(request.alias, .unchanged)
        XCTAssertEqual(request.relationship, .clear)
        XCTAssertEqual(request.note, .set("Hanoi meetup"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: PersonalContactsWire.encode(request)) as? [String: Any])
        XCTAssertFalse(json.keys.contains("alias"), "unchanged is omitted")
        XCTAssertTrue(json["relationship"] is NSNull, "clear is an explicit null")
        XCTAssertEqual(json["note"] as? String, "Hanoi meetup")
        XCTAssertEqual(json["expectedRevision"] as? Int, 3)
    }

    func testUnchangedEditIsRefusedBeforeTheWire() throws {
        let saved = try contact()
        var fields = PersonalContactsEditing.fields(for: saved)
        fields.alias = "  Bình "
        XCTAssertEqual(PersonalContactsEditing.plan(fields, contact: saved), .failure(.noChanges))
    }

    func testDecomposedInputMatchesItsSavedComposedValue() throws {
        let saved = try contact(alias: "Bình")
        var fields = PersonalContactsEditing.fields(for: saved)
        fields.alias = "Bi\u{0300}nh"
        XCTAssertEqual(PersonalContactsEditing.plan(fields, contact: saved), .failure(.noChanges))
    }

    func testPlansOfTheWrongKindAreRefused() throws {
        XCTAssertThrowsError(try PersonalContactsEditing.saveRequest(.update(alias: .clear, relationship: .unchanged,
                                                                             note: .unchanged),
                                                                     subject: NativeMatrixUser("@a:chat.example"),
                                                                     expectedBookRevision: 0))
        XCTAssertThrowsError(try PersonalContactsEditing.updateRequest(.create(alias: nil, relationship: nil, note: nil),
                                                                       expectedRevision: 1))
    }

    // MARK: - Failures

    func testFailuresMapToTheLockedCopy() throws {
        let current = try contact(revision: 4)
        let contactConflict = PersonalContactsFailure.conflict(
            try PersonalContactsConflict(scope: .contact, current: current, bookRevision: 9))
        let removedConflict = PersonalContactsFailure.conflict(
            try PersonalContactsConflict(scope: .book, current: nil, bookRevision: 9))
        let map = PersonalContactsEditing.notice(for:operation:)

        XCTAssertEqual(map(contactConflict, .update), .conflictUpdated)
        XCTAssertEqual(map(contactConflict, .remove), .conflictUpdated)
        XCTAssertEqual(map(contactConflict, .create), .conflictUpdated)
        XCTAssertEqual(map(removedConflict, .update), .conflictRemoved)
        XCTAssertEqual(map(removedConflict, .remove), .conflictRemoved)
        XCTAssertEqual(map(removedConflict, .create), .unavailable)
        XCTAssertEqual(map(.notFound, .update), .conflictRemoved)
        XCTAssertEqual(map(.notFound, .create), .unavailable)
        XCTAssertEqual(map(.limitReached(try PersonalContactsLimitReached(bookRevision: 500)), .create), .limitReached)
        XCTAssertEqual(map(.subjectUnavailable, .create), .subjectUnavailable)
        XCTAssertEqual(map(.rateLimited(retryAfterSeconds: 30), .update), .rateLimited)
        XCTAssertEqual(map(.unauthenticated, .update), .reauth)
        for failure: PersonalContactsFailure in [.unavailable, .transportUnavailable, .invalidResponse, .invalid,
                                                  .denied, .tooLarge, .unbound] {
            XCTAssertEqual(map(failure, .update), .unavailable, "\(failure)")
        }
        XCTAssertNil(map(.cancelled, .update))
    }

    func testStoreStateReducesForTheList() throws {
        XCTAssertEqual(PersonalContactsEditing.status(.idle), .idle)
        XCTAssertEqual(PersonalContactsEditing.status(.loading), .loading)
        XCTAssertEqual(PersonalContactsEditing.status(.loaded(bookRevision: 1, contacts: [try contact()])), .loaded)
        XCTAssertEqual(PersonalContactsEditing.status(.unavailable), .unavailable)
        XCTAssertEqual(PersonalContactsEditing.status(.failed(.transportUnavailable)), .failed)
    }
}
