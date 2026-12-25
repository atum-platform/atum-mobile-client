import AtumDesign
@testable import AtumNativeAPI
import Foundation
import XCTest

// REQ-CONTACT-MANAGEMENT-01 Slice 3B: Team Space People & roles copy,
// surface projection, editor session and scope fencing.
@MainActor
@available(macOS 14.0, *)
final class CompanyPeopleRolesPresentationTests: XCTestCase {
    private static let companyID = try! NativeID("11111111-1111-4111-8111-111111111111")
    private static let otherCompanyID = try! NativeID("99999999-9999-4999-8999-999999999999")
    private static let designChannel = try! NativeID("22222222-2222-4222-8222-222222222222")
    private static let opsChannel = try! NativeID("33333333-3333-4333-8333-333333333333")
    private static let hiddenChannel = try! NativeID("44444444-4444-4444-8444-444444444444")
    private static let refA = String(repeating: "A", count: 43) // viewer
    private static let refB = String(repeating: "B", count: 43)
    private static let refC = String(repeating: "C", count: 43)
    private static let refD = String(repeating: "D", count: 43) // not on the roster
    private static let refGone = String(repeating: "Z", count: 43) // in no list
    private static let digest = String(repeating: "ab", count: 32)

    // MARK: - Copy (pinned AtumDesign export, 72 keys × 5 locales)

    private static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    private static func sampleArguments(for key: CompanyPeopleRolesCopyKey) -> [AtumCopy.Argument] {
        key.argumentKinds.enumerated().map { index, kind in
            switch kind {
            case .string: .text(index == 0 ? "#design" : "Chi")
            case .number: .number(Int64(index + 2))
            }
        }
    }

    func testPinnedExportResolvesAll72KeysInEveryLocale() throws {
        let copy = try AtumCopy()
        XCTAssertEqual(CompanyPeopleRolesCopyKey.allCases.count, 72)
        var total = 0
        for key in CompanyPeopleRolesCopyKey.allCases {
            XCTAssertTrue(copy.contains(key.exportKey), "missing from pin: \(key.exportKey)")
            XCTAssertEqual(copy.parameterKinds(key.exportKey), key.argumentKinds.map(\.rawValue), key.exportKey)
            let args = Self.sampleArguments(for: key)
            for locale in Self.locales {
                let value = try copy.text(key.exportKey, locale: locale, arguments: args)
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(locale).\(key)")
                XCTAssertEqual(value, value.precomposedStringWithCanonicalMapping, "\(locale).\(key) NFC")
                total += 1
            }
        }
        XCTAssertEqual(total, 360)
    }

    func testPinnedCopyHasNoWireJargonOrOtherSurfaces() throws {
        let copy = try AtumCopy()
        let banned = ["memberRef", "snapshotDigest", "schemaVersion", "expectedRevision", "descriptionRevision",
                      "409", "503", "404", "403", "API", "endpoint", "cache", "CAS", "Contacts", "Guest",
                      "%@", "%d", "null", "undefined"]
        for key in CompanyPeopleRolesCopyKey.allCases {
            let args = Self.sampleArguments(for: key)
            for locale in Self.locales {
                let value = try copy.text(key.exportKey, locale: locale, arguments: args)
                for word in banned {
                    XCTAssertFalse(value.contains(word), "\(locale).\(key) contains \(word)")
                }
            }
        }
    }

    func testPinnedCopyVerbatimSpotChecksAndFormatting() throws {
        let copy = try AtumCopy()
        typealias Key = CompanyPeopleRolesCopyKey
        XCTAssertEqual(Key.title.exportKey, "src.matrix.company-people-roles.copy.copies.title")
        XCTAssertEqual(try copy.text(Key.title.exportKey, locale: "en"), "People & roles")
        XCTAssertEqual(try copy.text(Key.title.exportKey, locale: "vi"), "Thành viên & vai trò")
        XCTAssertEqual(try copy.text(Key.title.exportKey, locale: "ja"), "メンバーと役割")
        XCTAssertEqual(try copy.text(Key.title.exportKey, locale: "zh"), "成员与角色")
        XCTAssertEqual(try copy.text(Key.title.exportKey, locale: "zh-Hant"), "成員與角色")
        XCTAssertEqual(try copy.text(Key.staleBanner.exportKey, locale: "en"),
                       "Showing people & roles from earlier. Couldn’t refresh right now.")
        XCTAssertEqual(try copy.text(Key.errorSaveFailed.exportKey, locale: "zh-Hant"), "暫時無法儲存職務詳情，請重試。")
        XCTAssertEqual(try copy.text(Key.reportsToLine.exportKey, locale: "ja", arguments: [.text("佐藤")]), "上長：佐藤")
        XCTAssertEqual(try copy.text(Key.leadsChannel.exportKey, locale: "en", arguments: [.text("#design")]), "Leads #design")
        XCTAssertEqual(try copy.text(Key.countOne.exportKey, locale: "en"), "1 person")
        XCTAssertEqual(try copy.text(Key.count.exportKey, locale: "vi", arguments: [.number(12)]), "12 thành viên")
        XCTAssertEqual(try copy.text(Key.filteredCount.exportKey, locale: "ja",
                                     arguments: [.number(3), .number(9)]), "9人中 3人を表示")
        XCTAssertEqual(try copy.text(Key.leadsChannelsCountOne.exportKey, locale: "zh"), "负责 1 个频道")
        XCTAssertEqual(try copy.text(Key.leadsChannelsCount.exportKey, locale: "en", arguments: [.number(4)]), "Leads 4 channels")
        // Substitution must be single-pass: a literal placeholder token in a person's name stays verbatim.
        XCTAssertEqual(try copy.text(Key.reportsToLine.exportKey, locale: "en", arguments: [.text("%1$@ {count}")]),
                       "Reports to %1$@ {count}")
    }

    // MARK: - Surface

    func testUnconfirmedOrUnavailableFallsBackToLegacy() {
        let roster = Self.roster()
        // Idle, never answered.
        var snapshot = Self.snapshot(state: .idle, confirmed: false)
        XCTAssertEqual(surface(snapshot, roster: roster), .fallbackToLegacy)
        // Loading before any answer.
        snapshot.state = .loading
        XCTAssertEqual(surface(snapshot, roster: roster), .fallbackToLegacy)
        // A transport failure before any answer stays closed.
        snapshot.state = .failed(.transportUnavailable)
        XCTAssertEqual(surface(snapshot, roster: roster), .fallbackToLegacy)
        // "Off" (404).
        snapshot = Self.snapshot(state: .unavailable, confirmed: false)
        XCTAssertEqual(surface(snapshot, roster: roster), .fallbackToLegacy)
        XCTAssertFalse(surface(snapshot, roster: roster).replacesLegacy)
        // A loaded store for another company never draws here.
        snapshot = Self.loadedSnapshot(viewerRole: .owner)
        XCTAssertEqual(CompanyPeopleRolesProjection.surface(store: snapshot, companyID: Self.otherCompanyID,
                                                             roster: roster, channelNames: [:], unnamed: "Someone"),
                       .fallbackToLegacy)
        XCTAssertEqual(CompanyPeopleRolesProjection.surface(store: snapshot, companyID: nil, roster: roster,
                                                             channelNames: [:], unnamed: "Someone"),
                       .fallbackToLegacy)
    }

    func testDeniedShowsNoRowsAndNoEdit() {
        let snapshot = Self.snapshot(state: .failed(.denied), confirmed: true, lastError: .denied)
        let result = surface(snapshot, roster: Self.roster())
        XCTAssertEqual(result, .denied)
        XCTAssertNil(result.directory)
        XCTAssertFalse(snapshot.viewerCanEditDescriptions)
    }

