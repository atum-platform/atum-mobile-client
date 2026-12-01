import Foundation
import XCTest
@testable import AtumNativeAPI

/// Team Space wave 1 (phone): channel admission wire 1.4/1.6, the abilities,
/// the fresh-generation command runner, reconnect revocation and browse.
/// Behaviour contracts only: no catalog snapshots.
enum ChannelAdmissionFixture {
    static let company = "00000000-0000-4000-8000-0000000c0001"
    static let otherCompany = "00000000-0000-4000-8000-0000000c0002"
    static let general = "00000000-0000-4000-8000-0000000ca001"
    static let secret = "00000000-0000-4000-8000-0000000ca002"
    static let me = "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE"
    static let bao = "AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI"
    static let chi = "AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM"

    static func channel(id: String = secret, company: String = company, name: String = "design",
                        visibility: String = "private", state: String = "active", owner: String = me,
                        generation: Int = 4, systemKey: String? = nil) -> String {
        """
        {"id":"\(id)","companyId":"\(company)","displayName":"\(name)","visibility":"\(visibility)",
         "topic":"Weekly review","purpose":"Product design","state":"\(state)","ownerMemberRef":"\(owner)",
         \(systemKey.map { "\"systemKey\":\"\($0)\"," } ?? "")
         "authorityGeneration":2,"channelGeneration":\(generation),"metadataRevision":1}
        """
    }

    static func snapshot(channel: String = channel(), selfState: String = "active", admissionGeneration: Int = 3,
                         room: String = #"{"state":"ready","roomId":"!design:example.test"}"#,
                         actions: [String] = ["invite", "update_metadata", "leave", "archive", "remove"],
                         memberCount: Int = 3) -> String {
        """
        {"schemaVersion":5,"channel":\(channel),
         "selfAdmission":{"memberRef":"\(me)","state":"\(selfState)","admissionEpoch":1,"admissionGeneration":\(admissionGeneration)},
         "memberCount":\(memberCount),"room":\(room),
         "actions":[\(actions.map { "\"\($0)\"" }.joined(separator: ","))]}
        """
    }

