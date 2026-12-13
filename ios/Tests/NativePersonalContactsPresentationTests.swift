import AtumChat
import AtumDesign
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

    // MARK: - Pinned AtumDesign copy (61 keys × 5 locales)

    func testPinnedExportResolvesAll61KeysAcrossAllFiveLocales() throws {
        let copy = try AtumCopy()
        let locales = ["en", "vi", "ja", "zh", "zh-Hant"]
        let jargon = ["MXID", "principal", "schemaVersion", "bookRevision", "revision", "409", "503",
                      "API", "endpoint", "cache", "Guest", "audience", "Team Space"]
        XCTAssertEqual(PersonalContactsCopyKey.allCases.count, 61)
        for key in PersonalContactsCopyKey.allCases {
            XCTAssertTrue(copy.contains(key.exportKey), "missing from pin: \(key.exportKey)")
            let expectedKinds = key.takesCount ? ["number"] : []
            XCTAssertEqual(copy.parameterKinds(key.exportKey), expectedKinds, key.exportKey)
            let args: [AtumCopy.Argument] = key.takesCount ? [.number(3)] : []
            for locale in locales {
                let value = try copy.text(key.exportKey, locale: locale, arguments: args)
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(locale).\(key.rawValue)")
                XCTAssertTrue(value.unicodeScalars.elementsEqual(value.precomposedStringWithCanonicalMapping.unicodeScalars),
                              "\(locale).\(key.rawValue) is not NFC")
                for word in jargon {
                    XCTAssertFalse(value.contains(word), "\(locale).\(key.rawValue) mentions \(word)")
                }
            }
        }
        XCTAssertEqual(try copy.text(PersonalContactsCopyKey.title.exportKey, locale: "en"), "Contacts")
        XCTAssertEqual(try copy.text(PersonalContactsCopyKey.title.exportKey, locale: "vi"), "Danh bạ")
        XCTAssertEqual(try copy.text(PersonalContactsCopyKey.title.exportKey, locale: "ja"), "連絡先")
        XCTAssertEqual(try copy.text(PersonalContactsCopyKey.title.exportKey, locale: "zh"), "联系人")
        XCTAssertEqual(try copy.text(PersonalContactsCopyKey.title.exportKey, locale: "zh-Hant"), "聯絡人")
        XCTAssertEqual(try copy.text(PersonalContactsCopyKey.countOne.exportKey, locale: "en"), "1 contact")
        XCTAssertEqual(try copy.text(PersonalContactsCopyKey.count.exportKey, locale: "en", arguments: [.number(3)]), "3 contacts")
        XCTAssertEqual(try copy.text(PersonalContactsCopyKey.count.exportKey, locale: "ja", arguments: [.number(12)]), "12件の連絡先")
        XCTAssertEqual(try copy.text(PersonalContactsCopyKey.count.exportKey, locale: "zh-Hant", arguments: [.number(2)]), "2 位聯絡人")
        XCTAssertEqual(try copy.text(PersonalContactsCopyKey.count.exportKey, locale: "vi", arguments: [.number(5)]), "5 liên hệ")
        XCTAssertEqual(try PersonalContactRelationshipPreset.allCases.map { try copy.text($0.copyKey.exportKey, locale: "en") },
                       ["Friend", "Family", "Colleague", "Partner", "Client", "Advisor"])
    }

    func testInvalidInputMapsToTheLockedCopy() throws {
        let copy = try AtumCopy()
        let plan = PersonalContactsEditing.plan(.init(alias: "Lan", relationship: "Bad\u{200F}", note: ""), contact: nil)
        XCTAssertEqual(plan, .failure(.invalidCharacters(.relationship)))
        if case let .failure(notice) = plan {
            XCTAssertEqual(try copy.text(notice.copyKey.exportKey, locale: "en"),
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

    // MARK: - Card session (review R1)

    private let subject = "@binh:chat.example"

    func testSessionDiffsAndFencesOnTheLoadedContactNotANewerOne() throws {
        let v1 = try contact(alias: "Bình", relationship: "Friend", note: "Hanoi", revision: 1)
        var card = PersonalContactCardSession(subject: subject, opening: v1)
        XCTAssertFalse(card.isCreating)
        // Whatever the store adopts later, the card's base stays v1.
        card.fields.note = "Hanoi meetup"
        XCTAssertEqual(card.submission(), .success(.update(contactId: v1.contactId, expectedRevision: 1,
                                                           alias: .unchanged, relationship: .unchanged,
                                                           note: .set("Hanoi meetup"))))
        XCTAssertEqual(card.removal?.contactId, v1.contactId)
        XCTAssertEqual(card.removal?.expectedRevision, 1)
        card.fields.note = "Hanoi"
        XCTAssertEqual(card.submission(), .failure(.noChanges))
    }

    func testItem404DetachesIntoCreateModeKeepingTheDraft() throws {
        let v1 = try contact(revision: 2)
        var card = PersonalContactCardSession(subject: subject, opening: v1)
        card.fields = .init(alias: "Bình mới", relationship: "", note: "typed")
        card.settle(.notFound, operation: .update)
        XCTAssertEqual(card.notice, .conflictRemoved)
        XCTAssertTrue(card.isCreating)
        XCTAssertNil(card.removal)
        XCTAssertEqual(card.fields, .init(alias: "Bình mới", relationship: "", note: "typed"), "draft intact")
        // Save now creates from the draft; nothing re-adopts the stale row.
        XCTAssertEqual(card.submission(), .success(.create(alias: "Bình mới", relationship: nil, note: "typed")))
    }

    func testRemovedConflictDetachesAndUpdatedConflictReloads() throws {
        let v1 = try contact(revision: 1)
        var removed = PersonalContactCardSession(subject: subject, opening: v1)
        removed.fields.alias = "kept"
        removed.settle(.conflict(try PersonalContactsConflict(scope: .book, current: nil, bookRevision: 5)),
                       operation: .remove)
        XCTAssertEqual(removed.notice, .conflictRemoved)
        XCTAssertTrue(removed.isCreating)
        XCTAssertEqual(removed.fields.alias, "kept")

        let v3 = try contact(alias: "Anh Bình", revision: 3)
        var updated = PersonalContactCardSession(subject: subject, opening: v1)
        updated.fields.alias = "mine"
        updated.settle(.conflict(try PersonalContactsConflict(scope: .contact, current: v3, bookRevision: 5)),
                       operation: .update)
        XCTAssertEqual(updated.notice, .conflictUpdated)
        XCTAssertEqual(updated.base, v3)
        XCTAssertEqual(updated.fields.alias, "Anh Bình")
        XCTAssertEqual(updated.removal?.expectedRevision, 3)
    }

    func testAConflictForAnotherPersonIsNeverAdopted() throws {
        let other = try PersonalContact(contactId: NativeID("0b6f1a20-0000-4000-8000-000000000009"),
                                        subject: PersonalContactSubject(matrixUser: NativeMatrixUser("@chi:chat.example"),
                                                                        state: .active),
                                        alias: "Chi", relationship: nil, note: nil, revision: 1,
                                        createdAt: "2026-12-13T02:00:00Z", updatedAt: "2026-12-13T02:00:00Z")
        var card = PersonalContactCardSession(subject: subject, opening: nil)
        card.fields.alias = "Bình"
        card.settle(.conflict(try PersonalContactsConflict(scope: .book, current: other, bookRevision: 5)),
                    operation: .create)
        XCTAssertTrue(card.isCreating)
        XCTAssertEqual(card.fields.alias, "Bình")
        XCTAssertEqual(card.notice, .unavailable)
        // Opening with another person's record is refused too.
        XCTAssertTrue(PersonalContactCardSession(subject: subject, opening: other).isCreating)
    }

    func testCreateConflictWithTheSameSubjectLoadsTheirVersion() throws {
        let saved = try contact(alias: "From laptop", revision: 1)
        var card = PersonalContactCardSession(subject: subject, opening: nil)
        card.fields.alias = "From phone"
        card.settle(.conflict(try PersonalContactsConflict(scope: .book, current: saved, bookRevision: 4)),
                    operation: .create)
        XCTAssertEqual(card.notice, .conflictUpdated)
        XCTAssertEqual(card.base, saved)
        XCTAssertEqual(card.fields.alias, "From laptop")
    }

    func testCreateRetriesOnlyABookOnlyConflict() throws {
        let current = try contact()
        XCTAssertTrue(PersonalContactCardSession.shouldRetryCreate(
            after: .conflict(try PersonalContactsConflict(scope: .book, current: nil, bookRevision: 2))))
        XCTAssertFalse(PersonalContactCardSession.shouldRetryCreate(
            after: .conflict(try PersonalContactsConflict(scope: .book, current: current, bookRevision: 2))))
        XCTAssertFalse(PersonalContactCardSession.shouldRetryCreate(
            after: .conflict(try PersonalContactsConflict(scope: .contact, current: current, bookRevision: 2))))
        XCTAssertFalse(PersonalContactCardSession.shouldRetryCreate(after: .unavailable))
    }

    func testOpeningFromSearchSaysAlreadySaved() throws {
        let saved = try contact()
        XCTAssertEqual(PersonalContactCardSession(subject: subject, opening: saved, fromSearch: true).notice, .alreadySaved)
        XCTAssertNil(PersonalContactCardSession(subject: subject, opening: saved).notice)
        XCTAssertNil(PersonalContactCardSession(subject: subject, opening: nil, fromSearch: true).notice)
        var card = PersonalContactCardSession(subject: subject, opening: nil)
        card.load(saved)
        XCTAssertEqual(card.base, saved)
        XCTAssertEqual(card.fields, .init(alias: "Bình", relationship: "Friend", note: "Hanoi"))
    }

    func testAvailabilityProofExcludesTransportAndOff() {
        XCTAssertFalse(PersonalContactsFailure.transportUnavailable.provesAvailability)
        XCTAssertFalse(PersonalContactsFailure.cancelled.provesAvailability)
        XCTAssertFalse(PersonalContactsFailure.notFound.provesAvailability)
        XCTAssertFalse(PersonalContactsFailure.invalidResponse.provesAvailability)
        XCTAssertTrue(PersonalContactsFailure.unavailable.provesAvailability)
        XCTAssertTrue(PersonalContactsFailure.rateLimited(retryAfterSeconds: nil).provesAvailability)
        XCTAssertTrue(PersonalContactsFailure.unauthenticated.provesAvailability)
        XCTAssertTrue(PersonalContactsFailure.denied.provesAvailability)
    }

    func testStoreStateReducesForTheList() throws {
        XCTAssertEqual(PersonalContactsEditing.status(.idle), .idle)
        XCTAssertEqual(PersonalContactsEditing.status(.loading), .loading)
        XCTAssertEqual(PersonalContactsEditing.status(.loaded(bookRevision: 1, contacts: [try contact()])), .loaded)
        XCTAssertEqual(PersonalContactsEditing.status(.unavailable), .unavailable)
        XCTAssertEqual(PersonalContactsEditing.status(.failed(.transportUnavailable)), .failed)
    }
}
