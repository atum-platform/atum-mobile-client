import AtumChat
import Foundation
import XCTest
@testable import AtumNativeAPI

private func mac(_ index: Int) -> NativeID {
    try! NativeID(String(format: "%08d-0000-4000-8000-000000000000", index))
}

// MARK: - Client

private final class PriorityStub: URLProtocol {
    struct Seen: Sendable { let method: String, path: String, headers: [String: String], body: Data }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var answers: [(Int, String)] = []
    nonisolated(unsafe) private static var requests: [Seen] = []

    static func script(_ next: [(Int, String)]) { lock.withLock { answers = next; requests = [] } }
    static var seen: [Seen] { lock.withLock { requests } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(buffer, count: count) }
        }
        let seen = Seen(method: request.httpMethod ?? "", path: request.url?.path ?? "",
                        headers: request.allHTTPHeaderFields ?? [:], body: body)
        let answer: (Int, String)? = Self.lock.withLock {
            Self.requests.append(seen)
            return Self.answers.isEmpty ? nil : Self.answers.removeFirst()
        }
        guard let answer else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: answer.0, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json", "Cache-Control": "no-store"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class WorkRelayPriorityClientTests: XCTestCase {
    private func client() -> NativeDomainClient {
        NativeDomainClient(testAuthorization: { _ in "native-token" }, protocolClasses: [PriorityStub.self])
    }

    private func body(_ revision: String, _ order: [NativeID]) -> String {
        "{\"revision\":\(revision),\"deviceOrder\":[\(order.map { "\"\($0.rawValue)\"" }.joined(separator: ","))]}"
    }

    private func failure(_ call: () async throws -> Void) async -> WorkRelayPriorityFailure? {
        do { try await call(); return nil } catch { return error as? WorkRelayPriorityFailure }
    }

    private func object(_ data: Data) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    func testReadSendsTheClosedBodyAndReadsAbsentAndSavedOrders() async throws {
        PriorityStub.script([(200, body("0", [])), (200, body("7", [mac(2), mac(1)])), (200, body("8", []))])
        let absent = try await client().workRelayPriority()
        XCTAssertEqual(absent, try WorkRelayPriority(revision: 0, deviceOrder: []))
        XCTAssertTrue(absent.isAutomatic)
        let saved = try await client().workRelayPriority()
        XCTAssertEqual(saved.revision, 7)
        XCTAssertEqual(saved.deviceOrder, [mac(2), mac(1)])
        // Reset keeps its revision.
        let cleared = try await client().workRelayPriority()
        XCTAssertEqual(cleared.revision, 8)
        XCTAssertTrue(cleared.isAutomatic)

        let request = try XCTUnwrap(PriorityStub.seen.first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertTrue(request.path.hasSuffix("/device-services"))
        XCTAssertEqual(try object(request.body), ["operation": "work_relay_priority_read"])
        XCTAssertNil(request.headers["x-atum-work-selection-device"])
    }

    func testSetSendsTheWholeOrderAtItsRevision() async throws {
        PriorityStub.script([(200, body("8", [mac(1), mac(2)])), (200, body("9", []))])
        let saved = try await client().setWorkRelayPriority([mac(1), mac(2)], expectedRevision: 7)
        XCTAssertEqual(saved, .saved(try WorkRelayPriority(revision: 8, deviceOrder: [mac(1), mac(2)])))
        let reset = try await client().setWorkRelayPriority([], expectedRevision: 8)
        XCTAssertEqual(reset, .saved(try WorkRelayPriority(revision: 9, deviceOrder: [])))
        XCTAssertEqual(try object(PriorityStub.seen[0].body),
                       ["operation": "work_relay_priority_set", "expectedRevision": 7,
                        "deviceOrder": [mac(1).rawValue, mac(2).rawValue]])
        XCTAssertEqual(try object(PriorityStub.seen[1].body),
                       ["operation": "work_relay_priority_set", "expectedRevision": 8, "deviceOrder": [String]()])
    }

    func testSixteenMacsAreTheCapAndABadOrderIsNeverSent() async throws {
        let sixteen = (1...16).map(mac)
        PriorityStub.script([(200, body("1", sixteen))])
        let saved = try await client().setWorkRelayPriority(sixteen, expectedRevision: 0)
        XCTAssertEqual(saved, .saved(try WorkRelayPriority(revision: 1, deviceOrder: sixteen)))
        PriorityStub.script([])
        for (order, revision) in [((1...17).map(mac), Int64(1)), ([mac(1), mac(1)], 1), ([mac(1)], -1),
                                  ([mac(1)], NativeAPI.maximumInteger + 1)] {
            let refused = await failure { _ = try await client().setWorkRelayPriority(order, expectedRevision: revision) }
            XCTAssertEqual(refused, .invalid)
        }
        XCTAssertTrue(PriorityStub.seen.isEmpty)
    }

    func testAnythingOutsideTheContractFailsAndNeverReadsAsAutomatic() async {
        let id = mac(1).rawValue
        for bad in ["", "{}", "[]", "null", "{\"revision\":1}", "{\"deviceOrder\":[]}",
                    "{\"revision\":1,\"deviceOrder\":null}", "{\"revision\":\"1\",\"deviceOrder\":[]}",
                    "{\"revision\":1.5,\"deviceOrder\":[]}", "{\"revision\":-1,\"deviceOrder\":[]}",
                    "{\"revision\":9007199254740992,\"deviceOrder\":[]}",
                    "{\"revision\":1,\"deviceOrder\":[],\"more\":1}",
                    "{\"revision\":0,\"deviceOrder\":[\"\(id)\"]}",
                    "{\"revision\":1,\"deviceOrder\":[\"\(id)\",\"\(id)\"]}",
                    "{\"revision\":1,\"deviceOrder\":[\"studio-mac\"]}",
                    "{\"revision\":1,\"deviceOrder\":[\"AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA\"]}",
                    body("1", (1...17).map(mac))] {
            PriorityStub.script([(200, bad)])
            let read = await failure { _ = try await client().workRelayPriority() }
            XCTAssertEqual(read, .unavailable, bad)
        }
    }

    func testStatusesStayApart() async throws {
        for (status, expected) in [(400, WorkRelayPriorityFailure.invalid), (403, .denied), (503, .unavailable), (500, .unavailable)] {
            PriorityStub.script([(status, "{\"error\":\"x\"}")])
            let read = await failure { _ = try await client().workRelayPriority() }
            XCTAssertEqual(read, expected, "read \(status)")
            PriorityStub.script([(status, "{\"error\":\"x\"}")])
            let write = await failure { _ = try await client().setWorkRelayPriority([mac(1)], expectedRevision: 1) }
            XCTAssertEqual(write, expected, "write \(status)")
            XCTAssertEqual(PriorityStub.seen.count, 1)
        }
        PriorityStub.script([(409, "{\"error\":\"matrix_conflict\"}")])
        let stale = try await client().setWorkRelayPriority([mac(1)], expectedRevision: 1)
        XCTAssertEqual(stale, .conflict)
        XCTAssertEqual(PriorityStub.seen.count, 1, "a stale write is never resent")
        // No connection.
        PriorityStub.script([])
        let offline = await failure { _ = try await client().workRelayPriority() }
        XCTAssertEqual(offline, .unavailable)
    }

    func testAnAnswerForAnotherOrderIsNotASave() async {
        PriorityStub.script([(200, body("8", [mac(2)]))])
        let answer = await failure { _ = try await client().setWorkRelayPriority([mac(1)], expectedRevision: 7) }
        XCTAssertEqual(answer, .unavailable)
    }

    func testMacsAreTheActiveOnesAndAnUnreadableListIsNotAnEmptyOne() async throws {
        func row(_ index: Int, _ extra: String) -> String { "{\"deviceServiceId\":\"\(mac(index).rawValue)\"\(extra)}" }
        PriorityStub.script([(200, "{\"deviceServices\":[" + [
            row(1, ",\"displayName\":\"Studio Mac\",\"platform\":\"macos\",\"state\":\"active\""),
            row(2, ",\"displayName\":\"Phone\",\"platform\":\"ios\",\"state\":\"active\""),
            row(3, ",\"displayName\":\"Old Mac\",\"platform\":\"macos\",\"state\":\"revoked\""),
            row(4, ",\"displayName\":\"\(mac(4).rawValue)\""), "{\"other\":1}",
        ].joined(separator: ",") + "]}"), (200, "{\"deviceServices\":[{\"other\":1}]}"), (200, "{\"deviceServices\":[]}")])
        let macs = try await client().workMacs()
        XCTAssertEqual(macs, [WorkMac(id: mac(1), name: "Studio Mac"), WorkMac(id: mac(4), name: nil)])
        do {
            _ = try await client().workMacs()
            XCTFail("an unreadable list")
        } catch {}
        let none = try await client().workMacs()
        XCTAssertEqual(none, [])
    }

    func testAnExclusiveMacIsReadWithItsOwnCapabilityHeader() async throws {
        PriorityStub.script([
            (200, "{\"revision\":3,\"selection\":{\"deviceServiceId\":\"\(mac(2).rawValue)\"}}"),
            (200, "{\"revision\":3,\"selection\":{\"provider\":\"x\"}}"), (200, "{\"revision\":3,\"selection\":null}"),
        ])
        let pinned = try await client().workSelectionPin(agentPrincipal: mac(50))
        XCTAssertEqual(pinned, mac(2))
        for _ in 0..<2 {
            let none = try await client().workSelectionPin(agentPrincipal: mac(50))
            XCTAssertNil(none)
        }
        let headers = try XCTUnwrap(PriorityStub.seen.first?.headers)
        XCTAssertEqual(headers.first { $0.key.lowercased() == "x-atum-work-selection-device" }?.value, "1")
    }

    func testCompanyOnlyIsReadOnlyFromItsOwnFactAboutThatMac() async throws {
        func fact(_ index: Int, _ value: String) -> (Int, String) {
            (200, "{\"deviceServiceId\":\"\(mac(index).rawValue)\",\"companyHost\":\(value)}")
        }
        PriorityStub.script([fact(1, "true"), fact(1, "false"), fact(2, "true"), fact(1, "null")])
        let restricted = try await client().workMacIsCompanyOnly(mac(1))
        XCTAssertTrue(restricted)
        let open = try await client().workMacIsCompanyOnly(mac(1))
        XCTAssertFalse(open)
        for label in ["another Mac's answer", "no answer"] {
            do {
                _ = try await client().workMacIsCompanyOnly(mac(1))
                XCTFail(label)
            } catch {}
        }
    }
}

