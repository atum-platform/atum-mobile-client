import Foundation
import XCTest
@testable import AtumNativeAPI

// Team Space wave 1 (phone): the channel-admission client module's routes,
// wire values, profile header and request/answer binding, through the real
// `NativeDomainClient` transport with a stub protocol.

@MainActor final class CompanyChannelAdmissionRouteTests: XCTestCase {
    private typealias Admission = ChannelAdmissionFixture

    override func tearDown() {
        ChannelRouteProtocol.reset()
        super.tearDown()
    }

    private func client() -> NativeDomainClient {
        NativeDomainClient(testAuthorization: { _ in "token" }, protocolClasses: [ChannelRouteProtocol.self])
    }

    private func body(of request: URLRequest) -> Data? {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    func testTheAdmittedDirectoryIsReadUnder14AndMustBelongToTheCompanyAsked() async throws {
        ChannelRouteProtocol.reply = { _ in (Admission.directory([Admission.snapshot()])) }
        let directory = try await client()
            .companyAdmittedChannels(companyID: try NativeID(Admission.company))
        XCTAssertEqual(directory.channels.count, 1)
        let request = try XCTUnwrap(ChannelRouteProtocol.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/matrix/v1/companies/" + Admission.company + "/channels")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.4")
        do {
            _ = try await client()
                .companyAdmittedChannels(companyID: try NativeID(Admission.otherCompany))
            XCTFail("a directory for another company must be refused")
        } catch let error as CompanyAPIError {
            XCTAssertEqual(error, .invalid)
        }
    }

    func testBrowseIsReadUnder16AtItsOwnPath() async throws {
        let json = #"{"schemaVersion":7,"channels":[\#(Admission.browseChannel(id: Admission.general, name: "general", joined: true))]}"#
        ChannelRouteProtocol.reply = { _ in (Data(json.utf8)) }
        _ = try await client()
            .companyPublicChannels(companyID: try NativeID(Admission.company))
        let request = try XCTUnwrap(ChannelRouteProtocol.requests.first)
        XCTAssertEqual(request.url?.path, "/api/matrix/v1/companies/" + Admission.company + "/channels/browse")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.6")
    }

    func testMembersAreReadForTheChannelAsked() async throws {
        ChannelRouteProtocol.reply = { _ in (Admission.members([(Admission.me, "active", 1)])) }
        _ = try await client()
            .companyChannelMembers(companyID: try NativeID(Admission.company), channelID: try NativeID(Admission.secret))
        let request = try XCTUnwrap(ChannelRouteProtocol.requests.first)
        XCTAssertEqual(request.url?.path,
                       "/api/matrix/v1/companies/" + Admission.company + "/channels/" + Admission.secret + "/members")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.4")
    }

    func testACommandPostsToItsRouteWithTheProfileOnlyForADirectAdd() async throws {
        ChannelRouteProtocol.reply = { _ in (Admission.receipt(operation: "leave")) }
        let requestID = try NativeID("00000000-0000-4000-8000-00000000beef")
        _ = try await client()
            .companyChannelCommand(companyID: try NativeID(Admission.company), channelID: try NativeID(Admission.secret),
                                   requestID: requestID, command: .leave(channelGeneration: 4, admissionGeneration: 3))
        let leave = try XCTUnwrap(ChannelRouteProtocol.requests.last)
        XCTAssertEqual(leave.httpMethod, "POST")
        XCTAssertEqual(leave.url?.path,
                       "/api/matrix/v1/companies/" + Admission.company + "/channels/" + Admission.secret + "/leave")
        XCTAssertEqual(leave.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.4")
        XCTAssertNil(leave.value(forHTTPHeaderField: "Atum-Company-Channel-Command"))

        let added = Data("""
        {"schemaVersion":6,"operation":"add","channelId":"\(Admission.secret)","authorityGeneration":2,"channelGeneration":5,
         "admissions":[{"memberRef":"\(Admission.bao)","state":"active","admissionEpoch":1,"admissionGeneration":1}],"replayed":false}
        """.utf8)
        ChannelRouteProtocol.reply = { _ in (added) }
        _ = try await client()
            .companyChannelCommand(companyID: try NativeID(Admission.company), channelID: try NativeID(Admission.secret),
                                   requestID: requestID, command: .add(memberRef: Admission.bao, channelGeneration: 4))
        let add = try XCTUnwrap(ChannelRouteProtocol.requests.last)
        XCTAssertEqual(add.url?.path,
                       "/api/matrix/v1/companies/" + Admission.company + "/channels/" + Admission.secret + "/members")
        XCTAssertEqual(add.value(forHTTPHeaderField: "Atum-Company-Channel-Command"), "1.1")
    }

    func testACreateNamesNoChannelAndAnyOtherCommandNamesOne() async throws {
        let requestID = try NativeID("00000000-0000-4000-8000-00000000beef")
        do {
            _ = try await client()
                .companyChannelCommand(companyID: try NativeID(Admission.company), channelID: nil, requestID: requestID,
                                       command: .archive(channelGeneration: 4))
            XCTFail("an archive without a channel is not a request")
        } catch let error as CompanyAPIError {
            XCTAssertEqual(error, .invalid)
        }
        XCTAssertTrue(ChannelRouteProtocol.requests.isEmpty, "nothing was sent")
    }

    func testAnEmailInvitationPostsUnder19AndNeverEchoesTheAddress() async throws {
        ChannelRouteProtocol.reply = { _ in
            Data(#"{"schemaVersion":10,"invitationId":"00000000-0000-4000-8000-00000000a11a","state":"accepted","mailStatus":"accepted","expiresAt":1900000000,"replayed":false}"#.utf8)
        }
        let request = try XCTUnwrap(CompanyEmailInvitationCreateRequest(
            requestId: try NativeID("00000000-0000-4000-8000-00000000beef"), email: " colleague@example.com ",
            locale: "vi-VN"))
        _ = try await client()
            .createCompanyEmailInvitation(companyID: try NativeID(Admission.company), request: request)
        let sent = try XCTUnwrap(ChannelRouteProtocol.requests.first)
        XCTAssertEqual(sent.url?.path, "/api/matrix/v1/companies/" + Admission.company + "/email-invitations")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.9")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(body(of: sent))) as? [String: Any])
        XCTAssertEqual(object["email"] as? String, "colleague@example.com")
        XCTAssertEqual(object["locale"] as? String, "vi")
    }
}


// MARK: Review round 2: set-visibility, the history header, group conversion, wire 1.10

extension CompanyChannelAdmissionRouteTests {
    func testSetVisibilityPostsItsOwnRouteUnder14WithoutTheProfile() async throws {
        ChannelRouteProtocol.reply = { _ in
            Data(#"{"schemaVersion":1,"channelId":"\#(Admission.secret)","visibility":"private","channelGeneration":8,"metadataRevision":3,"replayed":false}"#.utf8)
        }
        _ = try await client().companyChannelCommand(
            companyID: try NativeID(Admission.company), channelID: try NativeID(Admission.secret),
            requestID: try NativeID("00000000-0000-4000-8000-00000000beef"),
            command: .setVisibility(visibility: .private, channelGeneration: 7))
        let request = try XCTUnwrap(ChannelRouteProtocol.requests.last)
        XCTAssertEqual(request.url?.path, "/api/matrix/v1/companies/" + Admission.company + "/channels/"
                       + Admission.secret + "/set-visibility")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.4")
        XCTAssertNil(request.value(forHTTPHeaderField: "Atum-Company-Channel-Command"))
    }

    func testTheSingleChannelReadCarriesTheHistoryWarningCapability() async throws {
        ChannelRouteProtocol.reply = { _ in Data(Admission.snapshot().utf8) }
        let plain = try await client().companyAdmittedChannel(companyID: try NativeID(Admission.company),
                                                              channelID: try NativeID(Admission.secret))
        XCTAssertFalse(plain.publishExposesPriorHistory)
        ChannelRouteProtocol.headers = ["Atum-Channel-Publish-Exposes-Prior-History": "true"]
        let advertised = try await client().companyAdmittedChannel(companyID: try NativeID(Admission.company),
                                                                   channelID: try NativeID(Admission.secret))
        XCTAssertTrue(advertised.publishExposesPriorHistory)
    }

    func testGroupConversionPostsConvertAndTheListCarriesItsCapability() async throws {
        let conversation = "18000000-0000-4000-8000-000000000009"
        ChannelRouteProtocol.reply = { request in
            if request.httpMethod == "GET" { return Data(#"{"schemaVersion":6,"conversations":[]}"#.utf8) }
            return Data(#"{"schemaVersion":1,"channelId":"\#(conversation)","roomId":"!original:example","channelGeneration":2,"replayed":false}"#.utf8)
        }
        ChannelRouteProtocol.headers = ["Atum-Group-DM-Conversion": "true"]
        let directory = try await client().companyConversations(companyID: try NativeID(Admission.company))
        XCTAssertTrue(directory.groupConversion)
        let request = try XCTUnwrap(CompanyConversationConvertRequest(
            requestId: try NativeID("00000000-0000-4000-8000-00000000beef"), expectedConversationGeneration: 3,
            displayName: "Launch", memberRef: Admission.bao))
        let answer = try await client().convertCompanyConversation(
            companyID: try NativeID(Admission.company), conversationID: try NativeID(conversation), request: request)
        XCTAssertEqual(answer.roomId, "!original:example")
        let post = try XCTUnwrap(ChannelRouteProtocol.requests.last)
        XCTAssertEqual(post.url?.path, "/api/matrix/v1/companies/" + Admission.company + "/conversations/"
                       + conversation + "/convert")
        XCTAssertEqual(post.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.5")
    }

    func testADirectoryInvitationPostsUnder110() async throws {
        ChannelRouteProtocol.reply = { _ in
            Data("""
            {"schemaVersion":11,"authorityGeneration":3,"replayed":false,"invitation":{
             "id":"00000000-0000-4000-8000-00000000a11a","companyId":"\(Admission.company)","targetHandle":null,
             "role":"member","state":"pending","createdAt":1,"expiresAt":2,
             "inviter":{"handle":null,"displayName":null},
             "supersededByInvitationId":null}}
            """.utf8)
        }
        try await client().inviteToCompany(companyID: try NativeID(Admission.company),
                                           requestID: try NativeID("00000000-0000-4000-8000-00000000beef"),
                                           memberMatrixUser: try NativeMatrixUser("@bao:example.test"))
        let post = try XCTUnwrap(ChannelRouteProtocol.requests.last)
        XCTAssertEqual(post.url?.path, "/api/matrix/v1/companies/" + Admission.company + "/invitations")
        XCTAssertEqual(post.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.10")
    }
}

private final class ChannelRouteProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: ((URLRequest) -> Data)?
    nonisolated(unsafe) private static var observed: [URLRequest] = []
    nonisolated(unsafe) private static var extraHeaders: [String: String] = [:]

    /// Response headers added to every answer (a capability flag under test).
    static var headers: [String: String] {
        get { lock.withLock { extraHeaders } }
        set { lock.withLock { extraHeaders = newValue } }
    }

    static var reply: ((URLRequest) -> Data)? {
        get { lock.withLock { handler } }
        set { lock.withLock { handler = newValue } }
    }
    static var requests: [URLRequest] { lock.withLock { observed } }
    static func reset() { lock.withLock { handler = nil; observed = []; extraHeaders = [:] } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "api.atumplatform.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let action = Self.lock.withLock { () -> ((URLRequest) -> Data)? in
            Self.observed.append(request)
            return Self.handler
        }
        guard let action else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let data = action(request)
        let fields = ["Content-Type": "application/json"].merging(Self.headers) { first, _ in first }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                       headerFields: fields)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
