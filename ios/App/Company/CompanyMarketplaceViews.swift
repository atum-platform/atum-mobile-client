import AtumNativeAPI
import SwiftUI
import UIKit

// P-4b: Team Space › Marketplace (`atum.company-store/1`), browse only. The
// page lists the company's team agents, then what the company can bring in.
// A card opens a detail sheet with its description and a "Try asking" prompt
// the person can copy. Nothing here acts: no hiring, no prices, no outside
// links. The tab only exists while the open company's catalog has something to
// show (`CompanyMarketplaceStore.isAvailable(for:)`), so this page never draws
// an empty state.

/// Bridge handed from `TeamSpaceTabHost` into `TeamSpaceScreen`.
struct CompanyMarketplaceActions {
    let store: CompanyMarketplaceStore
}

struct CompanyMarketplacePage: View {
    let design: LiveDesign
    @ObservedObject var store: CompanyMarketplaceStore
    let companyID: String
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    @State private var detail: CompanyStoreCatalogItem?
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { atum.kit }
    private func text(_ key: CompanyMarketplaceCopy.Key) -> String {
        CompanyMarketplaceCopy.text(key, locale: design.locale)
    }

    var body: some View {
        Group {
            if let snapshot = store.snapshot(for: companyID) {
                list(snapshot)
            } else {
                ProgressView(text(.loading))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityIdentifier("company.marketplace.page")
        .atumSheet(item: $detail) { item in
            CompanyMarketplaceDetailSheet(design: design, item: item)
                .atumDesign(visual: atum)
        }
        .onChange(of: store.active) { _, snapshot in
            if let detail, snapshot?.visibleItems.contains(detail) != true {
                self.detail = nil
            }
        }
    }

    private func list(_ snapshot: CompanyMarketplaceSnapshot) -> some View {
        List {
            if snapshot.refreshFailed {
                Section {
                    Label { Text(verbatim: text(.loadError)) } icon: { Image(atum.symbol(.alertCircle)) }
                        .font(kit.font(.callout))
                        .foregroundStyle(atum.kitColor(.ink2, scheme: scheme))
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("company.marketplace.loadError")
                }
            }
            if !snapshot.agents.isEmpty {
                Section {
                    ForEach(snapshot.agents) { agent in
                        CompanyMarketplaceAgentRow(design: design, agent: agent,
                                                   catalogTitle: snapshot.catalogTitle(for: agent)?
                                                       .localized(locale: design.locale),
                                                   loadMatrixThumbnail: loadMatrixThumbnail)
                            .listRowBackground(atum.color(.cell, scheme: scheme))
                    }
                } header: {
                    header(text(.sectionTeamAgents), id: "company.marketplace.team")
                }
            }
            if !snapshot.visibleItems.isEmpty {
                Section {
                    ForEach(snapshot.visibleItems) { item in
                        Button { detail = item } label: {
                            CompanyMarketplaceItemRow(design: design, item: item)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(atum.color(.cell, scheme: scheme))
                        .accessibilityIdentifier("company.marketplace.item.\(item.id)")
                    }
                } header: {
                    header(text(.sectionCatalog), id: "company.marketplace.catalog")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .refreshable { [store, companyID, generation = store.generation] in
            await store.refreshNow(for: companyID, generation: generation)
        }
    }

    private func header(_ title: String, id: String) -> some View {
        Text(verbatim: title)
            .font(kit.font(.callout).weight(.semibold))
            .foregroundStyle(atum.kitColor(.ink2, scheme: scheme))
            .textCase(nil)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(id)
    }
}

// MARK: Rows

/// A hired agent: its face, name, the catalog item it came from, and its state.
private struct CompanyMarketplaceAgentRow: View {
    let design: LiveDesign
    let agent: CompanyStoreAgent
    let catalogTitle: String?
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { atum.kit }

    var body: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: kit.space(.s2)))
            : AnyLayout(HStackLayout(alignment: .center, spacing: kit.space(.s2)))
        HStack(alignment: stacked ? .top : .center, spacing: kit.space(.s3)) {
            MatrixFace(kind: .assistant, name: agent.name, matrixURI: agent.avatarMatrixURI, size: 40,
                       loadMatrixThumbnail: loadMatrixThumbnail)
            layout {
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    Text(verbatim: agent.name)
                        .font(kit.font(.bodyStrong))
                        .foregroundStyle(atum.kitColor(.ink, scheme: scheme))
                    if let catalogTitle, !catalogTitle.isEmpty, catalogTitle != agent.name {
                        Text(verbatim: catalogTitle)
                            .font(kit.font(.callout))
                            .foregroundStyle(atum.kitColor(.ink2, scheme: scheme))
                    }
                }
                if !stacked { Spacer(minLength: kit.space(.s2)) }
                CompanyMarketplacePill(design: design, label: label, tone: tone)
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("company.marketplace.agent.\(agent.agentID.rawValue)")
    }

    private var label: String { CompanyMarketplaceCopy.agentState(agent.state, locale: design.locale) }

    private var tone: CompanyMarketplacePill.Tone {
        switch agent.state {
        case .ready: .positive
        case .preparing, .paused: .neutral
        case .ending: .caution
        }
    }
}

/// A catalog card: the accent-tinted glyph, title, summary, kind and ownership.
private struct CompanyMarketplaceItemRow: View {
    let design: LiveDesign
    let item: CompanyStoreCatalogItem

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { atum.kit }

    var body: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: kit.space(.s3)))
            : AnyLayout(HStackLayout(alignment: .top, spacing: kit.space(.s3)))
        layout {
            CompanyMarketplaceGlyph(design: design, item: item, base: 44)
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                Text(verbatim: item.item.title.localized(locale: design.locale))
                    .font(kit.font(.bodyStrong))
                    .foregroundStyle(atum.kitColor(.ink, scheme: scheme))
                Text(verbatim: item.item.summary.localized(locale: design.locale))
                    .font(kit.font(.callout))
                    .foregroundStyle(atum.kitColor(.ink2, scheme: scheme))
                    .lineLimit(3)
                CompanyMarketplaceBadges(design: design, item: item)
                    .padding(.top, kit.space(.s1))
            }
            if !stacked {
                Spacer(minLength: 0)
                Image(atum.symbol(.chevronRight))
                    .foregroundStyle(atum.kitColor(.ink3, scheme: scheme))
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, kit.space(.s1))
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: Detail

struct CompanyMarketplaceDetailSheet: View {
    let design: LiveDesign
    let item: CompanyStoreCatalogItem

    @State private var copies = 0
    @State private var showsCopied = false
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { atum.kit }
    private var prompt: String {
        item.item.tryPrompt.localized(locale: design.locale).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func text(_ key: CompanyMarketplaceCopy.Key) -> String {
        CompanyMarketplaceCopy.text(key, locale: design.locale)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: kit.space(.s5)) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: kit.space(.s4)) { identity }
                    VStack(alignment: .leading, spacing: kit.space(.s3)) { identity }
                }
                Text(verbatim: item.item.description.localized(locale: design.locale))
                    .font(kit.font(.body))
                    .foregroundStyle(atum.kitColor(.ink, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("company.marketplace.detail.description")
                if !prompt.isEmpty { tryCard }
            }
            .padding(kit.space(.s5))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("company.marketplace.detail")
    }

    @ViewBuilder private var identity: some View {
        CompanyMarketplaceGlyph(design: design, item: item, base: 56)
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            Text(verbatim: item.item.title.localized(locale: design.locale))
                .font(kit.font(.title))
                .foregroundStyle(atum.kitColor(.ink, scheme: scheme))
                .accessibilityAddTraits(.isHeader)
            CompanyMarketplaceBadges(design: design, item: item)
        }
    }

    private var tryCard: some View {
        VStack(alignment: .leading, spacing: kit.space(.s3)) {
            Text(verbatim: text(.tryAsking))
                .font(kit.font(.callout).weight(.semibold))
                .foregroundStyle(atum.kitColor(.ink2, scheme: scheme))
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: prompt)
                .font(kit.font(.body))
                .foregroundStyle(atum.kitColor(.ink, scheme: scheme))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                UIPasteboard.general.string = prompt
                showsCopied = true
                copies += 1
            } label: {
                Label {
                    Text(verbatim: text(showsCopied ? .copiedPrompt : .copyPrompt))
                } icon: {
                    Image(atum.symbol(showsCopied ? .check : .copy))
                }
                .frame(minHeight: 44)
            }
            .buttonStyle(.glass)
            .sensoryFeedback(.success, trigger: copies)
            .accessibilityIdentifier("company.marketplace.copyPrompt")
        }
        .padding(kit.space(.s4))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(atum.kitColor(.sunk, scheme: scheme),
                    in: RoundedRectangle(cornerRadius: kit.phoneRadius(.lg), style: .continuous))
        .accessibilityIdentifier("company.marketplace.tryAsking")
        // "Copied" reads for a moment, then the button offers itself again.
        .task(id: copies) {
            guard copies > 0 else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { showsCopied = false }
        }
    }
}