    func testFirstLoadFailureIsErrorNotEmpty() {
        let snapshot = Self.snapshot(state: .failed(.unavailable), confirmed: true, lastError: .unavailable)
        XCTAssertEqual(surface(snapshot, roster: Self.roster()), .failed(.unavailable))
        let reauth = Self.snapshot(state: .failed(.unauthenticated), confirmed: true, lastError: .unauthenticated)
        XCTAssertEqual(surface(reauth, roster: Self.roster()), .failed(.reauth))
        let loading = Self.snapshot(state: .loading, confirmed: true)
        XCTAssertEqual(surface(loading, roster: Self.roster()), .loading)
    }

    func testTransientFailureKeepsRosterWithStaleLine() throws {
        var snapshot = Self.loadedSnapshot(viewerRole: .member)
        snapshot.isStale = true
        snapshot.lastError = .unavailable
        let directory = try XCTUnwrap(surface(snapshot, roster: Self.roster()).directory)
        XCTAssertTrue(directory.isStale)
        XCTAssertEqual(directory.staleNotice, .unavailable)
        XCTAssertEqual(directory.rows.count, 4)
        XCTAssertFalse(directory.viewerCanEditDescriptions)
    }

    func testRowsResolveRolesLeadsAndManagersWithoutRawIDs() throws {
        let copy = try AtumCopy()
        let snapshot = Self.loadedSnapshot(viewerRole: .admin)
        let directory = try XCTUnwrap(surface(snapshot, roster: Self.roster(),
                                              channels: [Self.designChannel: "#design", Self.opsChannel: "#ops"])
            .directory)
        XCTAssertTrue(directory.viewerCanEditDescriptions)
        XCTAssertEqual(directory.viewerRole, .admin)
        // Viewer first, then owner, admin, member; by name within a role.
        XCTAssertEqual(directory.rows.map(\.id), [Self.refA, Self.refC, Self.refB, Self.refD])
        let viewer = try XCTUnwrap(directory.row(memberRef: Self.refA))
        XCTAssertTrue(viewer.isSelf)
        XCTAssertEqual(viewer.role, .admin)
        XCTAssertEqual(viewer.reportsToName, "Chi Owner")
        XCTAssertEqual(try copy.text(CompanyPeopleRolesCopyKey.reportsToLine.exportKey, locale: "en",
                                     arguments: [.text(try XCTUnwrap(viewer.reportsToName))]),
                       "Reports to Chi Owner")
        let owner = try XCTUnwrap(directory.row(memberRef: Self.refC))
        XCTAssertEqual(owner.role, .owner)
        XCTAssertEqual(owner.leadChannelNames, ["#design", "#ops"])
        XCTAssertEqual(owner.leadChannelCount, 3) // one channel the viewer cannot read
        XCTAssertEqual(owner.leadSummaryKind, .channels(3))
        let member = try XCTUnwrap(directory.row(memberRef: Self.refB))
        XCTAssertEqual(member.title, "Head of Design")
        XCTAssertEqual(member.leadSummaryKind, .namedChannel("#design"))
        // Not on the roster: the unnamed word, never the memberRef.
        let unlisted = try XCTUnwrap(directory.row(memberRef: Self.refD))
        XCTAssertEqual(unlisted.name, "Someone")
        // A manager in no list: no line at all.
        XCTAssertNil(unlisted.reportsToName)
        // A single unreadable lead channel: the count line, not an ID.
        XCTAssertEqual(unlisted.leadSummaryKind, .oneChannel)

        let rawIDs = [Self.refA, Self.refB, Self.refC, Self.refD, Self.refGone, Self.designChannel.rawValue,
                      Self.opsChannel.rawValue, Self.hiddenChannel.rawValue]
        for row in directory.rows {
            let leadText: String
            switch row.leadSummaryKind {
            case nil: leadText = ""
            case let .namedChannel(name):
                leadText = try copy.text(CompanyPeopleRolesCopyKey.leadsChannel.exportKey, locale: "en", arguments: [.text(name)])
            case .oneChannel:
                leadText = try copy.text(CompanyPeopleRolesCopyKey.leadsChannelsCountOne.exportKey, locale: "en")
            case let .channels(count):
                leadText = try copy.text(CompanyPeopleRolesCopyKey.leadsChannelsCount.exportKey, locale: "en",
                                         arguments: [.number(Int64(count))])
            }
            let reportsText = try row.reportsToName.map {
                try copy.text(CompanyPeopleRolesCopyKey.reportsToLine.exportKey, locale: "en", arguments: [.text($0)])
            } ?? ""
            let drawn = [row.name, row.title ?? "", reportsText, leadText] + row.leadChannelNames
            for text in drawn {
                for raw in rawIDs { XCTAssertFalse(text.contains(raw), "\(text) leaks \(raw)") }
            }
        }
        XCTAssertEqual(directory.managerCandidates(for: Self.refB).map(\.id).contains(Self.refB), false)
    }

    func testRoleBadgesAreDistinctAndReadOnly() throws {
        let copy = try AtumCopy()
        XCTAssertEqual(CompanyPersonRole.owner.copyKey, .roleOwner)
        XCTAssertEqual(CompanyPersonRole.admin.copyKey, .roleAdmin)
        XCTAssertEqual(CompanyPersonRole.member.copyKey, .roleMember)
        let words = Set(try Self.locales.flatMap { locale in
            try [CompanyPersonRole.owner, .admin, .member].map {
                locale + (try copy.text($0.copyKey.exportKey, locale: locale))
            }
        })
        XCTAssertEqual(words.count, 15)
    }

    func testSearchFilterAndPhases() throws {
        let copy = try AtumCopy()
        let directory = try XCTUnwrap(surface(Self.loadedSnapshot(viewerRole: .admin), roster: Self.roster(),
                                              channels: [Self.designChannel: "#design"]).directory)
        let roleWord: (CompanyPersonRole) -> String = { (try? copy.text($0.copyKey.exportKey, locale: "en")) ?? "" }
        let all = directory.rows
        XCTAssertEqual(CompanyPeopleRolesProjection.filter(all, query: "", filter: .admins, roleWord: roleWord)
            .map(\.id), [Self.refA, Self.refC])
        XCTAssertEqual(CompanyPeopleRolesProjection.filter(all, query: "", filter: .channelLeads, roleWord: roleWord)
            .map(\.id), [Self.refC, Self.refB, Self.refD])
        XCTAssertEqual(CompanyPeopleRolesProjection.filter(all, query: "head of", filter: .all, roleWord: roleWord)
            .map(\.id), [Self.refB])
        XCTAssertEqual(CompanyPeopleRolesProjection.filter(all, query: "OWNER", filter: .all, roleWord: roleWord)
            .map(\.id), [Self.refC])
        XCTAssertEqual(CompanyPeopleRolesProjection.filter(all, query: "@bao", filter: .all, roleWord: roleWord)
            .map(\.id), [Self.refB])
        XCTAssertEqual(CompanyPeopleRolesProjection.filter(all, query: "chí", filter: .all, roleWord: roleWord)
            .map(\.id), [Self.refC])
        XCTAssertEqual(CompanyPeopleRolesProjection.listPhase(total: 0, shown: 0, query: "", filter: .all), .empty)
        XCTAssertEqual(CompanyPeopleRolesProjection.listPhase(total: 3, shown: 0, query: "x", filter: .all),
                       .searchEmpty)
        XCTAssertEqual(CompanyPeopleRolesProjection.listPhase(total: 3, shown: 0, query: " ", filter: .admins),
                       .filterEmpty)
        XCTAssertEqual(CompanyPeopleRolesProjection.listPhase(total: 3, shown: 2, query: "", filter: .all), .list)
    }