    static func directory(_ snapshots: [String]) -> Data {
        Data(#"{"schemaVersion":5,"channels":[\#(snapshots.joined(separator: ","))]}"#.utf8)
    }

    static func browseChannel(id: String, name: String, joined: Bool, state: String = "active",
                              company: String = company, visibility: String = "public") -> String {
        """
        {"id":"\(id)","companyId":"\(company)","displayName":"\(name)","visibility":"\(visibility)",
         "topic":"","purpose":"About \(name)","state":"\(state)","memberCount":2,"joined":\(joined),
         "channelGeneration":7}
        """
    }

    static func members(_ rows: [(String, String, Int)], channel: String = secret) -> Data {
        let list = rows.map { ref, state, generation in
            #"{"memberRef":"\#(ref)","state":"\#(state)","admissionEpoch":1,"admissionGeneration":\#(generation)}"#
        }.joined(separator: ",")
        return Data(#"{"schemaVersion":5,"channelId":"\#(channel)","channelGeneration":9,"members":[\#(list)]}"#.utf8)
    }

    static func receipt(operation: String, channel: String = secret, admission: String = "null") -> Data {
        Data("""
        {"schemaVersion":5,"operation":"\(operation)","channelId":"\(channel)","authorityGeneration":2,
         "channelGeneration":10,"admission":\(admission),"replayed":false}
        """.utf8)
    }
}

final class CompanyChannelAdmissionTests: XCTestCase {
    typealias F = ChannelAdmissionFixture

    private func decodeSnapshot(_ json: String) throws -> CompanyAdmittedChannelSnapshot {
        try NativeAPI.decode(CompanyAdmittedChannelSnapshot.self, from: Data(json.utf8))
    }

    private let channels = CompanyTeamSpaceProfile(admin: true, channels: true, rooms: true)

    // MARK: Wire

    func testAnAdmittedSnapshotDecodesItsChannelAdmissionRoomAndActions() throws {
        let snapshot = try decodeSnapshot(F.snapshot())
        XCTAssertEqual(snapshot.channel.visibility, .private)
        XCTAssertEqual(snapshot.channel.topic, "Weekly review")
        XCTAssertEqual(snapshot.channel.purpose, "Product design")
        XCTAssertEqual(snapshot.selfAdmission.state, .active)
        XCTAssertEqual(snapshot.readyRoomID, "!design:example.test")
        XCTAssertTrue(snapshot.actions.contains(.updateMetadata))
    }

    func testOnlyAnActiveAdmissionMayHoldAReadyRoom() {
        XCTAssertThrowsError(try decodeSnapshot(F.snapshot(selfState: "removed")))
        XCTAssertNoThrow(try decodeSnapshot(F.snapshot(selfState: "invited",
                                                       room: #"{"state":"provisioning","roomId":null}"#)))
    }

    func testTheDefaultChannelIsPublicAndAnUnknownFieldIsNotAnAnswer() {
        XCTAssertThrowsError(try decodeSnapshot(F.snapshot(channel: F.channel(systemKey: "default"))))
        let extra = F.snapshot().replacingOccurrences(of: "\"memberCount\"", with: "\"secretName\":\"x\",\"memberCount\"")
        XCTAssertThrowsError(try decodeSnapshot(extra))
    }

    func testDuplicateActionsAndDuplicateChannelsAreRefused() {
        XCTAssertThrowsError(try decodeSnapshot(F.snapshot(actions: ["leave", "leave"])))
        XCTAssertThrowsError(try NativeAPI.decode(CompanyAdmittedChannelDirectory.self,
                                                  from: F.directory([F.snapshot(), F.snapshot()])))
    }

    func testBrowseIsPublicByConstruction() throws {
        let open = #"{"schemaVersion":7,"channels":[\#(F.browseChannel(id: F.general, name: "general", joined: true))]}"#
        XCTAssertEqual(try NativeAPI.decode(CompanyPublicChannelBrowse.self, from: Data(open.utf8)).channels.count, 1)
        // A private channel in browse would hand an outsider its name: not an answer.
        let leak = #"{"schemaVersion":7,"channels":[\#(F.browseChannel(id: F.secret, name: "design", joined: false, visibility: "private"))]}"#
        XCTAssertThrowsError(try NativeAPI.decode(CompanyPublicChannelBrowse.self, from: Data(leak.utf8)))
    }

    func testMembersSplitActiveFromInvited() throws {
        let members = try NativeAPI.decode(CompanyChannelMembers.self,
                                           from: F.members([(F.me, "active", 1), (F.bao, "invited", 2),
                                                            (F.chi, "removed", 3)]))
        XCTAssertEqual(members.active.map(\.memberRef), [F.me])
        XCTAssertEqual(members.invited.map(\.memberRef), [F.bao])
    }

    // MARK: Commands

    private func object(_ command: CompanyChannelCommand) throws -> [String: Any] {
        let request = try NativeID("00000000-0000-4000-8000-00000000beef")
        let data = try XCTUnwrap(command.body(requestID: request))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testEveryCommandCarriesExactlyItsFields() throws {
        XCTAssertEqual(Set(try object(.join(channelGeneration: 4)).keys),
                       ["requestId", "operation", "expectedChannelGeneration"])
        XCTAssertEqual(Set(try object(.leave(channelGeneration: 4, admissionGeneration: 3)).keys),
                       ["requestId", "operation", "expectedChannelGeneration", "expectedAdmissionGeneration"])
        XCTAssertEqual(Set(try object(.remove(memberRef: F.bao, channelGeneration: 4, admissionGeneration: 2)).keys),
                       ["requestId", "operation", "memberRef", "expectedChannelGeneration",
                        "expectedAdmissionGeneration"])
        let update = try object(.updateMetadata(channelGeneration: 4, displayName: nil, topic: "New header",
                                                purpose: nil))
        XCTAssertEqual(Set(update.keys), ["requestId", "operation", "expectedChannelGeneration", "topic"],
                       "visibility is never sent on update")
        XCTAssertEqual(update["operation"] as? String, "update_metadata")
    }

    func testAMalformedCommandSendsNothing() throws {
        let request = try NativeID("00000000-0000-4000-8000-00000000beef")
        XCTAssertNil(CompanyChannelCommand.updateMetadata(channelGeneration: 4, displayName: nil, topic: nil,
                                                          purpose: nil).body(requestID: request))
        XCTAssertNil(CompanyChannelCommand.create(displayName: "  ", visibility: .public, topic: nil, purpose: nil,
                                                  initialMemberRefs: nil).body(requestID: request))
        XCTAssertNil(CompanyChannelCommand.add(memberRef: "not-a-ref", channelGeneration: 4).body(requestID: request))
        XCTAssertNil(CompanyChannelCommand.create(displayName: "x", visibility: .private, topic: nil, purpose: nil,
                                                  initialMemberRefs: [F.bao, F.bao]).body(requestID: request))
        XCTAssertNil(CompanyChannelCommand.join(channelGeneration: 0).body(requestID: request))
    }

    func testOnlyACreateWithPeopleAndADirectAddUseTheCommandProfile() {
        XCTAssertTrue(CompanyChannelCommand.add(memberRef: F.bao, channelGeneration: 1).usesCommandProfile)
        XCTAssertTrue(CompanyChannelCommand.create(displayName: "x", visibility: .private, topic: nil, purpose: nil,
                                                   initialMemberRefs: []).usesCommandProfile)
        XCTAssertFalse(CompanyChannelCommand.create(displayName: "x", visibility: .private, topic: nil, purpose: nil,
                                                    initialMemberRefs: nil).usesCommandProfile)
        XCTAssertFalse(CompanyChannelCommand.invite(memberRef: F.bao, channelGeneration: 1).usesCommandProfile)
        XCTAssertEqual(CompanyChannelCommand.add(memberRef: F.bao, channelGeneration: 1).pathSegment, "members")
        XCTAssertNil(CompanyChannelCommand.create(displayName: "x", visibility: .public, topic: nil, purpose: nil,
                                                  initialMemberRefs: nil).pathSegment)
    }

    func testAnAnswerForAnotherChannelOrOperationIsRefused() throws {
        let secret = try NativeID(F.secret)
        XCTAssertNoThrow(try CompanyChannelAdmissionWire.decodeAnswer(F.receipt(operation: "archive"),
                                                                      command: .archive(channelGeneration: 4),
                                                                      channelID: secret))
        XCTAssertThrowsError(try CompanyChannelAdmissionWire.decodeAnswer(F.receipt(operation: "restore"),
                                                                          command: .archive(channelGeneration: 4),
                                                                          channelID: secret))
        XCTAssertThrowsError(try CompanyChannelAdmissionWire.decodeAnswer(
            F.receipt(operation: "archive", channel: F.general), command: .archive(channelGeneration: 4),
            channelID: secret))
    }

    func testADirectAddMustAnswerForExactlyThatPerson() throws {
        let secret = try NativeID(F.secret)
        func added(_ ref: String) -> Data {
            Data("""
            {"schemaVersion":6,"operation":"add","channelId":"\(F.secret)","authorityGeneration":2,"channelGeneration":5,
             "admissions":[{"memberRef":"\(ref)","state":"active","admissionEpoch":1,"admissionGeneration":1}],"replayed":false}
            """.utf8)
        }
        XCTAssertNoThrow(try CompanyChannelAdmissionWire.decodeAnswer(added(F.bao),
                                                                      command: .add(memberRef: F.bao, channelGeneration: 4),
                                                                      channelID: secret))
        XCTAssertThrowsError(try CompanyChannelAdmissionWire.decodeAnswer(added(F.chi),
                                                                          command: .add(memberRef: F.bao, channelGeneration: 4),
                                                                          channelID: secret))
    }

    // MARK: Abilities (desktop `channelAbilities`)

    func testTheServersActionsDecideAndTheDefaultChannelIsProtected() throws {
        let mine = try decodeSnapshot(F.snapshot())
        let abilities = CompanyChannelAbilities.resolve(profile: channels, viewerIsAdmin: false, viewerRef: F.me,
                                                        snapshot: mine)
        XCTAssertTrue(abilities.leave && abilities.archive && abilities.edit && abilities.addPeople)
        XCTAssertTrue(abilities.seeMembers, "an active member reads the members")

        let general = try decodeSnapshot(F.snapshot(channel: F.channel(id: F.general, name: "general",
                                                                       visibility: "public", owner: F.bao,
                                                                       systemKey: "default")))
        let protected = CompanyChannelAbilities.resolve(profile: channels, viewerIsAdmin: false, viewerRef: F.me,
                                                        snapshot: general)
        XCTAssertFalse(protected.leave || protected.archive || protected.removeMembers)
        XCTAssertTrue(protected.seeMembers, "every active member reads the list (platform audience rule)")
    }

    func testAnArchivedChannelChangesNothingButRestore() throws {
        let archived = try decodeSnapshot(F.snapshot(channel: F.channel(state: "archived"),
                                                     actions: ["restore"]))
        let abilities = CompanyChannelAbilities.resolve(profile: channels, viewerIsAdmin: true, viewerRef: F.me,
                                                        snapshot: archived)
        XCTAssertTrue(abilities.restore)
        XCTAssertFalse(abilities.leave || abilities.archive || abilities.edit || abilities.addPeople
                       || abilities.removeMembers)
    }

    func testNothingWithoutChannelAdmissionOrAnActiveAdmission() throws {
        let snapshot = try decodeSnapshot(F.snapshot())
        XCTAssertEqual(CompanyChannelAbilities.resolve(profile: .legacy, viewerIsAdmin: true, viewerRef: F.me,
                                                       snapshot: snapshot), .none)
        let invited = try decodeSnapshot(F.snapshot(selfState: "invited",
                                                    room: #"{"state":"provisioning","roomId":null}"#))
        XCTAssertEqual(CompanyChannelAbilities.resolve(profile: channels, viewerIsAdmin: true, viewerRef: F.me,
                                                       snapshot: invited), .none)
    }

    func testRemoveIsNeverOfferedOnYourselfOrTheCreator() throws {
        let snapshot = try decodeSnapshot(F.snapshot(channel: F.channel(owner: F.chi)))
        let abilities = CompanyChannelAbilities.resolve(profile: channels, viewerIsAdmin: true, viewerRef: F.me,
                                                        snapshot: snapshot)
        func row(_ ref: String, _ state: CompanyChannelAdmissionState = .active) -> CompanyChannelAdmission {
            CompanyChannelAdmission(memberRef: ref, state: state, admissionEpoch: 1, admissionGeneration: 1)
        }
        XCTAssertTrue(abilities.mayRemove(row(F.bao), viewerRef: F.me, snapshot: snapshot))
        XCTAssertFalse(abilities.mayRemove(row(F.bao, .invited), viewerRef: F.me, snapshot: snapshot),
                       "a pending invitation is withdrawn by its invitation id (cancel), never by Remove")
        XCTAssertFalse(abilities.mayRemove(row(F.me), viewerRef: F.me, snapshot: snapshot))
        XCTAssertFalse(abilities.mayRemove(row(F.chi), viewerRef: F.me, snapshot: snapshot))
        XCTAssertFalse(abilities.mayRemove(row(F.bao, .revoking), viewerRef: F.me, snapshot: snapshot))
    }

    // MARK: Reconnect

    func testARemovedDeviceLosesTheRoomOnTheNextAuthoritativeRead() throws {
        let kept = F.snapshot(channel: F.channel(id: F.general, name: "general", visibility: "public",
                                                 systemKey: "default"),
                              room: #"{"state":"ready","roomId":"!general:example.test"}"#)
        let directory = try NativeAPI.decode(CompanyAdmittedChannelDirectory.self, from: F.directory([kept]))
        let change = CompanyChannelAccessChange.between(previous: ["!general:example.test", "!design:example.test"],
                                                        current: directory)
        XCTAssertEqual(change.revokedRoomIDs, ["!design:example.test"])
        XCTAssertTrue(change.admittedRoomIDs.isEmpty)
    }

    func testTheAdmittedDirectoryReplacesTheCompanysChannelClaims() throws {
        var rooms = CompanyRoomDirectory()
        let company = try NativeID(F.company)
        let both = try NativeAPI.decode(CompanyAdmittedChannelDirectory.self, from: F.directory([
            F.snapshot(),
            F.snapshot(channel: F.channel(id: F.general, name: "general", visibility: "public", systemKey: "default"),
                       room: #"{"state":"ready","roomId":"!general:example.test"}"#),
        ]))
        XCTAssertTrue(rooms.replaceAdmitted(both, companyID: company).isEmpty)
        XCTAssertTrue(rooms.isCompanyChannel("!design:example.test"), "a private channel is a company room for its members")
        let generalOnly = try NativeAPI.decode(CompanyAdmittedChannelDirectory.self, from: F.directory([
            F.snapshot(channel: F.channel(id: F.general, name: "general", visibility: "public", systemKey: "default"),
                       room: #"{"state":"ready","roomId":"!general:example.test"}"#),
        ]))
        XCTAssertEqual(rooms.replaceAdmitted(generalOnly, companyID: company), ["!design:example.test"])
        XCTAssertFalse(rooms.isCompanyChannel("!design:example.test"), "removed: shown nowhere")
        XCTAssertEqual(rooms.roomIDs(companyID: F.company), ["!general:example.test"])
    }

    // MARK: Email invitations

    func testEmailInvitesAreOfferedOnlyWhenTheInstallCreatesThemAndTeamAdminIsOn() throws {
        func readiness(_ creation: String) throws -> CompanyInviteReadiness {
            let json = #"{"schemaVersion":1,"directoryInvite":"ready","emailInvite":"delivery_unavailable","emailCreation":""#
                + creation
                + #"","emailDelivery":"not_implemented","inviteLink":"ready","emailAutoClaim":"active"}"#
            return try NativeAPI.decode(CompanyInviteReadiness.self, from: Data(json.utf8))
        }
        let admin = CompanyTeamSpaceProfile(admin: true, channels: true, rooms: true)
        XCTAssertTrue(CompanyInviteAbilities.resolve(profile: admin, viewerIsAdmin: true,
                                                     readiness: try readiness("ready")).inviteEmail)
        XCTAssertFalse(CompanyInviteAbilities.resolve(profile: admin, viewerIsAdmin: true,
                                                      readiness: try readiness("not_configured")).inviteEmail)
        XCTAssertFalse(CompanyInviteAbilities.resolve(profile: .legacy, viewerIsAdmin: true,
                                                      readiness: try readiness("ready")).inviteEmail)
        XCTAssertFalse(CompanyInviteAbilities.resolve(profile: admin, viewerIsAdmin: true, readiness: nil).inviteEmail)
    }

    func testAnEmailRequestIsTrimmedAndItsLocaleIsOneThePlatformSends() throws {
        let id = try NativeID("00000000-0000-4000-8000-00000000beef")
        XCTAssertEqual(CompanyEmailInvitationCreateRequest(requestId: id, email: " colleague@example.com ", locale: "ja")?.locale, "en")
        XCTAssertEqual(CompanyEmailInvitationCreateRequest(requestId: id, email: "colleague@example.com", locale: "vi")?.email, "colleague@example.com")
        XCTAssertNil(CompanyEmailInvitationCreateRequest(requestId: id, email: "not an address", locale: "en"))
    }

    // MARK: Browse

    func testBrowseShowsUnjoinedChannelsByDefaultAndArchivedSeparately() throws {
        let rows = [
            F.browseChannel(id: F.general, name: "general", joined: true),
            F.browseChannel(id: "00000000-0000-4000-8000-0000000ca003", name: "Marketing", joined: false),
            F.browseChannel(id: "00000000-0000-4000-8000-0000000ca004", name: "archive-2025", joined: false,
                            state: "archived"),
        ].joined(separator: ",")
        let json = #"{"schemaVersion":7,"channels":["# + rows + "]}"
        let browse = try NativeAPI.decode(CompanyPublicChannelBrowse.self, from: Data(json.utf8))
        let locale = Locale(identifier: "en")
        XCTAssertEqual(CompanyChannelBrowse.rows(browse, filter: .notJoined, query: "", locale: locale)
            .map(\.displayName), ["Marketing"])
        XCTAssertEqual(CompanyChannelBrowse.rows(browse, filter: .all, query: "", locale: locale)
            .map(\.displayName), ["general", "Marketing"])
        XCTAssertEqual(CompanyChannelBrowse.rows(browse, filter: .archived, query: "", locale: locale)
            .map(\.displayName), ["archive-2025"])
        XCTAssertEqual(CompanyChannelBrowse.rows(browse, filter: .all, query: "about mark", locale: locale)
            .map(\.displayName), ["Marketing"], "search reads the purpose too")
    }
}

// MARK: The runner against a fake client

@MainActor
final class CompanyChannelCommandRunnerTests: XCTestCase {
    typealias F = ChannelAdmissionFixture

    final class FakeAPI: CompanyChannelAdmissionAPI, @unchecked Sendable {
        var snapshot: Result<CompanyAdmittedChannelSnapshot, Error>
        var answer: Result<CompanyChannelCommandAnswer, Error>
        var sent: [(NativeID, CompanyChannelCommand)] = []

        init(snapshot: Result<CompanyAdmittedChannelSnapshot, Error>,
             answer: Result<CompanyChannelCommandAnswer, Error>) {
            self.snapshot = snapshot
            self.answer = answer
        }

        func companyAdmittedChannels(companyID: NativeID) async throws -> CompanyAdmittedChannelDirectory {
            throw CompanyAPIError.unavailable
        }
        func companyAdmittedChannel(companyID: NativeID, channelID: NativeID) async throws
            -> CompanyAdmittedChannelSnapshot { try snapshot.get() }
        func companyPublicChannels(companyID: NativeID) async throws -> CompanyPublicChannelBrowse {
            throw CompanyAPIError.unavailable
        }
        func companyChannelMembers(companyID: NativeID, channelID: NativeID) async throws -> CompanyChannelMembers {
            throw CompanyAPIError.unavailable
        }
        func companyChannelCommand(companyID: NativeID, channelID: NativeID?, requestID: NativeID,
                                   command: CompanyChannelCommand) async throws -> CompanyChannelCommandAnswer {
            sent.append((requestID, command))
            return try answer.get()
        }
        func createCompanyEmailInvitation(companyID: NativeID, request: CompanyEmailInvitationCreateRequest)
            async throws -> CompanyEmailInvitationAnswer { throw CompanyAPIError.unavailable }
    }

    private func snapshot() throws -> CompanyAdmittedChannelSnapshot {
        try NativeAPI.decode(CompanyAdmittedChannelSnapshot.self, from: Data(F.snapshot().utf8))
    }

    private func receipt() throws -> CompanyChannelCommandAnswer {
        .receipt(try NativeAPI.decode(CompanyChannelReceipt.self, from: F.receipt(operation: "leave")))
    }

    private let request = { try! NativeID("00000000-0000-4000-8000-00000000f00d") }

    func testTheCommandIsBuiltFromTheFreshReadNotTheListDrawnEarlier() async throws {
        let api = FakeAPI(snapshot: .success(try snapshot()), answer: .success(try receipt()))
        let outcome = await CompanyChannelCommandRunner.run(
            api: api, companyID: try NativeID(F.company), channelID: try NativeID(F.secret), newRequestID: request
        ) { fresh in .leave(channelGeneration: fresh.channel.channelGeneration,
                            admissionGeneration: fresh.selfAdmission.admissionGeneration) }
        XCTAssertTrue(outcome.isDone)
        XCTAssertEqual(api.sent.first?.1, .leave(channelGeneration: 4, admissionGeneration: 3))
    }

    func testAFailedReadSendsNothing() async throws {
        let api = FakeAPI(snapshot: .failure(CompanyAPIError.transport), answer: .success(try receipt()))
        let outcome = await CompanyChannelCommandRunner.run(
            api: api, companyID: try NativeID(F.company), channelID: try NativeID(F.secret), newRequestID: request
        ) { _ in .join(channelGeneration: 1) }
        XCTAssertEqual(outcome, .notStarted)
        XCTAssertTrue(api.sent.isEmpty)
    }

    func testAStaleGenerationIsReportedAsStale() async throws {
        let api = FakeAPI(snapshot: .success(try snapshot()),
                          answer: .failure(CompanyAPIError.refused(.conflict, reason: "admission_generation_conflict",
                                                                   retryAfter: nil)))
        let outcome = await CompanyChannelCommandRunner.run(
            api: api, companyID: try NativeID(F.company), channelID: try NativeID(F.secret), newRequestID: request
        ) { fresh in .archive(channelGeneration: fresh.channel.channelGeneration) }
        XCTAssertTrue(outcome.isStale)
    }

    func testALostAnswerKeepsItsRequestIdAndTheReplayReusesIt() async throws {
        let api = FakeAPI(snapshot: .success(try snapshot()), answer: .failure(CompanyAPIError.transport))
        let first = await CompanyChannelCommandRunner.run(
            api: api, companyID: try NativeID(F.company), channelID: try NativeID(F.secret), newRequestID: request
        ) { fresh in .archive(channelGeneration: fresh.channel.channelGeneration) }
        guard case let .uncertain(requestID) = first else { return XCTFail("a lost answer is uncertain") }
        api.answer = .success(try receipt())
        api.snapshot = .failure(CompanyAPIError.transport)
        _ = await CompanyChannelCommandRunner.run(
            api: api, companyID: try NativeID(F.company), channelID: try NativeID(F.secret),
            replay: (requestID, .archive(channelGeneration: 4)), newRequestID: { XCTFail("no new id"); return requestID }
        ) { _ in nil }
        XCTAssertEqual(api.sent.map(\.0), [requestID, requestID], "the replay never reads again or mints a new id")
    }
}

// MARK: Review round 2 (team-space-authority v1, group DM addendum, wire 1.10)

final class TeamSpaceRound2ContractTests: XCTestCase {
    typealias F = ChannelAdmissionFixture
    private let channels = CompanyTeamSpaceProfile(admin: true, channels: true, rooms: true)

    private func snapshot(_ json: String) throws -> CompanyAdmittedChannelSnapshot {
        try NativeAPI.decode(CompanyAdmittedChannelSnapshot.self, from: Data(json.utf8))
    }

    func testSetVisibilitySendsExactlyItsThreeKeysWithoutTheProfile() throws {
        let command = CompanyChannelCommand.setVisibility(visibility: .private, channelGeneration: 8)
        let body = try XCTUnwrap(command.body(requestID: try NativeID("00000000-0000-4000-8000-00000000beef")))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["requestId", "visibility", "expectedChannelGeneration"])
        XCTAssertEqual(object["visibility"] as? String, "private")
        XCTAssertEqual(command.pathSegment, "set-visibility")
        XCTAssertFalse(command.usesCommandProfile)
        XCTAssertNil(CompanyChannelCommand.setVisibility(visibility: .public, channelGeneration: 0)
            .body(requestID: try NativeID("00000000-0000-4000-8000-00000000beef")))
    }

    func testTheVisibilityReceiptIsBoundToTheChannelAndVisibilityAsked() throws {
        let json = #"{"schemaVersion":1,"channelId":"\#(F.secret)","visibility":"private","channelGeneration":8,"metadataRevision":3,"replayed":false}"#
        let channel = try NativeID(F.secret)
        let command = CompanyChannelCommand.setVisibility(visibility: .private, channelGeneration: 7)
        let answer = try CompanyChannelAdmissionWire.decodeAnswer(Data(json.utf8), command: command, channelID: channel)
        guard case let .visibility(receipt) = answer else { return XCTFail("a visibility receipt") }
        XCTAssertEqual(receipt.channelGeneration, 8)
        XCTAssertThrowsError(try CompanyChannelAdmissionWire.decodeAnswer(
            Data(json.utf8), command: .setVisibility(visibility: .public, channelGeneration: 7), channelID: channel))
        XCTAssertThrowsError(try CompanyChannelAdmissionWire.decodeAnswer(
            Data(json.replacingOccurrences(of: "\"replayed\"", with: "\"extra\":1,\"replayed\"").utf8),
            command: command, channelID: channel), "the receipt is closed")
    }

    func testConversionFollowsTheRoleRulesAndTheAdvertisedCapability() throws {
        let publicMine = try snapshot(F.snapshot(channel: F.channel(visibility: "public")))
        let privateTheirs = try snapshot(F.snapshot(channel: F.channel(visibility: "private", owner: F.bao)))
        let general = try snapshot(F.snapshot(channel: F.channel(id: F.general, name: "general", visibility: "public",
                                                                 systemKey: "default")))
        func resolve(_ snapshot: CompanyAdmittedChannelSnapshot, admin: Bool, advertised: Bool = true)
            -> CompanyChannelAbilities {
            .resolve(profile: channels, viewerIsAdmin: admin, viewerRef: F.me, snapshot: snapshot,
                     visibilityConversion: advertised)
        }
        XCTAssertTrue(resolve(publicMine, admin: false).convertToPrivate, "the creator may make it private")
        XCTAssertFalse(resolve(publicMine, admin: false, advertised: false).convertToPrivate,
                       "never without the platform's header")
        XCTAssertFalse(resolve(privateTheirs, admin: false).convertToPublic, "publishing needs an admin")
        XCTAssertTrue(resolve(privateTheirs, admin: true).convertToPublic)
        XCTAssertFalse(resolve(general, admin: true).convertToPrivate, "#general stays public")
    }

    func testAdmittedSearchTargetsAreOnlyActiveReadyAdmissions() throws {
        let active = F.snapshot()
        let provisioning = F.snapshot(channel: F.channel(id: F.general, name: "general", visibility: "public"),
                                      room: #"{"state":"provisioning","roomId":null}"#)
        let directory = try NativeAPI.decode(CompanyAdmittedChannelDirectory.self, from: F.directory([active, provisioning]))
        let targets = CompanySearchTarget.targets(admitted: directory, conversations: nil)
        XCTAssertEqual(targets.map(\.roomID), ["!design:example.test"], "a private channel is a target for its member")
        XCTAssertTrue(CompanySearchTarget.targets(admitted: .empty, conversations: nil).isEmpty)
        XCTAssertTrue(CompanySearchTarget.targets(admitted: nil, conversations: nil).isEmpty,
                      "an uncertain directory withholds every channel target")
    }

    func testGroupConversionRequestAndReceipt() throws {
        let id = try NativeID("00000000-0000-4000-8000-00000000beef")
        XCTAssertNil(CompanyConversationConvertRequest(requestId: id, expectedConversationGeneration: 3,
                                                       displayName: "   ", memberRef: F.bao))
        XCTAssertNil(CompanyConversationConvertRequest(requestId: id, expectedConversationGeneration: 3,
                                                       displayName: String(repeating: "a", count: 81), memberRef: F.bao))
        XCTAssertNil(CompanyConversationConvertRequest(requestId: id, expectedConversationGeneration: 0,
                                                       displayName: "Launch", memberRef: F.bao))
        let request = try XCTUnwrap(CompanyConversationConvertRequest(
            requestId: id, expectedConversationGeneration: 3, displayName: " Launch ", memberRef: F.bao))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["requestId", "expectedConversationGeneration", "displayName", "memberRef"])
        XCTAssertEqual(object["displayName"] as? String, "Launch")

        let conversation = try NativeID("18000000-0000-4000-8000-000000000009")
        let receipt = try NativeAPI.decode(CompanyConversationConvertAnswer.self, from: Data("""
        {"schemaVersion":1,"channelId":"18000000-0000-4000-8000-000000000009","roomId":"!original:example",
         "channelGeneration":2,"replayed":false}
        """.utf8))
        XCTAssertTrue(receipt.holds(conversationID: conversation, roomID: "!original:example"))
        XCTAssertFalse(receipt.holds(conversationID: conversation, roomID: "!fresh:example"),
                       "a different room is never the converted group")
    }

    func testAddPeopleOnAGroupConvertsOnlyWhereAdvertisedAndNeverFallsBack() {
        XCTAssertEqual(ConversationAddPeople.resolve(kind: .dm, state: .active, participants: 2, roomReady: true,
                                                     conversionAdvertised: false), .newGroup)
        XCTAssertEqual(ConversationAddPeople.resolve(kind: .groupDM, state: .active, participants: 4, roomReady: true,
                                                     conversionAdvertised: true), .convert)
        XCTAssertEqual(ConversationAddPeople.resolve(kind: .groupDM, state: .active, participants: 4, roomReady: true,
                                                     conversionAdvertised: false), .none,
                       "no fresh room in place of a conversion")
        XCTAssertEqual(ConversationAddPeople.resolve(kind: .groupDM, state: .active, participants: 9, roomReady: true,
                                                     conversionAdvertised: true), .none, "an oversized source")
        XCTAssertEqual(ConversationAddPeople.resolve(kind: .groupDM, state: .readOnly, participants: 4,
                                                     roomReady: true, conversionAdvertised: true), .none)
    }

    func testDirectoryInvitationCapabilityAndAnswer() throws {
        let capability = try NativeAPI.decode(CompanyDirectoryInvitationCapability.self, from: Data("""
        {"schemaVersion":11,"wireVersion":"1.10","supportedWireVersions":["1.3","1.10"],
         "features":{"directoryInvitations":true}}
        """.utf8))
        XCTAssertTrue(capability.available)
        XCTAssertThrowsError(try NativeAPI.decode(CompanyDirectoryInvitationCapability.self, from: Data("""
        {"schemaVersion":4,"wireVersion":"1.3","supportedWireVersions":["1.3"],"features":{"directoryInvitations":true}}
        """.utf8)), "an older install's message is 'not available'")
        let request = CompanyDirectoryInvitationRequest(requestId: try NativeID("00000000-0000-4000-8000-00000000beef"),
                                                        memberMatrixUser: try NativeMatrixUser("@bao:example.test"))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["requestId", "memberMatrixUser", "role"])
        XCTAssertEqual(object["role"] as? String, "member")
    }
}