// MARK: Parts

/// The item's own Phosphor glyph (desktop `storeGlyphIcon`) in ink on a tile
/// washed with its server accent, so the glyph keeps its contrast whatever
/// the accent.
private struct CompanyMarketplaceGlyph: View {
    let design: LiveDesign
    let item: CompanyStoreCatalogItem
    let base: CGFloat

    @ScaledMetric(relativeTo: .body) private var scale = 1.0
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        let size = AtumAvatar.cappedPointSize(base: base, scaled: base * scale)
        let accent = item.accent.color
        let shape = RoundedRectangle(cornerRadius: atum.kit.phoneRadius(.sm), style: .continuous)
        Image(design.symbol(StoreGlyphs.alias(glyph: item.item.glyph, kind: item.item.kind)))
            .font(.title3.weight(.light))
            .foregroundStyle(atum.kitColor(.ink, scheme: scheme))
            .frame(width: size, height: size)
            .background(accent.opacity(scheme == .dark ? 0.28 : 0.18), in: shape)
            .overlay(shape.strokeBorder(accent.opacity(0.45), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

/// Kind and ownership, side by side, wrapping under each other when they do not fit.
private struct CompanyMarketplaceBadges: View {
    let design: LiveDesign
    let item: CompanyStoreCatalogItem

    private var kit: AtumKit { design.kit }

    var body: some View {
        let kind = CompanyMarketplaceCopy.kind(item.item.kind, locale: design.locale)
        let owned = CompanyMarketplaceCopy.ownership(item.ownership.state, locale: design.locale)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: kit.space(.s2)) { pills(kind: kind, owned: owned) }
            VStack(alignment: .leading, spacing: kit.space(.s1)) { pills(kind: kind, owned: owned) }
        }
    }

    @ViewBuilder private func pills(kind: String, owned: String) -> some View {
        CompanyMarketplacePill(design: design, label: kind, tone: .neutral)
        CompanyMarketplacePill(design: design, label: owned, tone: tone)
    }

    private var tone: CompanyMarketplacePill.Tone {
        switch item.ownership.state {
        case .owned: .positive
        case .visiting: .accent
        case .available: .neutral
        }
    }
}

/// A small status capsule in Kit semantic colours.
private struct CompanyMarketplacePill: View {
    enum Tone { case neutral, positive, caution, accent }

    let design: LiveDesign
    let label: String
    let tone: Tone

    @Environment(\.colorScheme) private var scheme
    /// Slice T: a themed company draws its accent pill as `accentText` on `accentSoft`.
    @Environment(\.companyWorkspaceTheme) private var workspaceTheme
    private var kit: AtumKit { design.kit }

    var body: some View {
        let theme = tone == .accent ? workspaceTheme?.palette(scheme) : nil
        Text(verbatim: label)
            .font(kit.font(.caption).weight(.semibold))
            .foregroundStyle(theme?.accentText.color ?? kit.color(ink, scheme: scheme))
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, kit.space(.s2))
            .padding(.vertical, kit.space(.s1))
            .background(theme?.accentSoft.color ?? kit.color(fill, scheme: scheme), in: Capsule())
    }

    private var ink: AtumKit.ColorRole {
        switch tone {
        case .neutral: .ink2
        case .positive: .ok
        case .caution: .warn
        case .accent: .ink
        }
    }

    private var fill: AtumKit.ColorRole {
        switch tone {
        case .neutral: .fillQuiet
        case .positive: .okFill
        case .caution: .warnFill
        case .accent: .fillSelected
        }
    }
}
