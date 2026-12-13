import Foundation
import XCTest
@testable import AtumChat

/// REQ-CONTACT-MANAGEMENT-01 Slice 2: the Personal Contacts copy lock, list
/// phases, local search and the editor's form diff.
final class PersonalContactsPresentationTests: XCTestCase {
    // MARK: - Copy lock

    func testEveryKeyHasAValueInEveryLockedLocale() {
        XCTAssertEqual(ContactsPendingCopy.locales, ["en", "vi", "ja", "zh", "zh-Hant"])
        for locale in ContactsPendingCopy.locales {
            let table = ContactsPendingCopy.tables[locale] ?? [:]
            for key in ContactsPendingCopy.Key.allCases {
                let value = table[key]
                XCTAssertNotNil(value, "\(locale).\(key.rawValue)")
                XCTAssertFalse(value?.isEmpty ?? true, "\(locale).\(key.rawValue)")
            }
            XCTAssertEqual(table.count, ContactsPendingCopy.Key.allCases.count, locale)
        }
    }

    func testCopyIsNFCAndCarriesNoWireJargon() {
        let jargon = ["MXID", "principal", "schemaVersion", "bookRevision", "revision", "409", "503",
                      "API", "endpoint", "cache", "Guest", "audience", "Team Space"]
        for (locale, table) in ContactsPendingCopy.tables {
            for (key, value) in table {
                XCTAssertTrue(value.unicodeScalars.elementsEqual(value.precomposedStringWithCanonicalMapping.unicodeScalars),
                              "\(locale).\(key.rawValue) is not NFC")
                for word in jargon {
                    XCTAssertFalse(value.contains(word), "\(locale).\(key.rawValue) mentions \(word)")
                }
                // Only `count` carries an argument.
                XCTAssertEqual(value.contains("%d"), key == .count, "\(locale).\(key.rawValue)")
                XCTAssertFalse(value.contains("{"), "\(locale).\(key.rawValue)")
            }
        }
    }

    func testLockedValuesAreVerbatim() {
        XCTAssertEqual(ContactsPendingCopy.text(.title, locale: "en"), "Contacts")
        XCTAssertEqual(ContactsPendingCopy.text(.title, locale: "vi"), "Danh bạ")
        XCTAssertEqual(ContactsPendingCopy.text(.title, locale: "ja"), "連絡先")
        XCTAssertEqual(ContactsPendingCopy.text(.title, locale: "zh"), "联系人")
        XCTAssertEqual(ContactsPendingCopy.text(.title, locale: "zh-Hant"), "聯絡人")
        XCTAssertEqual(ContactsPendingCopy.text(.staleBanner, locale: "en"),
                       "Showing saved contacts from earlier. Couldn’t refresh right now.")
        XCTAssertEqual(ContactsPendingCopy.text(.errorLimitReached, locale: "en"),
                       "You’ve reached the limit of 500 saved contacts. Remove one to add another.")
        XCTAssertEqual(ContactsPendingCopy.text(.removeConfirmBody, locale: "vi"),
                       "Tên gợi nhớ, mối quan hệ và ghi chú riêng của họ sẽ bị xóa khỏi danh bạ. Các cuộc trò chuyện của bạn sẽ không bị ảnh hưởng.")
        XCTAssertEqual(ContactsPendingCopy.text(.findPersonPlaceholder, locale: "zh-Hant"), "姓名、@帳號或電子郵件")
        XCTAssertEqual(ContactsPendingCopy.text(.relationshipPresetPartner, locale: "zh"), "合作伙伴")
        XCTAssertEqual(ContactsPendingCopy.text(.chatInfoEditPrompt, locale: "ja"), "連絡先を編集")
    }

    func testExportKeysFollowTheSharedContract() {
        XCTAssertEqual(ContactsPendingCopy.Key.title.exportKey, "src.matrix.contacts.copy.copies.title")
        XCTAssertEqual(ContactsPendingCopy.Key.relationshipPresetFriend.exportKey,
                       "src.matrix.contacts.copy.copies.relationshipPreset.friend")
    }

    func testLocaleNormalizationAndFallback() {
        XCTAssertEqual(ContactsPendingCopy.text(.title, locale: "zh_TW"), "聯絡人")
        XCTAssertEqual(ContactsPendingCopy.text(.title, locale: "zh-Hant-HK"), "聯絡人")
        XCTAssertEqual(ContactsPendingCopy.text(.title, locale: "zh-Hans-CN"), "联系人")
        XCTAssertEqual(ContactsPendingCopy.text(.title, locale: "vi-VN"), "Danh bạ")
        XCTAssertEqual(ContactsPendingCopy.text(.title, locale: "de"), "Contacts")
    }

