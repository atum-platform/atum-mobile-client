import Foundation

// Ported from T3 Code (MIT, Copyright (c) 2026 T3 Tools Inc.), pingdotgg/t3code
// at bede1303c571f486c3bb3e095d9631ca7053c574. Notice:
// ios/App/Resources/ThirdPartyNotices/T3Code-ModelPicker-NOTICE.txt. Rule-by-rule sources
// are in docs/ports/r17-t3-model-picker.md.

/// The model picker's catalog rules, ported from T3 Code's mobile picker
/// (owner, 2026-11-30: "do EXACTLY like T3 code does it"). The rows still come
/// only from Atum's decoded model-choice contracts (`PhoneModelPickerProjection`);
/// this file decides how they are grouped, ordered, searched, collapsed, staged
/// and labelled. Nothing here knows about SwiftUI, copy or storage.
public enum PhoneModelPickerCatalog {
    // MARK: Reasoning labels

    /// The reasoning control's own label. In T3 it is the provider's descriptor
    /// label (`CodexProvider.ts:294-297`, `model-manifest.json` `"label": "Reasoning"`),
    /// which T3 shows as sent, in English, in every locale.
    public static let reasoningLabel = "Reasoning"

    /// T3's exact words for each level (`CodexProvider.ts:175-184`
    /// `REASONING_EFFORT_LABELS`; the Claude manifest uses the same for
    /// low…max). English in every locale, as T3 shows them.
    public static func effortLabel(_ level: ManagedModelEffort) -> String {
        switch level {
        case .none: "None"
        case .minimal: "Minimal"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .xhigh: "Extra High"
        case .max: "Max"
        }
    }

    // MARK: Entries

    /// One model as T3's `ModelOption` (`apps/mobile/src/lib/modelOptions.ts:39-63`):
    /// an Atum cloud row or a Work row, with the fields the catalog rules read.
    public struct Entry: Equatable, Sendable, Identifiable {
        public enum Payload: Equatable, Sendable {
            case cloud(PhoneModelPickerProjection.Row)
            case work(PhoneModelPickerProjection.WorkRow)
        }

        public let payload: Payload
        /// `${instanceId}:${model}` in T3; here the row's own list identity.
        public let key: String
        public let label: String
        public let subtitle: String
        /// The model's slug, which T3's search also matches.
        public let model: String
        public let providerKey: String
        /// The star's identity. T3 stars every row by `provider:model`
        /// (`thread-settings-sheet-state.ts:4-6`); an Atum line-up row keeps
        /// the alias it has always been starred by.
        public let favoriteKey: String
        public let isDefault: Bool
        /// The saved choice (T3 `isApplied`).
        public let isApplied: Bool
        /// T3 `isUnavailable`: listed but it cannot be chosen now. The row is
        /// disabled and says "Unavailable".
        public let isUnavailable: Bool
        /// The row cannot be tapped (unavailable, read-only, or not named yet).
        public let isDisabled: Bool
        /// The account's own saved choice, even while its plan cannot run it.
        public let isSavedChoice: Bool
        /// T3 `ModelOption.isLegacy` (`mobile-nitro/.../modelOptions.ts:24`,
        /// from the provider's `model.isLegacy`). No Atum contract carries a
        /// legacy flag yet (Platform metadata request, 2026-12-12), so every
        /// row is current today and nothing folds behind "Show more". The fold
        /// rule in `sections` is live and switches on when a contract sets it.
        public var isLegacy: Bool = false

        public var id: String { key }

        public init(row: PhoneModelPickerProjection.Row, label: String, subtitle: String) {
            payload = .cloud(row)
            key = row.stableID
            self.label = label
            self.subtitle = subtitle
            model = row.model
            providerKey = row.connectionID
            favoriteKey = row.favoriteID ?? (row.connectionID + ":" + row.model)
            isDefault = row.badges.contains(.default)
            isApplied = row.selected
            isUnavailable = row.unavailable != nil && !row.selected
            isDisabled = row.namePending || (!row.selectable && !row.selected)
            isSavedChoice = row.selected || row.isSavedChoice
        }

        public init(work row: PhoneModelPickerProjection.WorkRow) {
            self.init(work: row, subtitle: "")
        }