// MARK: - Store

@MainActor
private final class ScriptedPriorityAPI: WorkRelayPriorityAPI {
    var order: Result<WorkRelayPriority, any Error>
    var macs: Result<[WorkMac], any Error> = .success([1, 2, 3].map { WorkMac(id: mac($0), name: "Mac \($0)") })
    var liveness: Result<[NativeID: WorkMobileSyncLivenessState], any Error> = .success([:])
    var restricted: [NativeID: Bool] = [:]
    var pinned: NativeID?
    /// Nil saves as the platform does; else this answer.
    var write: Result<WorkRelayPriorityWriteResult, any Error>?
    /// Another device's save, landing just before this one's.
    var beforeWrite: (() -> Void)?
    var hold: CheckedContinuation<Void, Never>?
    var holdsReads = false, holdsWrites = false
    private(set) var writes: [([NativeID], Int64)] = []
    private(set) var reads = 0, macReads = 0

    init(revision: Int64 = 0, _ order: [NativeID] = []) {
        self.order = Result { try WorkRelayPriority(revision: revision, deviceOrder: order) }
    }

    func release() { hold?.resume(); hold = nil }

    func workRelayPriority(isCurrent: @escaping NativeDispatchGate) async throws -> WorkRelayPriority {
        reads += 1
        let answer = order
        if holdsReads { await withCheckedContinuation { hold = $0 } }
        return try answer.get()
    }