    func testCountUsesTheSingularForOne() {
        XCTAssertEqual(ContactsPendingCopy.countText(1, locale: "en"), "1 contact")
        XCTAssertEqual(ContactsPendingCopy.countText(3, locale: "en"), "3 contacts")
        XCTAssertEqual(ContactsPendingCopy.countText(12, locale: "ja"), "12件の連絡先")
        XCTAssertEqual(ContactsPendingCopy.countText(2, locale: "zh-Hant"), "2 位聯絡人")
        XCTAssertEqual(ContactsPendingCopy.countText(5, locale: "vi"), "5 liên hệ")
    }

    func testPresetsCoverTheSixLockedChips() {
        XCTAssertEqual(PersonalContactRelationshipPreset.allCases.map { ContactsPendingCopy.text($0.copyKey, locale: "en") },
                       ["Friend", "Family", "Colleague", "Partner", "Client", "Advisor"])
    }

    // MARK: - List phase

    func testUnavailableHidesEverything() {
        XCTAssertEqual(PersonalContactsListProjection.phase(status: .unavailable, contactCount: 0, matchCount: 0, query: ""),
                       .hidden)
        XCTAssertFalse(PersonalContactsListProjection.entryVisible(status: .unavailable, availabilityConfirmed: true))
    }

    func testFailedFirstReadIsNeverTheEmptyBook() {
        XCTAssertEqual(PersonalContactsListProjection.phase(status: .failed, contactCount: 0, matchCount: 0, query: ""),
                       .failed)
        XCTAssertEqual(PersonalContactsListProjection.phase(status: .loaded, contactCount: 0, matchCount: 0, query: ""),
                       .empty)
        XCTAssertEqual(PersonalContactsListProjection.phase(status: .loading, contactCount: 0, matchCount: 0, query: ""),
                       .loading)
        XCTAssertEqual(PersonalContactsListProjection.phase(status: .idle, contactCount: 0, matchCount: 0, query: ""),
                       .loading)
    }

    func testSearchEmptyIsDistinctFromTheEmptyBook() {
        XCTAssertEqual(PersonalContactsListProjection.phase(status: .loaded, contactCount: 4, matchCount: 0, query: "zz"),
                       .searchEmpty)
        XCTAssertEqual(PersonalContactsListProjection.phase(status: .loaded, contactCount: 4, matchCount: 0, query: "  "),
                       .list)
        XCTAssertEqual(PersonalContactsListProjection.phase(status: .loaded, contactCount: 0, matchCount: 0, query: "zz"),
                       .empty)
        XCTAssertEqual(PersonalContactsListProjection.phase(status: .loaded, contactCount: 4, matchCount: 2, query: "an"),
                       .list)
    }

    func testAKeptBookStaysDrawnWhileReloading() {
        XCTAssertEqual(PersonalContactsListProjection.phase(status: .idle, contactCount: 3, matchCount: 3, query: ""),
                       .list)
        XCTAssertEqual(PersonalContactsListProjection.phase(status: .failed, contactCount: 3, matchCount: 3, query: ""),
                       .list)
    }

    func testStaleBannerOnlyOverADrawnBook() {
        XCTAssertTrue(PersonalContactsListProjection.showsStaleBanner(phase: .list, isStale: true))
        XCTAssertTrue(PersonalContactsListProjection.showsStaleBanner(phase: .searchEmpty, isStale: true))
        XCTAssertFalse(PersonalContactsListProjection.showsStaleBanner(phase: .list, isStale: false))
        XCTAssertFalse(PersonalContactsListProjection.showsStaleBanner(phase: .failed, isStale: true))
        XCTAssertFalse(PersonalContactsListProjection.showsStaleBanner(phase: .loading, isStale: true))
    }

    func testEntryPointsWaitForAConfirmedServerAnswer() {
        // (a) First read failed in transport before the server ever answered: hidden.
        XCTAssertFalse(PersonalContactsListProjection.entryVisible(status: .failed, availabilityConfirmed: false))
        XCTAssertFalse(PersonalContactsListProjection.entryVisible(status: .idle, availabilityConfirmed: false))
        XCTAssertFalse(PersonalContactsListProjection.entryVisible(status: .loading, availabilityConfirmed: false))
        // (b) A 503 or a loaded book confirmed the feature is on: shown.
        XCTAssertTrue(PersonalContactsListProjection.entryVisible(status: .failed, availabilityConfirmed: true))
        XCTAssertTrue(PersonalContactsListProjection.entryVisible(status: .loaded, availabilityConfirmed: true))
        // (c) Confirmed, then reloading or offline again: still shown.
        XCTAssertTrue(PersonalContactsListProjection.entryVisible(status: .loading, availabilityConfirmed: true))
        // Off always hides.
        XCTAssertFalse(PersonalContactsListProjection.entryVisible(status: .unavailable, availabilityConfirmed: true))
    }

    // MARK: - Local search