        /// `subtitle`: why a Work row waits (desktop `macsOff`), in the caller's words.
        public init(work row: PhoneModelPickerProjection.WorkRow, subtitle: String) {
            payload = .work(row)
            key = "work\u{0}" + row.id.plan.rawValue + "\u{0}" + row.id.model
            label = row.displayName
            self.subtitle = subtitle
            model = row.id.model
            providerKey = row.connectionID
            favoriteKey = row.connectionID + ":" + row.id.model
            isDefault = false
            isApplied = row.selected
            isUnavailable = !row.selectable && !row.selected
            isDisabled = !row.selectable && !row.selected
            // A saved model omitted by the catalog stays visible. Catalogued
            // models whose Macs are off have their own availability rule.
            isSavedChoice = row.selected || (!row.selectable && !row.macsOff)
        }
    }

    /// T3's `ProviderGroup` (`modelOptions.ts:70-76`).
    public struct ProviderGroup: Equatable, Sendable, Identifiable {
        public let key: String
        public let label: String
        public let entries: [Entry]
        public var id: String { key }
    }

    /// `groupByProvider` (`modelOptions.ts:515-548`): one group per provider in
    /// the order its first model appears, models in catalog order.
    public static func groupByProvider(_ entries: [Entry], label: (String) -> String) -> [ProviderGroup] {
        var order: [String] = []
        var groups: [String: [Entry]] = [:]
        for entry in entries {
            if groups[entry.providerKey] == nil { order.append(entry.providerKey) }
            groups[entry.providerKey, default: []].append(entry)
        }
        return order.map { ProviderGroup(key: $0, label: label($0), entries: groups[$0] ?? []) }
    }

    // MARK: Search, favorites, visibility

    /// SMALL1 (coordinator decision, 1 Dec 2026; App Store 2.1/2.3): the
    /// picker lists only models a person can choose. A model marked
    /// unavailable is not listed, for every account. (ASC 2.5.19, 1.0.12: the
    /// projection carries no announced, not-yet-served model at all.) Keep the
    /// saved choice and Work models temporarily waiting for their Macs, so the
    /// picker can explain their live state.
    public static func listed(_ entries: [Entry]) -> [Entry] {
        entries.filter { entry in
            if case let .work(row) = entry.payload, row.macsOff { return true }
            return !entry.isUnavailable || entry.isSavedChoice
        }
    }

    /// `favoritesFirst` (`thread-settings-sheet-state.ts:8-18`): starred models
    /// first, each half in catalog order.
    public static func favoritesFirst(_ entries: [Entry], favorites: Set<String>) -> [Entry] {
        entries.filter { favorites.contains($0.favoriteKey) } + entries.filter { !favorites.contains($0.favoriteKey) }
    }