    func setWorkRelayPriority(_ next: [NativeID], expectedRevision: Int64,
                              isCurrent: @escaping NativeDispatchGate) async throws -> WorkRelayPriorityWriteResult {
        writes.append((next, expectedRevision))
        if holdsWrites { await withCheckedContinuation { hold = $0 } }
        beforeWrite?()
        if let write { return try write.get() }
        guard try order.get().revision == expectedRevision else { return .conflict }
        let saved = try WorkRelayPriority(revision: expectedRevision + 1, deviceOrder: next)
        order = .success(saved)
        return .saved(saved)
    }

    func workMacs(isCurrent: @escaping NativeDispatchGate) async throws -> [WorkMac] {
        macReads += 1
        return try macs.get()
    }

    func workMacLiveness(isCurrent: @escaping NativeDispatchGate) async throws -> [NativeID: WorkMobileSyncLivenessState] {
        try liveness.get()
    }

    func workMacIsCompanyOnly(_ id: NativeID, isCurrent: @escaping NativeDispatchGate) async throws -> Bool {
        guard let value = restricted[id] else { throw NativeDomainClientFailure.invalidResponse }
        return value
    }

    func workSelectionPin(agentPrincipal: NativeID, isCurrent: @escaping NativeDispatchGate) async throws -> NativeID? {
        pinned
    }
}

