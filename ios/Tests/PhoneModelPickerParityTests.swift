import AtumChat
import XCTest
@testable import AtumNativeAPI

/// Picker parity with T3 Code's nitro picker at ed478ae0 (owner, 2026-12-12).
/// Each test names the upstream rule it pins; the audit is
/// docs/session-log/2026-12-12-picker-parity-audit.md.
final class PhoneModelPickerParityTests: XCTestCase {
    typealias Row = PhoneModelPickerProjection.Row
    typealias Entry = PhoneModelPickerCatalog.Entry
    typealias Catalog = PhoneModelPickerCatalog

    // MARK: Short names (`modelShortName.ts`, `providerClients.ts:85-92`)

    func testShortNamesMatchUpstreamsOwnTable() {
        // packages/provider-core/src/modelShortName.test.ts, verbatim cases.
        XCTAssertEqual(ModelShortName.short("Claude Opus 5.5", nativeFamilies: ["Claude "]), "Opus 5.5")
        XCTAssertEqual(ModelShortName.short("GPT-6.1-Sol", nativeFamilies: ["GPT-"]), "6.1 Sol")
        XCTAssertNil(ModelShortName.short("Grok 4 Pro", nativeFamilies: []))
        XCTAssertNil(ModelShortName.short("GPT-5.5", nativeFamilies: ["GPT-"]))
    }

    func testTheShortNameDropsTheFamilyOnlyWhenTheRestStillNamesAModel() {
        let claude = Catalog.nativeFamilies(plan: .claude)
        XCTAssertEqual(Catalog.shortName("Claude Sonnet 5.5", nativeFamilies: claude), "Sonnet 5.5")
        // Off its own provider the family goes only when the rest names a model.
        XCTAssertEqual(Catalog.shortName("Claude Sonnet 5.5", nativeFamilies: []), "Sonnet 5.5")
        XCTAssertEqual(Catalog.shortName("Gemini 4 Pro", nativeFamilies: []), "Gemini 4 Pro")
        XCTAssertEqual(Catalog.shortName("Gemini 4 Pro", nativeFamilies: Catalog.nativeFamilies(plan: .antigravity)),
                       "4 Pro")
        // A version alone never stands for a model.
        XCTAssertEqual(Catalog.shortName("GPT-6.1", nativeFamilies: Catalog.nativeFamilies(plan: .codex)), "GPT-6.1")
        XCTAssertEqual(Catalog.shortName("GPT-6 Luna", nativeFamilies: []), "6 Luna")
        // A vendor prefix goes (`VENDOR_PREFIX`).
        XCTAssertEqual(Catalog.shortName("OpenAI: GPT-6", nativeFamilies: Catalog.nativeFamilies(plan: .codex)),
                       "GPT-6")
        XCTAssertEqual(Catalog.shortName("DeepSeek V4.1 Flash", nativeFamilies: []), "DeepSeek V4.1 Flash")
    }

    func testNativeFamiliesFollowTheProvidersOwnMark() {
        XCTAssertEqual(Catalog.nativeFamilies(source: .chatGPTPlan), ["GPT-", "GPT "])
        XCTAssertEqual(Catalog.nativeFamilies(source: .atum), [])
        XCTAssertEqual(Catalog.nativeFamilies(source: .opencodeGo), [])
        XCTAssertEqual(Catalog.nativeFamilies(source: .ownKey("anthropic")), [])
    }

    func testTheChipDrawsTheShortNameBesideItsMarkAndTheFullNameWithoutIt() throws {
        let opus = try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-opus-5-5"))
        let work = PhoneModelPickerProjection.ChipShown.work(.init(selection: opus, name: "Claude Opus 5.5"))
        XCTAssertEqual(Catalog.chipName(work, marked: true), "Opus 5.5")
        XCTAssertEqual(Catalog.chipName(work, marked: false), "Claude Opus 5.5", "a warning replaces the mark")
        XCTAssertEqual(work.name, "Claude Opus 5.5", "the label keeps the full name")
        let cloud = PhoneModelPickerProjection.ChipShown.cloud(.init(name: "GPT-6.1 Sol", source: .chatGPTPlan))
        XCTAssertEqual(Catalog.chipName(cloud, marked: true), "6.1 Sol")
        let remembered = PhoneModelPickerProjection.ChipShown.remembered("Claude Opus 5.5")
        XCTAssertEqual(Catalog.chipName(remembered, marked: true), "Claude Opus 5.5", "no mark is drawn for it")
    }

