import Foundation
import XCTest
@testable import AtumNativeAPI

final class CompanyWorkspacePolicyTests: XCTestCase {
    private let company = "00000000-0000-4000-8000-2a39c7cf131c"
    private let defaultChannel = "00000000-0000-4000-8000-c52538d87a60"
    private let readyChannel = "00000000-0000-4000-8000-08deeedbba36"
    private let readyRoom = "!AbCdEf123:example.invalid"

    private func fixture(_ name: String) throws -> Data {
        let base = try XCTUnwrap(Bundle.module.url(forResource: "company-workspace-v1.1", withExtension: nil))
        return try Data(contentsOf: base.appendingPathComponent(name))
    }

    private func directory() throws -> CompanyChannelDirectory {
        let read = try CompanyWorkspaceWire.decodeChannelDirectory(
            try fixture("channel-directory.response.json"))
        return try XCTUnwrap(read.value)
    }

    private func emptyDirectory() throws -> CompanyChannelDirectory {
        let read = try CompanyWorkspaceWire.decodeChannelDirectory(
            try fixture("channel-directory-empty.response.json"))
        return try XCTUnwrap(read.value)
    }

    private func acknowledgement(state: String, retired: Bool = false) throws -> CompanyLeaveAcknowledgement {
        let body = Data("""
        {"schemaVersion":2,"companyId":"\(company)","state":"\(state)",
         "retired":\(retired),"authorityGeneration":9}
        """.utf8)
        return try CompanyWorkspaceWire.decodeLeave(body)
    }

    // MARK: Classification

    func testCompanyChannelsAreClassifiedOnlyByTheDirectoryRoomID() throws {
        var rooms = CompanyRoomDirectory()
        rooms.absorb(try directory(), companyID: try NativeID(company))
        let claim = try XCTUnwrap(rooms.claim(roomID: readyRoom))
        XCTAssertEqual(claim.companyID, company)
        XCTAssertEqual(claim.channelID, readyChannel)
        XCTAssertEqual(claim.displayName, "Thiết kế")
        XCTAssertFalse(claim.isDefault)
        XCTAssertTrue(rooms.isCompanyChannel(readyRoom))
        // A room the directory does not name is an ordinary group, even when
        // it has many members.
        XCTAssertNil(rooms.claim(roomID: "!not-a-company-room:example.invalid"))
    }

    func testClassificationSurvivesReconciliationAndDirectoryRefresh() throws {
        var rooms = CompanyRoomDirectory()
        rooms.absorb(try directory(), companyID: try NativeID(company))
        // A refresh that omits the room (manager reconciling) and a rebuilt
        // room list must not demote the room to an ordinary group.
        rooms.absorb(try emptyDirectory(), companyID: try NativeID(company))
        XCTAssertEqual(rooms.claim(roomID: readyRoom)?.companyID, company)
        // Leaving/removal ends the claims with the company.
        rooms.retain(companies: [company])
        XCTAssertNotNil(rooms.claim(roomID: readyRoom))
        rooms.retain(companies: [])
        XCTAssertNil(rooms.claim(roomID: readyRoom))
        XCTAssertTrue(rooms.isEmpty)
    }

    func testRemovingOneCompanyKeepsAnother() throws {
        var rooms = CompanyRoomDirectory()
        rooms.absorb(try directory(), companyID: try NativeID(company))
        let other = try NativeID("00000000-0000-4000-8000-48f58564068b")
        rooms.absorb(try directory(), companyID: other)
        rooms.remove(companyID: company)
        XCTAssertNil(rooms.claim(roomID: readyRoom))
        rooms.clear()
        XCTAssertTrue(rooms.isEmpty)
    }

    // MARK: Leave

    func testLeaveIsKeptUntilRemoved() throws {
        var tracker = CompanyLeaveTracker()
        tracker.begin(companyID: company, requestID: "00000000-0000-4000-8000-175097128f22")
        XCTAssertTrue(tracker.isPending)
        XCTAssertFalse(tracker.apply(try acknowledgement(state: "revoking")))
        XCTAssertTrue(tracker.isPending, "revoking is not the acknowledgement: the ban is not witnessed yet")
        XCTAssertTrue(tracker.apply(try acknowledgement(state: "removed")))
        XCTAssertFalse(tracker.isPending)
    }

    func testRetiredCompanyFinishesAPendingLeave() throws {
        var tracker = CompanyLeaveTracker()
        tracker.begin(companyID: company, requestID: "00000000-0000-4000-8000-175097128f22")
        XCTAssertTrue(tracker.apply(try acknowledgement(state: "revoking", retired: true)))
        XCTAssertFalse(tracker.isPending)
    }