@available(macOS 14.0, *)
@MainActor
final class WorkRelayPriorityStoreTests: XCTestCase {
    private func loaded(_ api: ScriptedPriorityAPI) async -> WorkRelayPriorityStore {
        let store = WorkRelayPriorityStore()
        store.bind(api)
        await store.load()
        return store
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<10_000 where !condition() { await Task.yield() }
        XCTAssertTrue(condition())
    }

    func testAutomaticIsShownOnlyAfterAVerifiedRead() async {
        let store = await loaded(ScriptedPriorityAPI())
        XCTAssertEqual(store.phase, .loaded)
        XCTAssertTrue(store.isAutomatic)
        XCTAssertEqual(store.savedOrder, [])
        XCTAssertFalse(store.showsPartialNote)
        XCTAssertEqual(store.unlistedRows.map(\.id), [mac(1), mac(2), mac(3)])

        let api = ScriptedPriorityAPI()
        for (failure, phase) in [(WorkRelayPriorityFailure.unavailable, WorkRelayPriorityStore.Phase.readFailed),
                                 (.invalid, .readFailed), (.unauthenticated, .readFailed), (.denied, .denied)] {
            api.order = .failure(failure)
            let failed = await loaded(api)
            XCTAssertEqual(failed.phase, phase)
            XCTAssertFalse(failed.isAutomatic)
            XCTAssertFalse(failed.hasNoMacs)
            XCTAssertNil(failed.savedOrder)
            XCTAssertNil(failed.resetToAutomatic(), "nothing is saved over an order not read")
        }
        XCTAssertTrue(api.writes.isEmpty)
    }

    func testARefreshThatFailsDropsTheOldOrderInsteadOfKeepingOrClearingIt() async {
        let api = ScriptedPriorityAPI(revision: 4, [mac(2)])
        let store = await loaded(api)
        XCTAssertEqual(store.savedOrder, [mac(2)])
        api.order = .failure(WorkRelayPriorityFailure.unavailable)
        await store.load()
        XCTAssertEqual(store.phase, .readFailed)
        XCTAssertNil(store.savedOrder)
        api.order = .success(try! WorkRelayPriority(revision: 4, deviceOrder: [mac(2)]))
        await store.load()
        XCTAssertEqual(store.savedOrder, [mac(2)])
    }