    private let lan = PersonalContactsListEntry(id: "c1", subject: "@lan:atum.chat", alias: "Lan Anh",
                                                relationship: "Co-founder", note: "Hanoi meetup\nLikes tea",
                                                displayName: "Nguyễn Lan", handle: "lananh", isSubjectUnavailable: false)
    private let minh = PersonalContactsListEntry(id: "c2", subject: "@minh:atum.chat", alias: nil,
                                                 relationship: "Mẹ", note: nil, displayName: "Minh",
                                                 handle: nil, isSubjectUnavailable: true)
    private let bare = PersonalContactsListEntry(id: "c3", subject: "@quiet:atum.chat", alias: nil,
                                                 relationship: nil, note: nil, displayName: nil,
                                                 handle: nil, isSubjectUnavailable: false)

    func testFilterMatchesEveryOwnerField() {
        let all = [lan, minh, bare]
        let en = Locale(identifier: "en")
        XCTAssertEqual(PersonalContactsFilter.filter(all, query: "anh", locale: en).map(\.id), ["c1"])
        XCTAssertEqual(PersonalContactsFilter.filter(all, query: "co-FOUNDER", locale: en).map(\.id), ["c1"])
        XCTAssertEqual(PersonalContactsFilter.filter(all, query: "tea", locale: en).map(\.id), ["c1"])
        XCTAssertEqual(PersonalContactsFilter.filter(all, query: "nguyen", locale: en).map(\.id), ["c1"],
                       "diacritic-insensitive on the profile name")
        XCTAssertEqual(PersonalContactsFilter.filter(all, query: "me", locale: en).map(\.id), ["c1", "c2"],
                       "Mẹ folds to Me; meetup matches the note")
        XCTAssertEqual(PersonalContactsFilter.filter(all, query: "", locale: en).map(\.id), ["c1", "c2", "c3"])
    }

    func testFilterMatchesVerifiedHandleWithOrWithoutAt() {
        let en = Locale(identifier: "en")
        XCTAssertEqual(PersonalContactsFilter.filter([lan, minh], query: "@lanan", locale: en).map(\.id), ["c1"])
        XCTAssertEqual(PersonalContactsFilter.filter([lan, minh], query: "lananh", locale: en).map(\.id), ["c1"])
        XCTAssertEqual(PersonalContactsFilter.filter([lan, minh], query: "@", locale: en).map(\.id), [])
    }

    func testFilterNeverMatchesTheMatrixIdentifier() {
        XCTAssertEqual(PersonalContactsFilter.filter([bare], query: "quiet", locale: Locale(identifier: "en")).map(\.id), [],
                       "the subject is a key, not searchable text")
    }

    func testRowNamesFallBackInOrder() {
        XCTAssertEqual(lan.primaryName, "Lan Anh")
        XCTAssertEqual(lan.secondaryName, "Nguyễn Lan")
        XCTAssertEqual(minh.primaryName, "Minh")
        XCTAssertNil(minh.secondaryName)
        let handleOnly = PersonalContactsListEntry(id: "c4", subject: "@x:atum.chat", alias: " ", relationship: nil,
                                                   note: nil, displayName: nil, handle: "xavier",
                                                   isSubjectUnavailable: false)
        XCTAssertEqual(handleOnly.primaryName, "@xavier")
        XCTAssertEqual(bare.primaryName, "quiet")
    }

    func testSortIsStableByNameThenContactID() {
        let twin = PersonalContactsListEntry(id: "c0", subject: "@m2:atum.chat", alias: "Minh", relationship: nil,
                                             note: nil, displayName: nil, handle: nil, isSubjectUnavailable: false)
        let sorted = PersonalContactsFilter.sorted([minh, lan, twin, bare], locale: Locale(identifier: "en"))
        XCTAssertEqual(sorted.map(\.id), ["c1", "c0", "c2", "c3"])
    }

    // MARK: - Editor

    /// A stand-in for the canonical sanitizer: trims, blank is nil, "!" is
    /// unsupported, and the per-field limits are 5 / 4 / 8 characters.
    private let fake: PersonalContactsSanitizer = { raw, field in
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("!") { return .invalidCharacters }
        let limit: Int
        switch field {
        case .alias: limit = 5
        case .relationship: limit = 4
        case .note: limit = 8
        }
        if trimmed.count > limit { return .tooLong }
        return .value(trimmed.isEmpty ? nil : trimmed)
    }

    func testCreateSendsSanitizedValuesAndAllowsBlankFields() {
        let plan = PersonalContactsEditor.plan(.init(alias: "  Lan ", relationship: "", note: "tea"),
                                               baseline: nil, sanitize: fake)
        XCTAssertEqual(plan, .success(.create(alias: "Lan", relationship: nil, note: "tea")))
        XCTAssertEqual(PersonalContactsEditor.plan(.init(), baseline: nil, sanitize: fake),
                       .success(.create(alias: nil, relationship: nil, note: nil)))
    }