    func testLeaveStopsOnRefusalsButSurvivesTransportFailures() {
        var tracker = CompanyLeaveTracker()
        tracker.begin(companyID: company, requestID: "00000000-0000-4000-8000-175097128f22")
        tracker.apply(.unavailable)
        tracker.apply(.transport)
        tracker.apply(.refused(.limit, reason: "invite_lookup_limited", retryAfter: 60))
        XCTAssertTrue(tracker.isPending)
        tracker.apply(.refused(.conflict, reason: "last_admin", retryAfter: nil))
        XCTAssertFalse(tracker.isPending)
    }

    func testLeaveJournalRoundTrips() throws {
        let suite = "company-leave-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let journal = CompanyLeaveJournal(defaults: defaults)
        var tracker = journal.load()
        XCTAssertFalse(tracker.isPending)
        tracker.begin(companyID: company, requestID: "00000000-0000-4000-8000-175097128f22")
        journal.save(tracker)
        XCTAssertEqual(journal.load(), tracker)
        tracker = CompanyLeaveTracker()
        journal.save(tracker)
        XCTAssertFalse(journal.load().isPending)
    }

    // MARK: Notice

    func testCompanyChannelsShowTheNonE2EELineUntilTheFirstMessage() {
        XCTAssertTrue(CompanyChannelNotice.isRequired(isCompanyChannel: true, roomEncrypted: false))
        XCTAssertTrue(CompanyChannelNotice.isRequired(isCompanyChannel: true, roomEncrypted: nil))
        XCTAssertFalse(CompanyChannelNotice.isRequired(isCompanyChannel: true, roomEncrypted: true))
        XCTAssertFalse(CompanyChannelNotice.isRequired(isCompanyChannel: false, roomEncrypted: false))
        XCTAssertTrue(CompanyChannelNotice.showsAboveComposer(required: true, hasOwnMessage: false))
        XCTAssertFalse(CompanyChannelNotice.showsAboveComposer(required: true, hasOwnMessage: true))
        XCTAssertFalse(CompanyChannelNotice.showsAboveComposer(required: false, hasOwnMessage: false))
    }

    // MARK: Degrade

    func testV1AndOneOneWriteRefusalsDegradeButTransportDoesNot() {
        XCTAssertTrue(CompanyWireDegrade.shouldDegrade(CompanyWireRefusal.v1Answer))
        XCTAssertTrue(CompanyWireDegrade.shouldDegrade(
            CompanyAPIError.refused(.invalid, reason: nil, retryAfter: nil)))
        XCTAssertTrue(CompanyWireDegrade.shouldDegrade(
            CompanyAPIError.refused(.missing, reason: nil, retryAfter: nil)))
        XCTAssertFalse(CompanyWireDegrade.shouldDegrade(
            CompanyAPIError.refused(.denied, reason: nil, retryAfter: nil)))
        XCTAssertFalse(CompanyWireDegrade.shouldDegrade(CompanyAPIError.transport))
        XCTAssertFalse(CompanyWireDegrade.shouldDegrade(CompanyAPIError.unavailable))
        XCTAssertFalse(CompanyWireDegrade.shouldDegrade(
            CompanyAPIError.refused(.limit, reason: nil, retryAfter: 10)))
    }

    // MARK: Convergence

    func testConvergenceJoinsAnInvitationThenOpensTheJoinedRoom() throws {
        let directory = try directory()
        let room = try XCTUnwrap(CompanyConvergence.targetRoomID(in: directory,
                                                                 preferredChannelID: nil))
        XCTAssertEqual(room, readyRoom, "the seeded default is not provisioned yet; the ready channel wins")
        XCTAssertEqual(CompanyConvergence.step(attempt: 0, directory: directory,
                                               preferredChannelID: nil, presence: .invited),
                       .join(roomID: readyRoom))
        XCTAssertEqual(CompanyConvergence.step(attempt: 1, directory: directory,
                                               preferredChannelID: nil, presence: .joined),
                       .open(roomID: readyRoom))
        XCTAssertEqual(CompanyConvergence.step(attempt: 1, directory: directory,
                                               preferredChannelID: nil, presence: .absent),
                       .wait)
        XCTAssertEqual(CompanyConvergence.step(attempt: 1, directory: directory,
                                               preferredChannelID: nil, presence: .unknown),
                       .wait)
    }

