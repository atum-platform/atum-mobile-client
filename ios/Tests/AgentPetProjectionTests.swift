import Foundation
import XCTest
@testable import AtumNativeAPI

@available(macOS 14.0, *)
@MainActor final class AgentPetProjectionTests: XCTestCase {
    private static let agent = "a"
    private let petID = "f825dafd-70d2-47cb-be2b-f2ea3d587dc5"
    private let contentHash = String(repeating: "ab", count: 32)
    private var activeAccount = "old"
    private var signedIn = true

    func testBundledSelectionUsesTheKnownAssetAndScale() throws {
        let data = Data(#"{"agent":"a","revision":1,"pet":{"ref":{"kind":"bundled","slug":"cookie"},"enabled":true,"scale":1.5}}"#.utf8)
        let selection = try JSONDecoder().decode(AgentPetSelection.self, from: data)
        let companion = AgentPetProjection.resolve(selection, catalog: nil, isPrimary: false).companion
        XCTAssertEqual(companion?.id, .bundled(slug: "cookie"))
        XCTAssertEqual(companion?.asset, .bundled(slug: "cookie"))
        XCTAssertEqual(companion?.scale, 1.5)
    }

    func testPersonalAssetUsesTheFreshCatalogAndRejectsMissingOrDeletedContent() throws {
        let selection = Self.selection(.init(ref: .personal(petID: petID), enabled: true))
        let body = """
        {"agent":"a","items":[],"personal":[{"pet_id":"\(petID)","display_name":"Pip",
          "content_sha256":"\(contentHash)","byte_size":1000,"deleted_at":null}]}
        """
        let catalog = try JSONDecoder().decode(AgentPetCatalog.self, from: Data(body.utf8))
        let companion = AgentPetProjection.resolve(selection, catalog: catalog, isPrimary: false).companion
        XCTAssertEqual(companion?.id, .personal(petID: petID))
        XCTAssertEqual(companion?.asset, .personal(contentSHA256: contentHash, byteSize: 1000))
        XCTAssertEqual(companion?.name, "Pip")

        for invalid in [body.replacingOccurrences(of: "null", with: "\"2026-11-29T00:00:00Z\""),
                        body.replacingOccurrences(of: contentHash, with: "invalid")] {
            let catalog = try JSONDecoder().decode(AgentPetCatalog.self, from: Data(invalid.utf8))
            XCTAssertEqual(AgentPetProjection.resolve(selection, catalog: catalog, isPrimary: false), .unavailable)
        }
    }

    func testOffNoneAndUnavailableStayDistinctEvenForTheDefaultAgent() {
        let catalog = AgentPetCatalog(agent: Self.agent, items: [
            .init(ref: .bundled(slug: "gigi"), name: "Gigi", access: .owned),
        ], personal: [])
        let empty = Self.selection(nil)
        XCTAssertEqual(AgentPetProjection.resolve(empty, catalog: catalog, isPrimary: true).companion?.id,
                       .bundled(slug: "gigi"))
        XCTAssertEqual(AgentPetProjection.resolve(empty, catalog: catalog, isPrimary: false), .none)
        XCTAssertEqual(AgentPetProjection.resolve(empty, catalog: nil, isPrimary: true), .unavailable)
        XCTAssertEqual(AgentPetProjection.resolve(Self.selection(.init(ref: nil, enabled: false)),
                                                  catalog: catalog, isPrimary: true), .none)
        XCTAssertEqual(AgentPetProjection.resolve(Self.selection(.init(ref: .bundled(slug: "cookie"), enabled: false)),
                                                  catalog: catalog, isPrimary: true), .off)
        XCTAssertEqual(AgentPetProjection.resolve(Self.selection(.init(ref: .other, enabled: true)),
                                                  catalog: catalog, isPrimary: true), .unavailable)
    }

    func testRetriesAtDesktopCadenceAndResetsAfterAReadSucceeds() async throws {
        let clock = ManualClock()
        var shouldFail = true
        var attempts = 0
        let reader = AgentPetReader(agentPrincipal: Self.agent, isPrimary: false, isCurrent: { true },
                                    readSelection: {
                                        attempts += 1
                                        if shouldFail { throw URLError(.notConnectedToInternet) }
                                        return Self.selection(nil)
                                    }, readCatalog: { throw URLError(.badURL) }, sleep: clock.sleep)
        defer { reader.retire(); clock.advance() }
        reader.beginObserving()
        await reader.refresh()
        XCTAssertEqual(reader.value, .unavailable)
        for (index, seconds) in [2, 5, 15, 60, 60].enumerated() {
            let delay = try await clock.nextDelay()
            XCTAssertEqual(delay, .seconds(seconds))
            XCTAssertEqual(attempts, index + 1)
            XCTAssertEqual(reader.value, .unavailable)
            if index == 4 { shouldFail = false }
            clock.advance()
        }
        try await waitUntil { reader.value == AgentPetProjection.none }
        XCTAssertEqual(attempts, 6)

        shouldFail = true
        await reader.refresh()
        let delay = try await clock.nextDelay()
        XCTAssertEqual(delay, .seconds(2))
    }

    func testRetryLivesOnlyWhileAtLeastOneSurfaceObservesAndReentryReadsAgain() async throws {
        let clock = ManualClock()
        var attempts = 0
        let reader = AgentPetReader(agentPrincipal: Self.agent, isPrimary: false, isCurrent: { true },
                                    readSelection: {
                                        attempts += 1
                                        if attempts < 3 { throw URLError(.notConnectedToInternet) }
                                        return Self.selection(.init(ref: .bundled(slug: "cookie"), enabled: true))
                                    }, readCatalog: { throw URLError(.badURL) }, sleep: clock.sleep)
        defer { reader.retire(); clock.advance() }
        reader.beginObserving()
        reader.beginObserving()
        _ = try await clock.nextDelay()
        XCTAssertEqual(attempts, 1)

        reader.endObserving()
        clock.advance()
        try await waitUntil { attempts == 2 }
        let next = try await clock.nextDelay()
        XCTAssertEqual(next, .seconds(5))

        reader.endObserving()
        reader.refreshIfObserved()
        await clock.advanceAndDrain()
        XCTAssertEqual(attempts, 2)
        XCTAssertNil(reader.value)

        reader.beginObserving()
        try await waitUntil { reader.value?.companion?.name == "Cookie" }
        XCTAssertEqual(attempts, 3)
    }

    func testLateCatalogFromAReplacedAccountCannotPublish() async throws {
        var pending: CheckedContinuation<AgentPetCatalog, Never>?
        let reader = AgentPetReader(agentPrincipal: Self.agent, isPrimary: true,
                                    isCurrent: { self.activeAccount == "old" },
                                    readSelection: { Self.selection(nil) },
                                    readCatalog: { await withCheckedContinuation { pending = $0 } })
        let read = Task { await reader.refresh() }
        defer { pending?.resume(returning: .init(agent: Self.agent, items: [], personal: [])) }
        try await waitUntil { pending != nil }
        XCTAssertEqual(reader.value, .loading)
        activeAccount = "replacement"
        reader.retire()
        let response = AgentPetCatalog(agent: Self.agent, items: [
            .init(ref: .bundled(slug: "gigi"), name: "Gigi", access: .owned),
        ], personal: [])
        pending?.resume(returning: response)
        pending = nil
        await read.value
        XCTAssertNil(reader.value)
        activeAccount = "old"
        XCTAssertNil(reader.value)
    }

    func testPendingRetryCannotReenterAfterSignOut() async throws {
        let clock = ManualClock()
        var attempts = 0
        let reader = AgentPetReader(agentPrincipal: Self.agent, isPrimary: false, isCurrent: { self.signedIn },
                                    readSelection: {
                                        attempts += 1
                                        throw URLError(.notConnectedToInternet)
                                    }, readCatalog: { throw URLError(.badURL) }, sleep: clock.sleep)
        defer { reader.retire(); clock.advance() }
        reader.beginObserving()
        await reader.refresh()
        _ = try await clock.nextDelay()
        signedIn = false
        reader.retire()
        await clock.advanceAndDrain()
        XCTAssertEqual(attempts, 1)
        XCTAssertNil(reader.value)
    }

    func testVisitingStandInRefreshesUsingTheCatalogServerClock() async throws {
        let clock = ManualClock()
        var hasVisit = true
        let reader = AgentPetReader(agentPrincipal: Self.agent, isPrimary: true, isCurrent: { true },
                                    readSelection: { Self.selection(nil) }, readCatalog: {
            AgentPetCatalog(agent: Self.agent, items: [
                .init(ref: .bundled(slug: "gigi"), name: "Gigi", access: hasVisit ? .visiting : .available,
                      visitEndsAt: "2026-01-01T00:00:10.500Z"),
            ], personal: [], serverTime: "2026-01-01T00:00:00.500Z")
        }, sleep: clock.sleep)
        defer { reader.retire(); clock.advance() }
        reader.beginObserving()
        await reader.refresh()
        XCTAssertEqual(reader.value?.companion?.id, .bundled(slug: "gigi"))
        let delay = try await clock.nextDelay()
        XCTAssertEqual(delay, .seconds(11))
        hasVisit = false
        clock.advance()
        try await waitUntil { reader.value == AgentPetProjection.none }
    }

    private static func selection(_ binding: AgentPetSelection.Binding?) -> AgentPetSelection {
        AgentPetSelection(agent: agent, revision: 1, pet: binding)
    }
}

@MainActor private final class ManualClock {
    private var sleeper: CheckedContinuation<Void, Never>?
    private var delay: Duration?

    func sleep(_ delay: Duration) async throws {
        await withCheckedContinuation { continuation in
            self.delay = delay
            sleeper = continuation
        }
    }

    func nextDelay() async throws -> Duration {
        try await waitUntil { sleeper != nil }
        return try XCTUnwrap(delay)
    }

    func advance() {
        let previous = sleeper
        sleeper = nil
        delay = nil
        previous?.resume()
    }

    func advanceAndDrain() async {
        advance()
        for _ in 0..<10 { await Task.yield() }
    }
}

@MainActor private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<1_000 {
        if condition() { return }
        await Task.yield()
    }
    _ = try XCTUnwrap(nil as Bool?, "Pet reader did not reach the expected state")
}