    // MARK: - Editor session

    func testSessionOnlyForOwnerOrAdminOverCompleteSnapshot() throws {
        let entry = try Self.entry(Self.refB, role: .member, title: "Designer", reportsTo: Self.refC, revision: 3)
        XCTAssertNil(CompanyMemberDescriptionEditSession(companyID: Self.companyID, entry: entry,
                                                         viewerCanEditDescriptions: false, hasCompleteSnapshot: true))
        XCTAssertNil(CompanyMemberDescriptionEditSession(companyID: Self.companyID, entry: entry,
                                                         viewerCanEditDescriptions: true, hasCompleteSnapshot: false))
        XCTAssertNil(CompanyMemberDescriptionEditSession(companyID: Self.companyID, entry: nil,
                                                         viewerCanEditDescriptions: true, hasCompleteSnapshot: true))
        let session = try XCTUnwrap(CompanyMemberDescriptionEditSession(
            companyID: Self.companyID, entry: entry, viewerCanEditDescriptions: true, hasCompleteSnapshot: true))
        XCTAssertEqual(session.baseRevision, 3)
        XCTAssertEqual(session.draftTitle, "Designer")
        XCTAssertEqual(session.draftReportsTo, Self.refC)
        XCTAssertFalse(session.hasChanges)

        let store = CompanyPeopleRolesStore()
        XCTAssertNil(CompanyMemberDescriptionEditSession(store: store, memberRef: Self.refB))
    }

    func testSessionTriStateDiffAndValidation() throws {
        var session = try Self.session(title: "Designer", reportsTo: Self.refC)
        XCTAssertEqual(session.plan(), .failure(.noChanges))

        // Whitespace-only edits are no change.
        session.draftTitle = "  Designer  "
        XCTAssertFalse(session.hasChanges)
        XCTAssertEqual(session.plan(), .failure(.noChanges))

        // Set title, manager untouched.
        session.draftTitle = "Lead  Designer"
        XCTAssertTrue(session.hasChanges)
        XCTAssertEqual(session.plan(), .success(CompanyMemberDescriptionPlan(
            expectedRevision: 3, title: .set("Lead Designer"), reportsTo: .unchanged)))

        // Blank clears; manager removed.
        session.draftTitle = "   "
        session.chooseManager(nil)
        XCTAssertEqual(session.plan(), .success(CompanyMemberDescriptionPlan(
            expectedRevision: 3, title: .clear, reportsTo: .clear)))

        // Self-reporting refused, draft untouched.
        session.chooseManager(Self.refB)
        XCTAssertEqual(session.notice, .selfReporting)
        XCTAssertNil(session.draftReportsTo)
        session.draftReportsTo = Self.refB
        XCTAssertEqual(session.plan(), .failure(.selfReporting))
        session.chooseManager(Self.refA)
        XCTAssertNil(session.notice)

        // Title validation: newline / control / bidi, and the 160-scalar cap.
        session.draftTitle = "Line\nbreak"
        XCTAssertEqual(session.plan(), .failure(.invalidCharacters))
        XCTAssertEqual(CompanyPeopleRolesNotice.invalidCharacters.field, .title)
        session.draftTitle = "Evil\u{202E}title"
        XCTAssertEqual(session.plan(), .failure(.invalidCharacters))
        session.draftTitle = String(repeating: "x", count: 161)
        XCTAssertEqual(session.plan(), .failure(.titleTooLong))
        XCTAssertTrue(session.showsTitleCount)
        XCTAssertEqual(session.titleScalarCount, 161)
        session.draftTitle = String(repeating: "é", count: 160)
        XCTAssertEqual(session.titleScalarCount, 160)
        if case .failure = session.plan() { XCTFail("160 scalars is allowed") }
        session.draftTitle = "Short"
        XCTAssertFalse(session.showsTitleCount)
        session.clearTitle()
        XCTAssertEqual(session.draftTitle, "")
    }

    func testConflictKeepsDraftThenKeepMyChangesRebases() async throws {
        let (store, api) = try await Self.loadedStore(viewerRole: .owner)
        var session = try XCTUnwrap(CompanyMemberDescriptionEditSession(store: store, memberRef: Self.refB))
        XCTAssertEqual(session.baseRevision, 3)
        session.draftTitle = "Principal Designer" // changed
        // reportsTo untouched (refC)

        let latest = try CompanyMemberDescription(memberRef: Self.refB, title: "Staff Designer",
                                                  reportsTo: Self.refA, descriptionRevision: 5)
        var sent: [CompanyMemberDescriptionPatchRequest] = []
        api.onPatch = { _, _, request in
            sent.append(request)
            throw CompanyPeopleRolesWireError.conflict(CompanyMemberDescriptionConflict(current: latest))
        }
        let outcome = await CompanyPeopleRolesEditing.save(&session, store: store, isCurrent: { true })
        XCTAssertEqual(outcome, .kept)
        XCTAssertEqual(sent.last?.expectedRevision, 3)
        XCTAssertEqual(sent.last?.title, .set("Principal Designer"))
        XCTAssertEqual(sent.last?.reportsTo, .unchanged)
        // Draft preserved; the latest is held for comparison.
        XCTAssertEqual(session.draftTitle, "Principal Designer")
        XCTAssertEqual(session.draftReportsTo, Self.refC)
        XCTAssertEqual(session.conflict, latest)
        XCTAssertEqual(session.notice, .conflictUpdated)
        XCTAssertTrue(session.notice?.isInformational ?? false)
        XCTAssertFalse(session.isSaving)
        // The store adopted the server's latest.
        XCTAssertEqual(store.person(memberRef: Self.refB)?.descriptionRevision, 5)

        session.keepMyChangesRebasingOnConflict()
        XCTAssertNil(session.conflict)
        XCTAssertNil(session.notice)
        XCTAssertEqual(session.baseRevision, 5)
        XCTAssertEqual(session.draftTitle, "Principal Designer") // mine
        XCTAssertEqual(session.draftReportsTo, Self.refA) // untouched → latest

        api.onPatch = { companyID, memberRef, request in
            sent.append(request)
            return CompanyMemberDescriptionPatchResponse(
                companyId: companyID,
                description: try CompanyMemberDescription(memberRef: memberRef, title: "Principal Designer",
                                                          reportsTo: Self.refA, descriptionRevision: 6))
        }
        let retry = await CompanyPeopleRolesEditing.save(&session, store: store, isCurrent: { true })
        guard case let .saved(saved) = retry else { return XCTFail("expected saved, got \(retry)") }
        XCTAssertEqual(saved.descriptionRevision, 6)
        XCTAssertEqual(sent.last?.expectedRevision, 5)
        XCTAssertEqual(sent.last?.title, .set("Principal Designer"))
        XCTAssertEqual(sent.last?.reportsTo, .unchanged) // never overwrites the other device's manager
        XCTAssertEqual(store.person(memberRef: Self.refB)?.title, "Principal Designer")
    }

    func testConflictUseLatestServerValues() throws {
        var session = try Self.session(title: "Designer", reportsTo: Self.refC)
        session.draftTitle = "Mine"
        let latest = try CompanyMemberDescription(memberRef: Self.refB, title: nil, reportsTo: nil,
                                                  descriptionRevision: 9)
        session.apply(failure: .conflict(CompanyMemberDescriptionConflict(current: latest)), setManager: false)
        XCTAssertEqual(session.draftTitle, "Mine")
        XCTAssertTrue(session.isInConflict)
        session.useLatestServerValues()
        XCTAssertEqual(session.baseRevision, 9)
        XCTAssertEqual(session.draftTitle, "")
        XCTAssertNil(session.draftReportsTo)
        XCTAssertFalse(session.hasChanges)
        XCTAssertFalse(session.isInConflict)
        XCTAssertNil(session.notice)
    }