    func testConvergencePrefersTheAcceptedChannelsDefaultAndGivesUpBounded() throws {
        let both = try CompanyWorkspaceWire.decodeChannelDirectory(Data("""
        {"schemaVersion":2,"channels":[
          {"schemaVersion":2,"channel":{"id":"\(defaultChannel)","companyId":"\(company)",
           "displayName":"general","visibility":"company","state":"active","projectId":null,
           "authorityGeneration":7,"channelGeneration":1,"systemKey":"default"},
           "memberCount":3,"room":{"state":"ready","roomId":"!general:example.invalid"}},
          {"schemaVersion":2,"channel":{"id":"\(readyChannel)","companyId":"\(company)",
           "displayName":"Thiết kế","visibility":"company","state":"active","projectId":null,
           "authorityGeneration":7,"channelGeneration":1},
           "memberCount":2,"room":{"state":"ready","roomId":"\(readyRoom)"}}
        ]}
        """.utf8)).value!
        XCTAssertEqual(CompanyConvergence.targetRoomID(in: both, preferredChannelID: defaultChannel),
                       "!general:example.invalid")
        XCTAssertEqual(CompanyConvergence.targetRoomID(in: both, preferredChannelID: nil),
                       "!general:example.invalid")
        XCTAssertEqual(CompanyConvergence.step(attempt: CompanyConvergence.attempts,
                                               directory: both, preferredChannelID: nil,
                                               presence: .joined), .giveUp)
        XCTAssertEqual(CompanyConvergence.step(attempt: -1, directory: both,
                                               preferredChannelID: nil, presence: .joined), .giveUp)
    }

    func testConvergenceWaitsWithoutADirectory() {
        XCTAssertEqual(CompanyConvergence.step(attempt: 0, directory: nil,
                                               preferredChannelID: nil, presence: .joined), .wait)
    }

    // MARK: Create

    func testACompanyNameIsShapedTheWayThePlatformRequiresBeforeItIsSent() {
        XCTAssertEqual(CompanyName.normalized("  Công ty Atum \n"), "Công ty Atum")
        // A paste can carry control characters; they become spaces, not a refusal.
        XCTAssertEqual(CompanyName.normalized("Anka\tLabs"), "Anka Labs")
        XCTAssertEqual(CompanyName.normalized("\u{FEFF}Anka\u{FEFF}"), "Anka")
        XCTAssertNil(CompanyName.normalized(""))
        XCTAssertNil(CompanyName.normalized("   \n\t "))
        // The platform counts UTF-16 units, so an astral character costs two.
        XCTAssertNotNil(CompanyName.normalized(String(repeating: "a", count: 120)))
        XCTAssertNil(CompanyName.normalized(String(repeating: "a", count: 121)))
        XCTAssertNotNil(CompanyName.normalized(String(repeating: "😀", count: 60)))
        XCTAssertNil(CompanyName.normalized(String(repeating: "😀", count: 61)))
        XCTAssertTrue(CompanyName.isAtLimit(String(repeating: "a", count: 120)))
        XCTAssertFalse(CompanyName.isAtLimit(String(repeating: "a", count: 119)))
    }

    func testEveryShapedNameIsExactlyWhatThePlatformAccepts() throws {
        let samples = ["Anka", "  Anka  ", "Công ty\nAtum", "😀 Studio", "a\u{0007}b", "\u{00A0}Anka\u{00A0}"]
        for sample in samples {
            let name = try XCTUnwrap(CompanyName.normalized(sample), sample.debugDescription)
            XCTAssertEqual(name, name.trimmingCharacters(in: .whitespacesAndNewlines))
            XCTAssertFalse(name.unicodeScalars.contains { $0.value <= 31 || $0.value == 127 })
            XCTAssertTrue((1...120).contains(name.utf16.count))
            XCTAssertEqual(CompanyName.normalized(name), name, "shaping is idempotent")
        }
    }

    func testCreateFailuresAreTheRefusalTheyAreAndOnlyALostAnswerMayHaveCommitted() {
        XCTAssertEqual(CompanyCreateFailure(.refused(.denied, reason: "company_creation_closed", retryAfter: nil)),
                       .closed)
        XCTAssertEqual(CompanyCreateFailure(.refused(.denied, reason: nil, retryAfter: nil)), .denied)
        XCTAssertEqual(CompanyCreateFailure(.refused(.invalid, reason: nil, retryAfter: nil)), .invalidName)
        XCTAssertEqual(CompanyCreateFailure(.refused(.conflict, reason: nil, retryAfter: nil)), .conflict)
        XCTAssertEqual(CompanyCreateFailure(.refused(.limit, reason: nil, retryAfter: 30)), .limit)
        XCTAssertEqual(CompanyCreateFailure(.refused(.authentication, reason: nil, retryAfter: nil)),
                       .authentication)
        for lost in [CompanyAPIError.transport, .unavailable, .invalid] {
            let failure = CompanyCreateFailure(lost)
            XCTAssertEqual(failure, .unavailable)
            XCTAssertTrue(failure.mayHaveCommitted, "a lost answer can hide a company that exists")
        }
        for refused in [CompanyCreateFailure.closed, .invalidName, .denied, .conflict, .limit, .authentication] {
            XCTAssertFalse(refused.mayHaveCommitted)
        }
    }