    func testNoMacsNeedsASuccessfulList() async {
        let api = ScriptedPriorityAPI()
        api.macs = .success([])
        let empty = await loaded(api)
        XCTAssertTrue(empty.hasNoMacs)
        api.macs = .failure(NativeDomainClientFailure.invalidResponse)
        let failed = await loaded(api)
        XCTAssertEqual(failed.phase, .readFailed)
        XCTAssertFalse(failed.hasNoMacs)
    }

    func testAPartialOrderRanksItsMacsAndNamesTheRestAsTriedLast() async {
        let store = await loaded(ScriptedPriorityAPI(revision: 2, [mac(3), mac(1)]))
        XCTAssertEqual(store.listedRows.map(\.rank), [1, 2])
        XCTAssertEqual(store.listedRows.map(\.name), ["Mac 3", "Mac 1"])
        XCTAssertEqual(store.unlistedRows.map(\.id), [mac(2)])
        XCTAssertTrue(store.showsPartialNote)
    }

    func testStateAndCompanyPolicyAreNeverReadFromEachOther() async {
        let api = ScriptedPriorityAPI(revision: 1, [mac(1), mac(2), mac(3)])
        api.liveness = .success([mac(1): .offline, mac(2): .sleeping, mac(3): .online])
        api.restricted = [mac(1): false, mac(3): true]
        let store = await loaded(api)
        XCTAssertEqual(store.listedRows.map(\.badges), [
            [.priorityOffline], [.priorityAsleep, .priorityStatusUnknown], [.priorityOnline, .priorityCompanyOnly],
        ])
        // Nothing reported at all: unknown, not offline, asleep or company-only.
        api.liveness = .failure(WorkMobileSyncError.transportUnavailable)
        api.restricted = [:]
        await store.load()
        XCTAssertEqual(store.listedRows.map(\.badges), Array(repeating: [.priorityStatusUnknown], count: 3))
        XCTAssertEqual(store.listedRows.map(\.companyRestricted), [nil, nil, nil])
    }

    func testARestrictedMacCanLeaveTheListButNotJoinIt() async throws {
        let api = ScriptedPriorityAPI(revision: 1, [mac(1), mac(2)])
        api.restricted = [mac(1): true, mac(2): false, mac(3): false]
        let store = await loaded(api)
        await store.remove(mac(1))?.value
        XCTAssertEqual(store.savedOrder, [mac(2)])
        let row = try XCTUnwrap(store.unlistedRows.first { $0.id == mac(1) })
        XCTAssertFalse(store.canAdd(row))
        XCTAssertNil(store.add(mac(1)))
        await store.add(mac(3))?.value
        XCTAssertEqual(store.savedOrder, [mac(2), mac(3)])
        XCTAssertFalse(store.showsPartialNote, "only a Mac that could answer is worth the note")
    }

    func testMoveButtonsAndDragSaveTheSameOrders() async {
        let api = ScriptedPriorityAPI(revision: 1, [mac(1), mac(2), mac(3)])
        let store = await loaded(api)
        XCTAssertFalse(store.canMove(mac(1), by: -1))
        XCTAssertFalse(store.canMove(mac(3), by: 1))
        XCTAssertNil(store.move(mac(1), by: -1))

        let save = store.move(mac(3), by: -1)
        XCTAssertEqual(store.order, [mac(1), mac(3), mac(2)], "on screen at once")
        XCTAssertEqual(store.savedOrder, [mac(1), mac(2), mac(3)], "but not claimed as saved")
        XCTAssertTrue(store.isSaving)
        XCTAssertNil(store.move(mac(1), by: 1), "one save at a time")
        await save?.value
        XCTAssertEqual(store.notice, .savedPendingSync)

        // SwiftUI's drag to the end: the destination counts the dragged row.
        await store.move(fromOffsets: [0], toOffset: 3)?.value
        XCTAssertEqual(store.savedOrder, [mac(3), mac(2), mac(1)])
        await store.move(fromOffsets: [2], toOffset: 0)?.value
        XCTAssertEqual(store.savedOrder, [mac(1), mac(3), mac(2)])
        XCTAssertNil(store.move(fromOffsets: [1], toOffset: 1), "a drop in place saves nothing")
        XCTAssertNil(store.move(fromOffsets: [9], toOffset: 0))
        XCTAssertEqual(api.writes.map(\.1), [1, 2, 3], "each at the revision just confirmed")
    }

