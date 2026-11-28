import XCTest
@testable import AtumNativeAPI

final class PhoneModelPickerProjectionTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(
            forResource: name, withExtension: "json", subdirectory: "model-choice-v1.3"
        ))
        return try Data(contentsOf: url)
    }

    private func cloudSnapshot() throws -> ManagedModelSnapshot {
        let object: [String: Any] = [
            "profile": "atum.model-choice/1.1",
            "agentPrincipal": "00000000-0000-4000-8000-bd7662a5eeb4",
            "revision": 1,
            "source": "saved",
            "policyVersion": "2026-10-17.1",
            "policyDigest": String(repeating: "a", count: 64),
            "choice": ["v": 2, "source": "atum", "model": "nhat-thuc", "effort": "medium"],
            "models": [
                offer(alias: "nguyet-thuc", name: "Nguyệt Thực 1.3", eligibility: ["state": "ready"]),
                offer(alias: "nhat-thuc", name: "Nhật Thực 1.1",
                      eligibility: ["state": "unavailable", "reason": "provider_unavailable"])
            ],
            "runtimes": [["runtime": "cloud"]],
            "grant": [
                "profile": "atum.model-grant/1", "state": "unavailable",
                "reason": "provider_unavailable", "policyDigest": String(repeating: "a", count: 64)
            ]
        ]
        return try NativeAPI.decode(ManagedModelSnapshot.self,
                                    from: JSONSerialization.data(withJSONObject: object))
    }

    private func offer(alias: String, name: String,
                       eligibility: [String: String]) -> [String: Any] {
        [
            "alias": alias, "displayName": name, "providerModel": "provider/hidden-from-projection",
            "contextBudget": 120_000, "outputBudget": 16_384,
            "efforts": ["low", "medium", "high"], "defaultEffort": "medium",
            "cost": ["currency": "USD", "inputPerMtok": "1.00", "outputPerMtok": "2.00",
                     "maxTurnMicroProtons": 1],
            "eligibility": eligibility, "inputModalities": ["text"], "supportsTools": true
        ]
    }

    private func destinationSnapshot(removing destination: String? = nil) throws
        -> ManagedModelDestinationSnapshot {
        let data = try fixture("destination.snapshot")
        guard let destination else {
            return try NativeAPI.decode(ManagedModelDestinationSnapshot.self, from: data)
        }
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let choices = try XCTUnwrap(object["choices"] as? [[String: Any]])
        object["choices"] = choices.filter { ($0["destination"] as? String) != destination }
        object["revision"] = 4
        return try NativeAPI.decode(
            ManagedModelDestinationSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
    }

    func testCloudProjectsTheLineUpWithOfferEligibilityAndCleanNames() throws {
        let rows = PhoneModelPickerProjection.cloud(try cloudSnapshot())
        XCTAssertEqual(rows.map(\.source), [.atum, .atum, .atum])
        XCTAssertEqual(rows.map(\.model), ["nguyet-thuc", "nhat-thuc", "thai-cuc"])
        XCTAssertEqual(rows.map(\.favoriteID), ["nguyet-thuc", "nhat-thuc", nil])
        XCTAssertEqual(rows.map(\.displayName), ["Nguyệt Thực 1.3", "Nhật Thực 1.1", "Thái Cực"])
        XCTAssertEqual(rows.map(\.selected), [false, true, false])
        XCTAssertEqual(rows.map(\.selectable), [true, false, false])
        XCTAssertEqual(rows.map(\.announced), [false, false, true])
        XCTAssertEqual(rows.map(\.tagline), [.everyday, .hard, .flagship])
        XCTAssertFalse(rows.map(\.displayName).contains("provider/hidden-from-projection"))
        XCTAssertFalse(rows.map(\.displayName).contains { $0.contains("20×") || $0.contains("20x") })
    }

    func testTheLineUpIsPresentEvenWhenTheOfferNamesNoModel() throws {
        // The picker must always show the three Atum rows: an older 1.1 offer
        // that lists nothing is a loading state, not a reason to hide it.
        let empty = try readySnapshot(efforts: ["medium"])
        let rows = PhoneModelPickerProjection.conversation(
            offer: empty, destination: nil, destinationID: try ManagedModelDestinationID("cloud"))
        XCTAssertEqual(rows.map(\.model), ["nguyet-thuc", "nhat-thuc", "thai-cuc"])
    }

    func testDefaultBadgeNamesTheLineUpDefaultOnlyWhileItCanBeChosen() throws {
        // `cloudSnapshot()` offers the default ready and the hard model unavailable.
        let ready = PhoneModelPickerProjection.cloud(try cloudSnapshot())
        XCTAssertEqual(ready.map(\.badges), [[.default], [], []])

        // A cloud destination whose default is not eligible now: a badge on a
        // row nobody can pick would lie, so nothing carries it.
        let offline = PhoneModelPickerProjection.destination(
            try NativeAPI.decode(ManagedModelDestinationSnapshot.self, from: fixture("destination.snapshot")),
            destination: try ManagedModelDestinationID("cloud"),
            cloudEligibleAliases: [ManagedModelLineup.hardAlias]
        )
        XCTAssertEqual(offline.map(\.badges), [[], [], []])
    }

    func testDestinationDefaultBadgeFollowsTheServerRecommendation() throws {
        let snapshot = try NativeAPI.decode(
            ManagedModelDestinationSnapshot.self, from: fixture("destination.snapshot")
        )
        XCTAssertEqual(snapshot.recommended.model, ManagedModelLineup.defaultAlias)

        let cloud = PhoneModelPickerProjection.destination(
            snapshot, destination: try ManagedModelDestinationID("cloud"),
            cloudEligibleAliases: Set(ManagedModelLineup.servedAliases)
        )
        XCTAssertEqual(cloud.filter { $0.badges.contains(.default) }.map(\.model),
                       [ManagedModelLineup.defaultAlias])

        // Default is not "current": this Mac runs the hard model and the badge
        // stays on the recommendation. An external saved row never carries it.
        let mini = PhoneModelPickerProjection.destination(
            snapshot, destination: try ManagedModelDestinationID("mac:mini-b"), cloudEligibleAliases: []
        )
        XCTAssertEqual(mini.filter(\.selected).map(\.model), [ManagedModelLineup.hardAlias])
        XCTAssertEqual(mini.filter { $0.badges.contains(.default) }.map(\.model),
                       [ManagedModelLineup.defaultAlias])
        let external = PhoneModelPickerProjection.destination(
            snapshot, destination: try ManagedModelDestinationID("mac:book-a"), cloudEligibleAliases: []
        )
        XCTAssertEqual(external.first?.badges, [])
        XCTAssertEqual(external.filter { $0.badges.contains(.default) }.map(\.model),
                       [ManagedModelLineup.defaultAlias])
    }

    func testSavedExternalMacIsActualReadOnlyChoiceWithoutFalseAtumSelection() throws {
        let snapshot = try NativeAPI.decode(
            ManagedModelDestinationSnapshot.self, from: fixture("destination.snapshot")
        )
        let destination = try ManagedModelDestinationID("mac:book-a")
        let rows = PhoneModelPickerProjection.mac(snapshot, destination: destination)

        XCTAssertEqual(rows.first?.source, .ownKey("openrouter"))
        XCTAssertEqual(rows.first?.model, "openai/gpt-6.1-sol")
        // The desktop card's label for a saved external model (`external.modelLabel`),
        // never the raw id.
        XCTAssertEqual(rows.first?.displayName, "Openai GPT 6.1 Sol")
        XCTAssertEqual(rows.first?.selected, true)
        XCTAssertEqual(rows.first?.selectable, false)
        XCTAssertNil(rows.first?.favoriteID, "no opaque controller route exists to favorite yet")
        XCTAssertFalse(rows.dropFirst().contains(where: \.selected),
                       "an external choice must not fall back to a selected Atum recommendation")
        XCTAssertTrue(rows.dropFirst().filter { !$0.announced }
            .allSatisfy { $0.source == .atum && $0.selectable })
    }

    func testMissingMacChoiceProducesNoSyntheticSelectableRows() throws {
        let snapshot = try destinationSnapshot()
        let destination = try ManagedModelDestinationID("mac:new-device")
        let rows = PhoneModelPickerProjection.mac(snapshot,
                                                   destination: destination)
        XCTAssertEqual(rows, [])
        XCTAssertFalse(PhoneModelPickerProjection.canSelectAtumModel(
            ManagedModelLineup.defaultAlias,
            snapshot: snapshot,
            destination: destination,
            cloudEligibleAliases: Set(ManagedModelLineup.servedAliases)
        ))
    }

    func testActiveMacAtumChoiceRemainsSelectable() throws {
        let snapshot = try destinationSnapshot()
        let destination = try ManagedModelDestinationID("mac:mini-b")
        let rows = PhoneModelPickerProjection.mac(snapshot, destination: destination)
        XCTAssertEqual(rows.filter(\.selected).map(\.model), [ManagedModelLineup.hardAlias])
        XCTAssertTrue(PhoneModelPickerProjection.canSelectAtumModel(
            ManagedModelLineup.defaultAlias,
            snapshot: snapshot,
            destination: destination,
            cloudEligibleAliases: []
        ))
    }

    func testTheSavedCloudAtumChoiceCanReplaceAnAnsweringWorkModel() throws {
        let model = ManagedModelLineup.hardAlias
        let snapshot = try destinationSnapshot(cloudSource: "atum", model: model)
        let cloud = try ManagedModelDestinationID("cloud")
        let work = try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-opus-5-5"))
        XCTAssertFalse(PhoneModelPickerProjection.canSelectAtumModel(
            model, snapshot: snapshot, destination: cloud, cloudEligibleAliases: [model]))
        XCTAssertTrue(PhoneModelPickerProjection.canSelectAtumModel(
            model, snapshot: snapshot, destination: cloud, cloudEligibleAliases: [model], answeringWork: work))
    }

    func testConflictReadbackRemovingMacClosesActualSelectionBoundary() throws {
        let destination = try ManagedModelDestinationID("mac:mini-b")
        let before = try destinationSnapshot()
        XCTAssertTrue(PhoneModelPickerProjection.canSelectAtumModel(
            ManagedModelLineup.defaultAlias,
            snapshot: before,
            destination: destination,
            cloudEligibleAliases: []
        ))

        // This is the authoritative snapshot the UI installs from a conflict
        // readback before a person can retry in the still-present destination view.
        let afterConflict = try destinationSnapshot(removing: destination.rawValue)
        XCTAssertEqual(PhoneModelPickerProjection.destination(
            afterConflict, destination: destination, cloudEligibleAliases: []
        ), [])
        XCTAssertFalse(PhoneModelPickerProjection.canSelectAtumModel(
            ManagedModelLineup.defaultAlias,
            snapshot: afterConflict,
            destination: destination,
            cloudEligibleAliases: []
        ))
    }

    func testCloudDestinationUsesOnlyAtumAndDecodedEligibility() throws {
        let snapshot = try NativeAPI.decode(
            ManagedModelDestinationSnapshot.self, from: fixture("destination.snapshot")
        )
        let rows = PhoneModelPickerProjection.destination(
            snapshot,
            destination: try ManagedModelDestinationID("cloud"),
            cloudEligibleAliases: [ManagedModelLineup.defaultAlias]
        )
        XCTAssertEqual(rows.map(\.source), [.atum, .atum, .atum])
        XCTAssertEqual(rows.map(\.selectable), [true, false, false])
        XCTAssertEqual(rows.filter(\.selected).map(\.model), [ManagedModelLineup.defaultAlias])
    }

    func testAnUnreadyDestinationDrawsTheConversationLineUpReadOnlyAndUnchecked() throws {
        // W4-X2 r2: a failed or loading destination readback. Neither the 1.1
        // offer's eligibility nor a cached 1.3 snapshot's saved choice may
        // stand in for it: every Atum row is drawn, none is current or choosable.
        let cloud = try ManagedModelDestinationID("cloud")
        let snapshot = try NativeAPI.decode(
            ManagedModelDestinationSnapshot.self, from: fixture("destination.snapshot"))
        for destination in [snapshot, nil] as [ManagedModelDestinationSnapshot?] {
            let ready = PhoneModelPickerProjection.conversation(
                offer: try cloudSnapshot(), destination: destination, destinationID: cloud)
            XCTAssertTrue(ready.contains(where: \.selectable))
            XCTAssertTrue(ready.contains(where: \.selected))
            let rows = PhoneModelPickerProjection.conversation(
                offer: try cloudSnapshot(), destination: destination, destinationID: cloud,
                selectedAtumModel: ManagedModelLineup.defaultAlias, destinationReady: false)
            XCTAssertEqual(rows.map(\.model), ["nguyet-thuc", "nhat-thuc", "thai-cuc"])
            XCTAssertEqual(rows.map(\.selected), [false, false, false])
            XCTAssertEqual(rows.map(\.selectable), [false, false, false])
            XCTAssertEqual(rows.map(\.badges), [[], [], []])
            let offer = try cloudSnapshot()
            XCTAssertNil(PhoneModelPickerProjection.conversationThinking(
                offer: offer, rows: rows, work: .init(revision: offer.revision, selection: nil)
            ))
        }
    }

    func testTheCardKeepsAStaleSnapshotReadOnlyAfterALaterFailure() throws {
        // The card's earlier read succeeded; a later one failed. Its old
        // snapshot's rows stay listed but greyed and unchecked.
        let snapshot = try NativeAPI.decode(
            ManagedModelDestinationSnapshot.self, from: fixture("destination.snapshot"))
        let cloud = try ManagedModelDestinationID("cloud")
        let fresh = PhoneModelPickerProjection.destination(
            snapshot, destination: cloud, cloudEligibleAliases: [ManagedModelLineup.defaultAlias])
        XCTAssertEqual(fresh.map(\.selectable), [true, false, false])
        XCTAssertEqual(fresh.filter(\.selected).map(\.model), [ManagedModelLineup.defaultAlias])
        let stale = PhoneModelPickerProjection.destination(
            snapshot, destination: cloud, cloudEligibleAliases: [ManagedModelLineup.defaultAlias],
            destinationReady: false)
        XCTAssertEqual(stale.map(\.model), fresh.map(\.model))
        XCTAssertEqual(stale.map(\.selectable), [false, false, false])
        XCTAssertEqual(stale.map(\.selected), [false, false, false])
        let mac = PhoneModelPickerProjection.destination(
            snapshot, destination: try ManagedModelDestinationID("mac:mini-b"), cloudEligibleAliases: [],
            destinationReady: false)
        XCTAssertFalse(mac.isEmpty)
        XCTAssertFalse(mac.contains { $0.selectable || $0.selected })
    }

    // MARK: Thinking level and the way back to Atum

    /// A cloud offer whose current model is ready, with the levels it accepts.
    private func readySnapshot(model: String = "nguyet-thuc", effort: String? = "medium",
                               efforts: [Any] = ["low", "medium", "high"],
                               revision: Int = 1) throws -> ManagedModelSnapshot {
        let digest = String(repeating: "a", count: 64)
        let ids = efforts.compactMap { $0 as? String }
        let defaultEffort = ids.contains("medium") ? "medium" : ids.first ?? "medium"
        var choice: [String: Any] = ["v": 2, "source": "atum", "model": model]
        if let effort { choice["effort"] = effort }
        var current = offer(alias: model, name: "Current", eligibility: ["state": "ready"])
        current["efforts"] = efforts
        current["defaultEffort"] = defaultEffort
        let object: [String: Any] = [
            "profile": "atum.model-choice/1.1",
            "agentPrincipal": "00000000-0000-4000-8000-bd7662a5eeb4",
            "revision": revision, "source": "saved", "policyVersion": "2026-10-17.1", "policyDigest": digest,
            "choice": choice, "models": [current], "runtimes": [["runtime": "cloud"]],
            "grant": [
                "profile": "atum.model-grant/1", "state": "active", "alias": model, "model": model,
                "effort": effort ?? defaultEffort, "policyDigest": digest, "contextBudget": 120_000,
                "outputBudget": 16_384, "maxTurnMicroProtons": 10_000_000
            ]
        ]
        return try NativeAPI.decode(ManagedModelSnapshot.self,
                                    from: JSONSerialization.data(withJSONObject: object))
    }

    func testThinkingOffersTheLevelsTheServerListsForTheCurrentModelQuickestFirst() throws {
        let thinking = try XCTUnwrap(PhoneModelPickerProjection.thinking(
            try readySnapshot(effort: "high", efforts: ["high", "low", "medium"])))
        XCTAssertEqual(thinking.model, "nguyet-thuc")
        XCTAssertEqual(thinking.levels, [.low, .medium, .high])
        XCTAssertEqual(thinking.current, .high)
    }

    func testThinkingReadsTheOffersDefaultWhenNoLevelWasSaved() throws {
        let thinking = try XCTUnwrap(PhoneModelPickerProjection.thinking(
            try readySnapshot(effort: nil, efforts: ["low", "high"])))
        XCTAssertEqual(thinking.levels, [.low, .high])
        XCTAssertEqual(thinking.current, .low, "the offer's default; nothing was saved")
    }

    func testThinkingReadsAllDesktopLevelsAndIgnoresFutureLevels() throws {
        let snapshot = try readySnapshot(effort: "maximum", efforts: [
            "off", "minimal", "low", "medium", "high", "extra-high", "extra_high", "max", "future"
        ])
        let thinking = try XCTUnwrap(PhoneModelPickerProjection.thinking(snapshot))
        XCTAssertEqual(thinking.levels, [.none, .minimal, .low, .medium, .high, .xhigh, .max])
        XCTAssertEqual(thinking.current, .max)
        XCTAssertTrue(PhoneModelPickerProjection.canChangeThinking(to: .none, snapshot: snapshot))

        let write = try ManagedModelWrite(requestId: try NativeID(UUID().uuidString.lowercased()),
                                          snapshot: snapshot, model: "nguyet-thuc", effort: .xhigh)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(write)) as? [String: Any])
        XCTAssertEqual((body["choice"] as? [String: Any])?["effort"] as? String, "extra-high")
    }

    func testAFutureSavedLevelIsNotMarkedAsTheDefault() throws {
        let snapshot = try readySnapshot(effort: "future", efforts: ["future", "medium"])
        let thinking = try XCTUnwrap(PhoneModelPickerProjection.thinking(snapshot))
        XCTAssertEqual(thinking.levels, [.medium])
        XCTAssertNil(thinking.current)
        XCTAssertTrue(PhoneModelPickerProjection.canChangeThinking(to: .medium, snapshot: snapshot))

        let unknownDefault = try readySnapshot(effort: nil, efforts: ["future", "high"])
        XCTAssertNil(unknownDefault.currentEffort)
        XCTAssertEqual(unknownDefault.models[0].selectionEffort, .high)

        let onlyFuture = try readySnapshot(effort: nil, efforts: ["future"])
        XCTAssertNil(PhoneModelPickerProjection.thinking(onlyFuture))
        XCTAssertFalse(PhoneModelPickerProjection.cloud(onlyFuture)[0].selectable)
    }

    func testAssistantHomeKeepsAUsableOfferWhenEffortEntriesAreMalformedOrDuplicated() throws {
        for entries: [Any] in [["medium", 7], ["medium", "future", "future"], ["medium", "medium"]] {
            let snapshot = try readySnapshot(efforts: entries)
            let offer = try XCTUnwrap(snapshot.models.first)
            XCTAssertEqual(offer.efforts, [.medium])
            XCTAssertTrue(AgentHomeModelRows.cloud(snapshot, selected: nil)[0].selectable)
            XCTAssertEqual(AgentHomeModelRows.cloudChoice(for: offer)?.effort, .medium)
        }
    }

    func testConversationCanUseAnOfferWhenTheDestinationRecommendationCannotBeWritten() throws {
        let bytes = try fixture("destination.snapshot")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        object["recommended"] = ["source": "atum", "model": "nguyet-thuc", "effort": "maximum"]
        let destination = try NativeAPI.decode(ManagedModelDestinationSnapshot.self,
                                               from: JSONSerialization.data(withJSONObject: object))
        let offer = try readySnapshot(model: "nhat-thuc", efforts: ["medium"])
        let rows = PhoneModelPickerProjection.conversation(
            offer: offer, destination: destination, destinationID: try ManagedModelDestinationID("cloud"))
        XCTAssertEqual(rows.filter { $0.selectable && !$0.selected }.map(\.model), ["nhat-thuc"])
    }

    func testAssistantHomeUsesOnlyLevelsItsCloudWriteAccepts() throws {
        let snapshot = try readySnapshot(effort: nil, efforts: ["xhigh", "max", "high"])
        XCTAssertTrue(AgentHomeModelRows.cloud(snapshot, selected: nil)[0].selectable)
        XCTAssertEqual(AgentHomeModelRows.cloudChoice(for: snapshot.models[0])?.effort, .high)

        let unsupported = try readySnapshot(effort: nil, efforts: ["xhigh", "max", "future"])
        XCTAssertFalse(AgentHomeModelRows.cloud(unsupported, selected: nil)[0].selectable)
    }

    func testThereIsNoThinkingControlForOneLevelOrAModelThatCannotBeWritten() throws {
        XCTAssertNil(PhoneModelPickerProjection.thinking(try readySnapshot(efforts: ["medium"])),
                     "a control with one choice is not a control")
        XCTAssertNil(PhoneModelPickerProjection.thinking(try cloudSnapshot()),
                     "the current model is not eligible now, so nothing can be written")
    }

    func testOnlyAnOfferedDifferentLevelMayBeWritten() throws {
        let snapshot = try readySnapshot(effort: "medium", efforts: ["low", "medium"])
        XCTAssertTrue(PhoneModelPickerProjection.canChangeThinking(to: .low, snapshot: snapshot))
        XCTAssertFalse(PhoneModelPickerProjection.canChangeThinking(to: .medium, snapshot: snapshot),
                       "already the saved level")
        XCTAssertFalse(PhoneModelPickerProjection.canChangeThinking(to: .high, snapshot: snapshot),
                       "not a level this model offers")
        XCTAssertFalse(PhoneModelPickerProjection.canChangeThinking(to: .low, snapshot: try cloudSnapshot()))
    }

    func testAThinkingChangeIsTheSameFencedWriteAModelPickIs() throws {
        let snapshot = try readySnapshot(effort: "medium")
        let write = try ManagedModelWrite(requestId: try NativeID(UUID().uuidString.lowercased()),
                                          snapshot: snapshot, model: "nguyet-thuc", effort: .high)
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(write)) as? [String: Any])
        let choice = try XCTUnwrap(encoded["choice"] as? [String: Any])
        XCTAssertEqual(choice["model"] as? String, "nguyet-thuc")
        XCTAssertEqual(choice["effort"] as? String, "high")
        XCTAssertEqual(encoded["expectedRevision"] as? Int, 1, "fenced by the snapshot it was read from")
        // The contract still refuses a level the model does not offer.
        XCTAssertThrowsError(try ManagedModelWrite(
            requestId: try NativeID(UUID().uuidString.lowercased()),
            snapshot: try readySnapshot(efforts: ["low", "medium"]), model: "nguyet-thuc", effort: .high))
    }

    func testLateOfferCannotChangeThinkingForThePreviousDestinationModel() throws {
        let cloud = try ManagedModelDestinationID("cloud")
        let savedDefault = try destinationSnapshot()
        var before = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture("destination.snapshot")) as? [String: Any])
        before["revision"] = savedDefault.revision - 1
        before["choices"] = [["destination": "cloud", "source": "atum", "model": "nhat-thuc", "effort": "medium"]]
        let prior = try NativeAPI.decode(ManagedModelDestinationSnapshot.self,
                                         from: JSONSerialization.data(withJSONObject: before))
        let pending = PhoneModelPickerProjection.conversation(offer: nil, destination: prior, destinationID: cloud)
        XCTAssertEqual(pending.filter(\.selected).map(\.model), [ManagedModelLineup.hardAlias])
        XCTAssertEqual(pending.filter { $0.selectable && !$0.selected }.map(\.model), [ManagedModelLineup.defaultAlias])

        // The destination fallback saves the default while the offer read is pending.
        let late = try readySnapshot(model: ManagedModelLineup.hardAlias, revision: 1)
        let withLateOffer = PhoneModelPickerProjection.conversation(
            offer: late, destination: savedDefault, destinationID: cloud
        )
        XCTAssertEqual(withLateOffer.filter(\.selected).map(\.model), [ManagedModelLineup.defaultAlias])
        XCTAssertNil(PhoneModelPickerProjection.conversationThinking(
            offer: late, rows: withLateOffer, work: .init(revision: late.revision, selection: nil)
        ))

        // The post-write offer read restores thinking with its own revision fence.
        let current = try readySnapshot(revision: 2)
        let rows = PhoneModelPickerProjection.conversation(offer: current, destination: savedDefault, destinationID: cloud)
        let thinking = try XCTUnwrap(PhoneModelPickerProjection.conversationThinking(
            offer: current, rows: rows, work: .init(revision: current.revision, selection: nil)
        ))
        XCTAssertEqual([thinking.model], rows.filter(\.selected).map(\.model))
        XCTAssertTrue(thinking.canChange(to: .high))
        let requestID = try NativeID("00000000-0000-4000-8000-303617b97304")
        let write = try ManagedModelWrite(requestId: requestID, snapshot: current,
                                          model: thinking.model, effort: .high)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(write)) as? [String: Any])
        XCTAssertEqual((body["choice"] as? [String: Any])?["model"] as? String, ManagedModelLineup.defaultAlias)
        XCTAssertEqual(body["expectedRevision"] as? Int, 2)
    }

    func testCloudThinkingRequiresAKnownClearedWorkChoiceAtTheSamePersistedRevision() throws {
        let offer = try readySnapshot(revision: 4)
        let rows = PhoneModelPickerProjection.conversation(
            offer: offer, destination: nil, destinationID: try .init("cloud")
        )
        let work = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-5.4"))
        let unavailableWork: [WorkModelSelectionSnapshot?] = [
            nil, .init(revision: 4, selection: work), .init(revision: 5, selection: nil)
        ]
        for unavailable in unavailableWork {
            XCTAssertNil(PhoneModelPickerProjection.conversationThinking(offer: offer, rows: rows, work: unavailable))
        }
        XCTAssertNotNil(PhoneModelPickerProjection.conversationThinking(
            offer: offer, rows: rows, work: .init(revision: 4, selection: nil)
        ))
        let missing = WorkModelSelectionSnapshot(revision: 0, selection: nil)
        XCTAssertFalse(missing.permitsCloudEffortWrite(at: 0))
    }

    func testSwitchBackNamesTheRecommendationForAMacOnAConnection() throws {
        let snapshot = try NativeAPI.decode(
            ManagedModelDestinationSnapshot.self, from: fixture("destination.snapshot"))
        // `mac:book-a` runs its own OpenRouter key, `mac:mini-a` a ChatGPT plan.
        for mac in ["mac:book-a", "mac:mini-a"] {
            let destination = try ManagedModelDestinationID(mac)
            let model = try XCTUnwrap(PhoneModelPickerProjection.switchBackModel(snapshot, destination: destination), mac)
            XCTAssertEqual(model, snapshot.recommended.model, mac)
            XCTAssertTrue(PhoneModelPickerProjection.canSelectAtumModel(
                model, snapshot: snapshot, destination: destination, cloudEligibleAliases: []),
                "the way back is the same write boundary as picking that model")
        }
    }

    func testThereIsNoWayBackWhenAlreadyOnAtumOrNotAMacOrNotInTheLatestSnapshot() throws {
        let snapshot = try NativeAPI.decode(
            ManagedModelDestinationSnapshot.self, from: fixture("destination.snapshot"))
        for destination in ["mac:mini-b", "cloud", "mac:new-device"] {
            XCTAssertNil(PhoneModelPickerProjection.switchBackModel(
                snapshot, destination: try ManagedModelDestinationID(destination)), destination)
        }
    }

    func testTheWayBackFallsBackToTheLineUpDefaultWhenTheRecommendationCannotBePicked() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(
            with: fixture("destination.snapshot")) as? [String: Any])
        object["recommended"] = ["source": "atum", "model": ManagedModelLineup.announcedAlias, "effort": "medium"]
        let snapshot = try NativeAPI.decode(ManagedModelDestinationSnapshot.self,
                                            from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(PhoneModelPickerProjection.switchBackModel(
            snapshot, destination: try ManagedModelDestinationID("mac:book-a")), ManagedModelLineup.defaultAlias)
    }

    func testCloudDestinationCannotUseMacProjectionOrDecodeExternalSource() throws {
        let snapshotData = try fixture("destination.snapshot")
        let snapshot = try NativeAPI.decode(ManagedModelDestinationSnapshot.self, from: snapshotData)
        XCTAssertEqual(PhoneModelPickerProjection.mac(
            snapshot, destination: try ManagedModelDestinationID("cloud")
        ), [])

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: snapshotData) as? [String: Any])
        var choices = try XCTUnwrap(object["choices"] as? [[String: Any]])
        choices[0]["source"] = "chatgpt_plan"
        choices[0]["model"] = "gpt-6-luna"
        object["choices"] = choices
        XCTAssertThrowsError(try NativeAPI.decode(
            ManagedModelDestinationSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object)
        ))
    }

    // MARK: The conversation picker, 1.4 subscriptions and the restored line-up

    /// The 1.4 contract is additive: the same shape plus `opencode_go` on a
    /// cloud destination. The phone accepts both profile literals and keeps a
    /// 1.3 snapshot working exactly as before.
    private func destinationSnapshot(cloudSource: String, model: String, revision: Int = 3) throws
        -> ManagedModelDestinationSnapshot {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(
            with: fixture("destination.snapshot")) as? [String: Any])
        object["profile"] = cloudSource == "chatgpt_plan" ? "atum.model-choice/1.5" : "atum.model-choice/1.4"
        object["revision"] = revision
        var choices = try XCTUnwrap(object["choices"] as? [[String: Any]])
        choices[0] = ["destination": "cloud", "source": cloudSource, "model": model, "effort": "high"]
        object["choices"] = choices
        return try NativeAPI.decode(
            ManagedModelDestinationSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
    }

    func testA14SnapshotDecodesAndDrawsTheSavedSubscriptionAfterTheLineUp() throws {
        let snapshot = try destinationSnapshot(cloudSource: "opencode_go", model: "glm-5.2")
        let destination = try ManagedModelDestinationID("cloud")
        let lineUp = PhoneModelPickerProjection.conversation(
            offer: nil, destination: snapshot, destinationID: destination)
        XCTAssertEqual(lineUp.map(\.model), ["nguyet-thuc", "nhat-thuc", "thai-cuc"],
                       "the line-up stays present when only the 1.4 read answers")
        XCTAssertTrue(lineUp.allSatisfy { !$0.selected },
                      "the saved choice belongs to a subscription")

        let subscriptions = PhoneModelPickerProjection.subscriptions(snapshot, destination: destination)
        XCTAssertEqual(subscriptions.count, 1)
        XCTAssertEqual(subscriptions[0].source, .opencodeGo)
        XCTAssertEqual(subscriptions[0].model, "glm-5.2")
        XCTAssertTrue(subscriptions[0].isSubscription)
        XCTAssertFalse(subscriptions[0].selected)
        XCTAssertFalse(subscriptions[0].selectable,
                       "without the account status the saved choice stays read-only")
    }

    @MainActor
    func testClosingThePickerKeepsItsSubmittedPlanUntilTheServerSettlesIt() async throws {
        let before = try destinationSnapshot()
        let server = try destinationSnapshot(cloudSource: "atum", model: ManagedModelLineup.hardAlias, revision: 4)
        let saved = try destinationSnapshot(cloudSource: "chatgpt_plan", model: "gpt-6.1", revision: 5)
        let store = ManagedModelPickerState<ManagedModelDestinationSnapshot>(revision: \.revision)
        let choice = ManagedModelPickerChoice.subscription(.chatGPTPlan, model: "gpt-6.1", effort: .high)
        var picker = ModelPickerLifetime()
        let selection = picker.beginSelection()
        let (started, notice) = AsyncStream<Void>.makeStream()
        var firstReply: CheckedContinuation<Void, Never>?
        var sent: [Int64] = []
        var consentChecks = 0
        let write = Task {
            await store.save(from: before, choice: choice, requestID: ModelWriteRequests<NativeID>.freshID(),
                             refreshAfterSecondConflict: true, isCurrent: { true }, fetch: { server },
                             revalidate: { consentChecks += 1; return true }) { fence, _ in
                sent.append(fence.revision)
                if fence == before {
                    await withCheckedContinuation {
                        firstReply = $0
                        notice.yield(())
                        notice.finish()
                    }
                    throw ManagedModelFenceConflict.revision
                }
                return saved
            }
        }
        _ = await started.first(where: { _ in true })

        picker.retire()
        XCTAssertFalse(picker.isCurrent(selection), "consent presentation still belongs to the open picker")
        let reopened = try await store.read(isCurrent: { true }) { before }
        XCTAssertEqual(reopened, before)
        XCTAssertEqual(store.submittedChoice, choice)
        let pending = PhoneModelPickerProjection.chipPresentation(unsettled: store.unsettledChoice, pick: nil,
                                                                   destination: reopened, offer: nil)
        guard case .pending = pending else { return XCTFail("The submitted plan must not read as current") }

        firstReply?.resume()
        guard case let .saved(settled) = await write.value else { return XCTFail("The submitted write did not settle") }
        XCTAssertEqual(sent, [before.revision, server.revision])
        XCTAssertEqual(consentChecks, 1)
        XCTAssertNil(store.submittedChoice)
        XCTAssertEqual(settled, saved)
        let readback = try await store.read(isCurrent: { true }) { before }
        XCTAssertEqual(readback, saved)
    }

    @MainActor
    func testAWriteWithALostReplyClearsThePendingChipAgainstServerReadback() async throws {
        let before = try destinationSnapshot()
        let server = try destinationSnapshot(cloudSource: "atum", model: ManagedModelLineup.hardAlias, revision: 4)
        let store = ManagedModelPickerState<ManagedModelDestinationSnapshot>(revision: \.revision)
        let choice = ManagedModelPickerChoice.subscription(.chatGPTPlan, model: "gpt-6.1", effort: .high)
        let result = await store.save(
            from: before, choice: choice, requestID: ModelWriteRequests<NativeID>.freshID(),
            refreshAfterSecondConflict: true, isCurrent: { true }, fetch: {
                XCTAssertEqual(store.submittedChoice, choice)
                return server
            }, refreshAfterTransportFailure: true
        ) { _, _ in throw NativeDomainClientFailure.transportUnavailable }

        guard case .failed = result else { return XCTFail("A lost reply is still a failed write response") }
        XCTAssertNil(store.submittedChoice)
        XCTAssertEqual(store.snapshot, server)
        XCTAssertEqual(PhoneModelPickerProjection.chip(pick: nil, destination: store.snapshot, offer: nil)?.source, .atum)
    }

    @MainActor
    func testLostReplyAndFailedReadbackLeaveTheBillingRoutePendingUntilReplay() async throws {
        let before = try destinationSnapshot(cloudSource: "chatgpt_plan", model: "gpt-6.1")
        let after = try destinationSnapshot(cloudSource: "atum", model: ManagedModelLineup.hardAlias, revision: 4)
        let store = ManagedModelPickerState<ManagedModelDestinationSnapshot>(revision: \.revision)
        let choice = ManagedModelPickerChoice.destination(try ManagedModelDestinationID("cloud"),
                                                          model: ManagedModelLineup.hardAlias)
        let id = ModelWriteRequests<NativeID>.freshID()
        _ = try await store.read(isCurrent: { true }) { before }
        let first = await store.save(from: before, choice: choice, requestID: id,
                                     refreshAfterSecondConflict: true, isCurrent: { true }, fetch: {
            throw NativeDomainClientFailure.transportUnavailable
        }, refreshAfterTransportFailure: true) { _, _ in
            throw NativeDomainClientFailure.transportUnavailable
        }
        guard case .failed = first else { return XCTFail("Expected an ambiguous write") }
        XCTAssertNil(store.submittedChoice)
        XCTAssertEqual(store.unsettledChoice, choice)
        let pending = PhoneModelPickerProjection.chipPresentation(unsettled: store.unsettledChoice, pick: nil,
                                                                   destination: store.snapshot, offer: nil)
        XCTAssertEqual(pending, .pending(modelName: "Nhật Thực"))

        let replay = await store.save(from: before, choice: choice, requestID: ModelWriteRequests<NativeID>.freshID(),
                                      refreshAfterSecondConflict: true, isCurrent: { true }, fetch: { after }) { _, key in
            XCTAssertEqual(key, id)
            return after
        }
        guard case .saved = replay else { return XCTFail("Expected replay to settle the write") }
        XCTAssertNil(store.unsettledChoice)
        XCTAssertEqual(PhoneModelPickerProjection.chipPresentation(unsettled: store.unsettledChoice, pick: nil,
                                                                   destination: store.snapshot, offer: nil),
                       .confirmed(.init(name: "Nhật Thực", source: .atum)))
    }

    @MainActor
    func testLateAtumReceiptAfterDismissalCannotPublishOverANewerSubscriptionChoice() async throws {
        let before = try destinationSnapshot()
        let newer = try destinationSnapshot(cloudSource: "chatgpt_plan", model: "gpt-6.1", revision: 4)
        let offer = try cloudSnapshot()
        let destinations = ManagedModelPickerState<ManagedModelDestinationSnapshot>(revision: \.revision)
        let offers = ManagedModelPickerState<ManagedModelSnapshot>(revision: \.revision)
        _ = try await destinations.read(isCurrent: { true }) { before }
        let submittedOver = destinations.snapshot?.revision
        var lifetime = ModelPickerLifetime()
        let selection = lifetime.beginSelection()
        let (started, notice) = AsyncStream<Void>.makeStream()
        var lateReceipt: CheckedContinuation<ManagedModelSnapshot, Never>?
        let write = Task {
            await offers.save(from: offer, choice: .offer(model: offer.choice.model, effort: .medium),
                              requestID: ModelWriteRequests<NativeID>.freshID(), refreshAfterSecondConflict: false,
                              isCurrent: { true }, fetch: { offer }) { _, _ in
                await withCheckedContinuation {
                    lateReceipt = $0
                    notice.yield(())
                    notice.finish()
                }
            }
        }
        _ = await started.first(where: { _ in true })
        lifetime.retire()
        XCTAssertFalse(lifetime.isCurrent(selection))
        _ = await destinations.save(from: before, choice: .subscription(.chatGPTPlan, model: "gpt-6.1", effort: .high),
                                    requestID: ModelWriteRequests<NativeID>.freshID(), refreshAfterSecondConflict: true,
                                    isCurrent: { true }, fetch: { newer }) { _, _ in newer }
        lateReceipt?.resume(returning: offer)
        guard case let .saved(receipt) = await write.value else { return XCTFail("Expected an Atum receipt") }
        let row = try XCTUnwrap(PhoneModelPickerProjection.cloud(receipt).first { $0.model == receipt.choice.model })
        let pick = PhoneModelPickerProjection.settledOfferPick(row, offerRevision: receipt.revision,
                                                               submittedOver: submittedOver,
                                                               destination: destinations.snapshot, offer: offers.snapshot)
        XCTAssertNil(pick)
        XCTAssertEqual(PhoneModelPickerProjection.chip(pick: pick, destination: destinations.snapshot,
                                                       offer: offers.snapshot)?.source, .chatGPTPlan)
    }

    @MainActor
    func testReplayedSubscriptionReceiptSettlesTheChipFromTheNewerHeldChoice() async throws {
        let before = try destinationSnapshot()
        let receipt = try destinationSnapshot(cloudSource: "chatgpt_plan", model: "gpt-6.1", revision: 4)
        let held = try destinationSnapshot(cloudSource: "atum", model: ManagedModelLineup.hardAlias, revision: 5)
        let state = ManagedModelPickerState<ManagedModelDestinationSnapshot>(revision: \.revision)
        let choice = ManagedModelPickerChoice.subscription(.chatGPTPlan, model: "gpt-6.1", effort: .high)
        let id = ModelWriteRequests<NativeID>.freshID()
        let tap = PhoneModelPickerProjection.Row(favoriteID: nil, source: .chatGPTPlan, model: "gpt-6.1",
                                                 displayName: "GPT-6.1", selected: false, selectable: true,
                                                 isSubscription: true, subscriptionEffort: .high)
        XCTAssertEqual(PhoneModelPickerProjection.settledDestinationPick(tap, destination: receipt), tap.selecting(true))

        let first = await state.save(from: before, choice: choice, requestID: id,
                                     refreshAfterSecondConflict: true, isCurrent: { true }, fetch: { before }) { _, _ in
            throw NativeDomainClientFailure.transportUnavailable
        }
        guard case .failed = first else { return XCTFail("Expected a lost response") }
        let latest = try await state.read(isCurrent: { true }) { held }
        let retry = await state.save(from: latest, choice: choice, requestID: ModelWriteRequests<NativeID>.freshID(),
                                     refreshAfterSecondConflict: true, isCurrent: { true }, fetch: { held }) { fence, key in
            XCTAssertEqual(fence, before)
            XCTAssertEqual(key, id)
            return receipt
        }
        guard case let .saved(settled) = retry else { return XCTFail("Expected the held snapshot after replay") }
        XCTAssertEqual(settled, held)
        let pick = PhoneModelPickerProjection.settledDestinationPick(tap, destination: settled).map {
            PhoneModelPickerProjection.ChipPick(row: $0, destinationRevision: settled.revision, offerRevision: nil)
        }
        let face = PhoneModelPickerProjection.ChipFace(name: "Nhật Thực", source: .atum)
        XCTAssertEqual(PhoneModelPickerProjection.chip(pick: pick, destination: settled, offer: nil), face)

        let refresh = try await state.read(isCurrent: { true }) { held }
        XCTAssertEqual(refresh.revision, settled.revision)
        let reconciled = PhoneModelPickerProjection.reconciled(pick, destination: refresh, offer: nil)
        XCTAssertEqual(PhoneModelPickerProjection.chip(pick: reconciled, destination: refresh, offer: nil), face)
    }

    func testOpencodeGoIsCloudOnly() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(
            with: fixture("destination.snapshot")) as? [String: Any])
        var choices = try XCTUnwrap(object["choices"] as? [[String: Any]])
        choices[1] = ["destination": "mac:mini-b", "source": "opencode_go",
                      "model": "glm-5.2", "effort": "high"]
        object["choices"] = choices
        XCTAssertThrowsError(try NativeAPI.decode(
            ManagedModelDestinationSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object)
        ))
    }

    func testAPickMovesTheCheckBeforeTheNextRead() throws {
        let offer = try cloudSnapshot()
        // The offer's saved choice is Nhật Thực; the 1.3 cloud default is
        // Nguyệt Thực. Before a pick, the 1.3 read is the authority.
        let destination = try NativeAPI.decode(
            ManagedModelDestinationSnapshot.self, from: fixture("destination.snapshot"))
        let before = PhoneModelPickerProjection.conversation(
            offer: offer, destination: destination,
            destinationID: try ManagedModelDestinationID("cloud"))
        XCTAssertEqual(before.filter(\.selected).map(\.model), [ManagedModelLineup.defaultAlias])

        // A successful 1.1 write moves the check at once; the old 1.3 read is
        // not allowed to pull it back until the next read returns.
        let after = PhoneModelPickerProjection.conversation(
            offer: offer, destination: destination,
            destinationID: try ManagedModelDestinationID("cloud"),
            selectedAtumModel: ManagedModelLineup.hardAlias)
        XCTAssertEqual(after.filter(\.selected).map(\.model), [ManagedModelLineup.hardAlias])
    }

    func testTheAnnouncedRowIsAlreadyInThe13Projection() throws {
        let mac = PhoneModelPickerProjection.mac(
            try NativeAPI.decode(ManagedModelDestinationSnapshot.self, from: fixture("destination.snapshot")),
            destination: try ManagedModelDestinationID("mac:mini-b"))
        XCTAssertEqual(mac.last?.model, ManagedModelLineup.announcedAlias)
        XCTAssertEqual(mac.last?.displayName, "Thái Cực")
        XCTAssertEqual(mac.last?.tagline, .flagship)
        XCTAssertEqual(mac.last?.announced, true)
        XCTAssertEqual(mac.last?.selectable, false)
    }
}