    func testARetryOfTheSameNameAfterALostAnswerReplaysTheSameRequest() {
        var ids = ["id-1", "id-2", "id-3"]
        let make = { ids.removeFirst() }
        var tracker = CompanyCreateTracker()
        let first = tracker.attempt(for: "Anka", makeRequestID: make)
        XCTAssertEqual(first.requestID, "id-1")
        tracker.failed(.unavailable)
        XCTAssertEqual(tracker.attempt(for: "Anka", makeRequestID: make).requestID, "id-1",
                       "the platform answers the same company instead of creating a second one")
        // Another name is another company.
        XCTAssertEqual(tracker.attempt(for: "Studio", makeRequestID: make).requestID, "id-2")
        // A refusal ends the attempt; the next try is new.
        tracker.failed(.invalidName)
        XCTAssertNil(tracker.pending)
        XCTAssertEqual(tracker.attempt(for: "Studio", makeRequestID: make).requestID, "id-3")
        tracker.succeeded()
        XCTAssertNil(tracker.pending)

        // Editing the name abandons the attempt even when it may have committed.
        ids = ["id-4"]
        _ = tracker.attempt(for: "Anka", makeRequestID: make)
        tracker.failed(.unavailable)
        XCTAssertNotNil(tracker.pending)
        tracker.abandoned()
        XCTAssertNil(tracker.pending)
    }

    // MARK: Switcher foot

    func testTheClosedNoteIsOnlyForAnAccountWithNoCompany() {
        XCTAssertEqual(CompanySwitcherFooter.resolve(canCreate: false, companyCount: 0), .closedNote,
                       "empty state: say creating is not open")
        XCTAssertEqual(CompanySwitcherFooter.resolve(canCreate: false, companyCount: 1), .nothing,
                       "one company: no dead-end line")
        XCTAssertEqual(CompanySwitcherFooter.resolve(canCreate: false, companyCount: 3), .nothing)
    }

    func testAnAccountThatCanCreateIsOfferedCreateWithOrWithoutCompanies() {
        XCTAssertEqual(CompanySwitcherFooter.resolve(canCreate: true, companyCount: 0), .create)
        XCTAssertEqual(CompanySwitcherFooter.resolve(canCreate: true, companyCount: 2), .create)
    }

    // MARK: Personal group candidates isolation

    func testGroupCandidatesExcludesClaimedTeamSpaceRoomsAndNonPersonalRooms() {
        let own = "@owner:example.test"
        let companyDM = PersonalGroupCandidatesPolicy.DirectRoom(
            roomID: "!team-dm:example.test", displayName: "Colleague DM", isDirect: true, memberCount: 2,
            roomType: ConversationRoomType.value, latestTimestamp: 200,
            memberUserIDs: ["@colleague:example.test"]
        )
        let companyChannel = PersonalGroupCandidatesPolicy.DirectRoom(
            roomID: "!team-ch:example.test", displayName: "Small Channel", isDirect: true, memberCount: 2,
            roomType: TeamSpaceRoomType.channel, latestTimestamp: 201,
            memberUserIDs: ["@channelpeer:example.test"]
        )
        let workspaceClassified = PersonalGroupCandidatesPolicy.DirectRoom(
            roomID: "!classified-company:example.test", displayName: "Workspace Room", isDirect: true, memberCount: 2,
            roomType: nil, latestTimestamp: 202,
            memberUserIDs: ["@workspacepeer:example.test"]
        )
        let hiddenNotes = PersonalGroupCandidatesPolicy.DirectRoom(
            roomID: "!notes:example.test", displayName: "Notes", isDirect: true, memberCount: 2,
            roomType: MobileRoomTypePolicy.notesSelf, latestTimestamp: 203,
            memberUserIDs: ["@notespeer:example.test"]
        )
        let personalDM = PersonalGroupCandidatesPolicy.DirectRoom(
            roomID: "!personal:example.test", displayName: "Lan", isDirect: true, memberCount: 2,
            roomType: nil, latestTimestamp: 100,
            memberUserIDs: ["@lan:example.test"]
        )

        let result = PersonalGroupCandidatesPolicy.candidates(
            rooms: [companyDM, companyChannel, workspaceClassified, hiddenNotes, personalDM],
            ownUserID: own,
            isPersonalRoom: { $0 != workspaceClassified.roomID },
            handle: { $0 == "@lan:example.test" ? "lan" : nil }
        )

        XCTAssertEqual(result, [
            PersonalGroupCandidatesPolicy.Candidate(id: "@lan:example.test", name: "Lan", avatarURL: nil, handle: "lan")
        ])
    }

