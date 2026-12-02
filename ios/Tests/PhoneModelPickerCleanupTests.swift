import AtumChat
import Foundation
import XCTest
@testable import AtumNativeAPI

/// W4-AF (owner, 2026-11-29, TestFlight r13): the picker names every model by
/// its plain name, never the retired moniker and never a default while reads
/// are in flight; each model is listed once, never under a raw size suffix;
/// and the list opens short, by priority, with the rest behind "Show all models".
@available(macOS 14.0, *)
@MainActor final class PhoneModelPickerCleanupTests: XCTestCase {
    typealias Row = PhoneModelPickerProjection.Row
    typealias WorkRow = PhoneModelPickerProjection.WorkRow

    private let cloud = try! ManagedModelDestinationID("cloud")
    private let agent = try! NativeID("7ad4a8b3-58fa-40b9-9f68-d595bbff618e")

    // MARK: Fixtures

    private func decode<T: Decodable>(_ type: T.Type, _ object: [String: Any]) throws -> T {
        try NativeAPI.decode(type, from: JSONSerialization.data(withJSONObject: object))
    }

    private func offer(_ alias: String, name: String, providerModel: String) -> [String: Any] {
        ["alias": alias, "displayName": name, "providerModel": providerModel,
         "contextBudget": 120_000, "outputBudget": 16_384,
         "efforts": ["low", "medium", "high"], "defaultEffort": "medium",
         "cost": ["currency": "USD", "inputPerMtok": "1.00", "outputPerMtok": "2.00",
                  "maxTurnMicroProtons": 1],
         "eligibility": ["state": "ready"], "inputModalities": ["text"], "supportsTools": true]
    }

    /// A 1.1 offer. `legacy` is a server from before platform #952, whose
    /// display names only spell the alias (the retired monikers, built here
    /// from the alias so no moniker string is written anywhere).
    private func offerSnapshot(legacy: Bool = false, selectedAlias: String = ManagedModelLineup.defaultAlias,
                               defaultName: String = "GPT-6 Luna", defaultProvider: String = "openai/gpt-6-luna",
                               extra: [[String: Any]] = []) throws -> ManagedModelSnapshot {
        func spelled(_ alias: String, _ version: String) -> String {
            alias.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
                + " " + version
        }
        let digest = String(repeating: "a", count: 64)
        return try decode(ManagedModelSnapshot.self, [
            "profile": "atum.model-choice/1.1", "agentPrincipal": agent.rawValue,
            "revision": 2, "source": "saved", "policyVersion": "2026-11-27.1", "policyDigest": digest,
            "choice": ["v": 2, "source": "atum", "model": selectedAlias, "effort": "medium"],
            "models": [
                offer("nguyet-thuc", name: legacy ? spelled("nguyet-thuc", "1.3") : defaultName,
                      providerModel: defaultProvider),
                offer("nhat-thuc", name: legacy ? spelled("nhat-thuc", "1.2") : "GPT-6.1 Terra",
                      providerModel: "openai/gpt-6.1-terra"),
            ] + extra,
            "runtimes": [["runtime": "cloud"]],
            "grant": ["profile": "atum.model-grant/1", "state": "active", "alias": selectedAlias,
                      "model": selectedAlias, "effort": "medium", "policyDigest": digest,
                      "contextBudget": 120_000, "outputBudget": 16_384, "maxTurnMicroProtons": 1],
        ])
    }

    private func destination(cloudChoice: [String: Any]? = nil) throws -> ManagedModelDestinationSnapshot {
        try decode(ManagedModelDestinationSnapshot.self, [
            "profile": "atum.model-choice/1.5", "agentPrincipal": agent.rawValue,
            "revision": 7, "policyDigest": String(repeating: "b", count: 64),
            "recommended": ["source": "atum", "model": "nguyet-thuc", "effort": "medium"],
            "choices": cloudChoice.map { [$0] } ?? [],
            "dailyCap": ["dailyProtons": 0, "timeZone": "Asia/Ho_Chi_Minh",
                         "warningPercent": 80, "counts": "atum_billed_only"],
            "spend": ["day": "2026-11-29", "usedProtons": 0, "state": "normal", "notice": "none"],
        ])
    }

    private func model(_ id: String, _ name: String) -> [String: Any] {
        ["id": id, "displayName": name, "efforts": ["low", "medium", "high"], "defaultEffort": "medium",
         "contextBudget": 400_000, "outputBudget": 128_000]
    }