    // MARK: Legacy fold (`ModelPicker.tsx:705-716`)

    private func atum(_ alias: String, selected: Bool = false, legacy: Bool = false) -> Entry {
        var entry = Entry(row: Row(favoriteID: alias, source: .atum, model: alias, displayName: alias,
                                   selected: selected, selectable: true),
                          label: alias, subtitle: "")
        entry.isLegacy = legacy
        return entry
    }

    private func sections(_ entries: [Entry], query: String = "", filter: Catalog.Filter = .none,
                          favorites: Set<String> = [], expanded: Set<String> = [],
                          displayed: String? = nil) -> [Catalog.Section] {
        Catalog.sections(Catalog.groupByProvider(entries) { _ in "Atum" }, filter: filter, query: query,
                         favorites: favorites, expansionOverrides: [], legacyExpanded: expanded,
                         displayed: displayed)
    }

    private var lineup: [Entry] {
        [atum("old-a", legacy: true), atum("new-a", selected: true), atum("old-b", legacy: true), atum("new-b")]
    }

    func testTodayNoContractMarksAModelLegacySoNothingFolds() {
        let entry = Entry(row: Row(favoriteID: "a", source: .atum, model: "a", displayName: "A",
                                   selected: false, selectable: true), label: "A", subtitle: "")
        XCTAssertFalse(entry.isLegacy)
        let shown = sections([atum("a"), atum("b"), atum("c")]).first
        XCTAssertEqual(shown?.entries.map(\.model), ["a", "b", "c"], "no top-N cut")
        XCTAssertNil(shown?.legacyToggle)
    }

    func testOlderModelsGoLastBehindShowMoreAndShowLessBringsThemBack() {
        let folded = sections(lineup).first
        XCTAssertEqual(folded?.entries.map(\.model), ["new-a", "new-b"])
        XCTAssertEqual(folded?.legacyToggle, .showMore)
        XCTAssertEqual(folded?.modelCount, 4, "the header still counts every model")
        let open = sections(lineup, expanded: ["atum"]).first
        XCTAssertEqual(open?.entries.map(\.model), ["new-a", "new-b", "old-a", "old-b"])
        XCTAssertEqual(open?.legacyToggle, .showLess)
    }

    func testTheChosenAndStarredModelsAlwaysShow() {
        let applied = [atum("old-a", selected: true, legacy: true), atum("new-a"), atum("old-b", legacy: true)]
        XCTAssertEqual(sections(applied).first?.entries.map(\.model), ["new-a", "old-a"], "the applied model")
        XCTAssertEqual(sections(lineup, displayed: lineup[2].key).first?.entries.map(\.model),
                       ["new-a", "new-b", "old-b"], "the staged model")
        let starred = sections(lineup, favorites: ["old-b"]).first
        XCTAssertEqual(starred?.entries.map(\.model), ["old-b", "new-a", "new-b"], "a favorite is never older")
        XCTAssertEqual(starred?.legacyToggle, .showMore)
        let onlyChosenIsOlder = [atum("old-a", selected: true, legacy: true), atum("new-a")]
        XCTAssertNil(sections(onlyChosenIsOlder).first?.legacyToggle, "nothing else is folded")
    }

