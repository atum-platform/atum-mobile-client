import AtumChat
import XCTest
@testable import AtumNativeAPI

/// The picker's catalog rules, ported from T3 Code mobile (r17; owner,
/// 2026-11-30). Each test names the T3 rule it pins; the rule map is
/// docs/ports/r17-t3-model-picker.md.
final class PhoneModelPickerCatalogTests: XCTestCase {
    typealias Row = PhoneModelPickerProjection.Row
    typealias Entry = PhoneModelPickerCatalog.Entry

    private func atum(_ alias: String, name: String, selected: Bool = false, badges: [Row.Badge] = []) -> Row {
        Row(favoriteID: alias, source: .atum, model: alias, displayName: name, selected: selected,
            selectable: true, badges: badges)
    }

    private func plan(_ model: String, name: String, selected: Bool = false,
                      unavailable: Row.Unavailable? = nil) -> Row {
        Row(favoriteID: nil, source: .chatGPTPlan, model: model, displayName: name, selected: selected,
            selectable: unavailable == nil, isSubscription: true, unavailable: unavailable)
    }

    private func key(_ provider: String, _ model: String, name: String, selected: Bool = false) -> Row {
        Row(favoriteID: provider + "/" + model, source: .ownKey(provider), model: model, displayName: name,
            selected: selected, selectable: true)
    }

    private var rows: [Row] {
        [
            atum(ManagedModelLineup.defaultAlias, name: "GPT-6 Luna", selected: true, badges: [.default]),
            atum(ManagedModelLineup.hardAlias, name: "GPT-6.1 Terra"),
            plan("gpt-6-sol", name: "GPT-6 Sol"),
            plan("gpt-6.1-sol", name: "GPT-6.1 Sol"),
            key("anthropic", "opus", name: "Claude Opus 5.5"),
            key("anthropic", "sonnet", name: "Claude Sonnet 5.5"),
            key("openrouter", "deepseek", name: "DeepSeek V4.1 Flash"),
        ]
    }

    private func groups(_ rows: [Row]? = nil) -> [PhoneModelPickerCatalog.ProviderGroup] {
        PhoneModelPickerCatalog.groupByProvider((rows ?? self.rows).map { Entry(row: $0, label: $0.displayName,
                                                                               subtitle: "") }) { key in
            ["atum": "Atum", "chatgpt_plan": "ChatGPT plan", "own_key:anthropic": "Anthropic",
             "own_key:openrouter": "OpenRouter"][key] ?? key
        }
    }

    private func sections(_ rows: [Row]? = nil, query: String = "", filter: PhoneModelPickerCatalog.Filter = .none,
                          favorites: Set<String> = [], overrides: Set<String> = [])
        -> [PhoneModelPickerCatalog.Section] {
        PhoneModelPickerCatalog.sections(groups(rows), filter: filter, query: query, favorites: favorites,
                                         expansionOverrides: overrides)
    }

    // MARK: Reasoning words (CodexProvider.ts:175-184)

    func testEveryLevelReadsT3sOwnEnglishWord() {
        let words = ManagedModelEffort.allCases.map(PhoneModelPickerCatalog.effortLabel)
        XCTAssertEqual(words, ["None", "Minimal", "Low", "Medium", "High", "Extra High", "Max"])
        XCTAssertEqual(PhoneModelPickerCatalog.reasoningLabel, "Reasoning")
        for word in words {
            XCTAssertFalse(["Quick", "Balanced", "Thorough"].contains(word), "no invented level names")
        }
    }

    // MARK: Grouping (modelOptions.ts:515-548)

    func testOneSectionPerProviderInFirstSeenOrderWithModelsInCatalogOrder() {
        let shown = sections()
        XCTAssertEqual(shown.map(\.key), ["atum", "chatgpt_plan", "own_key:anthropic", "own_key:openrouter"])
        XCTAssertEqual(shown[0].entries.map(\.label), ["GPT-6 Luna", "GPT-6.1 Terra"])
        XCTAssertEqual(shown[1].entries.map(\.model), ["gpt-6-sol", "gpt-6.1-sol"])
    }