    func testSaveFailuresKeepDraftWithLockedCopy() throws {
        let cases: [(CompanyPeopleRolesFailure, Bool, CompanyPeopleRolesNotice?)] = [
            (.denied, false, .denied),
            (.notFound, false, .memberNotFound),
            (.rateLimited(retryAfterSeconds: 3), false, .rateLimited),
            (.unavailable, false, .unavailable),
            (.transportUnavailable, false, .unavailable),
            (.unauthenticated, false, .reauth),
            (.invalid, true, .invalidManager),
            (.invalid, false, .saveFailed),
            (.invalidResponse, false, .saveFailed),
            (.tooLarge, false, .saveFailed),
        ]
        for (failure, setManager, expected) in cases {
            var session = try Self.session(title: "Designer", reportsTo: Self.refC)
            session.draftTitle = "Draft I typed"
            session.draftReportsTo = Self.refA
            session.apply(failure: failure, setManager: setManager)
            XCTAssertEqual(session.notice, expected, "\(failure)")
            XCTAssertEqual(session.draftTitle, "Draft I typed", "\(failure)")
            XCTAssertEqual(session.draftReportsTo, Self.refA, "\(failure)")
            XCTAssertNil(session.conflict)
        }
        XCTAssertEqual(CompanyPeopleRolesNotice.saveNotice(.cancelled, setManager: false), .unavailable)
        XCTAssertEqual(CompanyPeopleRolesNotice.saveNotice(.unbound, setManager: false), .unavailable)
        XCTAssertEqual(CompanyPeopleRolesNotice.selfReporting.copyKey, .errorSelfReporting)
        XCTAssertEqual(CompanyPeopleRolesNotice.invalidManager.field, .reportsTo)
    }

    func testDemotedSaveKeepsDraftAndStoreFailure() async throws {
        let (store, api) = try await Self.loadedStore(viewerRole: .admin)
        var session = try XCTUnwrap(CompanyMemberDescriptionEditSession(store: store, memberRef: Self.refB))
        session.draftTitle = "New"
        api.onPatch = { _, _, _ in throw CompanyPeopleRolesWireError.denied }
        let outcome = await CompanyPeopleRolesEditing.save(&session, store: store, isCurrent: { true })
        XCTAssertEqual(outcome, .kept)
        XCTAssertEqual(session.notice, .denied)
        XCTAssertEqual(session.draftTitle, "New")
    }

    func testValidationStopsBeforeSending() async throws {
        let (store, api) = try await Self.loadedStore(viewerRole: .owner)
        var session = try XCTUnwrap(CompanyMemberDescriptionEditSession(store: store, memberRef: Self.refB))
        var calls = 0
        api.onPatch = { _, _, _ in calls += 1; throw CompanyPeopleRolesWireError.unavailable }
        let first = await CompanyPeopleRolesEditing.save(&session, store: store, isCurrent: { true })
        XCTAssertEqual(first, .kept)
        XCTAssertEqual(session.notice, .noChanges)
        session.draftTitle = "bad\u{0007}"
        let second = await CompanyPeopleRolesEditing.save(&session, store: store, isCurrent: { true })
        XCTAssertEqual(second, .kept)
        XCTAssertEqual(session.notice, .invalidCharacters)
        XCTAssertEqual(calls, 0)
    }

    // MARK: - Scope fencing

    func testScopeFence() {
        let scope = CompanyPeopleRolesScope(accountGeneration: 4, companyID: Self.companyID)
        XCTAssertTrue(scope.isCurrent(accountGeneration: 4, activeCompanyID: Self.companyID.rawValue,
                                      storeCompanyID: Self.companyID))
        XCTAssertFalse(scope.isCurrent(accountGeneration: 5, activeCompanyID: Self.companyID.rawValue,
                                       storeCompanyID: Self.companyID))
        XCTAssertFalse(scope.isCurrent(accountGeneration: 4, activeCompanyID: Self.otherCompanyID.rawValue,
                                       storeCompanyID: Self.companyID))
        XCTAssertFalse(scope.isCurrent(accountGeneration: 4, activeCompanyID: nil, storeCompanyID: Self.companyID))
        XCTAssertFalse(scope.isCurrent(accountGeneration: 4, activeCompanyID: Self.companyID.rawValue,
                                       storeCompanyID: nil))
    }

    func testSaveRetiredByScopeChangeLeavesSessionUntouched() async throws {
        let (store, api) = try await Self.loadedStore(viewerRole: .owner)
        var session = try XCTUnwrap(CompanyMemberDescriptionEditSession(store: store, memberRef: Self.refB))
        session.draftTitle = "Typed"
        var current = true
        api.onPatch = { _, _, _ in
            current = false
            throw CompanyPeopleRolesWireError.unavailable
        }
        let outcome = await CompanyPeopleRolesEditing.save(&session, store: store, isCurrent: { current })
        XCTAssertEqual(outcome, .retired)
        XCTAssertNil(session.notice)

        // A save asked after the company changed never sends.
        var calls = 0
        api.onPatch = { _, _, _ in calls += 1; throw CompanyPeopleRolesWireError.unavailable }
        store.selectCompany(Self.otherCompanyID)
        let late = await CompanyPeopleRolesEditing.save(&session, store: store, isCurrent: { true })
        XCTAssertEqual(late, .retired)
        XCTAssertEqual(calls, 0)
        // And the store's own data for the old company is gone.
        XCTAssertEqual(surface(CompanyPeopleRolesStoreSnapshot(store: store), roster: Self.roster()),
                       .fallbackToLegacy)
    }

    func testAccountSwitchWipesSurface() async throws {
        let (store, _) = try await Self.loadedStore(viewerRole: .owner)
        XCTAssertNotNil(surface(CompanyPeopleRolesStoreSnapshot(store: store), roster: Self.roster()).directory)
        store.bind(owner: "@other:atum.example")
        XCTAssertEqual(surface(CompanyPeopleRolesStoreSnapshot(store: store), roster: Self.roster()),
                       .fallbackToLegacy)
        XCTAssertNil(CompanyMemberDescriptionEditSession(store: store, memberRef: Self.refB))
    }

    // MARK: - Sol R1: new locked copy (P1 #5, P2)

    func testNewLockedKeysVerbatim() throws {
        let copy = try AtumCopy()
        typealias Key = CompanyPeopleRolesCopyKey
        XCTAssertEqual(Key.deniedTitle.exportKey, "src.matrix.company-people-roles.copy.copies.deniedTitle")
        let expected: [(Key, [String])] = [
            (.deniedTitle, ["You don’t have access to this Team Space", "Bạn không có quyền truy cập Không gian nhóm này",
                            "このチームスペースにアクセスできません", "你无权访问此团队空间", "你無權存取此團隊空間"]),
            (.deniedBody, ["Ask a Team Space owner or admin if you think this is a mistake.",
                           "Hãy hỏi chủ sở hữu hoặc quản trị viên Không gian nhóm nếu bạn nghĩ đây là nhầm lẫn.",
                           "誤りと思われる場合は、チームスペースのオーナーまたは管理者に確認してください。",
                           "如果你认为这是误操作，请联系团队空间所有者或管理员。",
                           "如果你認為這是誤操作，請聯絡團隊空間擁有者或管理員。"]),
            (.conflictKeepMyChangesAction, ["Keep my changes", "Giữ thay đổi của tôi", "自分の変更を残す",
                                            "保留我的更改", "保留我的變更"]),
            (.conflictUseLatestAction, ["Use latest", "Dùng bản mới nhất", "最新を使う", "使用最新内容", "使用最新內容"]),
        ]
        for (key, values) in expected {
            for (locale, value) in zip(Self.locales, values) {
                XCTAssertEqual(try copy.text(key.exportKey, locale: locale), value, "\(locale).\(key)")
            }
        }
    }