    func testAFoldedProviderHoldingAFavoriteOpensSoTheStarIsOnScreen() {
        let deepseek = Entry(row: Row(favoriteID: "openrouter/deepseek", source: .ownKey("openrouter"),
                                      model: "deepseek", displayName: "DeepSeek", selected: false, selectable: true),
                             label: "DeepSeek", subtitle: "")
        let groups = Catalog.groupByProvider([atum("luna", selected: true), deepseek]) { $0 }
        func openRouter(_ favorites: Set<String>) -> Catalog.Section? {
            Catalog.sections(groups, filter: .none, query: "", favorites: favorites, expansionOverrides: [])
                .first { $0.key == "own_key:openrouter" }
        }
        XCTAssertEqual(openRouter([])?.collapsed, true, "a non-primary provider still folds")
        XCTAssertEqual(openRouter(["openrouter/deepseek"])?.collapsed, false)
        XCTAssertEqual(openRouter(["openrouter/deepseek"])?.entries.map(\.model), ["deepseek"])
    }

    func testSearchAndFavoritesOnlyCoverTheFullListFlat() {
        let searched = sections(lineup, query: "old").first
        XCTAssertEqual(searched?.entries.map(\.model), ["old-a", "old-b"])
        XCTAssertNil(searched?.legacyToggle)
        let favorites = sections(lineup, filter: .init(favoritesOnly: true), favorites: ["old-a", "new-b"]).first
        XCTAssertEqual(favorites?.entries.map(\.model), ["old-a", "new-b"])
        XCTAssertNil(favorites?.legacyToggle)
    }

    // MARK: Preview before commit (`ModelPicker.tsx:735-797`)

    private func workEntry(_ model: String, selected: Bool = false) throws -> Entry {
        let id = try XCTUnwrap(WorkModelSelection(plan: .claude, model: model))
        return Entry(work: .init(id: id, displayName: model, selected: selected, selectable: true))
    }

    func testAReasoningTapOnAStagedModelOnlyStagesIt() {
        let applied = PhoneModelPickerProjection.Thinking(model: "luna", levels: [.low, .medium, .high],
                                                          current: .medium)
        XCTAssertEqual(Catalog.levelChoice(.high, pending: "staged", applied: applied, busy: false), .stage(.high))
        XCTAssertEqual(Catalog.levelChoice(.high, pending: "staged", applied: nil, busy: true), .stage(.high),
                       "a staged level needs no applied model and writes nothing")
        XCTAssertEqual(Catalog.levelChoice(.high, pending: nil, applied: applied, busy: false), .writeApplied(.high))
        XCTAssertEqual(Catalog.levelChoice(.medium, pending: nil, applied: applied, busy: false), .ignore)
        XCTAssertEqual(Catalog.levelChoice(.high, pending: nil, applied: applied, busy: true), .ignore)
        XCTAssertEqual(Catalog.levelChoice(.max, pending: nil, applied: applied, busy: false), .ignore)
    }

    func testStagingNamesNoWriteAndSaveIsTheOneWrite() throws {
        let saved = try workEntry("claude-opus-5-5", selected: true)
        let other = try workEntry("claude-sonnet-5-5")
        let cloud = atum("nhat-thuc")
        let entries = [saved, other, cloud]
        XCTAssertNil(Catalog.pendingAfterPress(saved), "a tap on the saved model stages nothing")
        XCTAssertNil(Catalog.commit(nil, stagedEffort: .high, stagedLevels: [.low, .high], in: entries),
                     "with nothing staged Done only closes")
        XCTAssertNil(Catalog.commit("gone", stagedEffort: nil, stagedLevels: nil, in: entries))

        let pending = Catalog.pendingAfterPress(other)
        let sonnetHigh = try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-sonnet-5-5", effort: .high))
        XCTAssertEqual(Catalog.commit(pending, stagedEffort: .high, stagedLevels: [.low, .medium, .high], in: entries),
                       .work(sonnetHigh))
        XCTAssertEqual(Catalog.commit(pending, stagedEffort: .high, stagedLevels: nil, in: entries),
                       .work(try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-sonnet-5-5"))),
                       "a level the staged Options did not list is never written")
        guard case let .cloud(row, effort)? = Catalog.commit(cloud.key, stagedEffort: .low, stagedLevels: nil,
                                                             in: entries) else {
            return XCTFail("an Atum row commits through the cloud write")
        }
        XCTAssertEqual(row.model, "nhat-thuc")
        XCTAssertEqual(effort, .low)
    }
}