    private func relayAccount(_ models: [[String: Any]]) throws -> PhoneSubscriptionAccount {
        let relay = try decode(ChatGPTRelayStatus.self, [
            "profile": "atum.chatgpt-relay/1", "revision": 3, "state": "enabled",
            "deviceServiceId": "11111111-2222-4333-8444-555555555555", "selectedAt": 1_764_000_000,
            "models": models,
        ])
        return PhoneSubscriptionAccount(chatGPT: relay, openCodeGo: nil)
    }

    private func row(_ model: String, connection: String = "c", selected: Bool = false,
                     unavailable: Row.Unavailable? = nil, subscription: Bool = false) -> Row {
        Row(favoriteID: nil, source: subscription ? .chatGPTPlan : .ownKey("p"), model: model, displayName: model,
            selected: selected, selectable: true, connectionID: subscription ? nil : connection,
            isSubscription: subscription, unavailable: unavailable)
    }

    private func workRow(_ plan: AccountPlan, _ model: String, selected: Bool = false,
                         selectable: Bool = true) -> WorkRow {
        WorkRow(id: WorkModelSelection(plan: plan, model: model)!, displayName: model,
                selected: selected, selectable: selectable)
    }

    // MARK: 1. Plain names, never the moniker

    func testFirstFrameUsesThePersistedChoiceUntilALiveWorkReadAnswers() async throws {
        let suite = "PhoneModelPickerCleanupTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scope = ModelPickerPreferencesStore.AgentScope(accountID: "@owner:atum.test",
                                                           roomID: "!assistant:atum.test", principal: agent.rawValue)
        let preferences = ModelPickerPreferencesStore(defaults: defaults)
        let offer = try offerSnapshot(legacy: true, selectedAlias: ManagedModelLineup.hardAlias)
        let last = try XCTUnwrap(PhoneModelPickerProjection.chip(pick: nil, destination: nil, offer: offer))
        preferences.remember(.init(model: try XCTUnwrap(last.model), name: last.name), for: scope)