    func testConflictChoicesUseLockedActionCopy() throws {
        let copy = try AtumCopy()
        XCTAssertEqual(CompanyMemberDescriptionConflictChoice.keepMyChanges.copyKey, .conflictKeepMyChangesAction)
        XCTAssertEqual(CompanyMemberDescriptionConflictChoice.useLatest.copyKey, .conflictUseLatestAction)
        XCTAssertEqual(try copy.text(CompanyMemberDescriptionConflictChoice.keepMyChanges.copyKey.exportKey,
                                     locale: "en"), "Keep my changes")
        XCTAssertEqual(try copy.text(CompanyMemberDescriptionConflictChoice.useLatest.copyKey.exportKey,
                                     locale: "en"), "Use latest")
        let latest = try CompanyMemberDescription(memberRef: Self.refB, title: "Latest", reportsTo: Self.refA,
                                                  descriptionRevision: 7)
        var mine = try Self.session(title: "Designer", reportsTo: Self.refC)
        mine.draftTitle = "Mine"
        mine.apply(failure: .conflict(CompanyMemberDescriptionConflict(current: latest)), setManager: false)
        var theirs = mine
        mine.resolveConflict(.keepMyChanges)
        XCTAssertEqual(mine.draftTitle, "Mine")
        XCTAssertEqual(mine.draftReportsTo, Self.refA)
        XCTAssertEqual(mine.baseRevision, 7)
        theirs.resolveConflict(.useLatest)
        XCTAssertEqual(theirs.draftTitle, "Latest")
        XCTAssertFalse(theirs.hasChanges)
    }

    func testDeniedSurfaceUsesDeniedCopyAndFailedUsesLoadFailed() {
        XCTAssertEqual(CompanyPeopleRolesSurface.denied.stateCopy?.title, .deniedTitle)
        XCTAssertEqual(CompanyPeopleRolesSurface.denied.stateCopy?.body, .deniedBody)
        XCTAssertEqual(CompanyPeopleRolesSurface.failed(.unavailable).stateCopy?.title, .loadFailedTitle)
        XCTAssertEqual(CompanyPeopleRolesSurface.failed(.unavailable).stateCopy?.body, .loadFailedBody)
        XCTAssertEqual(CompanyPeopleRolesSurface.failed(.reauth).stateCopy?.body, .errorReauth)
        XCTAssertNil(CompanyPeopleRolesSurface.fallbackToLegacy.stateCopy)
    }

    // MARK: - Sol R1 P1 #1: a 403 read hides the cached roster

    func testMembershipDenialHidesCachedRosterForThatCompanyOnly() async throws {
        let api = PresentationMockPeopleRolesAPI()
        api.onRead = { _ in throw CompanyPeopleRolesWireError.denied }
        let store = CompanyPeopleRolesStore()
        store.bind(owner: "@viewer:atum.example", api: api)
        store.selectCompany(Self.companyID)
        await store.refresh()
        let snapshot = CompanyPeopleRolesStoreSnapshot(store: store)
        XCTAssertTrue(CompanyPeopleRolesProjection.isMembershipDenied(store: snapshot,
                                                                      companyID: Self.companyID.rawValue))
        XCTAssertFalse(CompanyPeopleRolesProjection.isMembershipDenied(store: snapshot,
                                                                       companyID: Self.otherCompanyID.rawValue))
        // The first frame with the store already bound draws `.denied`, never the legacy roster.
        XCTAssertEqual(surface(snapshot, roster: Self.roster()), .denied)
        // A transient failure is not a denial.
        api.onRead = { _ in throw CompanyPeopleRolesWireError.unavailable }
        store.selectCompany(Self.otherCompanyID)
        store.selectCompany(Self.companyID)
        await store.refresh()
        XCTAssertFalse(CompanyPeopleRolesProjection.isMembershipDenied(
            store: CompanyPeopleRolesStoreSnapshot(store: store), companyID: Self.companyID.rawValue))
    }

    // MARK: - Sol R1 P1 #2: the app's fence at dispatch and adoption

    func testLiveCompanyExcludesLeavingAndDepartedCompanies() {
        let id = Self.companyID.rawValue
        XCTAssertEqual(CompanyPeopleRolesScope.liveCompanyID(activeCompanyID: id, leaving: [], departed: []), id)
        XCTAssertNil(CompanyPeopleRolesScope.liveCompanyID(activeCompanyID: id, leaving: [id], departed: []))
        XCTAssertNil(CompanyPeopleRolesScope.liveCompanyID(activeCompanyID: id, leaving: [], departed: [id]))
        XCTAssertNil(CompanyPeopleRolesScope.liveCompanyID(activeCompanyID: nil, leaving: [], departed: []))
        XCTAssertEqual(CompanyPeopleRolesScope.liveCompanyID(activeCompanyID: id, leaving: ["x"], departed: ["y"]), id)
    }

    func testExternalFenceBlocksReadDispatchForStaleOrLeavingCompany() async throws {
        let api = PresentationMockPeopleRolesAPI()
        var reads = 0
        api.onRead = { companyID in
            reads += 1
            return try Self.response(companyID: companyID)
        }
        let store = CompanyPeopleRolesStore()
        var appCompany: NativeID? = Self.otherCompanyID // routing already moved on
        store.externalScopeCheck = { _, companyID in appCompany == companyID }
        store.bind(owner: "@viewer:atum.example", api: api)
        store.selectCompany(Self.companyID)
        await store.refresh()
        XCTAssertEqual(reads, 0)
        XCTAssertNotEqual(store.state, .loading)
        XCTAssertFalse(store.hasConfirmedAvailability)
        // Leaving (the app reports no live company): still nothing goes out.
        appCompany = nil
        await store.refresh()
        XCTAssertEqual(reads, 0)
        // Current again: the read goes out.
        appCompany = Self.companyID
        await store.refresh()
        XCTAssertEqual(reads, 1)
        XCTAssertTrue(store.hasCompleteSnapshot)
    }

    func testExternalFenceDropsReadAnswerAfterCompanyMovesMidFlight() async throws {
        let api = PresentationMockPeopleRolesAPI()
        var appCompany: NativeID? = Self.companyID
        api.onRead = { companyID in
            appCompany = Self.otherCompanyID // routing switched company while the read was in flight
            return try Self.response(companyID: companyID)
        }
        let store = CompanyPeopleRolesStore()
        store.externalScopeCheck = { _, companyID in appCompany == companyID }
        store.bind(owner: "@viewer:atum.example", api: api)
        store.selectCompany(Self.companyID)
        await store.refresh()
        XCTAssertFalse(store.hasCompleteSnapshot)
        XCTAssertTrue(store.people.isEmpty)
        XCTAssertNotEqual(store.state, .loading) // never stuck loading
    }