    /// `modelMatchesCatalogQuery` (`thread-settings-sheet-state.ts:20-36`): the
    /// trimmed, lower-cased query is a substring of the model's label, subtitle,
    /// slug or provider label.
    public static func matches(_ entry: Entry, providerLabel: String, query: String,
                               locale: Locale = .current) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(with: locale)
        guard !query.isEmpty else { return true }
        return [entry.label, entry.subtitle, entry.model, providerLabel].contains {
            $0.lowercased(with: locale).contains(query)
        }
    }

    /// `visibleCatalogModels` (`thread-settings-sheet-state.ts:38-66`). Atum's
    /// contracts carry no legacy flag, so T3's legacy filter has nothing to hide.
    public static func visible(_ entries: [Entry], providerLabel: String, query: String,
                               favorites: Set<String>, favoritesOnly: Bool,
                               locale: Locale = .current) -> [Entry] {
        favoritesFirst(entries.filter {
            (!favoritesOnly || favorites.contains($0.favoriteKey))
                && matches($0, providerLabel: providerLabel, query: query, locale: locale)
        }, favorites: favorites)
    }

    /// `providerSectionIsCollapsed` (`thread-settings-sheet-state.ts:96-105`):
    /// a narrowed list never collapses; otherwise a tap flips the default.
    public static func isCollapsed(defaultExpanded: Bool, hasExpansionOverride: Bool, isNarrowed: Bool) -> Bool {
        if isNarrowed { return false }
        return defaultExpanded ? hasExpansionOverride : !hasExpansionOverride
    }

    /// T3's `PRIMARY_PROVIDER_DRIVERS` (`ThreadSettingsSheet.tsx:130-134`:
    /// claudeAgent, codex, antigravity) open by default. Atum's own line-up is
    /// the app's primary provider; ChatGPT is Codex's plan; Claude and
    /// Antigravity are the other two plans. Every other provider opens only
    /// when it holds the current choice.
    public static func isPrimary(providerKey: String) -> Bool {
        ["atum", "chatgpt_plan", AccountPlan.claude.pickerID, AccountPlan.antigravity.pickerID].contains(providerKey)
    }

    // MARK: The list

    /// One provider's section as drawn (`ThreadSettingsSheet.tsx:722-731`).
    public struct Section: Equatable, Sendable, Identifiable {
        public let key: String
        public let label: String
        public let collapsible: Bool
        public let collapsed: Bool
        /// The models a search or filter leaves, counted even while collapsed.
        public let modelCount: Int
        /// Empty while collapsed.
        public let entries: [Entry]
        /// T3 nitro's "Show more" / "Show less" row under a provider's models
        /// (`ModelPicker.tsx:401-420`): nil when nothing is folded.
        public var legacyToggle: LegacyToggle? = nil
        public var id: String { key }
    }

    /// The legacy fold's row: "Show more" while older models are folded,
    /// "Show less" once a person opened them.
    public enum LegacyToggle: Equatable, Sendable { case showMore, showLess }

    /// The filter menu's choices (`ThreadSettingsSheet.tsx:1374-1396`).
    public struct Filter: Equatable, Sendable {
        public var favoritesOnly: Bool
        /// One provider key; nil lists every provider.
        public var provider: String?

        public init(favoritesOnly: Bool = false, provider: String? = nil) {
            self.favoritesOnly = favoritesOnly
            self.provider = provider
        }

        public static let none = Filter()
        public var isActive: Bool { favoritesOnly || provider != nil }
    }

    /// `buildThreadSettingsCatalogItems` (`ThreadSettingsSheet.tsx:898-970`):
    /// the provider filter keeps one group; each group keeps its visible
    /// models; a group with none is not drawn; a search, favorites-only or a
    /// provider filter flattens every group open and not collapsible.
    /// `isDisplayed` is the staged model when there is one, else the saved one
    /// (`ThreadSettingsSheet.tsx:523-524`).
    ///
    /// The legacy fold is T3 nitro's (`mobile-nitro/.../ModelPicker.tsx:705-716`):
    /// a provider lists its older models last, behind "Show more"; a favorite
    /// is never older; the model shown as chosen (`displayed`, else the
    /// applied one) always shows; a search and Favorites only stay flat. The
    /// fold hides nothing else: there is no top-N cut.
    public static func sections(_ groups: [ProviderGroup], filter: Filter, query: String,
                                favorites: Set<String>, expansionOverrides: Set<String>,
                                legacyExpanded: Set<String> = [], displayed: String? = nil,
                                locale: Locale = .current) -> [Section] {
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isNarrowed = filter.isActive || searching
        let foldsLegacy = !searching && !filter.favoritesOnly
        return groups.compactMap { group in
            if let provider = filter.provider, group.key != provider { return nil }
            let listed = visible(group.entries, providerLabel: group.label, query: query, favorites: favorites,
                                 favoritesOnly: filter.favoritesOnly, locale: locale)
            guard !listed.isEmpty else { return nil }
            let isOlder: (Entry) -> Bool = { foldsLegacy && $0.isLegacy && !favorites.contains($0.favoriteKey) }
            let isChosen: (Entry) -> Bool = { entry in displayed.map { entry.key == $0 } ?? entry.isApplied }
            let older = listed.filter(isOlder)
            let expanded = legacyExpanded.contains(group.key)
            let shown = listed.filter { !isOlder($0) } + older.filter { expanded || isChosen($0) }
            let folds = older.contains { !isChosen($0) }
            // A provider holding the applied model or a favorite opens, so the
            // current and starred models are on screen when the sheet opens (T3
            // nitro opens on its Favorites rail, else the current provider's,
            // `ModelPicker.tsx:689-698`).
            let defaultExpanded = isPrimary(providerKey: group.key) || group.entries.contains(where: \.isApplied)
                || group.entries.contains { favorites.contains($0.favoriteKey) }
            let collapsed = isCollapsed(defaultExpanded: defaultExpanded,
                                        hasExpansionOverride: expansionOverrides.contains(group.key),
                                        isNarrowed: isNarrowed)
            return Section(key: group.key, label: group.label, collapsible: !isNarrowed, collapsed: collapsed,
                           modelCount: listed.count, entries: collapsed ? [] : shown,
                           legacyToggle: collapsed || !folds ? nil : (expanded ? .showLess : .showMore))
        }
    }

    /// `toggleProvider` (`ThreadSettingsSheet.tsx:619-627`).
    public static func toggling(_ key: String, in overrides: Set<String>) -> Set<String> {
        var next = overrides
        if next.remove(key) == nil { next.insert(key) }
        return next
    }

    /// The empty state's three cases (`ThreadSettingsSheet.tsx:1156-1169`).
    public enum Empty: Equatable, Sendable { case noFavorites, noMatches, noModels }

    public static func empty(filter: Filter, query: String) -> Empty {
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if filter.favoritesOnly, filter.provider == nil, !searching { return .noFavorites }
        return filter.isActive || searching ? .noMatches : .noModels
    }

    // MARK: Staging a pick

    /// `pendingModelAfterPress` (`thread-settings-sheet-state.ts:68-83`): a
    /// tap on the saved model clears the staged one; a tap on another stages it.
    public static func pendingAfterPress(_ pressed: Entry) -> String? {
        pressed.isApplied ? nil : pressed.key
    }

    /// `canCommitPendingModel` (`thread-settings-sheet-state.ts:85-94`): the
    /// staged model is still listed and can be chosen.
    public static func canCommit(_ pending: String, in entries: [Entry]) -> Bool {
        entries.contains { $0.key == pending && !$0.isUnavailable && !$0.isDisabled }
    }

    /// What a reasoning tap does (T3 nitro `setOption`, `ModelPicker.tsx:796-808`).
    /// While a model is staged the level stays with it and nothing is written,
    /// whichever provider it belongs to; on the applied model it is the
    /// existing assistant-level write, at once.
    public enum LevelChoice: Equatable, Sendable {
        /// Kept with the staged model until Save. Writes nothing.
        case stage(ManagedModelEffort)
        /// The applied model's own level: the existing write, now.
        case writeApplied(ManagedModelEffort)
        /// Not a change the applied model accepts, or a save is running.
        case ignore
    }

    public static func levelChoice(_ level: ManagedModelEffort, pending: String?,
                                   applied: PhoneModelPickerProjection.Thinking?, busy: Bool) -> LevelChoice {
        if pending != nil { return .stage(level) }
        guard !busy, applied?.canChange(to: level) == true else { return .ignore }
        return .writeApplied(level)
    }

    /// The one write Save makes for the staged model (T3 nitro `confirm`,
    /// `ModelPicker.tsx:763-771`). Nil when nothing is staged or it can no
    /// longer be chosen: Done then only closes. An Atum row carries its
    /// staged level for the container to check against the offer; a Work row
    /// carries it only when the staged Options listed it, so the Work write
    /// never names a level the picker did not show.
    public enum Commit: Equatable, Sendable {
        case cloud(PhoneModelPickerProjection.Row, effort: ManagedModelEffort?)
        case work(WorkModelSelection)
    }

    public static func commit(_ pending: String?, stagedEffort: ManagedModelEffort?,
                              stagedLevels: [ManagedModelEffort]?, in entries: [Entry]) -> Commit? {
        guard let pending, canCommit(pending, in: entries),
              let entry = entries.first(where: { $0.key == pending }) else { return nil }
        switch entry.payload {
        case let .cloud(row):
            return .cloud(row, effort: stagedEffort)
        case let .work(row):
            let level = stagedEffort.flatMap { stagedLevels?.contains($0) == true ? $0 : nil }
            return .work(level.flatMap { WorkModelSelection(plan: row.id.plan, model: row.id.model, effort: $0) }
                ?? row.id)
        }
    }

    // MARK: The closed chip

    /// The chip's muted summary (`modelTraits.ts:110-196`
    /// `buildTraitsTriggerDisplay`): the reasoning level's label. Atum's
    /// contracts carry no speed tier, fast mode or other trait, so the
    /// reasoning label is the whole summary.
    public static func chipSummary(_ level: ManagedModelEffort?) -> String? {
        level.map(effortLabel)
    }

    // MARK: Short names (T3 `resolveModelShortName`)

    /// The families a provider's own mark already names
    /// (`packages/client-runtime/src/providerClients.ts:50-74` `modelFamilies`
    /// at ed478ae0): Codex is GPT, Claude is Claude, Antigravity is Gemini.
    /// Atum's line-up, OpenCode Go and an own key name no family of their own.
    public static func nativeFamilies(plan: AccountPlan) -> [String] {
        switch plan {
        case .codex: ["GPT-", "GPT "]
        case .claude: ["Claude "]
        case .antigravity: ["Gemini "]
        }
    }

    public static func nativeFamilies(source: ManagedModelDestinationSource) -> [String] {
        source == .chatGPTPlan ? nativeFamilies(plan: .codex) : []
    }

    /// T3 `resolveModelShortName` (`providerClients.ts:85-92`) without the
    /// provider's own `shortName`, which no Atum contract carries yet: the
    /// name beside the provider mark, "Sonnet 5.5" for "Claude Sonnet 5.5".
    /// The full name stays the chip's accessibility label and the row's name.
    public static func shortName(_ name: String, nativeFamilies: [String]) -> String {
        ModelShortName.short(name, nativeFamilies: nativeFamilies) ?? name
    }

    /// The closed chip's visible name (T3 `ComposerModelControl.tsx:54, 87`:
    /// `modelOption.shortName ?? label` beside the provider icon). The short
    /// form leans on the mark beside it, so a face drawn without its mark (a
    /// name remembered from an earlier launch, or a warning in the mark's
    /// place) keeps its full name.
    public static func chipName(_ shown: PhoneModelPickerProjection.ChipShown, marked: Bool) -> String {
        guard marked else { return shown.name }
        switch shown {
        case let .work(face): return shortName(face.name, nativeFamilies: nativeFamilies(plan: face.plan))
        case let .cloud(face): return shortName(face.name, nativeFamilies: nativeFamilies(source: face.source))
        case let .remembered(name): return name
        }
    }
}