        let reopened = ModelPickerPreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let stored = try XCTUnwrap(reopened.resolvedModel(for: scope))
        let remembered = PhoneModelPickerProjection.ChipShown.remembered(stored.name)
        func shown(work: PhoneModelPickerProjection.WorkFace? = nil,
                   remembered: PhoneModelPickerProjection.ChipShown?) -> PhoneModelPickerProjection.ChipShown? {
            PhoneModelPickerProjection.shownChip(settled: false, picked: false, work: work, cloud: last,
                                                 remembered: remembered)
        }
        XCTAssertEqual(shown(remembered: remembered)?.name, "GPT-6.1 Terra")
        XCTAssertNil(shown(remembered: nil))
        for retiredOrPlaceholder in ["Nguyệt Thực", "Model", "Loading model…"] {
            XCTAssertNil(shown(remembered: .remembered(retiredOrPlaceholder)))
        }
        let current = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6.1-sol"))
        let work = try codexPicker(models: [["id": current.model, "displayName": "GPT-6.1 Sol"]], selection: current)
        await work.reload()
        let face = PhoneModelPickerProjection.workFace(current, reported: [], state: work.value)
        XCTAssertEqual(shown(work: face, remembered: remembered)?.name, "GPT-6.1 Sol")
        XCTAssertEqual(shown(work: face, remembered: remembered)?.model, current.model)
    }

    func testAnOfferNamesEachAliasByItsPlainModelName() throws {
        let names = ManagedModelNames(offer: try offerSnapshot())
        XCTAssertEqual(names["nguyet-thuc"], "GPT-6 Luna")
        XCTAssertEqual(names["nhat-thuc"], "GPT-6.1 Terra")
    }

    func testAnOlderServersMonikerIsReplacedByTheProviderModelsWords() throws {
        let legacy = try offerSnapshot(legacy: true)
        // The served aliases' display names are never read (desktop #186): the plain
        // name is the provider model's.
        XCTAssertNotEqual(legacy.models[0].displayName, "GPT-6 Luna")
        XCTAssertEqual(legacy.models.map(\.name), ["GPT-6 Luna", "GPT-6.1 Terra"])
        XCTAssertEqual(ManagedModelName.name(alias: "nguyet-thuc", displayName: "Anything",
                                             providerModel: "openai/gpt-6.1-sol"), "GPT-6.1 Sol")
        let rows = PhoneModelPickerProjection.cloud(legacy)
        XCTAssertEqual(rows.map(\.displayName), ["GPT-6 Luna", "GPT-6.1 Terra", "Sonnet 5.5"])
        XCTAssertEqual(PhoneModelPickerProjection.chip(pick: nil, destination: nil, offer: legacy)?.name, "GPT-6 Luna")
    }

    func testANewerAliasKeepsTheServersOwnName() {
        XCTAssertEqual(ManagedModelName.name(alias: "gemini", displayName: "Gemini 3.8 Flash",
                                             providerModel: "google/gemini-3.8-flash"), "Gemini 3.8 Flash")
        XCTAssertEqual(ManagedModelName.name(alias: "nhat-thuc", displayName: "GPT-6.1 Terra",
                                             providerModel: "openai/gpt-6.1-terra"), "GPT-6.1 Terra")
    }

    func testTheOfferWinsOverANameAnEarlierReadLeft() throws {
        let names = ManagedModelNames(offer: try offerSnapshot(), cached: ["nguyet-thuc": "Old", "other": "Kept"])
        XCTAssertEqual(names["nguyet-thuc"], "GPT-6 Luna")
        XCTAssertEqual(names["other"], "Kept")
    }

    func testRetiredNamesCannotComeBackFromAnOfferPeerOrCache() throws {
        let stale = "Nguye\u{0323}\u{0302}t_Thu\u{0323}\u{031B}c 1.3"
        let alias = ManagedModelLineup.defaultAlias
        let names = ManagedModelNames(cached: [alias: stale])
        XCTAssertNil(names[alias])
        for wireAlias in [ManagedModelLineup.hardAlias, "binh-minh", "thai-cuc"] {
            let label = wireAlias.replacingOccurrences(of: "-", with: "_").uppercased() + " 1.3"
            XCTAssertNil(ModelDisplayName.showable(label))
        }
        XCTAssertNil(ManagedModelName.name(alias: alias, displayName: stale, providerModel: "atum-managed/\(alias)"))
        XCTAssertNil(ManagedModelName.name(alias: alias, displayName: stale, providerModel: "openai//gpt-6-luna"))
        XCTAssertEqual(ManagedModelName.name(alias: "other", displayName: stale, providerModel: "openai/gpt-6-sol"),
                       "GPT-6 Sol")
        XCTAssertEqual(ModelDisplayName.name(model: "gpt-6-sol", displayName: stale), "GPT-6 Sol")
        XCTAssertEqual(ModelDisplayName.destinationLabel(model: alias), "Atum")
        XCTAssertNil(PhoneModelPickerProjection.shownChip(settled: false, picked: false, work: nil,
                                                          cloud: nil, remembered: .remembered(stale)))
        let current = ManagedModelNames(offer: try offerSnapshot())
        XCTAssertEqual(AgentHomeModelRows.modelName(source: .atum, model: "binh-minh",
                                                    peerLabel: "Stale peer name", names: current), "GPT-6 Luna")
        XCTAssertNil(AgentHomeModelRows.modelName(source: .atum, model: alias, peerLabel: stale, names: names))
    }

    func testRetiredSavedChoiceUsesTheOfferNameWithoutChangingItsWireAlias() throws {
        let saved = try destination(cloudChoice: ["destination": "cloud", "source": "atum",
                                                  "model": "binh-minh", "effort": "medium"])
        let offer = try offerSnapshot()
        let rows = PhoneModelPickerProjection.conversation(offer: offer, destination: saved, destinationID: cloud)
        XCTAssertEqual(rows.filter(\.selected).map(\.model), [ManagedModelLineup.defaultAlias])
        XCTAssertEqual(PhoneModelPickerProjection.chip(pick: nil, destination: saved, offer: offer)?.name,
                       "GPT-6 Luna")
        XCTAssertEqual(saved.choice(for: cloud)?.model, "binh-minh")
    }

    func testTheExactProtectedOfferNamesTheCurrentRowAndKeepsItsWireID() throws {
        let alias = "google-protected"
        let offer = try offerSnapshot(selectedAlias: alias, extra: [
            self.offer(alias, name: "Gemini 3.8 Flash", providerModel: "google/gemini-3.8-flash")
        ])
        let saved = try destination(cloudChoice: ["destination": "cloud", "source": "atum",
                                                  "model": alias, "effort": "medium"])
        let rows = PhoneModelPickerProjection.conversation(offer: offer, destination: saved, destinationID: cloud)
        let current = try XCTUnwrap(rows.first(where: \.selected))
        XCTAssertEqual(rows.filter(\.selected).map(\.model), [alias])
        XCTAssertEqual(current.displayName, "Gemini 3.8 Flash")
        XCTAssertEqual(rows.first?.displayName, "GPT-6 Luna")
        XCTAssertEqual(PhoneModelPickerProjection.chip(pick: nil, destination: saved, offer: offer)?.name,
                       current.displayName)
        XCTAssertNil(ManagedModelNames(offer: try offerSnapshot())[alias], "Luna cannot name an unoffered protected alias")
        XCTAssertNil(ManagedModelNames(offer: try offerSnapshot())["default"])

        let write = try ManagedModelWrite(requestId: agent, snapshot: offer, model: current.model, effort: .medium)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(write)) as? [String: Any])
        let choice = try XCTUnwrap(payload["choice"] as? [String: Any])
        XCTAssertEqual(choice["model"] as? String, alias)
    }

    func testAnExactRuntimeEquivalentOfferWinsOverTheFallbackName() throws {
        let alias = "binh-minh"
        let snapshot = try offerSnapshot(selectedAlias: alias, extra: [
            offer(alias, name: "GPT-6 Sol", providerModel: "openai/gpt-6-sol")
        ])
        let rows = PhoneModelPickerProjection.cloud(snapshot)
        XCTAssertEqual(rows.filter(\.selected).map(\.model), [alias])
        XCTAssertEqual(rows.first(where: \.selected)?.displayName, "GPT-6 Sol")
    }

    func testAnUnnamedSavedChoiceDoesNotFallBackToTheOfferDefault() throws {
        let saved = try destination(cloudChoice: ["destination": "cloud", "source": "atum",
                                                  "model": "future-model", "effort": "medium"])
        XCTAssertNil(PhoneModelPickerProjection.chip(pick: nil, destination: saved, offer: try offerSnapshot()))
    }

    func testAtumRowsWithoutAnOfferHaveNoNameRatherThanABuiltInOne() throws {
        let rows = PhoneModelPickerProjection.conversation(offer: nil, destination: try destination(),
                                                           destinationID: cloud)
        XCTAssertEqual(rows.map(\.model), ManagedModelLineup.servedAliases + [ManagedModelLineup.announcedID])
        XCTAssertTrue(rows.dropLast().allSatisfy { $0.namePending && $0.displayName.isEmpty })
        XCTAssertFalse(rows.contains(where: \.selectable))
        XCTAssertEqual(rows.map(\.tagline), [.everyday, .hard, .flagship])
    }

    // MARK: The chip's first name (the r13 blip)

    func testTheChipsFirstRenderedNameBeforeAnyReadIsNeverAMoniker() throws {
        // Nothing read: no face at all, so the chip uses the loading copy.
        let before = PhoneModelPickerProjection.chip(pick: nil, destination: nil, offer: nil)
        XCTAssertNil(before)
        XCTAssertNil(PhoneModelPickerProjection.shownChip(settled: false, picked: false, work: nil,
                                                          cloud: before, remembered: nil))
        // A cached destination alone (the reads in flight) names nothing either.
        XCTAssertNil(PhoneModelPickerProjection.chip(pick: nil, destination: try destination(), offer: nil))
        let cachedNames = ManagedModelNames(cached: [ManagedModelLineup.defaultAlias: "GPT-6 Luna"])
        XCTAssertNil(PhoneModelPickerProjection.chip(pick: nil, destination: try destination(), offer: nil,
                                                     names: cachedNames), "a recommendation cannot name the chip")
        // Even an old server's offer read first never shows its moniker.
        let legacy = try offerSnapshot(legacy: true)
        let first = PhoneModelPickerProjection.chip(pick: nil, destination: nil, offer: legacy)
        XCTAssertEqual(first?.name, "GPT-6 Luna")
        XCTAssertNotEqual(first?.name, legacy.models[0].displayName)
    }

    func testTheChipHoldsACloudFaceUntilTheWorkReadHasAnswered() throws {
        let cloudFace = PhoneModelPickerProjection.ChipFace(name: "GPT-6 Luna", source: .atum)
        let work = PhoneModelPickerProjection.workFace(WorkModelSelection(plan: .codex, model: "gpt-6-sol"),
                                                       reported: [])
        // In flight: the cloud's saved Atum model is not drawn; Work may answer.
        XCTAssertNil(PhoneModelPickerProjection.shownChip(settled: false, picked: false, work: nil,
                                                          cloud: cloudFace, remembered: nil))
        // The last real face this assistant had stands in meanwhile.
        let remembered = PhoneModelPickerProjection.ChipShown.work(try XCTUnwrap(work))
        XCTAssertEqual(PhoneModelPickerProjection.shownChip(settled: false, picked: false, work: nil,
                                                            cloud: cloudFace, remembered: remembered), remembered)
        // Work answers: it is real at once, ahead of the cloud's choice.
        XCTAssertEqual(PhoneModelPickerProjection.shownChip(settled: false, picked: false, work: work,
                                                            cloud: cloudFace, remembered: nil)?.name, "GPT-6 Sol")
        // Settled with no Work model: the cloud's face.
        XCTAssertEqual(PhoneModelPickerProjection.shownChip(settled: true, picked: false, work: nil,
                                                            cloud: cloudFace, remembered: remembered), .cloud(cloudFace))
        // A pick names itself at once.
        XCTAssertEqual(PhoneModelPickerProjection.shownChip(settled: false, picked: true, work: nil,
                                                            cloud: cloudFace, remembered: nil), .cloud(cloudFace))
    }

    func testSettledCloudFacesWithNoWorkUseTheOfferOrStayUnnamed() throws {
        let retired = "Nguyệt Thực"
        let alias = ManagedModelLineup.defaultAlias
        let provider = "atum-managed/\(alias)"
        let saved = try destination(cloudChoice: ["destination": "cloud", "source": "atum",
                                                  "model": alias, "effort": "medium"])
        for (offered, expected) in [("GPT-6 Luna", Optional("GPT-6 Luna")), (retired, nil)] {
            let offer = try offerSnapshot(defaultName: offered, defaultProvider: provider)
            let cloud = PhoneModelPickerProjection.chip(pick: nil, destination: saved, offer: offer)
            let shown = PhoneModelPickerProjection.shownChip(settled: true, picked: false, work: nil,
                                                            cloud: cloud, remembered: .remembered(retired))
            XCTAssertEqual(shown?.name, expected)
        }
    }

    func testUnavailableDestinationKeepsOnlyARememberedCloudName() throws {
        let saved = try destination(cloudChoice: ["destination": "cloud", "source": "chatgpt_plan",
                                                  "model": "gpt-6-sol", "effort": "medium"])
        let account = try relayAccount([model("gpt-6-sol", "GPT-6 Sol")])
        let face = try XCTUnwrap(PhoneModelPickerProjection.chip(pick: nil, destination: saved,
                                                                offer: nil, account: account))
        for picked in [true, false] {
            XCTAssertEqual(PhoneModelPickerProjection.shownChip(settled: true, picked: picked, work: nil,
                                                                cloud: face, remembered: nil,
                                                                destinationIsRemembered: true), .remembered("GPT-6 Sol"))
        }
    }

    // MARK: 2. One row per model, never a size suffix

    func testTheRelaysLongContextAliasesAreNotListed() throws {
        let account = try relayAccount([model("gpt-6-sol", "GPT-6 Sol"), model("gpt-6-sol-900k", "GPT-6 Sol 900K"),
                                        model("gpt-5.6-luna-900K", "gpt-5.6-luna-900K")])
        let rows = PhoneModelPickerProjection.subscriptions(try destination(), destination: cloud, account: account)
        XCTAssertEqual(rows.map(\.model), ["gpt-6-sol"])
        XCTAssertFalse(rows.contains { $0.displayName.uppercased().contains("900K") })
    }

    func testASavedLongContextAliasCanBeNamedButIsNeverListedOrWritable() throws {
        let account = try relayAccount([model("gpt-6-sol", "GPT-6 Sol"), model("gpt-6-sol-900k", "GPT-6 Sol 900K")])
        let saved = try destination(cloudChoice: ["destination": "cloud", "source": "chatgpt_plan",
                                                  "model": "gpt-6-sol-900k", "effort": "medium"])
        let rows = PhoneModelPickerProjection.subscriptions(saved, destination: cloud, account: account)
        XCTAssertEqual(rows.map(\.model), ["gpt-6-sol"])
        XCTAssertTrue(rows.filter(\.selected).isEmpty)
        let alias = row("gpt-6-sol-900k", subscription: true)
        XCTAssertNil(PhoneModelPickerProjection.canSelectSubscription(alias, snapshot: saved, account: account))
        let chip = try XCTUnwrap(PhoneModelPickerProjection.chip(pick: nil, destination: saved, offer: nil, account: account))
        XCTAssertEqual(chip.name, "GPT-6 Sol")
        XCTAssertEqual(chip.model, "gpt-6-sol-900k", "the saved wire choice remains intact")
    }

    private func codexPicker(models: [[String: String]], selection: WorkModelSelection?) throws
        -> PhoneModelPickerWorkSelection {
        let plans: [[String: Any]] = [["plan": "codex", "status": "selectable", "models": models]]
        let eligible = try decode(WorkPlanEligibilitySnapshot.self, ["plans": plans])
        return PhoneModelPickerWorkSelection(agentPrincipal: agent, calls: WorkSelectionCalls(
            read: { _, _ in .init(revision: 7, selection: selection) },
            readEligibility: { _, _ in eligible },
            write: { _, _, _, _ in .conflict }), isCurrent: { true })
    }

    /// Desktop `bf9d4732`: a plan row carries the Macs that list its model (a
    /// Mac that lists none serves the whole plan). With Macs known and every
    /// one off, the row waits and cannot be chosen; a failed Mac read keeps
    /// the row choosable.
    func testWorkRowsCarryTheirMacsAndWaitWhileEveryMacIsOff() async throws {
        let plans: [[String: Any]] = [["plan": "claude", "status": "selectable", "models": [
            ["id": "claude-sonnet-5-5", "displayName": "Claude Sonnet 5.5"],
            ["id": "claude-opus-5-5", "displayName": "Claude Opus 5.5"],
            ["id": "claude-haiku-5-5", "displayName": "Claude Haiku 5.5"],
        ]]]
        let eligible = try decode(WorkPlanEligibilitySnapshot.self, ["plans": plans])
        let air = WorkPlanMachine(id: try NativeID("33333333-3333-4333-8333-33333333abcd"), plan: .claude,
                                  name: "MacBook Air", online: true, models: ["claude-sonnet-5-5"])
        let mini = WorkPlanMachine(id: try NativeID("44444444-4444-4444-8444-44444444abcd"), plan: .claude,
                                   name: nil, online: false, models: ["claude-opus-5-5", "claude-sonnet-5-5"])
        var machinesFail = false
        var asked: [AccountPlan] = []
        let picker = PhoneModelPickerWorkSelection(agentPrincipal: agent, calls: WorkSelectionCalls(
            read: { _, _ in .init(revision: 2, selection: nil) },
            readEligibility: { _, _ in eligible },
            write: { _, _, _, _ in .conflict },
            readMachines: { plan, _ in
                asked.append(plan)
                if machinesFail { throw ContractViolation.invalidValue }
                return [air, mini]
            }), isCurrent: { true })
        await picker.reload()
        XCTAssertEqual(asked, [.claude])
        let rows = PhoneModelPickerProjection.workRows(state: picker.value)
        XCTAssertEqual(rows.map(\.id.model), ["claude-sonnet-5-5", "claude-opus-5-5", "claude-haiku-5-5"])
        XCTAssertEqual(rows.map { $0.machines.map(\.id) }, [[air.id, mini.id], [mini.id], []])
        XCTAssertEqual(rows.map(\.macsOff), [false, true, false])
        XCTAssertEqual(rows.map(\.selectable), [true, false, true])
        let entries = rows.map { PhoneModelPickerCatalog.Entry(work: $0, subtitle: $0.macsOff ? "off" : "") }
        XCTAssertEqual(entries.map(\.isDisabled), [false, true, false])
        XCTAssertEqual(entries.map(\.subtitle), ["", "off", ""])
        XCTAssertFalse(entries[1].isSavedChoice)
        XCTAssertEqual(PhoneModelPickerCatalog.listed(entries), entries)

        machinesFail = true
        await picker.reload()
        XCTAssertTrue(PhoneModelPickerProjection.workRows(state: picker.value).allSatisfy(\.selectable))
    }

    func testWorkRowsDropTheLongContextAliasesEvenWhenSaved() async throws {
        let saved = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6-sol-900k"))
        let picker = try codexPicker(models: [
            ["id": "gpt-6-sol", "displayName": "GPT-6 Sol"],
            ["id": "gpt-6-sol-900k", "displayName": "GPT-6 Sol 900K"],
        ], selection: saved)
        await picker.reload()
        XCTAssertEqual(PhoneModelPickerProjection.workRows(state: picker.value).map(\.id.model), ["gpt-6-sol"])
        XCTAssertEqual(PhoneModelPickerProjection.workFace(saved, reported: [], state: picker.value)?.name, "GPT-6 Sol")
        XCTAssertTrue(SubscriptionModelListing.isListed("gpt-6-sol-900k", plan: .claude), "only ChatGPT carries them")
        XCTAssertTrue(SubscriptionModelListing.isListed("glm-900k", source: .opencodeGo))
    }

    func testOneChatGPTCatalogSurvivesSearchAndProviderFiltering() async throws {
        let ids = ["gpt-6.1-sol", "gpt-6.1-terra", "gpt-6-luna", "gpt-5.6-codex"]
        let names = ["GPT-6.1 Sol", "GPT-6.1 Terra", "GPT-6 Luna", "GPT-5.6 Codex"]
        let legacy = "gpt-6.1-sol-900K"
        let cloudSaved = try destination(cloudChoice: ["destination": "cloud", "source": "chatgpt_plan",
                                                       "model": ids[0], "effort": "medium"])
        let relay = try relayAccount(zip(ids, names).map { model($0.0, $0.1) }
                                      + [model(legacy, "GPT-6.1 Sol 900K"), model("gpt-6.1-mini", "GPT-6.1 mini")])
        let selection = try XCTUnwrap(WorkModelSelection(plan: .codex, model: ids[0]))
        let work = try codexPicker(models: zip(ids, names).map { ["id": $0.0, "displayName": $0.1] }
                                   + [["id": legacy, "displayName": "GPT-6.1 Sol 900K"]], selection: selection)
        await work.reload()
        let rows = PhoneModelPickerProjection.subscriptions(cloudSaved, destination: cloud, account: relay,
                                                             cloudSelectionConfirmed: false)
        let catalog = PhoneModelPickerProjection.pickerCatalog(rows: rows, work: work.rows, answering: selection)
        XCTAssertTrue(catalog.rows.isEmpty, "an inactive saved relay cannot create a second ChatGPT list")
        XCTAssertEqual(catalog.work.map(\.id.model), ids)
        // T3's catalog over that one list: one ChatGPT provider, every model
        // listed (no short list), search and the provider filter across it.
        let entries = catalog.work.map(PhoneModelPickerCatalog.Entry.init(work:))
        let groups = PhoneModelPickerCatalog.groupByProvider(entries) { _ in "ChatGPT plan" }
        XCTAssertEqual(groups.map(\.key), ["chatgpt_plan"])
        let all = PhoneModelPickerCatalog.sections(groups, filter: .none, query: "", favorites: [],
                                                   expansionOverrides: [])
        XCTAssertEqual(all.flatMap(\.entries).map(\.model), ids)
        let filter = PhoneModelPickerCatalog.Filter(provider: "chatgpt_plan")
        XCTAssertEqual(PhoneModelPickerCatalog.sections(groups, filter: filter, query: "5.6 coDEX", favorites: [],
                                                        expansionOverrides: []).flatMap(\.entries).map(\.model),
                       [ids[3]])
        XCTAssertTrue(PhoneModelPickerCatalog.sections(groups, filter: filter, query: "900K", favorites: [],
                                                       expansionOverrides: []).isEmpty)

        let fallback = PhoneModelPickerProjection.pickerCatalog(rows: rows, work: work.rows)
        XCTAssertEqual(fallback.rows.map(\.model), ids + ["gpt-6.1-mini"], "the saved relay stays visible while it answers")
        XCTAssertTrue(fallback.work.isEmpty)
    }

    func testWorkMustConfirmBeforeTheSavedCloudRouteGetsACheck() async throws {
        let saved = try destination(cloudChoice: ["destination": "cloud", "source": "chatgpt_plan",
                                                  "model": "gpt-6-sol", "effort": "medium"])
        let account = try relayAccount([model("gpt-6-sol", "GPT-6 Sol")])
        let workRevision = saved.revision + 6
        var workReadFails = true
        let picker = PhoneModelPickerWorkSelection(agentPrincipal: agent, calls: WorkSelectionCalls(
            read: { _, _ in
                if workReadFails { throw ContractViolation.invalidValue }
                return .init(revision: workRevision, selection: nil)
            },
            readEligibility: { _, _ in try self.decode(WorkPlanEligibilitySnapshot.self, ["plans": []]) },
            write: { _, _, _, _ in .conflict }), isCurrent: { true })
        func cloudRow() throws -> Row {
            let confirmed = PhoneModelPickerProjection.cloudSelectionConfirmed(
                work: picker.value, expectsWork: true)
            return try XCTUnwrap(PhoneModelPickerProjection.subscriptions(
                saved, destination: cloud, account: account, cloudSelectionConfirmed: confirmed).first)
        }

        XCTAssertTrue(try cloudRow().isSavedChoice)
        XCTAssertFalse(try cloudRow().selected)
        await picker.reload()
        XCTAssertEqual(picker.value?.readState, .failed)
        let unresolved = try cloudRow()
        XCTAssertFalse(unresolved.selected)
        XCTAssertEqual(PhoneModelPickerProjection.canSelectSubscription(
            unresolved, snapshot: saved, account: account, cloudSelectionConfirmed: false), .medium)

        picker.invalidateSelectionRead()
        await picker.reload()
        XCTAssertFalse(try cloudRow().selected, "an unresolved read alone cannot confirm Cloud")

        workReadFails = false
        await picker.reload()
        XCTAssertTrue(try cloudRow().selected, "a successful nil Work selection confirms Cloud")
        XCTAssertEqual(picker.value?.readySnapshot?.revision, workRevision)

        let work = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6-sol"))
        picker.recordSavedSelection(.init(revision: workRevision + 1, selection: work))
        picker.invalidateSelectionRead()
        await picker.reload()
        XCTAssertEqual(PhoneModelPickerProjection.answeringWork(picker.value), work)
        XCTAssertFalse(try cloudRow().selected, "newer Work supersedes the cloud write")
    }

    func testDedupKeepsASavedRouteAcrossCatalogOmissionAndDestinationRefresh() throws {
        let id = "gpt-6-sol"
        let saved = try destination(cloudChoice: ["destination": "cloud", "source": "chatgpt_plan",
                                                  "model": id, "effort": "medium"])
        let work = [workRow(.codex, id)]
        for (models, destinationReady) in [([model("gpt-6-luna", "GPT-6 Luna")], true),
                                            ([model(id, "GPT-6 Sol")], false)] {
            let rows = PhoneModelPickerProjection.subscriptions(saved, destination: cloud,
                                                                account: try relayAccount(models),
                                                                destinationReady: destinationReady)
            let row = try XCTUnwrap(rows.first { $0.model == id })
            XCTAssertFalse(row.selected)
            XCTAssertTrue(row.isSavedChoice)
            let catalog = PhoneModelPickerProjection.pickerCatalog(rows: rows, work: work)
            XCTAssertEqual(catalog.rows, rows)
            XCTAssertTrue(catalog.work.isEmpty)
            XCTAssertTrue(row.readOnly().isSavedChoice)
        }
    }

    func testDedupKeepsLegacyRouteBesideReadOnlyWorkOrWhileSaving() {
        let row = row("gpt-6-sol", subscription: true)
        let readOnlyWork = workRow(.codex, row.model, selected: true, selectable: false)
        XCTAssertEqual(PhoneModelPickerProjection.pickerCatalog(rows: [row], work: [readOnlyWork]).work, [readOnlyWork])
        let actionableWork = workRow(.codex, row.model)
        let saving = PhoneModelPickerProjection.pickerCatalog(rows: [], work: [actionableWork], savingRow: row)
        XCTAssertEqual(saving.rows, [row.readOnly()])
        XCTAssertTrue(saving.work.isEmpty)
    }

    // MARK: 3. T3's provider sections over the deduplicated catalog

    func testEachSubscriptionIsItsOwnProviderAndOnlyPrimaryProvidersOpen() {
        let atum = ManagedModelLineup.servedAliases.map {
            Row(favoriteID: $0, source: .atum, model: $0, displayName: $0, selected: false, selectable: true)
        }
        let relay = (1...5).map { row("gpt-\($0)", subscription: true) }
        let go = (1...4).map {
            Row(favoriteID: nil, source: .opencodeGo, model: "glm-\($0)", displayName: "GLM \($0)",
                selected: $0 == 4, selectable: true, isSubscription: true)
        }
        let keys = (1...4).map { row("key-\($0)", connection: "k") }
        let entries = (atum + relay + go + keys).map {
            PhoneModelPickerCatalog.Entry(row: $0, label: $0.displayName, subtitle: "")
        }
        let groups = PhoneModelPickerCatalog.groupByProvider(entries) { $0 }
        let sections = PhoneModelPickerCatalog.sections(groups, filter: .none, query: "", favorites: [],
                                                        expansionOverrides: [])
        XCTAssertEqual(sections.map(\.key), ["atum", "chatgpt_plan", "opencode_go", "k"])
        XCTAssertEqual(sections.map(\.collapsed), [false, false, false, true],
                       "Atum and ChatGPT are primary; OpenCode Go holds the saved model; the key folds")
        XCTAssertEqual(sections.map(\.modelCount), [atum.count, 5, 4, 4])
        XCTAssertEqual(sections[1].entries.map(\.model), relay.map(\.model), "every model, in catalog order")
        XCTAssertTrue(sections[3].entries.isEmpty)
    }

    func testWorkRowsGroupPerPlanInCatalogOrder() {
        let rows = (1...5).map { workRow(.codex, "gpt-\($0)", selected: $0 == 5) }
            + (1...2).map { workRow(.claude, "claude-\($0)") }
        let groups = PhoneModelPickerCatalog.groupByProvider(rows.map(PhoneModelPickerCatalog.Entry.init(work:))) { $0 }
        XCTAssertEqual(groups.map(\.key), ["chatgpt_plan", "claude-plan"])
        XCTAssertEqual(groups[0].entries.map(\.model), (1...5).map { "gpt-\($0)" })
        let sections = PhoneModelPickerCatalog.sections(groups, filter: .none, query: "", favorites: [],
                                                        expansionOverrides: [])
        XCTAssertEqual(sections.map(\.collapsed), [false, false], "both plans are T3 primary providers")
    }
}