    func testExternalFenceBlocksPatchDispatchAndAdoption() async throws {
        let (store, api) = try await Self.loadedStore(viewerRole: .owner)
        var appCompany: NativeID? = Self.companyID
        store.externalScopeCheck = { _, companyID in appCompany == companyID }
        var patches = 0
        api.onPatch = { companyID, memberRef, _ in
            patches += 1
            appCompany = nil // a leave started while the save was in flight
            return CompanyMemberDescriptionPatchResponse(
                companyId: companyID,
                description: try CompanyMemberDescription(memberRef: memberRef, title: "Late", reportsTo: nil,
                                                          descriptionRevision: 9))
        }
        do {
            _ = try await store.updateDescription(memberRef: Self.refB, title: .set("Late"))
            XCTFail("a save landing after the company was left must not be adopted")
        } catch {
            XCTAssertEqual(error as? CompanyPeopleRolesFailure, .cancelled)
        }
        XCTAssertEqual(patches, 1)
        XCTAssertEqual(store.person(memberRef: Self.refB)?.title, "Designer")
        // Before dispatch: nothing goes out at all.
        do {
            _ = try await store.updateDescription(memberRef: Self.refB, title: .set("Never"))
            XCTFail("expected cancelled")
        } catch {
            XCTAssertEqual(error as? CompanyPeopleRolesFailure, .cancelled)
        }
        XCTAssertEqual(patches, 1)
    }

    // MARK: - Sol R1 P1 #3: a 403 save revokes editing and re-reads the role

    func testPatchDenialRevokesEditingKeepsDraftAndRereadsRole() async throws {
        let (store, api) = try await Self.loadedStore(viewerRole: .admin)
        var reads = 0
        api.onRead = { companyID in
            reads += 1
            return try Self.response(companyID: companyID, viewerRole: .member)
        }
        var session = try XCTUnwrap(CompanyMemberDescriptionEditSession(store: store, memberRef: Self.refB))
        session.draftTitle = "Typed before demotion"
        api.onPatch = { _, _, _ in throw CompanyPeopleRolesWireError.denied }
        let outcome = await CompanyPeopleRolesEditing.save(&session, store: store, isCurrent: { true })
        XCTAssertEqual(outcome, .kept)
        // Editing is off at once, before the re-read lands.
        XCTAssertTrue(store.writePermissionRevoked)
        XCTAssertFalse(store.viewerCanEditDescriptions)
        XCTAssertFalse(CompanyPeopleRolesStoreSnapshot(store: store).viewerCanEditDescriptions)
        XCTAssertEqual(surface(CompanyPeopleRolesStoreSnapshot(store: store), roster: Self.roster())
            .directory?.viewerCanEditDescriptions, false) // the person sheet hides Edit
        XCTAssertFalse(session.canSave(viewerCanEditDescriptions: store.viewerCanEditDescriptions, isSaving: false))
        XCTAssertNil(CompanyMemberDescriptionEditSession(store: store, memberRef: Self.refB)) // no Edit on reopen
        // The draft stays.
        XCTAssertEqual(session.draftTitle, "Typed before demotion")
        XCTAssertEqual(session.notice, .denied)
        // The role is re-read.
        await Self.waitUntil { reads == 1 }
        await Self.waitUntil { store.viewer?.role == .member }
        XCTAssertEqual(store.viewer?.role, .member)
        XCTAssertFalse(store.writePermissionRevoked)
        XCTAssertFalse(store.viewerCanEditDescriptions)
    }

    func testPatchDenialThenReadDenialDeniesRoster() async throws {
        let (store, api) = try await Self.loadedStore(viewerRole: .owner)
        api.onRead = { _ in throw CompanyPeopleRolesWireError.denied }
        api.onPatch = { _, _, _ in throw CompanyPeopleRolesWireError.denied }
        var session = try XCTUnwrap(CompanyMemberDescriptionEditSession(store: store, memberRef: Self.refB))
        session.draftTitle = "x"
        _ = await CompanyPeopleRolesEditing.save(&session, store: store, isCurrent: { true })
        await Self.waitUntil { store.state == .failed(.denied) }
        XCTAssertEqual(surface(CompanyPeopleRolesStoreSnapshot(store: store), roster: Self.roster()), .denied)
        XCTAssertEqual(session.draftTitle, "x")
    }

    func testPatchDenialClearedByAuthoritativeAdminReread() async throws {
        let (store, api) = try await Self.loadedStore(viewerRole: .admin)
        api.onPatch = { _, _, _ in throw CompanyPeopleRolesWireError.denied }
        api.onRead = { companyID in try Self.response(companyID: companyID, viewerRole: .admin) }
        _ = try? await store.updateDescription(memberRef: Self.refB, title: .set("x"))
        XCTAssertFalse(store.viewerCanEditDescriptions)
        await Self.waitUntil { !store.writePermissionRevoked }
        XCTAssertTrue(store.viewerCanEditDescriptions)
    }

    // MARK: - Sol R1 P1 #4: a same-scope client swap keeps the draft

    func testSameScopeClientSwapKeepsDraftAndEditor() async throws {
        let (store, api) = try await Self.loadedStore(viewerRole: .owner)
        let replacement = PresentationMockPeopleRolesAPI()
        var session = try XCTUnwrap(CompanyMemberDescriptionEditSession(store: store, memberRef: Self.refB))
        session.draftTitle = "Keep me"
        api.onPatch = { companyID, memberRef, _ in
            store.setAPI(replacement) // sign-in renewal swaps the client mid-save
            return CompanyMemberDescriptionPatchResponse(
                companyId: companyID,
                description: try CompanyMemberDescription(memberRef: memberRef, title: "Keep me", reportsTo: Self.refC,
                                                          descriptionRevision: 4))
        }
        let outcome = await CompanyPeopleRolesEditing.save(&session, store: store, isCurrent: { true })
        XCTAssertEqual(outcome, .kept)
        XCTAssertEqual(session.notice, .unavailable)
        XCTAssertEqual(session.draftTitle, "Keep me")
        XCTAssertFalse(session.isSaving)

        // Retry on the new client succeeds.
        replacement.onPatch = { companyID, memberRef, request in
            XCTAssertEqual(request.title, .set("Keep me"))
            return CompanyMemberDescriptionPatchResponse(
                companyId: companyID,
                description: try CompanyMemberDescription(memberRef: memberRef, title: "Keep me", reportsTo: Self.refC,
                                                          descriptionRevision: 4))
        }
        let retry = await CompanyPeopleRolesEditing.save(&session, store: store, isCurrent: { true })
        guard case .saved = retry else { return XCTFail("expected saved, got \(retry)") }
    }

    func testSameScopeUnboundClientKeepsDraftAndConflict() async throws {
        let (store, _) = try await Self.loadedStore(viewerRole: .owner)
        var session = try XCTUnwrap(CompanyMemberDescriptionEditSession(store: store, memberRef: Self.refB))
        session.draftTitle = "Draft"
        let latest = try CompanyMemberDescription(memberRef: Self.refB, title: "Other device", reportsTo: nil,
                                                  descriptionRevision: 8)
        session.apply(failure: .conflict(CompanyMemberDescriptionConflict(current: latest)), setManager: false)
        store.setAPI(nil) // signed-in client gone for a moment, same account and company
        let outcome = await CompanyPeopleRolesEditing.save(&session, store: store, isCurrent: { true })
        XCTAssertEqual(outcome, .kept)
        XCTAssertEqual(session.notice, .unavailable)
        XCTAssertEqual(session.draftTitle, "Draft")
        XCTAssertEqual(session.conflict, latest) // still on screen to choose from
    }

    func testCanSave() throws {
        var session = try Self.session(title: "Designer", reportsTo: Self.refC)
        XCTAssertFalse(session.canSave(viewerCanEditDescriptions: true, isSaving: false))
        session.draftTitle = "Changed"
        XCTAssertTrue(session.canSave(viewerCanEditDescriptions: true, isSaving: false))
        XCTAssertFalse(session.canSave(viewerCanEditDescriptions: true, isSaving: true))
        XCTAssertFalse(session.canSave(viewerCanEditDescriptions: false, isSaving: false))
    }

