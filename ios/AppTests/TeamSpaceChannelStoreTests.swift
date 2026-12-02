import Foundation
import XCTest
@testable import AtumMobile
@testable import AtumNativeAPI

/// Team Space wave 1 (phone): the channel store's commands against a fake
/// client. Every command is decided on a fresh read, a removed device's
/// directory is applied in read order, Browse joins and lands only in an
/// admitted room, an add never turns into an invitation, and a create replays
/// its request id only for identical input.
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
            // After the join the platform admits the viewer: the read now answers with the room,
            // and the admitted directory carries it.
            api.snapshotFailure = nil
            let general = try? F.snapshot(channel: F.channel(id: F.general, name: "general", visibility: "public"),
                                          room: #"{"state":"ready","roomId":"!general:example.test"}"#)
            api.snapshot = general
            api.directory = try? F.directory(general.map { [$0] } ?? [])
        }
        let channel = try F.browse(id: F.general, name: "general", joined: false, generation: 7)
        let result = await store.join(companyID: F.company, channel: channel)
        XCTAssertEqual(api.commands, [.join(channelGeneration: 7)])
        XCTAssertEqual(joined, ["!general:example.test"])
        XCTAssertEqual(result, .done(roomID: "!general:example.test"))
    }

    func testAnAddWithoutTheProfileIsRefusedNeverTurnedIntoAnInvitation() async throws {
        let api = FakeChannelAPI()
        api.snapshot = try F.snapshot()
        api.directory = try F.directory([F.snapshot()])
        api.answers = [.failure(CompanyAPIError.refused(.invalid, reason: nil, retryAfter: nil))]
        let store = store(api)
        _ = await store.refresh(companyID: F.company)
        let result = await store.add(companyID: F.company, channelID: F.secret, memberRef: F.bao)
        XCTAssertEqual(result, .refused(.refused(.invalid, reason: nil, retryAfter: nil)))
        XCTAssertEqual(api.commands, [.add(memberRef: F.bao, channelGeneration: 4)])
    }

    func testACreateRetryReusesTheRequestIDOnlyForIdenticalInput() async throws {
        let api = FakeChannelAPI()
        api.answers = [.failure(CompanyAPIError.transport), .failure(CompanyAPIError.transport),
                       .failure(CompanyAPIError.transport)]
        let store = store(api)
        let first = await store.create(companyID: F.company, name: "design", visibility: .private,
                                       purpose: "Product", header: "", people: [F.bao])
        XCTAssertEqual(first, .unavailable)
        // The same input again: the same request id and the same command.
        _ = await store.create(companyID: F.company, name: "design", visibility: .private,
                               purpose: "Product", header: "", people: [F.bao])
        // A changed purpose: a new request id, never the old one with a changed body.
        _ = await store.create(companyID: F.company, name: "design", visibility: .private,
                               purpose: "Product design", header: "", people: [F.bao])
        XCTAssertEqual(api.requestIDs.count, 3)
        XCTAssertEqual(api.requestIDs[0], api.requestIDs[1])
        XCTAssertNotEqual(api.requestIDs[1], api.requestIDs[2])
        XCTAssertEqual(api.commands[0], api.commands[1])
        XCTAssertNotEqual(api.commands[1], api.commands[2])
    }

    func testACreateWithPeopleRefusedByAnOlderInstallIsNotRetriedWithoutThem() async throws {
        let api = FakeChannelAPI()
        api.answers = [.failure(CompanyAPIError.refused(.invalid, reason: nil, retryAfter: nil))]
        let store = store(api)
        let result = await store.create(companyID: F.company, name: "design", visibility: .private,
                                        purpose: "", header: "", people: [F.bao])
        XCTAssertEqual(result, .refused(.refused(.invalid, reason: nil, retryAfter: nil)))
        XCTAssertEqual(api.commands.count, 1, "no plain create and no adds follow")
    }

    func testASlowerOlderDirectoryNeverRestoresARemovedChannel() async throws {
        let api = FakeChannelAPI()
        let admitted = try F.directory([F.snapshot()])
        let removed = try F.directory([])
        let store = store(api)
        var release: CheckedContinuation<Void, Never>?
        var reads = 0
        api.directoryHandler = {
            reads += 1
            if reads == 1 {
                // The first (older) read answers last, with the old admission.
                await withCheckedContinuation { release = $0 }
                return admitted
            }
            return removed
        }
        let older = Task { await store.refresh(companyID: F.company) }
        while release == nil { await Task.yield() }
        let newer = await store.refresh(companyID: F.company)
        release?.resume()
        let olderApplied = await older.value
        XCTAssertTrue(newer)
        XCTAssertFalse(olderApplied, "the older answer is dropped")
        XCTAssertNil(store.snapshot(roomID: "!design:example.test"))
    }

    func testADefinitiveRefusalAdmitsNothingAndATransientFailureWithholds() async throws {
        let api = FakeChannelAPI()
        api.directory = try F.directory([F.snapshot()])
        let store = store(api)
        var applied: [Int] = []
        store.applyDirectory = { _, directory in applied.append(directory.channels.count) }
        _ = await store.refresh(companyID: F.company)
        XCTAssertTrue(store.isVerified(companyID: F.company))
        XCTAssertTrue(store.isSettled(companyID: F.company))

        api.directory = nil  // the fake answers `.unavailable`: may pass
        _ = await store.refresh(companyID: F.company)
        XCTAssertEqual(store.authority[F.company], .uncertain)
        XCTAssertFalse(store.isVerified(companyID: F.company))
        XCTAssertFalse(store.isSettled(companyID: F.company), "a transient failure keeps classification open")
        XCTAssertNotNil(store.snapshot(roomID: "!design:example.test"), "the committed directory stays")

        api.directoryFailure = CompanyAPIError.refused(.denied, reason: nil, retryAfter: nil)
        _ = await store.refresh(companyID: F.company)
        XCTAssertEqual(store.authority[F.company], .denied)
        XCTAssertTrue(store.isSettled(companyID: F.company), "a definitive refusal settles: nothing admitted")
        XCTAssertNil(store.snapshot(roomID: "!design:example.test"))
        XCTAssertEqual(applied, [1, 0], "the model is told to close every channel room")
    }

    func testJoinDoesNotOpenARoomTheAdmittedDirectoryDoesNotCarry() async throws {
        let api = FakeChannelAPI()
        api.snapshot = try F.snapshot(channel: F.channel(id: F.general, name: "general", visibility: "public"),
                                      room: #"{"state":"ready","roomId":"!general:example.test"}"#)
        api.directory = try F.directory([])  // the directory has not caught up
        let store = store(api)
        store.presence = { _ in .joined }
        let channel = try F.browse(id: F.general, name: "general", joined: false, generation: 7)
        let result = await store.join(companyID: F.company, channel: channel)
        XCTAssertEqual(result, .preparing)
        XCTAssertTrue(api.commands.isEmpty, "already admitted: nothing to send")
    }

    func testAStaleJoinReloadsBrowseBeforeTheNextTap() async throws {
        let api = FakeChannelAPI()
        api.snapshotFailure = CompanyAPIError.refused(.missing, reason: "channel_not_admitted", retryAfter: nil)
        api.answers = [.failure(CompanyAPIError.refused(.conflict, reason: "admission_generation_conflict",
                                                        retryAfter: nil))]
        let store = store(api)
        let channel = try F.browse(id: F.general, name: "general", joined: false, generation: 7)
        let result = await store.join(companyID: F.company, channel: channel)
        XCTAssertTrue(result.isStale)
        XCTAssertEqual(api.calls.last, "browse")
    }

    func testConvertToPrivateSendsOnlyTheVisibilityOnTheFreshGeneration() async throws {
        let api = FakeChannelAPI()
        api.snapshot = try F.snapshot(channel: F.channel(visibility: "public", generation: 6))
        api.directory = try F.directory([F.snapshot(channel: F.channel(visibility: "public", generation: 6))])
        api.answer = .visibility(try NativeAPI.decode(CompanyChannelVisibilityReceipt.self, from: Data("""
        {"schemaVersion":1,"channelId":"\(F.secret)","visibility":"private","channelGeneration":7,
         "metadataRevision":2,"replayed":false}
        """.utf8)))
        let store = store(api)
        let result = await store.setVisibility(companyID: F.company, channelID: F.secret, visibility: .private)
        XCTAssertEqual(result, .done(roomID: nil))
        XCTAssertEqual(api.commands, [.setVisibility(visibility: .private, channelGeneration: 6)])
    }

    func testTheHistoryHeaderTurnsOnConversionForAdminsOnly() async throws {
        let api = FakeChannelAPI()
        var advertised = try F.snapshot(channel: F.channel(visibility: "private", owner: F.bao))
        advertised.publishExposesPriorHistory = true
        api.snapshot = advertised
        api.directory = try F.directory([advertised])
        let member = store(api)
        _ = await member.refresh(companyID: F.company)
        let unannounced = try XCTUnwrap(member.snapshot(companyID: F.company, channelID: F.secret))
        XCTAssertFalse(member.abilities(companyID: F.company, snapshot: unannounced).convertToPublic)
        _ = await member.loadChannel(companyID: F.company, channelID: F.secret)
        XCTAssertFalse(member.abilities(companyID: F.company, snapshot: unannounced).convertToPublic,
                       "publishing is an admin's")
        let admin = store(api, isAdmin: true)
        _ = await admin.refresh(companyID: F.company)
        _ = await admin.loadChannel(companyID: F.company, channelID: F.secret)
        XCTAssertTrue(admin.abilities(companyID: F.company, snapshot: unannounced).convertToPublic)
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

    func testEveryActiveMemberReadsTheMemberList() async throws {
        let api = FakeChannelAPI()
        api.directory = try F.directory([F.snapshot(channel: F.channel(owner: F.bao))])
        let store = store(api)
        _ = await store.refresh(companyID: F.company)
        _ = await store.members(companyID: F.company, channelID: F.secret)
        XCTAssertTrue(api.calls.contains("members"), "the platform's audience rule decides, not the creator rule")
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
    var directoryFailure: Error?
    var directoryHandler: (@MainActor () async throws -> CompanyAdmittedChannelDirectory)?
    var snapshot: CompanyAdmittedChannelSnapshot?
    var snapshotFailure: Error?
    var answer: CompanyChannelCommandAnswer?
    var answers: [Result<CompanyChannelCommandAnswer, Error>] = []
    private(set) var calls: [String] = []
    private(set) var commands: [CompanyChannelCommand] = []
    private(set) var requestIDs: [NativeID] = []

    func companyAdmittedChannels(companyID: NativeID) async throws -> CompanyAdmittedChannelDirectory {
        calls.append("directory")
        if let directoryHandler { return try await directoryHandler() }
        if let directoryFailure { throw directoryFailure }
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