    func testGroupCandidatesExcludesPrivateCosAgentsOwnAgentsAndBots() {
        let own = "@owner:example.test"
        let cosAgent = "@cos-agent:example.test"
        let ownAgent = "@my-assistant:example.test"
        let appBot = "@app-bot:example.test"
        let friend = "@friend:example.test"

        let rooms = [
            PersonalGroupCandidatesPolicy.DirectRoom(
                roomID: "!cos:example.test", displayName: "Chief of Staff", isDirect: true, memberCount: 2,
                latestTimestamp: 300, memberUserIDs: [cosAgent]
            ),
            PersonalGroupCandidatesPolicy.DirectRoom(
                roomID: "!agent:example.test", displayName: "Atlas", isDirect: true, memberCount: 2,
                latestTimestamp: 290, memberUserIDs: [ownAgent]
            ),
            PersonalGroupCandidatesPolicy.DirectRoom(
                roomID: "!bot:example.test", displayName: "Moon", isDirect: true, memberCount: 2,
                latestTimestamp: 280, memberUserIDs: [appBot]
            ),
            PersonalGroupCandidatesPolicy.DirectRoom(
                roomID: "!self:example.test", displayName: "Me", isDirect: true, memberCount: 2,
                latestTimestamp: 270, memberUserIDs: [own]
            ),
            PersonalGroupCandidatesPolicy.DirectRoom(
                roomID: "!friend:example.test", displayName: "Friend", isDirect: true, memberCount: 2,
                latestTimestamp: 260, memberUserIDs: [friend]
            ),
        ]

        let result = PersonalGroupCandidatesPolicy.candidates(
            rooms: rooms,
            ownUserID: own,
            agentUserIDs: [ownAgent],
            appBotUserIDs: [appBot],
            privateCosAgentUserIDs: [cosAgent],
            isPersonalRoom: { _ in true }
        )

        XCTAssertEqual(result.map(\.id), [friend])
    }

    func testGroupCandidatesReturnsPersonalDirectRoomsSortedWithNewestProfileAndHandles() {
        let rooms = [
            // Older room for the same peer should lose to the newer room's profile/avatar.
            PersonalGroupCandidatesPolicy.DirectRoom(
                roomID: "!old-zoe:example.test", displayName: "Zoe Old", isDirect: true, memberCount: 2,
                latestTimestamp: 100, memberUserIDs: ["@zoe:example.test"],
                memberProfiles: [PersonalGroupCandidatesPolicy.MemberProfile(
                    userID: "@zoe:example.test", displayName: "Zoe Old", avatarURL: "mxc://example.test/old"
                )]
            ),
            PersonalGroupCandidatesPolicy.DirectRoom(
                roomID: "!new-zoe:example.test", displayName: "Room Fallback", isDirect: true, memberCount: 2,
                latestTimestamp: 500, memberUserIDs: ["@zoe:example.test"],
                memberProfiles: [PersonalGroupCandidatesPolicy.MemberProfile(
                    userID: "@zoe:example.test", displayName: "Zoe", avatarURL: "mxc://example.test/new"
                )]
            ),
            // No member profile: falls back to room displayName.
            PersonalGroupCandidatesPolicy.DirectRoom(
                roomID: "!an:example.test", displayName: "Ánh", isDirect: true, memberCount: 2,
                latestTimestamp: 200, memberUserIDs: ["@anh:example.test"]
            ),
            // Group room (>2 members) and non-direct room must not contribute candidates.
            PersonalGroupCandidatesPolicy.DirectRoom(
                roomID: "!group:example.test", displayName: "Group", isDirect: true, memberCount: 3,
                latestTimestamp: 900, memberUserIDs: ["@groupmember:example.test"]
            ),
            PersonalGroupCandidatesPolicy.DirectRoom(
                roomID: "!nondirect:example.test", displayName: "NonDirect", isDirect: false, memberCount: 2,
                latestTimestamp: 950, memberUserIDs: ["@nondirect:example.test"]
            ),
        ]

        let handles = ["@anh:example.test": "anh_handle", "@zoe:example.test": "zoe_handle"]
        let result = PersonalGroupCandidatesPolicy.candidates(
            rooms: rooms,
            ownUserID: "@owner:example.test",
            isPersonalRoom: { _ in true },
            handle: { handles[$0] },
            locale: Locale(identifier: "en")
        )

        XCTAssertEqual(result, [
            PersonalGroupCandidatesPolicy.Candidate(
                id: "@anh:example.test", name: "Ánh", avatarURL: nil, handle: "anh_handle"
            ),
            PersonalGroupCandidatesPolicy.Candidate(
                id: "@zoe:example.test", name: "Zoe", avatarURL: "mxc://example.test/new", handle: "zoe_handle"
            ),
        ])
    }