    func testTheSameModelNameOnTwoConnectionsIsTwoRows() {
        let twin = [key("anthropic", "opus", name: "Opus"), key("openrouter", "opus", name: "Opus")]
        XCTAssertEqual(sections(twin).map(\.collapsed), [true, true], "neither is primary or holds the choice")
        let shown = sections(twin, query: "opus")
        XCTAssertEqual(shown.count, 2)
        XCTAssertNotEqual(shown[0].entries[0].key, shown[1].entries[0].key)
        XCTAssertNotEqual(shown[0].entries[0].favoriteKey, shown[1].entries[0].favoriteKey)
    }

    // MARK: Collapsing (ThreadSettingsSheet.tsx:929-940, thread-settings-sheet-state.ts:96-105)

    func testPrimaryProvidersAndTheOneHoldingTheChoiceOpenTheRestFoldWithTheirCount() {
        var withChoice = rows
        withChoice[6] = key("openrouter", "deepseek", name: "DeepSeek V4.1 Flash", selected: true)
        let shown = sections(withChoice)
        XCTAssertEqual(shown.map(\.collapsed), [false, false, true, false])
        XCTAssertEqual(shown[2].modelCount, 2)
        XCTAssertTrue(shown[2].entries.isEmpty)
        XCTAssertTrue(shown.allSatisfy(\.collapsible))
    }

    func testATapFlipsTheDefaultAndASecondTapRestoresIt() {
        let opened = PhoneModelPickerCatalog.toggling("own_key:anthropic", in: [])
        XCTAssertFalse(sections(overrides: opened)[2].collapsed)
        let closed = PhoneModelPickerCatalog.toggling("atum", in: opened)
        XCTAssertTrue(sections(overrides: closed)[0].collapsed, "a primary provider folds on a tap too")
        XCTAssertEqual(PhoneModelPickerCatalog.toggling("atum", in: closed), opened)
    }

    func testANarrowedListNeverFoldsAndCannotBeFolded() {
        for shown in [sections(query: "claude"), sections(filter: .init(favoritesOnly: true),
                                                          favorites: ["own_key:anthropic:opus", "anthropic/opus"])] {
            XCTAssertFalse(shown.isEmpty)
            XCTAssertTrue(shown.allSatisfy { !$0.collapsed && !$0.collapsible })
        }
    }

    // MARK: Search (thread-settings-sheet-state.ts:20-36)

    func testSearchIsOneCaseInsensitiveSubstringOverNameSubtitleSlugAndProvider() {
        XCTAssertEqual(sections(query: "  SONNET ").flatMap(\.entries).map(\.model), ["sonnet"])
        XCTAssertEqual(sections(query: "gpt-6.1-sol").flatMap(\.entries).map(\.model), ["gpt-6.1-sol"],
                       "the slug matches")
        XCTAssertEqual(sections(query: "openrouter").flatMap(\.entries).map(\.model), ["deepseek"],
                       "the provider label matches")
        XCTAssertTrue(sections(query: "claude flash").isEmpty, "the query is one phrase, not words")
        let subtitled = [Entry(row: plan("gpt-6-sol", name: "GPT-6 Sol"), label: "GPT-6 Sol",
                               subtitle: "Loading models…")]
        XCTAssertTrue(PhoneModelPickerCatalog.matches(subtitled[0], providerLabel: "", query: "loading"))
        XCTAssertEqual(sections(query: "").flatMap(\.entries).count, 2 + 2 + 0 + 0,
                       "a blank query lists every open section")
    }

    // MARK: Favorites (thread-settings-sheet-state.ts:4-18, 38-66)

    func testEveryRowCanBeStarredAndStarredRowsLeadTheirOwnProvider() {
        let entries = groups().flatMap(\.entries)
        XCTAssertEqual(entries.map(\.favoriteKey), [
            ManagedModelLineup.defaultAlias, ManagedModelLineup.hardAlias,
            "chatgpt_plan:gpt-6-sol", "chatgpt_plan:gpt-6.1-sol",
            "anthropic/opus", "anthropic/sonnet", "openrouter/deepseek",
        ], "an Atum or own-key row keeps its old star; a plan row gets T3's provider:model")
        let shown = sections(favorites: ["chatgpt_plan:gpt-6.1-sol", ManagedModelLineup.hardAlias])
        XCTAssertEqual(shown.map(\.key), ["atum", "chatgpt_plan", "own_key:anthropic", "own_key:openrouter"],
                       "a star never moves a model out of its provider")
        XCTAssertEqual(shown[0].entries.map(\.model), [ManagedModelLineup.hardAlias, ManagedModelLineup.defaultAlias])
        XCTAssertEqual(shown[1].entries.map(\.model), ["gpt-6.1-sol", "gpt-6-sol"])
    }