    func testResetSendsAnEmptyOrderAtTheCurrentRevisionAndKeepsIt() async {
        let api = ScriptedPriorityAPI(revision: 5, [mac(1)])
        let store = await loaded(api)
        await store.resetToAutomatic()?.value
        XCTAssertEqual(api.writes.map(\.0), [[]])
        XCTAssertEqual(api.writes.map(\.1), [5])
        XCTAssertTrue(store.isAutomatic)
        await store.add(mac(2))?.value
        XCTAssertEqual(api.writes.map(\.1), [5, 6])
    }

    func testAStaleSaveLoadsTheLatestOrderAndIsNeverResent() async {
        let api = ScriptedPriorityAPI(revision: 5, [mac(1), mac(2)])
        let store = await loaded(api)
        api.beforeWrite = { api.order = .success(try! WorkRelayPriority(revision: 6, deviceOrder: [mac(3)])) }
        await store.remove(mac(1))?.value
        XCTAssertEqual(store.notice, .conflict)
        XCTAssertEqual(store.savedOrder, [mac(3)], "the other device's order stands")
        XCTAssertEqual(api.writes.count, 1)
        XCTAssertNil(store.retrySave())
        // The next edit starts from what was loaded.
        api.beforeWrite = nil
        await store.add(mac(1))?.value
        XCTAssertEqual(store.savedOrder, [mac(3), mac(1)])
        XCTAssertEqual(api.writes.last?.1, 6)
    }

    func testAConflictWhoseReloadFailsShowsTheReadError() async {
        let api = ScriptedPriorityAPI(revision: 5, [mac(1)])
        let store = await loaded(api)
        api.write = .success(.conflict)
        api.order = .failure(WorkRelayPriorityFailure.unavailable)
        await store.resetToAutomatic()?.value
        XCTAssertEqual(store.phase, .readFailed)
        XCTAssertFalse(store.isAutomatic)
    }

    func testAFailedSaveKeepsThePreviousOrderAndRetriesTheSameOne() async {
        let api = ScriptedPriorityAPI(revision: 5, [mac(1), mac(2)])
        let store = await loaded(api)
        api.write = .failure(WorkRelayPriorityFailure.unavailable)
        await store.move(mac(2), by: -1)?.value
        XCTAssertEqual(store.notice, .writeFailed)
        XCTAssertEqual(store.order, [mac(1), mac(2)])
        api.write = nil
        await store.retrySave()?.value
        XCTAssertEqual(store.savedOrder, [mac(2), mac(1)])
        XCTAssertEqual(store.notice, .savedPendingSync)
    }

    func testASaveWhoseAnswerWasLostIsReadBackNotGuessed() async {
        let api = ScriptedPriorityAPI(revision: 5, [mac(1), mac(2)])
        let store = await loaded(api)
        api.write = .failure(WorkRelayPriorityFailure.unavailable)
        api.beforeWrite = { api.order = .success(try! WorkRelayPriority(revision: 6, deviceOrder: [mac(2), mac(1)])) }
        await store.move(mac(2), by: -1)?.value
        XCTAssertEqual(store.notice, .savedPendingSync, "it had landed")
        XCTAssertEqual(store.savedOrder, [mac(2), mac(1)])
    }