    // MARK: Typed member state & snapshot staleness

    func testCompanyMemberRosterPolicyFiltersByTypedMemberState() {
        XCTAssertTrue(CompanyMemberRosterPolicy.isActive(.active))
        XCTAssertFalse(CompanyMemberRosterPolicy.isActive(.invited))
        XCTAssertFalse(CompanyMemberRosterPolicy.isActive(.revoking))
        XCTAssertFalse(CompanyMemberRosterPolicy.isActive(.removed))

        // Channel-add filtering admits only non-self, non-admitted `.active` members.
        XCTAssertTrue(CompanyMemberRosterPolicy.canAddToChannel(
            memberID: "member-active", memberState: .active, isSelf: false, admitted: ["member-in-channel"]
        ))
        XCTAssertFalse(CompanyMemberRosterPolicy.canAddToChannel(
            memberID: "member-self", memberState: .active, isSelf: true, admitted: []
        ))
        XCTAssertFalse(CompanyMemberRosterPolicy.canAddToChannel(
            memberID: "member-in-channel", memberState: .active, isSelf: false, admitted: ["member-in-channel"]
        ))
        for nonActive in [CompanyMemberState.invited, .revoking, .removed] {
            XCTAssertFalse(CompanyMemberRosterPolicy.canAddToChannel(
                memberID: "member-\(nonActive.rawValue)", memberState: nonActive, isSelf: false, admitted: []
            ))
        }
    }

    private func makeSnapshot(companyID: String, generation: Int = 1) throws -> CompanySnapshot {
        let body = Data("""
        {
            "schemaVersion": 2,
            "company": {
                "id": "\(companyID)",
                "displayName": "Studio",
                "role": "admin",
                "authorityGeneration": \(generation)
            },
            "members": [
                {
                    "memberRef": "\(String(repeating: "a", count: 43))",
                    "role": "admin",
                    "state": "active",
                    "self": true,
                    "handle": "owner",
                    "displayName": "Owner"
                },
                {
                    "memberRef": "\(String(repeating: "b", count: 43))",
                    "role": "member",
                    "state": "invited",
                    "self": false,
                    "handle": "pending",
                    "displayName": "Pending"
                },
                {
                    "memberRef": "\(String(repeating: "c", count: 43))",
                    "role": "member",
                    "state": "revoking",
                    "self": false,
                    "handle": "leaving",
                    "displayName": "Leaving"
                },
                {
                    "memberRef": "\(String(repeating: "d", count: 43))",
                    "role": "member",
                    "state": "removed",
                    "self": false,
                    "handle": null,
                    "displayName": null
                }
            ],
            "projects": [],
            "defaultChannelId": null
        }
        """.utf8)
        return try XCTUnwrap(CompanyWorkspaceWire.decodeSnapshot(body).value)
    }

    func testCompanySnapshotCacheTracksStalenessAcrossFailureRefreshRetainAndClear() throws {
        let companyB = "00000000-0000-4000-8000-48f58564068b"
        let snapA1 = try makeSnapshot(companyID: company, generation: 1)
        let snapA2 = try makeSnapshot(companyID: company, generation: 2)
        let snapB1 = try makeSnapshot(companyID: companyB, generation: 1)

        var cache = CompanySnapshotCache()

        // Failure with no prior cached snapshot does not mark the company stale.
        cache.markRefreshFailed(companyID: company)
        XCTAssertFalse(cache.isStale(companyID: company))
        XCTAssertTrue(cache.staleCompanyIDs.isEmpty)

        // Applying a fresh snapshot stores it cleanly (not stale).
        cache.apply(snapA1, companyID: company)
        XCTAssertEqual(cache[company], snapA1)
        XCTAssertFalse(cache.isStale(companyID: company))

        // Refresh failure retains the cached snapshot and marks it stale.
        cache.markRefreshFailed(companyID: company)
        XCTAssertEqual(cache[company], snapA1)
        XCTAssertTrue(cache.isStale(companyID: company))
        XCTAssertEqual(cache.staleCompanyIDs, [company])

        // A subsequent fresh snapshot replaces the cached copy and clears staleness.
        cache.apply(snapA2, companyID: company)
        XCTAssertEqual(cache[company], snapA2)
        XCTAssertFalse(cache.isStale(companyID: company))
        XCTAssertTrue(cache.staleCompanyIDs.isEmpty)

        // List-level failure marks all retained snapshots stale; retain prunes removed companies.
        cache.apply(snapB1, companyID: companyB)
        cache.markAllRefreshFailed()
        XCTAssertEqual(cache.staleCompanyIDs, [company, companyB])

        cache.retain(companies: [company])
        XCTAssertNil(cache[companyB])
        XCTAssertFalse(cache.isStale(companyID: companyB))
        XCTAssertEqual(cache.staleCompanyIDs, [company])

        // Explicit clear wipes both cached snapshots and staleness flags.
        cache.clear()
        XCTAssertTrue(cache.snapshots.isEmpty)
        XCTAssertTrue(cache.staleCompanyIDs.isEmpty)
        XCTAssertFalse(cache.isStale(companyID: company))
    }