    func testFavoritesOnlyKeepsStarredRowsAndSaysWhenThereAreNone() {
        let only = PhoneModelPickerCatalog.Filter(favoritesOnly: true)
        XCTAssertEqual(sections(filter: only, favorites: ["anthropic/sonnet"]).flatMap(\.entries).map(\.model),
                       ["sonnet"])
        XCTAssertTrue(sections(filter: only).isEmpty)
        XCTAssertEqual(PhoneModelPickerCatalog.empty(filter: only, query: ""), .noFavorites)
        XCTAssertEqual(PhoneModelPickerCatalog.empty(filter: only, query: "x"), .noMatches)
        XCTAssertEqual(PhoneModelPickerCatalog.empty(filter: .init(provider: "atum"), query: ""), .noMatches)
        XCTAssertEqual(PhoneModelPickerCatalog.empty(filter: .none, query: ""), .noModels)
    }

    func testAStarSurvivesARestartThroughTheExistingStore() throws {
        let suite = "PhoneModelPickerCatalogTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = "@an:atum.test"
        let store = ModelPickerPreferencesStore(defaults: defaults)
        store.write(store.read(matrixAccountID: account, destinationID: "cloud").toggling("chatgpt_plan:gpt-6.1-sol"),
                    matrixAccountID: account, destinationID: "cloud")
        let relaunched = ModelPickerPreferencesStore(defaults: defaults).read(matrixAccountID: account,
                                                                              destinationID: "cloud")
        XCTAssertEqual(sections(favorites: Set(relaunched.favorites))[1].entries.first?.model, "gpt-6.1-sol")
        let other = ModelPickerPreferencesStore(defaults: defaults).read(matrixAccountID: account,
                                                                         destinationID: "mac:mini-b")
        XCTAssertTrue(other.favorites.isEmpty, "another destination's picker is its own list")
    }

    // MARK: The provider filter (ThreadSettingsSheet.tsx:904-906, 1358-1396)

    func testTheProviderFilterKeepsOneProvider() {
        let filter = PhoneModelPickerCatalog.Filter(provider: "own_key:anthropic")
        XCTAssertEqual(sections(filter: filter).map(\.key), ["own_key:anthropic"])
        XCTAssertEqual(sections(query: "opus", filter: filter).flatMap(\.entries).map(\.model), ["opus"])
        XCTAssertFalse(PhoneModelPickerCatalog.Filter.none.isActive)
        XCTAssertTrue(PhoneModelPickerCatalog.Filter(favoritesOnly: true).isActive)
        XCTAssertTrue(filter.isActive)
    }

    // MARK: Staging (thread-settings-sheet-state.ts:68-94)

    func testATapStagesAnotherModelAndATapOnTheSavedOneClearsIt() {
        let entries = groups().flatMap(\.entries)
        let saved = entries[0], other = entries[1]
        XCTAssertTrue(saved.isApplied)
        XCTAssertEqual(PhoneModelPickerCatalog.pendingAfterPress(other), other.key)
        XCTAssertNil(PhoneModelPickerCatalog.pendingAfterPress(saved))
        XCTAssertTrue(PhoneModelPickerCatalog.canCommit(other.key, in: entries))
        XCTAssertFalse(PhoneModelPickerCatalog.canCommit("gone", in: entries), "a model no longer listed")
    }

