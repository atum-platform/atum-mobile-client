@testable import AtumMobile
import XCTest

@MainActor
final class FirstRunIntegrationTests: XCTestCase {
    func testMarkerRecordUsesCanonicalV2KeysAndCompletionPayload() throws {
        XCTAssertEqual(FirstRunMarkerRecord.v2EventType, "io.atum.onboarding.first_run.v2")
        XCTAssertEqual(FirstRunMarkerRecord.legacyV1EventType, "io.atum.onboarding.first_run")

        let json = try XCTUnwrap(FirstRunMarkerRecord.phoneCompletionAnswerJSON(
            nowMilliseconds: 1_760_000_000_000
        ))
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        )
        XCTAssertEqual(object["v"] as? Int, 2)
        XCTAssertEqual(object["state"] as? String, "done")
        XCTAssertNil(object["folders"], "phone never writes legacy v1 folders payload")
        XCTAssertEqual((object["at"] as? NSNumber)?.int64Value, 1_760_000_000_000)
        XCTAssertNil(FirstRunMarkerRecord.phoneCompletionAnswerJSON(nowMilliseconds: -1))
    }

    func testMarkerRecordStateResolutionMatrixMatchesDesktopContract() {
        let v2Open = #"{"v":2,"state":"open","at":1}"#
        let v2OpenEnvelope = #"{"type":"io.atum.onboarding.first_run.v2","content":{"v":2,"state":"open","at":1}}"#
        let v2Done = #"{"v":2,"state":"done","at":2}"#
        let v2Dismissed = #"{"v":2,"state":"dismissed","at":3}"#
        let legacyV1 = #"{"v":1,"folders":"declined","at":1}"#

        XCTAssertNil(FirstRunMarkerRecord.welcomeV2State(from: nil))
        XCTAssertEqual(FirstRunMarkerRecord.welcomeV2State(from: v2Open), .open)
        XCTAssertEqual(FirstRunMarkerRecord.welcomeV2State(from: v2OpenEnvelope), .open)
        XCTAssertEqual(FirstRunMarkerRecord.welcomeV2State(from: v2Done), .done)
        XCTAssertEqual(FirstRunMarkerRecord.welcomeV2State(from: v2Dismissed), .dismissed)
        for malformed in ["{}", "not json", #"{"v":1,"state":"open"}"#, #"{"v":3,"state":"open"}"#,
                          #"{"v":true,"state":"open"}"#, #"{"v":2.5,"state":"open"}"#,
                          #"{"v":2,"state":"future"}"#] {
            XCTAssertEqual(FirstRunMarkerRecord.welcomeV2State(from: malformed), .done, malformed)
        }

        XCTAssertEqual(FirstRunMarkerRecord.state(v2Content: nil, legacyV1Content: nil), .unseen)
        XCTAssertEqual(FirstRunMarkerRecord.state(v2Content: nil, legacyV1Content: legacyV1), .answered)
        XCTAssertEqual(FirstRunMarkerRecord.state(v2Content: nil, legacyV1Content: "unreadable"), .answered)
        XCTAssertEqual(FirstRunMarkerRecord.state(v2Content: v2Open, legacyV1Content: nil), .unseen)
        XCTAssertEqual(FirstRunMarkerRecord.state(v2Content: v2Done, legacyV1Content: nil), .answered)
        XCTAssertEqual(FirstRunMarkerRecord.state(v2Content: v2Dismissed, legacyV1Content: nil), .answered)
        XCTAssertEqual(FirstRunMarkerRecord.state(v2Content: "not json", legacyV1Content: nil), .answered)
        XCTAssertEqual(FirstRunMarkerRecord.state(v2Content: #"{"v":3,"state":"open"}"#, legacyV1Content: nil),
                       .answered)
        // Mixed rollout state: Desktop writes legacy `v1` first and suppresses via its `v1` gate.
        // If `v2` stays `open` while `v1` is present, iOS must resolve `.answered` without rewriting.
        XCTAssertEqual(FirstRunMarkerRecord.state(v2Content: v2Open, legacyV1Content: legacyV1), .answered)
        XCTAssertEqual(FirstRunMarkerRecord.state(v2Content: v2Done, legacyV1Content: legacyV1), .answered)
    }

    func testPreSyncAndOfflineAccountDataIsNotAuthoritative() {
        XCTAssertFalse(FirstRunMarkerReadiness.canRead(sessionReady: true,
                                                       completedInitialSync: false,
                                                       syncHealthy: true))
        XCTAssertFalse(FirstRunMarkerReadiness.canRead(sessionReady: false,
                                                       completedInitialSync: true,
                                                       syncHealthy: true))
        XCTAssertFalse(FirstRunMarkerReadiness.canRead(sessionReady: true,
                                                       completedInitialSync: true,
                                                       syncHealthy: false))
        XCTAssertTrue(FirstRunMarkerReadiness.canRead(sessionReady: true,
                                                      completedInitialSync: true,
                                                      syncHealthy: true))
    }

    func testMarkerRefreshNeverTurnsAnAnswerBackIntoAnOffer() async {
        var v2Content: String? = nil
        var legacyV1Content: String? = nil
        var current = true
        let coordinator = FirstRunMarkerCoordinator(io: .init(
            readV2: { v2Content },
            readLegacyV1: { legacyV1Content },
            writeV2: { _ in XCTFail("refresh never writes") },
            isCurrent: { current },
            nowMilliseconds: { 1 }
        ))

        await coordinator.refresh()
        XCTAssertEqual(coordinator.state, .unseen)

        v2Content = #"{"v":2,"state":"open","at":1}"#
        await coordinator.refresh()
        XCTAssertEqual(coordinator.state, .unseen)

        v2Content = #"{"v":2,"state":"done","at":2}"#
        await coordinator.refresh()
        XCTAssertEqual(coordinator.state, .answered)

        v2Content = nil
        legacyV1Content = nil
        await coordinator.refresh()
        XCTAssertEqual(coordinator.state, .answered,
                       "a synced answer stays answered through later missing reads")

        current = false
        v2Content = #"{"v":2,"state":"open","at":3}"#
        await coordinator.refresh()
        XCTAssertEqual(coordinator.state, .answered,
                       "a stale refresh never publishes into a newer context")
    }

    func testMarkerReadFailureOnEitherKeyIsUnknownRatherThanAnOffer() async {
        struct Refused: Error {}
        for failV2 in [true, false] {
            let coordinator = FirstRunMarkerCoordinator(io: .init(
                readV2: {
                    if failV2 { throw Refused() }
                    return nil
                },
                readLegacyV1: {
                    if !failV2 { throw Refused() }
                    return nil
                },
                writeV2: { _ in XCTFail("refresh never writes") },
                isCurrent: { true },
                nowMilliseconds: { 1 }
            ))

            await coordinator.refresh()
            XCTAssertEqual(coordinator.state, .unknown)
        }
    }

    func testAnswerTransitionsOpenAndAbsentToV2DoneAndPreservesTerminalOrLegacyAccounts() async throws {
        // v2 open -> writes v2 done.
        var openWritten: [String] = []
        let openCoordinator = FirstRunMarkerCoordinator(io: .init(
            readV2: { #"{"v":2,"state":"open","at":1}"# },
            readLegacyV1: { nil },
            writeV2: { openWritten.append($0) },
            isCurrent: { true },
            nowMilliseconds: { 100 }
        ))
        try await openCoordinator.answer()
        XCTAssertEqual(openWritten, [#"{"v":2,"state":"done","at":100}"#])
        XCTAssertEqual(openCoordinator.state, .answered)

        // Both absent -> writes v2 done.
        var freshWritten: [String] = []
        let freshCoordinator = FirstRunMarkerCoordinator(io: .init(
            readV2: { nil },
            readLegacyV1: { nil },
            writeV2: { freshWritten.append($0) },
            isCurrent: { true },
            nowMilliseconds: { 200 }
        ))
        try await freshCoordinator.answer()
        XCTAssertEqual(freshWritten, [#"{"v":2,"state":"done","at":200}"#])
        XCTAssertEqual(freshCoordinator.state, .answered)

        // Terminal v2 states, legacy v1-only accounts, and mixed (v2: open + legacy v1 present)
        // latch answered with zero writes.
        let preservedCases: [(v2: String?, v1: String?)] = [
            (#"{"v":2,"state":"done","at":1}"#, nil),
            (#"{"v":2,"state":"dismissed","at":1}"#, nil),
            ("unreadable-future", nil),
            (#"{"v":3,"state":"open","at":1}"#, nil),
            (nil, #"{"v":1,"folders":"allowed","at":1}"#),
            (#"{"v":2,"state":"open","at":1}"#, #"{"v":1,"folders":"declined","at":1}"#),
        ]
        for (v2, v1) in preservedCases {
            var writes = 0
            let coordinator = FirstRunMarkerCoordinator(io: .init(
                readV2: { v2 },
                readLegacyV1: { v1 },
                writeV2: { _ in writes += 1 },
                isCurrent: { true },
                nowMilliseconds: { 300 }
            ))
            try await coordinator.answer()
            XCTAssertEqual(writes, 0)
            XCTAssertEqual(coordinator.state, .answered)
        }

        // Offline / pre-sync (!isCurrent) refuses writes completely.
        var offlineReads = 0
        var offlineWrites = 0
        let offlineCoordinator = FirstRunMarkerCoordinator(io: .init(
            readV2: { offlineReads += 1; return nil },
            readLegacyV1: { offlineReads += 1; return nil },
            writeV2: { _ in offlineWrites += 1 },
            isCurrent: { false },
            nowMilliseconds: { 400 }
        ))
        do {
            try await offlineCoordinator.answer()
            XCTFail("offline / pre-sync answer must fail closed as stale")
        } catch {
            XCTAssertEqual(error as? FirstRunMarkerFailure, .stale)
        }
        XCTAssertEqual(offlineReads, 0)
        XCTAssertEqual(offlineWrites, 0)
        XCTAssertEqual(offlineCoordinator.state, .unknown)
    }

    func testPerformAnswerPreflightReadFailureTransitionsUnseenToUnknownAndPreservesAnswered() async throws {
        struct ReadFailed: Error {}
        @MainActor final class Flag { var shouldThrow = false }

        for failV2 in [true, false] {
            let flag = Flag()
            let coordinator = FirstRunMarkerCoordinator(io: .init(
                readV2: {
                    if flag.shouldThrow, failV2 { throw ReadFailed() }
                    return #"{"v":2,"state":"open","at":1}"#
                },
                readLegacyV1: {
                    if flag.shouldThrow, !failV2 { throw ReadFailed() }
                    return nil
                },
                writeV2: { _ in XCTFail("preflight read failure must not write") },
                isCurrent: { true },
                nowMilliseconds: { 500 }
            ))
            await coordinator.refresh()
            XCTAssertEqual(coordinator.state, .unseen)

            flag.shouldThrow = true
            do {
                try await coordinator.answer()
                XCTFail("preflight read failure must throw")
            } catch {
                XCTAssertEqual(error as? FirstRunMarkerFailure, .failed)
            }
            XCTAssertEqual(coordinator.state, .unknown,
                           "unseen coordinator must fall back to .unknown when preflight read fails")
        }

        // If the coordinator becomes .answered while a preflight read is suspended and then fails,
        // the latched .answered state is preserved.
        var readCall = 0
        var continuation: CheckedContinuation<Void, Never>?
        let racing = FirstRunMarkerCoordinator(io: .init(
            readV2: {
                readCall += 1
                if readCall == 1 {
                    return #"{"v":2,"state":"open","at":1}"#
                }
                if readCall == 2 {
                    await withCheckedContinuation { continuation = $0 }
                    throw ReadFailed()
                }
                return #"{"v":2,"state":"done","at":2}"#
            },
            readLegacyV1: { nil },
            writeV2: { _ in XCTFail("must not write") },
            isCurrent: { true },
            nowMilliseconds: { 600 }
        ))
        await racing.refresh()
        XCTAssertEqual(racing.state, .unseen)

        let pendingAnswer = Task { try await racing.answer() }
        for _ in 0..<100 where continuation == nil { await Task.yield() }
        await racing.refresh()
        XCTAssertEqual(racing.state, .answered)

        continuation?.resume()
        do {
            try await pendingAnswer.value
            XCTFail("suspended preflight read threw")
        } catch {
            XCTAssertEqual(error as? FirstRunMarkerFailure, .failed)
        }
        XCTAssertEqual(racing.state, .answered,
                       "preflight read failure must never clear a latched .answered state")
    }

    func testConcurrentAnswersShareOneSuspendedReadAndOneWrite() async throws {
        var v2Content: String?
        var reads = 0
        var writes = 0
        var continuation: CheckedContinuation<Void, Never>?
        let coordinator = FirstRunMarkerCoordinator(io: .init(
            readV2: {
                reads += 1
                if reads == 1 {
                    await withCheckedContinuation { continuation = $0 }
                }
                return v2Content
            },
            readLegacyV1: { nil },
            writeV2: { payload in
                writes += 1
                v2Content = payload
            },
            isCurrent: { true },
            nowMilliseconds: { 42 }
        ))

        let first = Task { try await coordinator.answer() }
        for _ in 0..<100 where reads == 0 { await Task.yield() }
        XCTAssertEqual(reads, 1)

        let second = Task { try await coordinator.answer() }
        for _ in 0..<100 { await Task.yield() }
        let overlappedReads = reads

        continuation?.resume()
        try await first.value
        try await second.value
        XCTAssertEqual(overlappedReads, 1,
                       "the second caller joins the one suspended answer")
        XCTAssertEqual(writes, 1, "two local answers never write twice")
        XCTAssertEqual(v2Content, #"{"v":2,"state":"done","at":42}"#)
        XCTAssertEqual(coordinator.state, .answered)

        let readsAfterAnswer = reads
        try await coordinator.answer()
        XCTAssertEqual(reads, readsAfterAnswer, "the answered latch issues no further read")
    }

    func testRetryAfterAnswerFailureStartsAFreshSingleFlight() async throws {
        struct Refused: Error {}
        var v2Content: String?
        var writes = 0
        var refuseWrite = true
        let coordinator = FirstRunMarkerCoordinator(io: .init(
            readV2: { v2Content },
            readLegacyV1: { nil },
            writeV2: { payload in
                if refuseWrite { throw Refused() }
                writes += 1
                v2Content = payload
            },
            isCurrent: { true },
            nowMilliseconds: { 1 }
        ))
        await coordinator.refresh()

        do {
            try await coordinator.answer()
            XCTFail("a refused account-data write must not complete setup")
        } catch {
            XCTAssertEqual(error as? FirstRunMarkerFailure, FirstRunMarkerFailure.failed)
        }
        XCTAssertEqual(coordinator.state, .unseen)

        refuseWrite = false
        try await coordinator.answer()
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(v2Content, #"{"v":2,"state":"done","at":1}"#)
        XCTAssertEqual(coordinator.state, .answered)
    }

    func testMarkerAnswerStaleCompletionWritesNothing() async {
        var writes = 0
        var current = true
        let coordinator = FirstRunMarkerCoordinator(io: .init(
            readV2: { nil },
            readLegacyV1: { nil },
            writeV2: { _ in
                writes += 1
                current = false
            },
            isCurrent: { current },
            nowMilliseconds: { 1 }
        ))
        await coordinator.refresh()
        do {
            try await coordinator.answer()
            XCTFail("the old account/assistant context is a hard fence")
        } catch {
            XCTAssertEqual(error as? FirstRunMarkerFailure, FirstRunMarkerFailure.stale)
        }
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(coordinator.state, .unseen)
    }

    func testGreetingScopeChangesAcrossAccountDeviceAndAssistant() {
        let primary = FirstRunContext.scope(accountID: "account-a", deviceID: "device-a",
                                            assistantID: "agent-primary")
        XCTAssertNotEqual(primary, FirstRunContext.scope(accountID: "account-b",
                                                         deviceID: "device-a",
                                                         assistantID: "agent-primary"))
        XCTAssertNotEqual(primary, FirstRunContext.scope(accountID: "account-a",
                                                         deviceID: "device-b",
                                                         assistantID: "agent-primary"))
        XCTAssertNotEqual(primary, FirstRunContext.scope(accountID: "account-a",
                                                         deviceID: "device-a",
                                                         assistantID: "agent-second"))
    }
}