    func testADeniedSaveClosesTheList() async {
        let api = ScriptedPriorityAPI(revision: 5, [mac(1)])
        let store = await loaded(api)
        api.write = .failure(WorkRelayPriorityFailure.denied)
        await store.resetToAutomatic()?.value
        XCTAssertEqual(store.phase, .denied)
        XCTAssertFalse(store.isAutomatic)
    }

    func testALateReadOfAnotherAccountIsDropped() async {
        let first = ScriptedPriorityAPI(revision: 5, [mac(1)])
        first.holdsReads = true
        let store = WorkRelayPriorityStore()
        store.bind(first)
        let late = Task { await store.load() }
        await wait { first.hold != nil }
        let second = ScriptedPriorityAPI(revision: 2, [mac(2)])
        store.bind(second)
        await store.load()
        first.release()
        await late.value
        XCTAssertEqual(store.savedOrder, [mac(2)])
        XCTAssertEqual(store.phase, .loaded)
    }

    func testALateSaveAfterSignOutChangesNothing() async {
        let api = ScriptedPriorityAPI(revision: 5, [mac(1), mac(2)])
        let store = await loaded(api)
        XCTAssertEqual(store.macNames[mac(1).rawValue], "Mac 1")
        api.holdsWrites = true
        let save = store.move(mac(2), by: -1)
        await wait { api.hold != nil }
        let generation = store.generation
        store.reset()
        XCTAssertGreaterThan(store.generation, generation)
        api.release()
        await save?.value
        XCTAssertEqual(store.phase, .idle)
        XCTAssertNil(store.savedOrder)
        XCTAssertNil(store.notice)
        XCTAssertFalse(store.isSaving)
        XCTAssertEqual(store.macNames, [:], "no chat keeps the old account's Mac names")
        await store.load()
        XCTAssertEqual(store.phase, .idle)
    }

    func testChatNamesAreReadOnceAndOnceMoreForAMacNotListedYet() async {
        let api = ScriptedPriorityAPI()
        let store = WorkRelayPriorityStore()
        store.bind(api)
        await store.loadMacNames(including: mac(1).rawValue)
        await store.loadMacNames(including: mac(2).rawValue)
        XCTAssertEqual(api.macReads, 1)
        for _ in 0..<3 { await store.loadMacNames(including: mac(9).rawValue) }
        XCTAssertEqual(api.macReads, 2)
        XCTAssertNil(store.macNames[mac(9).rawValue])
        XCTAssertEqual(store.phase, .idle, "names alone say nothing of the order")
        XCTAssertFalse(store.isAutomatic)
    }

    func testAnExclusiveMacIsNamedWhenItCanBe() async {
        let api = ScriptedPriorityAPI()
        let store = await loaded(api)
        let none = await store.pin(agentPrincipal: mac(50))
        XCTAssertNil(none)
        api.pinned = mac(2)
        let named = await store.pin(agentPrincipal: mac(50))
        XCTAssertEqual(named, .init(deviceServiceID: mac(2), macName: "Mac 2"))
        api.pinned = mac(9)
        let unnamed = await store.pin(agentPrincipal: mac(50))
        XCTAssertEqual(unnamed, .init(deviceServiceID: mac(9), macName: nil))
    }

    func testRanksJoinByTheFullDeviceID() {
        let order = [mac(2), mac(1)]
        let ranks = WorkMacRanks(order)
        XCTAssertEqual(ranks.rank(mac(2).rawValue), 1)
        XCTAssertNil(ranks.rank(String(mac(2).rawValue.prefix(8))))
        let hosts = [3, 1, 4, 2].map { mac($0).rawValue }
        XCTAssertEqual(ranks.sorted(hosts) { $0 }, [2, 1, 3, 4].map { mac($0).rawValue })
        XCTAssertEqual(WorkMacRanks(nil).sorted(hosts) { $0 }, hosts)
    }
}