    func testAnUnavailableOrReadOnlyRowCannotBeStagedOrSaved() {
        let down = Entry(row: plan("gpt-6-sol", name: "GPT-6 Sol", unavailable: .signedOut), label: "GPT-6 Sol",
                         subtitle: "")
        XCTAssertTrue(down.isUnavailable)
        XCTAssertTrue(down.isDisabled)
        XCTAssertFalse(PhoneModelPickerCatalog.canCommit(down.key, in: [down]))
        let readOnly = Entry(row: rows[1].readOnly(), label: "GPT-6.1 Terra", subtitle: "")
        XCTAssertTrue(readOnly.isDisabled)
        XCTAssertFalse(readOnly.isUnavailable, "read-only is the destination's state, said by its own line")
        let pending = Entry(row: Row(favoriteID: "x", source: .atum, model: "x", displayName: "", selected: false,
                                     selectable: false, namePending: true), label: "Loading model…", subtitle: "")
        XCTAssertTrue(pending.isDisabled)
    }

    // MARK: SMALL1: no coming-soon or unavailable models listed

    func testComingSoonAndUnavailableModelsAreNotListedButTheSavedChoiceStays() {
        let announced = Row(favoriteID: nil, source: .atum, model: ManagedModelLineup.announcedID,
                            displayName: "Sonnet 5.5", selected: false, selectable: false, tagline: .flagship)
        let down = plan("gpt-5.5-sol", name: "GPT-5.5 Sol", unavailable: .signedOut)
        let savedDown = Row(favoriteID: nil, source: .chatGPTPlan, model: "gpt-5.6-sol", displayName: "GPT-5.6 Sol",
                            selected: false, selectable: false, isSavedChoice: true, isSubscription: true,
                            unavailable: .signedOut)
        let entries = (rows + [announced, down, savedDown]).map {
            Entry(row: $0, label: $0.displayName, subtitle: "")
        }
        let listed = PhoneModelPickerCatalog.listed(entries)
        XCTAssertFalse(listed.contains { $0.model == ManagedModelLineup.announcedID }, "no Coming soon row")
        XCTAssertFalse(listed.contains(where: \.isComingSoon))
        XCTAssertFalse(listed.contains { $0.key == entries[entries.count - 2].key }, "no unavailable row")
        XCTAssertTrue(listed.contains { $0.key == entries[entries.count - 1].key },
                      "the account's own saved choice stays, with its reason")
        XCTAssertEqual(Array(listed.prefix(rows.count)).map(\.key), Array(entries.prefix(rows.count)).map(\.key),
                       "every choosable model stays, in catalog order")
    }

    func testTheDefaultBadgeIsTheContractsOwn() {
        let entries = groups().flatMap(\.entries)
        XCTAssertEqual(entries.filter(\.isDefault).map(\.model), [ManagedModelLineup.defaultAlias])
    }

    // MARK: Real projections

    private func fixture() throws -> ManagedModelDestinationSnapshot {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "destination.snapshot", withExtension: "json",
                                                  subdirectory: "model-choice-v1.3"))
        return try NativeAPI.decode(ManagedModelDestinationSnapshot.self, from: Data(contentsOf: url))
    }

    func testAMacWithASavedExternalChoiceOpensItsProviderAndKeepsAtumReachable() throws {
        let names = ManagedModelNames(cached: [
            ManagedModelLineup.defaultAlias: "GPT-6 Luna", ManagedModelLineup.hardAlias: "GPT-6.1 Terra",
        ])
        let projected = PhoneModelPickerProjection.destination(try fixture(),
                                                               destination: try ManagedModelDestinationID("mac:book-a"),
                                                               cloudEligibleAliases: [], names: names)
        let shown = sections(projected)
        XCTAssertEqual(shown.map(\.key), ["own_key:openrouter", "atum"])
        XCTAssertEqual(shown.map(\.collapsed), [false, false])
        XCTAssertEqual(shown[0].entries.filter(\.isApplied).map(\.model), ["openai/gpt-6.1-sol"])
        let external = shown[0].entries[0]
        XCTAssertNil(PhoneModelPickerCatalog.pendingAfterPress(external),
                     "the saved external choice is shown, and a tap on it stages nothing")
        guard case let .cloud(row) = external.payload else { return XCTFail("not a cloud row") }
        XCTAssertFalse(row.selectable, "read-only: no opaque route exists to select")
        XCTAssertEqual(shown[1].entries.filter { !$0.isDisabled }.map(\.model), ManagedModelLineup.servedAliases)
    }
}
