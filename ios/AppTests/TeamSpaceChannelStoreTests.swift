import Foundation
import XCTest
@testable import AtumMobile
@testable import AtumNativeAPI

/// Team Space wave 1 (phone): the channel store's commands against a fake
/// client. Every command is decided on a fresh read, a removed device's
/// directory is applied, Browse joins and lands, an add falls back to the
/// invitation on an install without the command profile, and a create with
/// people falls back to create-then-add.
@MainActor
final class TeamSpaceChannelStoreTests: XCTestCase {
    private typealias F = TeamSpaceStoreFixture

    private func store(_ api: FakeChannelAPI, isAdmin: Bool = false) -> TeamSpaceChannelStore {
        let store = TeamSpaceChannelStore()
        store.clientProvider = { api }
        store.profile = { CompanyTeamSpaceProfile(admin: true, channels: true, rooms: true) }
        store.viewer = { _ in (F.me, isAdmin) }
        store.sleep = { _ in }
        return store
    }

    func testARefreshAppliesTheAuthoritativeDirectory() async throws {
        let api = FakeChannelAPI()
        api.directory = try F.directory([F.snapshot()])
        let store = store(api)
        var applied: [String] = []
        store.applyDirectory = { company, _ in applied.append(company) }
        let read = await store.refresh(companyID: F.company)
        XCTAssertTrue(read)
        XCTAssertEqual(applied, [F.company])
        XCTAssertEqual(store.snapshot(roomID: "!design:example.test")?.companyID, F.company)
    }

    func testNothingIsReadWithoutChannelAdmission() async {
        let api = FakeChannelAPI()
        let store = store(api)
        store.profile = { .legacy }
        let read = await store.refresh(companyID: F.company)
        XCTAssertFalse(read)
        XCTAssertEqual(api.calls, [])
    }

    func testLeaveUsesTheFreshGenerations() async throws {
        let api = FakeChannelAPI()
        api.snapshot = try F.snapshot(generation: 9, admissionGeneration: 5)
        api.directory = try F.directory([])
        api.answer = try F.receipt("leave")
        let store = store(api)
        var changed = 0
        store.afterChange = { _ in changed += 1 }
        let result = await store.leave(companyID: F.company, channelID: F.secret)
        XCTAssertEqual(result, .done(roomID: nil))
        XCTAssertEqual(api.commands, [.leave(channelGeneration: 9, admissionGeneration: 5)])
        XCTAssertEqual(changed, 1)
    }

    func testAnEditThatChangesNothingSendsNothing() async throws {
        let api = FakeChannelAPI()
        api.snapshot = try F.snapshot()
        api.directory = try F.directory([F.snapshot()])
        let store = store(api)
        let result = await store.update(companyID: F.company, channelID: F.secret, name: "design",
                                        purpose: "Product design", header: "Weekly review")
        XCTAssertEqual(result, .done(roomID: nil))
        XCTAssertTrue(api.commands.isEmpty)
    }

    func testAnEditSendsOnlyTheChangedFields() async throws {
        let api = FakeChannelAPI()
        api.snapshot = try F.snapshot()
        api.directory = try F.directory([F.snapshot()])
        api.answer = try F.receipt("update_metadata")
        let store = store(api)
        _ = await store.update(companyID: F.company, channelID: F.secret, name: "design", purpose: "Product design",
                               header: "Ship list")
        XCTAssertEqual(api.commands, [.updateMetadata(channelGeneration: 4, displayName: nil, topic: "Ship list",
                                                      purpose: nil)])
    }