    /// Sol R1 P1 #4: leaving and stale memberships must never count as
    /// confirmed active memberships; healthy fresh `.active` snapshots do.
    func testConfirmedActiveCompanyIDsExcludesLeavingStaleAndNonActiveMemberships() throws {
        let companyB = "00000000-0000-4000-8000-48f58564068b"
        let companyC = "00000000-0000-4000-8000-48f58564068c"
        let snapA = try makeSnapshot(companyID: company, generation: 1)
        let snapB = try makeSnapshot(companyID: companyB, generation: 1)
        let revokingBody = Data("""
        {
            "schemaVersion": 2,
            "company": {
                "id": "\(companyC)",
                "displayName": "Leaving Co",
                "role": "member",
                "authorityGeneration": 1
            },
            "members": [
                {
                    "memberRef": "\(String(repeating: "e", count: 43))",
                    "role": "member",
                    "state": "revoking",
                    "self": true,
                    "handle": "owner",
                    "displayName": "Owner"
                }
            ],
            "projects": [],
            "defaultChannelId": null
        }
        """.utf8)
        let snapCRevoking = try XCTUnwrap(CompanyWorkspaceWire.decodeSnapshot(revokingBody).value)

        var cache = CompanySnapshotCache()
        cache.apply(snapA, companyID: company)
        cache.apply(snapB, companyID: companyB)
        cache.apply(snapCRevoking, companyID: companyC)

        // Healthy fresh active snapshots count; self-revoking snapshot does not.
        XCTAssertEqual(
            cache.confirmedActiveCompanyIDs(listedCompanyIDs: [company, companyB, companyC], leavingCompanyIDs: []),
            [company, companyB]
        )

        // A company with a pending leave is excluded immediately even while its cached snapshot is active.
        XCTAssertEqual(
            cache.confirmedActiveCompanyIDs(listedCompanyIDs: [company, companyB], leavingCompanyIDs: [company]),
            [companyB]
        )

        // A company whose snapshot refresh failed (marked stale) is excluded immediately.
        cache.markRefreshFailed(companyID: companyB)
        XCTAssertEqual(
            cache.confirmedActiveCompanyIDs(listedCompanyIDs: [company, companyB], leavingCompanyIDs: []),
            [company]
        )

        // A list-level refresh failure marks all retained snapshots stale -> none remain confirmed.
        cache.markAllRefreshFailed()
        XCTAssertTrue(
            cache.confirmedActiveCompanyIDs(listedCompanyIDs: [company, companyB], leavingCompanyIDs: []).isEmpty
        )

        // Once a fresh snapshot succeeds again (and company is not leaving), confirmation returns.
        cache.apply(snapA, companyID: company)
        XCTAssertEqual(
            cache.confirmedActiveCompanyIDs(listedCompanyIDs: [company, companyB], leavingCompanyIDs: []),
            [company]
        )
    }