    // MARK: - Sol R2 regression tests (R1 #1 retry, R1 #3 in-flight GET, R1 #4 conflict keep-mine cancel)

    func testRetryAfterGet403KeepsRosterGateClosedThroughLoadingAndTransientFailure() async throws {
        let (store, api) = try await Self.loadedStore(viewerRole: .admin)
        api.onRead = { _ in throw CompanyPeopleRolesWireError.denied }
        await store.refresh()
        XCTAssertTrue(store.membershipDenied)
        XCTAssertTrue(CompanyPeopleRolesProjection.isMembershipDenied(
            store: CompanyPeopleRolesStoreSnapshot(store: store), companyID: Self.companyID.rawValue))
        XCTAssertEqual(surface(CompanyPeopleRolesStoreSnapshot(store: store), roster: Self.roster()), .denied)

        // Overview reopening triggers a refresh: during `.loading` AND after a transient `503`,
        // the roster gate and surface MUST stay denied (never revealing cached faces or legacy roster).
        var releaseRetry: CheckedContinuation<CompanyPeopleRolesResponse, any Error>?
        api.onRead = { _ in
            try await withCheckedThrowingContinuation { releaseRetry = $0 }
        }
        let retryTask = Task { await store.refresh() }
        await Self.waitUntil { releaseRetry != nil }
        XCTAssertEqual(store.state, .loading)
        XCTAssertTrue(store.membershipDenied)
        XCTAssertTrue(CompanyPeopleRolesProjection.isMembershipDenied(
            store: CompanyPeopleRolesStoreSnapshot(store: store), companyID: Self.companyID.rawValue))
        XCTAssertEqual(surface(CompanyPeopleRolesStoreSnapshot(store: store), roster: Self.roster()), .denied)

        releaseRetry?.resume(throwing: CompanyPeopleRolesWireError.unavailable)
        await retryTask.value
        XCTAssertEqual(store.state, .failed(.unavailable))
        XCTAssertTrue(store.membershipDenied)
        XCTAssertTrue(CompanyPeopleRolesProjection.isMembershipDenied(
            store: CompanyPeopleRolesStoreSnapshot(store: store), companyID: Self.companyID.rawValue))
        XCTAssertEqual(surface(CompanyPeopleRolesStoreSnapshot(store: store), roster: Self.roster()), .denied)

        // Only a fresh authoritative `200` clears membershipDenied and restores the directory.
        let restored = try Self.response(companyID: Self.companyID, viewerRole: .member)
        api.onRead = { _ in restored }
        await store.refresh()
        XCTAssertFalse(store.membershipDenied)
        XCTAssertFalse(CompanyPeopleRolesProjection.isMembershipDenied(
            store: CompanyPeopleRolesStoreSnapshot(store: store), companyID: Self.companyID.rawValue))
        guard case .directory = surface(CompanyPeopleRolesStoreSnapshot(store: store), roster: Self.roster()) else {
            return XCTFail("Expected directory after fresh 200")
        }
    }

    func testInFlightPreDemotionGetCannotRestoreEditingAfterPatch403() async throws {
        let (store, api) = try await Self.loadedStore(viewerRole: .admin)
        XCTAssertTrue(store.viewerCanEditDescriptions)

        // Start a pre-demotion GET that is still in flight when PATCH 403 arrives.
        var readCount = 0
        var releaseStaleAdminRead: CheckedContinuation<CompanyPeopleRolesResponse, any Error>?
        var releasePostDenialRead: CheckedContinuation<CompanyPeopleRolesResponse, any Error>?
        api.onRead = { _ in
            readCount += 1
            if readCount == 1 {
                return try await withCheckedThrowingContinuation { releaseStaleAdminRead = $0 }
            }
            return try await withCheckedThrowingContinuation { releasePostDenialRead = $0 }
        }
        let staleReadTask = Task { await store.refresh() }
        await Self.waitUntil { releaseStaleAdminRead != nil }
        XCTAssertEqual(readCount, 1)

        // PATCH 403 arrives: must revoke editing immediately, cancel/fence the stale GET,
        // and launch a brand-new post-denial role GET (readCount == 2).
        api.onPatch = { _, _, _ in throw CompanyPeopleRolesWireError.denied }
        var session = try XCTUnwrap(CompanyMemberDescriptionEditSession(store: store, memberRef: Self.refB))
        session.draftTitle = "Demoted Edit"
        let outcome = await CompanyPeopleRolesEditing.save(&session, store: store, isCurrent: { true })
        XCTAssertEqual(outcome, .kept)
        XCTAssertFalse(store.viewerCanEditDescriptions)
        XCTAssertTrue(store.writePermissionRevoked)

        await Self.waitUntil { releasePostDenialRead != nil }
        XCTAssertEqual(readCount, 2, "PATCH 403 must dispatch a fresh post-denial GET rather than joining the stale GET")

        // Even if the stale pre-demotion GET returns an `.admin` snapshot, it MUST be discarded.
        let staleAdminSnapshot = try Self.response(companyID: Self.companyID, viewerRole: .admin)
        releaseStaleAdminRead?.resume(returning: staleAdminSnapshot)
        await staleReadTask.value
        XCTAssertTrue(store.writePermissionRevoked)
        XCTAssertFalse(store.viewerCanEditDescriptions)

        // Now the fresh post-denial GET lands with `.member`: viewer stays read-only.
        let demotedSnapshot = try Self.response(companyID: Self.companyID, viewerRole: .member)
        releasePostDenialRead?.resume(returning: demotedSnapshot)
        await Self.waitUntil { store.viewer?.role == .member }
        XCTAssertEqual(store.viewer?.role, .member)
        XCTAssertFalse(store.viewerCanEditDescriptions)
        XCTAssertEqual(session.draftTitle, "Demoted Edit")
    }

    func testConflictKeepMyChangesInterruptedByClientSwapPreservesConflictAndUseLatest() async throws {
        let (store, api) = try await Self.loadedStore(viewerRole: .owner)
        let replacement = PresentationMockPeopleRolesAPI()
        var session = try XCTUnwrap(CompanyMemberDescriptionEditSession(store: store, memberRef: Self.refB))
        session.draftTitle = "My Title"

        // First save hits 409 conflict with server's newer title & manager.
        let latest = try CompanyMemberDescription(memberRef: Self.refB, title: "Server Title",
                                                  reportsTo: nil, descriptionRevision: 8)
        api.onPatch = { _, _, _ in throw CompanyPeopleRolesWireError.conflict(.init(current: latest)) }
        let conflictOutcome = await CompanyPeopleRolesEditing.save(&session, store: store, isCurrent: { true })
        XCTAssertEqual(conflictOutcome, .kept)
        XCTAssertEqual(session.conflict, latest)

        // User taps "Keep my changes" (save() while in conflict), but a same-scope client swap cancels the PATCH.
        var sentRevision: Int?
        var sentTitle: CompanyMemberTitlePatch?
        var sentReportsTo: CompanyMemberReportsToPatch?
        api.onPatch = { companyID, memberRef, request in
            sentRevision = request.expectedRevision
            sentTitle = request.title
            sentReportsTo = request.reportsTo
            store.setAPI(replacement)
            return CompanyMemberDescriptionPatchResponse(
                companyId: companyID,
                description: try CompanyMemberDescription(memberRef: memberRef, title: "My Title",
                                                          reportsTo: nil, descriptionRevision: 9))
        }
        let cancelledOutcome = await CompanyPeopleRolesEditing.save(&session, store: store, isCurrent: { true })
        XCTAssertEqual(cancelledOutcome, .kept)
        XCTAssertEqual(sentRevision, 8)
        XCTAssertEqual(sentTitle, .set("My Title"))
        XCTAssertEqual(sentReportsTo, .unchanged, "Untouched manager field must not overwrite server's latest value")
        XCTAssertEqual(session.notice, .unavailable)
        XCTAssertEqual(session.draftTitle, "My Title")
        XCTAssertEqual(session.conflict, latest, "Conflict comparison & Use latest must survive same-scope cancel")

        // User can still choose "Use latest" OR retry "Keep my changes" cleanly.
        var useLatestCopy = session
        useLatestCopy.resolveConflict(.useLatest)
        XCTAssertEqual(useLatestCopy.draftTitle, "Server Title")
        XCTAssertNil(useLatestCopy.draftReportsTo)
        XCTAssertNil(useLatestCopy.conflict)

        replacement.onPatch = { companyID, memberRef, request in
            XCTAssertEqual(request.expectedRevision, 8)
            XCTAssertEqual(request.title, .set("My Title"))
            XCTAssertEqual(request.reportsTo, .unchanged)
            return CompanyMemberDescriptionPatchResponse(
                companyId: companyID,
                description: try CompanyMemberDescription(memberRef: memberRef, title: "My Title",
                                                          reportsTo: nil, descriptionRevision: 9))
        }
        let retryOutcome = await CompanyPeopleRolesEditing.save(&session, store: store, isCurrent: { true })
        guard case .saved = retryOutcome else { return XCTFail("Expected retry to save cleanly, got \(retryOutcome)") }
    }