    func testJoinFromBrowseUsesTheBrowseGenerationThenLandsInTheRoom() async throws {
        let api = FakeChannelAPI()
        api.snapshotFailure = CompanyAPIError.refused(.missing, reason: "channel_not_admitted", retryAfter: nil)
        api.answer = try F.receipt("join", channel: F.general)
        let store = store(api)
        var joined: [String] = []
        store.presence = { _ in .invited }
        store.join = { room in joined.append(room); return true }
        store.afterChange = { _ in
            // After the join the platform admits the viewer: the read now answers with the room.
            api.snapshotFailure = nil
            api.snapshot = try? F.snapshot(channel: F.channel(id: F.general, name: "general", visibility: "public"),
                                           room: #"{"state":"ready","roomId":"!general:example.test"}"#)
        }
        let channel = try F.browse(id: F.general, name: "general", joined: false, generation: 7)
        let result = await store.join(companyID: F.company, channel: channel)
        XCTAssertEqual(api.commands, [.join(channelGeneration: 7)])
        XCTAssertEqual(joined, ["!general:example.test"])
        XCTAssertEqual(result, .done(roomID: "!general:example.test"))
    }

    func testAddFallsBackToTheInvitationOnAPrivateChannelWithoutTheProfile() async throws {
        let api = FakeChannelAPI()
        api.snapshot = try F.snapshot()
        api.directory = try F.directory([F.snapshot()])
        api.answers = [.failure(CompanyAPIError.refused(.invalid, reason: nil, retryAfter: nil)),
                       .success(try F.invitation(memberRef: F.bao))]
        let store = store(api)
        _ = await store.refresh(companyID: F.company)
        let result = await store.add(companyID: F.company, channelID: F.secret, memberRef: F.bao)
        XCTAssertEqual(result, .done(roomID: nil))
        XCTAssertEqual(api.commands, [.add(memberRef: F.bao, channelGeneration: 4),
                                      .invite(memberRef: F.bao, channelGeneration: 4)])
    }

    func testALostAnswerReplaysTheSameRequest() async throws {
        let api = FakeChannelAPI()
        api.snapshot = try F.snapshot()
        api.directory = try F.directory([F.snapshot()])
        api.answers = [.failure(CompanyAPIError.transport), .success(try F.receipt("archive"))]
        let store = store(api)
        let first = await store.archive(companyID: F.company, channelID: F.secret)
        XCTAssertEqual(first, .unavailable)
        let second = await store.archive(companyID: F.company, channelID: F.secret)
        XCTAssertEqual(second, .done(roomID: nil))
        XCTAssertEqual(api.requestIDs.count, 2)
        XCTAssertEqual(api.requestIDs[0], api.requestIDs[1], "the retry replays the same request id")
    }

    func testMembersAreHiddenFromAMemberWhoDidNotCreateTheChannel() async throws {
        let api = FakeChannelAPI()
        api.directory = try F.directory([F.snapshot(channel: F.channel(owner: F.bao))])
        let store = store(api)
        _ = await store.refresh(companyID: F.company)
        let read = await store.members(companyID: F.company, channelID: F.secret)
        XCTAssertEqual(read, .hidden)
        XCTAssertFalse(api.calls.contains("members"), "the list is not asked for")
    }
}

// MARK: Fixtures and the fake client

enum TeamSpaceStoreFixture {
    static let company = "00000000-0000-4000-8000-0000000c0001"
    static let general = "00000000-0000-4000-8000-0000000ca001"
    static let secret = "00000000-0000-4000-8000-0000000ca002"
    static let me = "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE"
    static let bao = "AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI"

    static func channel(id: String = secret, name: String = "design", visibility: String = "private",
                        owner: String = me, generation: Int = 4) -> String {
        """
        {"id":"\(id)","companyId":"\(company)","displayName":"\(name)","visibility":"\(visibility)",
         "topic":"Weekly review","purpose":"Product design","state":"active","ownerMemberRef":"\(owner)",
         "authorityGeneration":2,"channelGeneration":\(generation),"metadataRevision":1}
        """
    }

    static func snapshotJSON(channel: String, admissionGeneration: Int = 3,
                             room: String = #"{"state":"ready","roomId":"!design:example.test"}"#) -> String {
        """
        {"schemaVersion":5,"channel":\(channel),
         "selfAdmission":{"memberRef":"\(me)","state":"active","admissionEpoch":1,"admissionGeneration":\(admissionGeneration)},
         "memberCount":3,"room":\(room),"actions":["invite","update_metadata","leave","archive","remove"]}
        """
    }

