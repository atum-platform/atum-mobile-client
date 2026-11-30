import Foundation
import XCTest
@testable import AtumNativeAPI

/// Desktop's Hide/Show (`apps/desktop/src/matrix/pet/actions.ts:144`, `selection.ts:184`):
/// the account's pet binding with `enabled` flipped, behind the read revision.
@available(macOS 14.0, *)
@MainActor final class AgentPetVisibilityTests: XCTestCase {
    private static let agent = "@atum:atum.test"
    typealias Binding = AgentPetSelection.Binding

    /// The platform's one saved binding per agent, shared by every reader.
    @MainActor private final class Account {
        var selection: AgentPetSelection
        var writes = [(Int64, Binding)]()
        var refuse: Error?
        var loseReply = false
        var hold: CheckedContinuation<Void, Never>?
        var holdNextWrite = false

        init(_ pet: Binding?, revision: Int64 = 4) {
            selection = AgentPetSelection(agent: AgentPetVisibilityTests.agent, revision: revision, pet: pet)
        }

        func read() -> AgentPetSelection { selection }

        func write(_ revision: Int64, _ pet: Binding) async throws -> AgentPetSelection {
            writes.append((revision, pet))
            if holdNextWrite {
                holdNextWrite = false
                await withCheckedContinuation { hold = $0 }
            }
            if let refuse { throw refuse }
            guard revision == selection.revision else {
                throw NativeDomainClientFailure.http(try NativeHTTPFailure(
                    status: 409, headers: [:], body: Data(#"{"error":"matrix_409"}"#.utf8)))
            }
            selection = AgentPetSelection(agent: selection.agent, revision: revision + 1, pet: pet)
            if loseReply { throw URLError(.networkConnectionLost) }
            return selection
        }

        func reader(isPrimary: Bool = false, writes: Bool = true) -> AgentPetReader {
            let catalog = AgentPetCatalog(agent: AgentPetVisibilityTests.agent, items: [
                .init(ref: .bundled(slug: "gigi"), name: "Gigi", access: .owned),
            ], personal: [])
            let write: AgentPetReader.WriteSelection = { revision, pet in try await self.write(revision, pet) }
            return AgentPetReader(agentPrincipal: AgentPetVisibilityTests.agent, isPrimary: isPrimary,
                                  isCurrent: { true }, readSelection: { self.read() }, readCatalog: { catalog },
                                  writeSelection: writes ? write : nil)
        }
    }

    func testHideSavesTheSameBindingOffAtTheReadRevisionAndStaysHiddenEverywhere() async throws {
        let account = Account(.init(ref: .bundled(slug: "cookie"), enabled: true, scale: 2))
        let reader = account.reader()
        defer { reader.retire() }
        reader.beginObserving()
        await reader.refresh()
        XCTAssertEqual(reader.visibility, AgentPetVisibility(shown: true, binding: account.selection.pet!))
        XCTAssertEqual(reader.shownCompanion?.name, "Cookie")

        await reader.setShown(false)
        XCTAssertEqual(account.writes.count, 1)
        XCTAssertEqual(account.writes.first?.0, 4)
        XCTAssertEqual(account.writes.first?.1, Binding(ref: .bundled(slug: "cookie"), enabled: false, scale: 2))
        XCTAssertEqual(reader.value, .off)
        XCTAssertNil(reader.shownCompanion)
        XCTAssertNil(reader.writeFailure)
        XCTAssertEqual(reader.visibility?.shown, false)

        // Another surface or device reads the account: still hidden, from its first value.
        let elsewhere = account.reader()
        defer { elsewhere.retire() }
        XCTAssertNil(elsewhere.shownCompanion, "nothing to draw before the read")
        elsewhere.beginObserving()
        await elsewhere.refresh()
        XCTAssertEqual(elsewhere.value, .off)
        XCTAssertNil(elsewhere.shownCompanion)

        // Leaving and coming back re-reads; she stays hidden and never shows meanwhile.
        reader.endObserving()
        XCTAssertNil(reader.shownCompanion)
        reader.beginObserving()
        XCTAssertNil(reader.shownCompanion)
        await reader.refresh()
        XCTAssertEqual(reader.value, .off)
    }

    func testShowBringsHerBackAtTheNewRevision() async throws {
        let account = Account(.init(ref: .bundled(slug: "gigi"), enabled: false), revision: 9)
        let reader = account.reader()
        defer { reader.retire() }
        reader.beginObserving()
        await reader.refresh()
        XCTAssertEqual(reader.value, .off)
        XCTAssertEqual(reader.visibility?.shown, false)

        await reader.setShown(true)
        XCTAssertEqual(account.writes.map(\.0), [9])
        XCTAssertEqual(account.writes.first?.1.enabled, true)
        XCTAssertEqual(reader.shownCompanion?.id, .bundled(slug: "gigi"))
        XCTAssertEqual(account.selection.revision, 10)
    }

    func testHideTakesHerOffTheStageWhileTheWriteIsInFlight() async throws {
        let account = Account(.init(ref: .bundled(slug: "gigi"), enabled: true))
        account.holdNextWrite = true
        let reader = account.reader()
        defer { reader.retire() }
        reader.beginObserving()
        await reader.refresh()
        let hiding = Task { await reader.setShown(false) }
        try await waitUntil { account.hold != nil }
        XCTAssertEqual(reader.requestedShown, false)
        XCTAssertNil(reader.shownCompanion)
        XCTAssertNil(reader.visibility, "no second write while one is saving")
        account.hold?.resume()
        await hiding.value
        XCTAssertNil(reader.requestedShown)
        XCTAssertEqual(reader.value, .off)
    }

    func testTheUnsavedStandInBecomesAnExplicitHiddenPick() async throws {
        let account = Account(nil)
        let reader = account.reader(isPrimary: true)
        defer { reader.retire() }
        reader.beginObserving()
        await reader.refresh()
        XCTAssertEqual(reader.shownCompanion?.id, .bundled(slug: "gigi"))
        await reader.setShown(false)
        XCTAssertEqual(account.writes.first?.1, Binding(ref: .bundled(slug: "gigi"), enabled: false, scale: 1))
        XCTAssertEqual(reader.value, .off)
    }

    func testAConflictBringsHerBackAndSaysSo() async throws {
        let account = Account(.init(ref: .bundled(slug: "gigi"), enabled: true))
        let reader = account.reader()
        defer { reader.retire() }
        reader.beginObserving()
        await reader.refresh()
        // Another device saved first.
        account.selection = AgentPetSelection(agent: Self.agent, revision: 5,
                                              pet: .init(ref: .bundled(slug: "gigi"), enabled: true, scale: 1.5))
        await reader.setShown(false)
        XCTAssertEqual(reader.writeFailure, .conflict)
        XCTAssertEqual(reader.shownCompanion?.scale, 1.5, "the fresh read is drawn")
        XCTAssertEqual(account.writes.count, 1, "never replayed")

        // The fresh read is the new fence: the next Hide lands.
        await reader.setShown(false)
        XCTAssertNil(reader.writeFailure)
        XCTAssertEqual(reader.value, .off)
    }

    func testALostReplyIsReconciledByOneRead() async throws {
        let account = Account(.init(ref: .bundled(slug: "gigi"), enabled: true))
        account.loseReply = true
        let reader = account.reader()
        defer { reader.retire() }
        reader.beginObserving()
        await reader.refresh()
        await reader.setShown(false)
        XCTAssertNil(reader.writeFailure)
        XCTAssertEqual(reader.value, .off)
        XCTAssertEqual(account.writes.count, 1)
    }

    func testAFailedWriteThatDidNotLandKeepsHerAndSaysUnavailable() async throws {
        let account = Account(.init(ref: .bundled(slug: "gigi"), enabled: true))
        account.refuse = URLError(.notConnectedToInternet)
        let reader = account.reader()
        defer { reader.retire() }
        reader.beginObserving()
        await reader.refresh()
        await reader.setShown(false)
        XCTAssertEqual(reader.writeFailure, .unavailable)
        XCTAssertEqual(reader.shownCompanion?.id, .bundled(slug: "gigi"))
        XCTAssertNil(reader.requestedShown)
    }

    func testNothingToSaveWithoutARouteARefOrAResolvedRead() async throws {
        let noRoute = Account(.init(ref: .bundled(slug: "gigi"), enabled: true)).reader(writes: false)
        defer { noRoute.retire() }
        noRoute.beginObserving()
        await noRoute.refresh()
        XCTAssertNil(noRoute.visibility)

        for pet in [Binding(ref: .other, enabled: true), Binding(ref: nil, enabled: true)] {
            let account = Account(pet)
            let reader = account.reader()
            defer { reader.retire() }
            XCTAssertNil(reader.visibility, "before the read")
            reader.beginObserving()
            await reader.refresh()
            XCTAssertNil(reader.visibility)
            await reader.setShown(false)
            XCTAssertTrue(account.writes.isEmpty)
        }
    }

    func testWriteBodyIsDesktopsClosedShapeAndRefusesUnknownRefs() throws {
        let write = try AgentPetWrite(expectedRevision: 4,
                                      pet: .init(ref: .personal(petID: "p-1"), enabled: false, scale: 1.25))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(write)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["expected_revision", "pet"])
        XCTAssertEqual(body["expected_revision"] as? Int, 4)
        let pet = try XCTUnwrap(body["pet"] as? [String: Any])
        XCTAssertEqual(pet["enabled"] as? Bool, false)
        XCTAssertEqual(pet["scale"] as? Double, 1.25)
        XCTAssertEqual(pet["ref"] as? [String: String], ["kind": "personal", "pet_id": "p-1"])

        let none = try AgentPetWrite(expectedRevision: 0, pet: .init(ref: nil, enabled: false))
        let noneBody = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(none)) as? [String: Any])
        XCTAssertTrue((noneBody["pet"] as? [String: Any])?["ref"] is NSNull)

        XCTAssertThrowsError(try AgentPetWrite(expectedRevision: 1, pet: .init(ref: .other, enabled: true)))
        XCTAssertThrowsError(try AgentPetWrite(expectedRevision: -1, pet: .init(ref: nil, enabled: true)))

        let saved = AgentPetSelection(agent: Self.agent, revision: 5, pet: write.pet)
        XCTAssertTrue(write.isAcknowledged(by: saved, agent: Self.agent))
        XCTAssertFalse(write.isAcknowledged(by: AgentPetSelection(agent: Self.agent, revision: 6, pet: write.pet),
                                            agent: Self.agent))
        XCTAssertFalse(write.isAcknowledged(by: AgentPetSelection(agent: Self.agent, revision: 5, pet: nil),
                                            agent: Self.agent))
        XCTAssertFalse(write.isAcknowledged(by: saved, agent: "@other:atum.test"))
    }
}

@MainActor private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<1_000 {
        if condition() { return }
        await Task.yield()
    }
    _ = try XCTUnwrap(nil as Bool?, "Pet reader did not reach the expected state")
}