    // MARK: - Helpers

    private func surface(_ snapshot: CompanyPeopleRolesStoreSnapshot,
                         roster: [CompanyPeopleRolesRosterMember],
                         channels: [NativeID: String] = [:]) -> CompanyPeopleRolesSurface {
        CompanyPeopleRolesProjection.surface(store: snapshot, companyID: Self.companyID, roster: roster,
                                             channelNames: channels, unnamed: "Someone",
                                             locale: Locale(identifier: "en"))
    }

    private static func roster() -> [CompanyPeopleRolesRosterMember] {
        [CompanyPeopleRolesRosterMember(memberRef: refA, name: "An Admin", handle: "an", isSelf: true),
         CompanyPeopleRolesRosterMember(memberRef: refB, name: "Bảo Member", handle: "bao"),
         CompanyPeopleRolesRosterMember(memberRef: refC, name: "Chi Owner", handle: "chi")]
    }

    private static func entry(_ ref: String, role: CompanyPersonRole, title: String? = nil,
                              reportsTo: String? = nil, leads: [NativeID] = [],
                              revision: Int = 0) throws -> CompanyPersonRoleEntry {
        try CompanyPersonRoleEntry(memberRef: ref, role: role,
                                   channelLeadOf: leads.map { try CompanyChannelLeadEntry(channelId: $0, revision: 1) },
                                   title: title, reportsTo: reportsTo, descriptionRevision: revision)
    }

    private static func people(viewerRole: CompanyPersonRole) throws -> [CompanyPersonRoleEntry] {
        [try entry(refA, role: viewerRole, reportsTo: refC, revision: 1),
         try entry(refB, role: .member, title: "Head of Design", reportsTo: refC, leads: [designChannel], revision: 3),
         try entry(refC, role: .owner, leads: [designChannel, opsChannel, hiddenChannel], revision: 0),
         try entry(refD, role: .member, reportsTo: refGone, leads: [hiddenChannel], revision: 0)]
    }

    private static func snapshot(state: CompanyPeopleRolesStore.State, confirmed: Bool,
                                 lastError: CompanyPeopleRolesFailure? = nil) -> CompanyPeopleRolesStoreSnapshot {
        CompanyPeopleRolesStoreSnapshot(state: state, activeCompanyID: companyID,
                                        hasConfirmedAvailability: confirmed, hasCompleteSnapshot: false,
                                        isStale: false, lastError: lastError, viewer: nil, people: [])
    }

    private static func loadedSnapshot(viewerRole: CompanyPersonRole) -> CompanyPeopleRolesStoreSnapshot {
        let viewer = try! CompanyPeopleRolesViewer(memberRef: refA, role: viewerRole)
        let people = try! people(viewerRole: viewerRole)
        return CompanyPeopleRolesStoreSnapshot(
            state: .loaded(companyId: companyID, viewer: viewer, snapshotDigest: digest, people: people),
            activeCompanyID: companyID, hasConfirmedAvailability: true, hasCompleteSnapshot: true,
            isStale: false, lastError: nil, viewer: viewer, people: people)
    }

    private static func session(title: String?, reportsTo: String?) throws -> CompanyMemberDescriptionEditSession {
        let entry = try entry(refB, role: .member, title: title, reportsTo: reportsTo, revision: 3)
        return try XCTUnwrap(CompanyMemberDescriptionEditSession(companyID: companyID, entry: entry,
                                                                 viewerCanEditDescriptions: true,
                                                                 hasCompleteSnapshot: true))
    }

    private static func response(companyID: NativeID,
                                 viewerRole: CompanyPersonRole = .owner) throws -> CompanyPeopleRolesResponse {
        try CompanyPeopleRolesResponse(
            companyId: companyID, viewer: CompanyPeopleRolesViewer(memberRef: refA, role: viewerRole),
            snapshotDigest: digest,
            people: [try entry(refA, role: viewerRole, revision: 1),
                     try entry(refB, role: .member, title: "Designer", reportsTo: refC, revision: 3),
                     try entry(refC, role: .owner, revision: 0)])
    }

    private static func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<200 where !condition() { await Task.yield() }
    }

    private static func loadedStore(viewerRole: CompanyPersonRole) async throws
        -> (CompanyPeopleRolesStore, PresentationMockPeopleRolesAPI) {
        let api = PresentationMockPeopleRolesAPI()
        let response = try CompanyPeopleRolesResponse(
            companyId: companyID, viewer: CompanyPeopleRolesViewer(memberRef: refA, role: viewerRole),
            snapshotDigest: digest,
            people: [try entry(refA, role: viewerRole, revision: 1),
                     try entry(refB, role: .member, title: "Designer", reportsTo: refC, revision: 3),
                     try entry(refC, role: .owner, revision: 0)])
        api.onRead = { _ in response }
        let store = CompanyPeopleRolesStore()
        store.bind(owner: "@viewer:atum.example", api: api)
        store.selectCompany(companyID)
        await store.refresh()
        XCTAssertTrue(store.hasCompleteSnapshot)
        return (store, api)
    }
}

@MainActor
private final class PresentationMockPeopleRolesAPI: CompanyPeopleRolesAPI {
    var onRead: ((NativeID) async throws -> CompanyPeopleRolesResponse)?
    var onPatch: ((NativeID, String, CompanyMemberDescriptionPatchRequest) async throws
        -> CompanyMemberDescriptionPatchResponse)?

    func companyPeopleRoles(companyID: NativeID,
                            isCurrent: @escaping NativeDispatchGate) async throws -> CompanyPeopleRolesResponse {
        guard isCurrent() else { throw NativeDomainClientFailure.cancelled }
        guard let onRead else { throw CompanyPeopleRolesWireError.unavailable }
        return try await onRead(companyID)
    }

    func updateCompanyMemberDescription(companyID: NativeID, memberRef: String,
                                        _ request: CompanyMemberDescriptionPatchRequest,
                                        isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyMemberDescriptionPatchResponse {
        guard isCurrent() else { throw NativeDomainClientFailure.cancelled }
        guard let onPatch else { throw CompanyPeopleRolesWireError.unavailable }
        return try await onPatch(companyID, memberRef, request)
    }
}