    static func snapshot(channel: String = channel(), generation: Int? = nil, admissionGeneration: Int = 3,
                         room: String = #"{"state":"ready","roomId":"!design:example.test"}"#) throws
        -> CompanyAdmittedChannelSnapshot {
        let body = generation.map { Self.channel(generation: $0) } ?? channel
        return try NativeAPI.decode(CompanyAdmittedChannelSnapshot.self,
                                    from: Data(snapshotJSON(channel: body, admissionGeneration: admissionGeneration,
                                                            room: room).utf8))
    }

    static func directory(_ snapshots: [CompanyAdmittedChannelSnapshot]) throws -> CompanyAdmittedChannelDirectory {
        // Re-encode through the wire: the directory is only ever decoded.
        let rows = snapshots.map { snapshot in
            snapshotJSON(channel: channel(id: snapshot.channel.id.rawValue, name: snapshot.channel.displayName,
                                          visibility: snapshot.channel.visibility.rawValue,
                                          owner: snapshot.channel.ownerMemberRef,
                                          generation: Int(snapshot.channel.channelGeneration)),
                         admissionGeneration: Int(snapshot.selfAdmission.admissionGeneration),
                         room: snapshot.readyRoomID.map { #"{"state":"ready","roomId":"\#($0)"}"# }
                             ?? #"{"state":"provisioning","roomId":null}"#)
        }
        return try NativeAPI.decode(CompanyAdmittedChannelDirectory.self,
                                    from: Data((#"{"schemaVersion":5,"channels":["# + rows.joined(separator: ",") + "]}").utf8))
    }

    static func browse(id: String, name: String, joined: Bool, generation: Int) throws -> CompanyPublicChannel {
        let json = """
        {"schemaVersion":7,"channels":[{"id":"\(id)","companyId":"\(company)","displayName":"\(name)",
         "visibility":"public","topic":"","purpose":"","state":"active","memberCount":2,"joined":\(joined),
         "channelGeneration":\(generation)}]}
        """
        return try NativeAPI.decode(CompanyPublicChannelBrowse.self, from: Data(json.utf8)).channels[0]
    }

    static func receipt(_ operation: String, channel: String = secret) throws -> CompanyChannelCommandAnswer {
        .receipt(try NativeAPI.decode(CompanyChannelReceipt.self, from: Data("""
        {"schemaVersion":5,"operation":"\(operation)","channelId":"\(channel)","authorityGeneration":2,
         "channelGeneration":10,"admission":null,"replayed":false}
        """.utf8)))
    }

    static func invitation(memberRef: String) throws -> CompanyChannelCommandAnswer {
        .invitation(try NativeAPI.decode(CompanyChannelInvitationAnswer.self, from: Data("""
        {"schemaVersion":5,"invitation":{"id":"00000000-0000-4000-8000-00000000a11a","channelId":"\(secret)",
         "memberRef":"\(memberRef)","state":"pending","createdAt":1,"expiresAt":2},"channelGeneration":5,"replayed":false}
        """.utf8)))
    }
}

final class FakeChannelAPI: CompanyChannelAdmissionAPI, @unchecked Sendable {
    var directory: CompanyAdmittedChannelDirectory?
    var snapshot: CompanyAdmittedChannelSnapshot?
    var snapshotFailure: Error?
    var answer: CompanyChannelCommandAnswer?
    var answers: [Result<CompanyChannelCommandAnswer, Error>] = []
    private(set) var calls: [String] = []
    private(set) var commands: [CompanyChannelCommand] = []
    private(set) var requestIDs: [NativeID] = []

    func companyAdmittedChannels(companyID: NativeID) async throws -> CompanyAdmittedChannelDirectory {
        calls.append("directory")
        guard let directory else { throw CompanyAPIError.unavailable }
        return directory
    }

    func companyAdmittedChannel(companyID: NativeID, channelID: NativeID) async throws
        -> CompanyAdmittedChannelSnapshot {
        calls.append("read")
        if let snapshotFailure { throw snapshotFailure }
        guard let snapshot else { throw CompanyAPIError.unavailable }
        return snapshot
    }

    func companyPublicChannels(companyID: NativeID) async throws -> CompanyPublicChannelBrowse {
        calls.append("browse")
        throw CompanyAPIError.unavailable
    }

    func companyChannelMembers(companyID: NativeID, channelID: NativeID) async throws -> CompanyChannelMembers {
        calls.append("members")
        throw CompanyAPIError.unavailable
    }

    func companyChannelCommand(companyID: NativeID, channelID: NativeID?, requestID: NativeID,
                               command: CompanyChannelCommand) async throws -> CompanyChannelCommandAnswer {
        calls.append("command")
        commands.append(command)
        requestIDs.append(requestID)
        if !answers.isEmpty { return try answers.removeFirst().get() }
        guard let answer else { throw CompanyAPIError.unavailable }
        return answer
    }

    func createCompanyEmailInvitation(companyID: NativeID, request: CompanyEmailInvitationCreateRequest)
        async throws -> CompanyEmailInvitationAnswer {
        calls.append("email")
        throw CompanyAPIError.unavailable
    }
}