    func testUpdateIsTriState() {
        let saved = PersonalContactsEditorBaseline(alias: "Lan", relationship: "Mom", note: "tea")
        let plan = PersonalContactsEditor.plan(.init(alias: "Lan", relationship: " ", note: "coffee"),
                                               baseline: saved, sanitize: fake)
        XCTAssertEqual(plan, .success(.update(alias: .unchanged, relationship: .clear, note: .set("coffee"))))
    }

    func testUpdateWithNothingChangedAsksForAChange() {
        let saved = PersonalContactsEditorBaseline(alias: "Lan", relationship: nil, note: nil)
        XCTAssertEqual(PersonalContactsEditor.plan(.init(alias: " Lan  ", relationship: "", note: ""),
                                                   baseline: saved, sanitize: fake),
                       .failure(.noChanges))
        XCTAssertTrue(PersonalContactsEditor.isDirty(.init(alias: " Lan  "), baseline: saved))
        XCTAssertFalse(PersonalContactsEditor.isDirty(.init(alias: "Lan"), baseline: saved))
        XCTAssertTrue(PersonalContactsEditor.isDirty(.init(), baseline: nil))
    }

    func testValidationStopsAtTheFirstFailingFieldInFormOrder() {
        XCTAssertEqual(PersonalContactsEditor.plan(.init(alias: "toolong", relationship: "x!", note: ""),
                                                   baseline: nil, sanitize: fake),
                       .failure(.aliasTooLong))
        XCTAssertEqual(PersonalContactsEditor.plan(.init(alias: "ok", relationship: "x!", note: "waytoolong!"),
                                                   baseline: nil, sanitize: fake),
                       .failure(.invalidCharacters(.relationship)))
        XCTAssertEqual(PersonalContactsEditor.plan(.init(alias: "ok", relationship: "abcde", note: ""),
                                                   baseline: nil, sanitize: fake),
                       .failure(.relationshipTooLong))
        XCTAssertEqual(PersonalContactsEditor.plan(.init(alias: "ok", relationship: "", note: "123456789"),
                                                   baseline: nil, sanitize: fake),
                       .failure(.noteTooLong))
    }

    func testNoticesMapToTheLockedKeysAndFields() {
        XCTAssertEqual(PersonalContactsNotice.aliasTooLong.copyKey, .errorAliasTooLong)
        XCTAssertEqual(PersonalContactsNotice.aliasTooLong.field, .alias)
        XCTAssertEqual(PersonalContactsNotice.invalidCharacters(.note).copyKey, .errorInvalidCharacters)
        XCTAssertEqual(PersonalContactsNotice.invalidCharacters(.note).field, .note)
        XCTAssertEqual(PersonalContactsNotice.conflictUpdated.copyKey, .errorConflictUpdated)
        XCTAssertTrue(PersonalContactsNotice.conflictUpdated.isInformational)
        XCTAssertEqual(PersonalContactsNotice.conflictRemoved.copyKey, .errorConflictRemoved)
        XCTAssertFalse(PersonalContactsNotice.conflictRemoved.isInformational)
        XCTAssertNil(PersonalContactsNotice.limitReached.field)
        XCTAssertEqual(PersonalContactsNotice.alreadySaved.copyKey, .alreadySavedNotice)
        XCTAssertEqual(PersonalContactsNotice.reauth.copyKey, .errorReauth)
        XCTAssertEqual(PersonalContactsNotice.rateLimited.copyKey, .errorRateLimited)
        XCTAssertEqual(PersonalContactsNotice.unavailable.copyKey, .errorUnavailable)
        XCTAssertEqual(PersonalContactsNotice.subjectUnavailable.copyKey, .errorSubjectUnavailable)
    }

    func testAPresetIsOnlyFreeTextTheOwnerMayEdit() {
        // A chip writes its localized word into the box; the plan treats it
        // like anything typed (no closed vocabulary reaches the wire).
        let word = ContactsPendingCopy.text(PersonalContactRelationshipPreset.advisor.copyKey, locale: "vi")
        XCTAssertEqual(word, "Cố vấn")
        var fields = PersonalContactsEditorFields(alias: "Lan", relationship: word, note: "")
        fields.relationship += " cũ"
        XCTAssertEqual(PersonalContactsEditor.plan(fields, baseline: nil, sanitize: fake),
                       .failure(.relationshipTooLong), "the fake's 4-character limit still applies")
        fields.relationship = "Mẹ"
        XCTAssertEqual(PersonalContactsEditor.plan(fields, baseline: nil, sanitize: fake),
                       .success(.create(alias: "Lan", relationship: "Mẹ", note: nil)))
    }
}