    /// REQ-MOBILE-CRASH-SENTRY-AND-BOARD-NAV-01: active-session retention must
    /// keep an active company across transient refresh failures (`isStale`),
    /// while still evicting immediately on pending leave, authoritative removal
    /// (`retain`), `403 denied` (`remove`), or non-active member state.
    func testRetainedActiveCompanyIDsSurvivesTransientStalenessAndEvictsAuthoritativeLoss() throws {
        let companyB = "00000000-0000-4000-8000-48f58564068b"
        let companyC = "00000000-0000-4000-8000-48f58564068c"
        let snapA = try makeSnapshot(companyID: company, generation: 1)
        let snapB = try makeSnapshot(companyID: companyB, generation: 1)
        let revokingBody = Data("""
        {
            "schemaVersion": 2,
            "company": {
                "id": "\(companyC)",
                "displayName": "Leaving Co",
                "role": "member",
                "authorityGeneration": 1
            },
            "members": [
                {
                    "memberRef": "\(String(repeating: "e", count: 43))",
                    "role": "member",
                    "state": "revoking",
                    "self": true,
                    "handle": "owner",
                    "displayName": "Owner"
                }
            ],
            "projects": [],
            "defaultChannelId": null
        }
        """.utf8)
        let snapCRevoking = try XCTUnwrap(CompanyWorkspaceWire.decodeSnapshot(revokingBody).value)

        var cache = CompanySnapshotCache()
        cache.apply(snapA, companyID: company)
        cache.apply(snapB, companyID: companyB)
        cache.apply(snapCRevoking, companyID: companyC)

        // Fresh active snapshots are retained; non-active (`revoking`) is excluded.
        XCTAssertEqual(
            cache.retainedActiveCompanyIDs(listedCompanyIDs: [company, companyB, companyC], leavingCompanyIDs: []),
            [company, companyB]
        )

        // Single-company transient failure marks stale: excluded from confirmed, kept in retained.
        cache.markRefreshFailed(companyID: companyB)
        XCTAssertEqual(
            cache.confirmedActiveCompanyIDs(listedCompanyIDs: [company, companyB], leavingCompanyIDs: []),
            [company]
        )
        XCTAssertEqual(
            cache.retainedActiveCompanyIDs(listedCompanyIDs: [company, companyB], leavingCompanyIDs: []),
            [company, companyB]
        )

        // List-level transient failure marks all stale: confirmed empties, retained keeps both.
        cache.markAllRefreshFailed()
        XCTAssertTrue(
            cache.confirmedActiveCompanyIDs(listedCompanyIDs: [company, companyB], leavingCompanyIDs: []).isEmpty
        )
        XCTAssertEqual(
            cache.retainedActiveCompanyIDs(listedCompanyIDs: [company, companyB], leavingCompanyIDs: []),
            [company, companyB]
        )

        // Pending leave still excludes immediately even while retained.
        XCTAssertEqual(
            cache.retainedActiveCompanyIDs(listedCompanyIDs: [company, companyB], leavingCompanyIDs: [company]),
            [companyB]
        )

        // Authoritative `403 denied` (`remove(companyID:)`) evicts immediately.
        cache.remove(companyID: companyB)
        XCTAssertEqual(
            cache.retainedActiveCompanyIDs(listedCompanyIDs: [company, companyB], leavingCompanyIDs: []),
            [company]
        )

        // Authoritative removal from the server list (`retain(companies:)`) evicts immediately.
        cache.retain(companies: [])
        XCTAssertTrue(
            cache.retainedActiveCompanyIDs(listedCompanyIDs: [company, companyB], leavingCompanyIDs: []).isEmpty
        )
    }

    func testPersonalGroupCandidatesExcludeAssistantTypedAndCaptureRoomsEvenWithoutPrivateCosBindings() {
        let own = "@owner:atum.example"
        let cosAgent = "@company-cos:atum.example"
        let missingCreateAgent = "@untyped-cos:atum.example"
        let captureBot = "@capture-peer:atum.example"
        let friend = "@linh:atum.example"

        let rooms: [PersonalGroupCandidatesPolicy.DirectRoom] = [
            // Cold-launch private CoS room when privateCos read failed (privateCosAgentUserIDs empty,
            // reconciliation fell through to personal): roomType == "io.atum.assistant" must still block it.
            .init(roomID: "!cos:atum.example", displayName: "Chief of Staff", isDirect: true,
                  memberCount: 2, roomType: MobileRoomTypePolicy.assistant, latestTimestamp: 300,
                  memberUserIDs: [own, cosAgent],
                  memberProfiles: [.init(userID: cosAgent, displayName: "Chief of Staff")]),
            // Cold-launch room whose cached m.room.create is unavailable yet (hasCreateState == false,
            // so roomType is nil even if it is an assistant or claimed Team Space room) must be withheld.
            .init(roomID: "!cos-unloaded:atum.example", displayName: "Chief of Staff", isDirect: true,
                  memberCount: 2, roomType: nil, hasCreateState: false, latestTimestamp: 280,
                  memberUserIDs: [own, missingCreateAgent],
                  memberProfiles: [.init(userID: missingCreateAgent, displayName: "Chief of Staff")]),
            // Retired capture room flagged via isCaptureRoom must also stay excluded.
            .init(roomID: "!cap:atum.example", displayName: "Voice Capture", isDirect: true,
                  memberCount: 2, roomType: nil, isCaptureRoom: true, latestTimestamp: 250,
                  memberUserIDs: [own, captureBot],
                  memberProfiles: [.init(userID: captureBot, displayName: "Capture")]),
            // Genuine personal human DM with confirmed m.room.create still passes.
            .init(roomID: "!dm:atum.example", displayName: "Linh", isDirect: true,
                  memberCount: 2, roomType: nil, hasCreateState: true, latestTimestamp: 100,
                  memberUserIDs: [own, friend],
                  memberProfiles: [.init(userID: friend, displayName: "Linh")]),
        ]

        let result = PersonalGroupCandidatesPolicy.candidates(
            rooms: rooms,
            ownUserID: own,
            privateCosAgentUserIDs: [],
            isPersonalRoom: { _ in true }
        )

        XCTAssertEqual(result.map(\.id), [friend])
    }
}
