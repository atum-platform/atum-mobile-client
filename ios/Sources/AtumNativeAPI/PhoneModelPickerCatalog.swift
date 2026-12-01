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
        /// An announced model that is not served yet ("Coming soon"). SMALL1:
        /// never listed (`listed(_:)`).
        public let isComingSoon: Bool
        /// The account's own saved choice, even while its plan cannot run it.
        public let isSavedChoice: Bool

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
            isComingSoon = row.model == ManagedModelLineup.announcedID || row.tagline == .flagship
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
            isComingSoon = false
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
    /// picker lists only models a person can choose. An announced model
    /// ("Coming soon") and a model marked unavailable are not listed, for
    /// every account. Keep the saved choice and Work models temporarily
    /// waiting for their Macs, so the picker can explain their live state.
    public static func listed(_ entries: [Entry]) -> [Entry] {
        entries.filter { entry in
            if case let .work(row) = entry.payload, row.macsOff { return true }
            return !entry.isComingSoon && (!entry.isUnavailable || entry.isSavedChoice)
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
        public var id: String { key }
    }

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
    public static func sections(_ groups: [ProviderGroup], filter: Filter, query: String,
                                favorites: Set<String>, expansionOverrides: Set<String>,
                                locale: Locale = .current) -> [Section] {
        let isNarrowed = filter.isActive || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return groups.compactMap { group in
            if let provider = filter.provider, group.key != provider { return nil }
            let shown = visible(group.entries, providerLabel: group.label, query: query, favorites: favorites,
                                favoritesOnly: filter.favoritesOnly, locale: locale)
            guard !shown.isEmpty else { return nil }
            let defaultExpanded = isPrimary(providerKey: group.key) || group.entries.contains(where: \.isApplied)
            let collapsed = isCollapsed(defaultExpanded: defaultExpanded,
                                        hasExpansionOverride: expansionOverrides.contains(group.key),
                                        isNarrowed: isNarrowed)
            return Section(key: group.key, label: group.label, collapsible: !isNarrowed, collapsed: collapsed,
                           modelCount: shown.count, entries: collapsed ? [] : shown)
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

    // MARK: The closed chip

    /// The chip's muted summary (`modelTraits.ts:110-196`
    /// `buildTraitsTriggerDisplay`): the reasoning level's label. Atum's
    /// contracts carry no speed tier, fast mode or other trait, so the
    /// reasoning label is the whole summary.
    public static func chipSummary(_ level: ManagedModelEffort?) -> String? {
        level.map(effortLabel)
    }
}