/// T3's `modelShortName` (`packages/provider-core/src/modelShortName.ts` at
/// ed478ae0, MIT, Copyright (c) 2026 T3 Tools Inc.), re-expressed in Swift.
/// Nil when the name is already as short as it gets.
enum ModelShortName {
    static let familyPrefixes = ["Claude ", "GPT-", "GPT ", "Gemini ", "Muse ", "Grok "]

    /// Words that describe a variant within a family rather than name a model.
    static let variantWords: Set<String> = [
        "pro", "flash", "mini", "max", "lite", "nano", "ultra", "plus", "fast", "turbo", "preview",
        "latest", "thinking", "reasoning", "build", "code", "image", "vision", "audio", "live",
        "custom", "tools", "exp", "experimental", "chat", "tts", "stt", "non", "transcribe",
    ]

    static func short(_ name: String, nativeFamilies: [String]) -> String? {
        let unprefixed = name.replacing(#/^[A-Z][\w.&\- ]{0,24}: (?=\S)/#, with: "", maxReplacements: 1)
        let short = withoutFamily(unprefixed, nativeFamilies: nativeFamilies)
            ?? (namesModel(unprefixed) ? unprefixed : name)
        return short == name ? nil : short
    }

    private static func withoutFamily(_ name: String, nativeFamilies: [String]) -> String? {
        guard let prefix = familyPrefixes.first(where: { name.hasPrefix($0) }) else { return nil }
        let rest = name.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        let keep = nativeFamilies.contains(prefix) ? !nonVersionWords(rest).isEmpty : namesModel(rest)
        guard keep else { return nil }
        return rest.contains(where: \.isWhitespace) ? rest : rest.replacingOccurrences(of: "-", with: " ")
    }

    private static func nonVersionWords(_ text: String) -> [String] {
        text.replacing(#/\(.*?\)/#, with: " ")
            .split(whereSeparator: { $0.isWhitespace || $0 == "-" })
            .map(String.init)
            .filter { $0.wholeMatch(of: #/(?i)v?\d+(?:\.\d+)*[a-z]?/#) == nil }
    }

    private static func namesModel(_ text: String) -> Bool {
        nonVersionWords(text).contains { !variantWords.contains($0.lowercased()) }
    }
}
