import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI

extension EnvironmentValues {
    /// The signed-in account's beta features (`LiveAppModel.betaFeatures`),
    /// installed by `AppRoot`. False wherever no root installs it, so a Store
    /// without the entitlement lists no unowned hires or skills at all (REL-B1,
    /// `StoreBetaGate.listsRow`): no placeholder rows. The App Review account
    /// has the entitlement and reviews every gated surface.
    @Entry var atumBetaFeatures: Bool = false
}

/// S6's Store. Every row is one button with one trailing value: an item opens
/// its sheet (`StoreItemSheet`); an app with an already joined canonical room
/// opens it, and a live app with a published bot but no room yet starts a chat
/// through that app's own disclosure flow (`AppStartPolicy`). Catalog rows are
/// display data; only `LiveStoreCommerce` reviews and confirms an acquisition.
struct StoreScreen: View {
    let design: LiveDesign
    let store: LiveProductStoreRead
    let onRefresh: @MainActor () async -> Void
    let onOpenRoom: (String) -> Void
    /// Starts the chat with a catalog app that has no room yet, by slug.
    var onStartApp: ((String) -> Void)? = nil
    var loadingRevealAfter: Date? = nil
    /// Acquisition, ownership and recovery. Without it the sheet shows the
    /// item only and offers no action.
    var commerce: LiveStoreCommerce? = nil
    /// A shelf to scroll to once (an assistant card's Pet or Skills row);
    /// `onShelfShown` clears the request.
    var shelfRequest: StoreSectionKind? = nil
    var onShelfShown: (() -> Void)? = nil
    /// The shell pushes Purchased on its Store path (`Router.openStorePurchased`),
    /// so a shelf route that resets the path also leaves Purchased (#101).
    /// Hosts without a Router path keep the local destination.
    var onOpenPurchased: (() -> Void)? = nil
    /// The Store tab's root (HDR1's one header row, no navigation bar).
    /// Settings pushes the Store with `false`: it keeps the system bar and
    /// its back button.
    var isRoot = true
    /// RD-1b: Discover's Preferences, Settings › Discover; nil draws none.
    var onOpenPreferences: (() -> Void)? = nil
    /// Tier 2 lazy domain load when Store/Discover enters view.
    var onAppearLoad: (@MainActor () async -> Void)? = nil

    @Environment(\.domainLoadRevision) private var domainLoadRevision
    @Environment(\.protonTopUp) private var topUp
    /// RD-5: the person's face leads the root header while space switching is on.
    @Environment(\.spaceSwitch) private var spaceSwitch
    @Environment(\.atumBetaFeatures) private var betaFeatures
    /// Apple checkout, mirrored from the coordinator: the balance opens the
    /// packs only once it is open (fails closed while settling or closed).
    @State private var checkout: StorePurchaseGate.Checkout = .settling
    @State private var showsDelayedLoadingMark = false
    @State private var selectedItem: LiveProductStoreItem?
    @State private var showsPurchased = false
    @State private var opensPurchasedAfterDetail = false
    @State private var query = ""
    @Environment(\.colorScheme) private var scheme
    @Environment(\.showsConnectionGlyph) private var showsConnectionGlyph

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        // One container, not a `Group`, so the header bar below attaches
        // once and a state change never rebuilds the search field.
        ZStack {
            switch store.availability {
            case .ready:
                catalog
            case .loading:
                firstLoad
            case .empty:
                catalog
            case .offline, .unavailable:
                unavailable
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        // No drawn "Store" title (owner, 29 Nov 2026); the name is spoken only.
        .phoneScreenName(copy("src.matrix.mobile-device-copy.mobileDeviceCopy.uiStore"))
        .modifier(PhoneHeaderChrome(isRoot: isRoot, query: $query,
                                    prompt: copy(StoreShelfCopyKey.search),
                                    rootHeader: { header }, barItems: { barItems }))
        .onReceive(StorePurchaseGate.checkoutUpdates(topUp)) { checkout = $0 }
        .atumSheet(item: $selectedItem, onDismiss: {
            guard opensPurchasedAfterDetail else { return }
            opensPurchasedAfterDetail = false
            openPurchased()
        }) { item in
            StoreItemSheet(design: design, item: item, commerce: commerce,
                           openRoom: onOpenRoom, openPurchased: { opensPurchasedAfterDetail = true })
                .environment(\.protonTopUpRequiresBeta, StoreBetaGate.requiresBeta(item.kind))
        }
        .navigationDestination(isPresented: $showsPurchased) { purchasedDestination }
        .navigationDestination(for: Router.StoreDestination.self) { destination in
            switch destination {
            case .purchased: purchasedDestination
            }
        }
        .task(id: domainLoadRevision) {
            await onAppearLoad?()
        }
        .task(id: commerce?.journalReady) {
            // Ownership and unfinished purchases for the rows and Purchased.
            guard let commerce, commerce.journalReady, !commerce.busy, !commerce.ready else { return }
            await commerce.refresh()
        }
        .task(id: store.availability) {
            showsDelayedLoadingMark = false
            guard store.availability == .loading else { return }
            let deadline = loadingRevealAfter?.addingTimeInterval(0.4)
                ?? Date().addingTimeInterval(0.4)
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
            catch { return }
            guard !Task.isCancelled, store.availability == .loading else { return }
            showsDelayedLoadingMark = true
        }
    }

    /// Desktop shelf order: Featured, Skills, Assistants, Apps, Pets, then
    /// Purchased. Featured items also sit in their kind's shelf.
    private var catalog: some View {
        ScrollViewReader { proxy in
            catalogList
                .task(id: ShelfScroll(shelf: shelfRequest, itemCount: store.items.count)) {
                    guard let shelf = shelfRequest else { return }
                    // A card opening a shelf lands on the unfiltered Store:
                    // drop a leftover search, then let the full list draw
                    // before scrolling to it.
                    if !query.isEmpty {
                        query = ""
                        try? await Task.sleep(for: .milliseconds(50))
                        guard !Task.isCancelled else { return }
                    }
                    if let first = firstItemID(on: shelf) {
                        withMotion(.standard) { proxy.scrollTo(first, anchor: .top) }
                    }
                    onShelfShown?()
                }
        }
    }

    private struct ShelfScroll: Equatable {
        let shelf: StoreSectionKind?
        let itemCount: Int
    }

    /// The first row of a shelf as `catalogList` draws it (no search query:
    /// a card opening a shelf lands on the unfiltered Store).
    private func firstItemID(on shelf: StoreSectionKind) -> String? {
        let plan = shelfPlan(query: "")
        switch shelf {
        case .featured: return plan.featured.first?.id
        case .apps: return plan.apps.first?.id
        case .assistants: return plan.assistants.first?.id
        case .skills: return plan.skills.first?.id
        case .pets: return plan.pets.first?.id
        }
    }

    private var catalogList: some View {
        let plan = shelfPlan(query: query)
        return List {
            if !plan.featured.isEmpty { featuredSection(plan.featured) }
            if !plan.skills.isEmpty { itemSection(.skills, items: plan.skills) }
            // ASC 2.5.19 / 2.1 (1.0.12): an empty Assistants shelf is not drawn
            // for any account, so no "Coming soon" placeholder shelf exists.
            if !plan.assistants.isEmpty { itemSection(.assistants, items: plan.assistants) }
            if !plan.apps.isEmpty { appSection(plan.apps) }
            if !plan.pets.isEmpty { itemSection(.pets, items: plan.pets) }
            if showsPurchasedEntry && !plan.searching { purchasedSection }
            if plan.searching && plan.isEmpty {
                ContentUnavailableView.search(text: query)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityIdentifier("store.search.empty")
            } else if plan.isEmpty {
                // With beta features this is exactly an empty catalog; without,
                // also a catalog of nothing but hidden hires and skills.
                emptySection
            }
            if store.staleAvailability != nil { staleSection }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable {
            await onRefresh()
            await commerce?.refresh()
        }
        .accessibilityIdentifier("store.catalog")
    }

    /// The root's one header row (`PhoneRootHeader`): the Kit search field,
    /// then status only while it says something (no empty glass), then the
    /// root's own control, the balance (P6's trailing order, kept).
    private var header: some View {
        PhoneRootHeader(design: design, query: $query, prompt: copy(StoreShelfCopyKey.search),
                        label: copy(StoreShelfCopyKey.search), identifier: "store.search") {
            if let spaceSwitch {
                SpaceSwitchPersonFace(design: design, context: spaceSwitch, identifier: "store.account")
            }
        } trailing: {
            // RD-1b: Preferences right after Search, as on Chats.
            if let onOpenPreferences {
                PhoneRootHeaderPreferences(design: design, section: .discover, identifier: "store.preferences",
                                           action: onOpenPreferences)
            }
            if showsConnectionGlyph {
                ConnectionGlyph(design: design)
                    .frame(width: 44, height: 44)
                    .modifier(LiveGlass(design: design, radius: 22))
            }
            // FlowPhone › Store: the balance once, at the top, as the Proton
            // mark and whole Protons. Pressing it opens the top-up (desktop
            // `discover-view.tsx:563-581`, lane 4 W14).
            if let value = store.walletText(locale: design.locale) {
                balanceChip(value)
            }
        }
    }

    /// The same controls as system bar items, for the pushed Store.
    @ToolbarContentBuilder private var barItems: some ToolbarContent {
        if showsConnectionGlyph {
            ToolbarItem(placement: .topBarTrailing) { ConnectionGlyph(design: design) }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
        }
        if let value = store.walletText(locale: design.locale) {
            ToolbarItem(placement: .topBarTrailing) { balanceChip(value, inBar: true) }
        }
    }

    private func shelfPlan(query: String) -> StoreShelfPlan {
        StoreShelfPlan(items: store.items, apps: store.apps, query: query, listed: listed,
                       canStartApps: onStartApp != nil) { status(for: $0) == .comingSoon }
    }

    /// Purchased, once the account's purchase journal can be read: the way
    /// back to anything owned and to any purchase still being checked.
    private var showsPurchasedEntry: Bool { Self.showsPurchasedEntry(commerce) }

    /// Shared with Settings › Billing & Protons, which offers the same list.
    @MainActor
    static func showsPurchasedEntry(_ commerce: LiveStoreCommerce?) -> Bool {
        guard let commerce else { return false }
        return commerce.journalReady || commerce.readState != .unavailable
    }

    @ViewBuilder private var purchasedDestination: some View {
        if let commerce {
            StorePurchasedScreen(design: design, commerce: commerce, title: itemTitle)
        }
    }

    private var purchasedSection: some View {
        Section {
            Button(action: openPurchased) {
                StorePurchasedEntry(design: design,
                                    checking: !(commerce?.unresolvedAttempts.isEmpty ?? true))
            }
            .buttonStyle(StoreRowButtonStyle(design: design))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .accessibilityIdentifier("store.purchased.entry")
        }
    }

    private func openPurchased() {
        if let onOpenPurchased { onOpenPurchased() } else { showsPurchased = true }
    }

    private func itemTitle(_ itemID: String) -> String {
        Self.itemTitle(itemID, store: store, commerce: commerce, design: design)
    }

    /// An owned item's title, shared with Settings › Billing & Protons.
    @MainActor
    static func itemTitle(_ itemID: String, store: LiveProductStoreRead,
                          commerce: LiveStoreCommerce?, design: LiveDesign) -> String {
        if let item = store.items.first(where: { $0.id == itemID }) { return item.title }
        // An offer may disappear from the shop while the item remains owned.
        if let item = commerce?.catalog.first(where: { $0.itemID == itemID }) {
            return item.title.localized(locale: design.locale, fallback: itemID)
        }
        let kind = itemID.split(separator: "/").first.map(String.init)
        return design.text(kind == "skill" ? "desktop.atum.discover.skillsSection"
            : kind == "pet" ? "desktop.atum.discover.petsSection" : "desktop.atum.discover.agentsSection")
    }

    /// The mark stands for the word, as a currency sign does; VoiceOver
    /// reads "N Protons". With a top-up context and Apple checkout open it is
    /// the top-up button; otherwise only the balance (REL-15 follow-up).
    @ViewBuilder private func balanceChip(_ value: String, inBar: Bool = false) -> some View {
        let label = balanceLabel(value, inBar: inBar)
        if topUp != nil, StorePurchaseGate.showsTopUpEntry(checkout) {
            ProtonTopUpEntry(design: design) { present in
                Button(action: present) { label }
                    .accessibilityLabel(copy(StoreCopyKey.protons, [.text(value)]))
                    .accessibilityHint(copy(ProtonTopUpCopyKey.topUp))
                    .accessibilityIdentifier("store.balance")
            }
        } else {
            label
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(copy(StoreCopyKey.protons, [.text(value)]))
                .accessibilityIdentifier("store.balance")
        }
    }

    /// In the root header row the chip draws its own 44 pt glass capsule,
    /// as Home's controls do; a system bar item gets the bar's glass.
    @ViewBuilder private func balanceLabel(_ value: String, inBar: Bool) -> some View {
        let label = HStack(spacing: kit.space(.s1)) {
            ProtonMark(.small)
            Text(verbatim: value).monospacedDigit()
        }
        .font(.subheadline.weight(.semibold))
        .lineLimit(1)
        if inBar {
            label.padding(.horizontal, kit.space(.s2))
        } else {
            label
                .padding(.horizontal, kit.space(.s3))
                .frame(minHeight: 44)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .contentShape(Capsule())
                .modifier(LiveGlass(design: design, radius: 22))
        }
    }

    private func featuredSection(_ rows: [StoreShelfPlan.FeaturedRow]) -> some View {
        Section {
            ForEach(rows) { row in
                switch row {
                case .app(let app):
                    appRow(app, featuredID: row.id)
                case .item(let listing):
                    itemRow(listing)
                        .accessibilityIdentifier(row.id)
                }
            }
        } header: {
            sectionHeader(copy(sectionKey(.featured)))
        }
    }

    private func itemSection(_ kind: StoreSectionKind, items: [StoreListing]) -> some View {
        Section {
            ForEach(items) { listing in
                itemRow(listing)
                    .accessibilityIdentifier("store.item.\(listing.id)")
            }
        } header: {
            sectionHeader(copy(sectionKey(kind)))
        }
    }

    private func itemRow(_ listing: StoreListing) -> some View {
        let item = listing.item
        return Button { selectedItem = item } label: {
            StoreItemRow(design: design, item: item, status: status(for: item),
                         regularOffer: listing.regularOffer)
        }
        .buttonStyle(StoreRowButtonStyle(design: design))
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
    }

    private func appSection(_ apps: [LiveProductStoreApp]) -> some View {
        Section {
            ForEach(apps) { app in
                appRow(app)
            }
        } header: {
            sectionHeader(copy(sectionKey(.apps)))
        }
    }

    private func appRow(_ app: LiveProductStoreApp, featuredID: String? = nil) -> some View {
        StoreAppRow(
            design: design,
            app: app,
            open: {
                guard let roomID = app.roomID else { return }
                onOpenRoom(roomID)
            },
            start: onStartApp.map { start in { start(app.slug) } },
            featuredID: featuredID
        )
    }

    private var emptySection: some View {
        Section {
            Text(copy(StoreShelfCopyKey.empty))
                .font(.subheadline)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, kit.space(.s4))
                .listRowBackground(Color.clear)
        }
    }

    private var staleSection: some View {
        Section {
            EmptyView()
        } footer: {
            Text(copy("desktop.atum.discover.catalogStale"))
                .font(.footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .textCase(nil)
        }
    }

    private var firstLoad: some View {
        ZStack {
            Color.clear
                .accessibilityHidden(true)
            if showsDelayedLoadingMark {
                AtomWait()
                    .frame(width: 28, height: 28)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .accessibilityRepresentation {
                        Text(copy("desktop.atum.discover.catalogLoading"))
                            .accessibilityIdentifier("store.loading")
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var unavailable: some View {
        ContentUnavailableView {
            VStack(spacing: kit.space(.s3)) {
                Image(atum.symbol(.compass))
                    .font(.largeTitle)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .accessibilityHidden(true)
                Text(copy("desktop.atum.discover.storeUnavailable"))
                    .font(.headline)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        } actions: {
            Button(copy("src.matrix.chat-copy.copies.retry")) {
                Task { await onRefresh() }
            }
            .buttonStyle(AtumCompactButtonStyle(atum: atum, scheme: scheme, size: .regular))
        }
        .accessibilityIdentifier("store.unavailable")
    }

    private func sectionHeader(_ value: String) -> some View {
        Text(value)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(atum.color(.muted, scheme: scheme))
            .textCase(nil)
    }

    /// The row's one trailing value: owned or getting ready instead of a
    /// price, and "Coming soon" for a hire or skill nobody here owns yet
    /// (`StoreBetaGate`). The row still opens its sheet.
    private func status(for item: LiveProductStoreItem) -> StoreItemRow.Status {
        let ids = StoreShelfPlan.itemIDs(for: item.id)
        if commerce?.purchases.contains(where: { ids.contains($0.itemID) && $0.state == .deliveryPending }) == true {
            return .pending
        }
        let owned = ids.contains { id in
            let projection = id == item.id ? item.ownership : nil
            return commerce?.ownedAnywhere(itemID: id, projection: projection)
                ?? (projection?.state == .owned)
        }
        // A skill is owned per assistant: its row keeps the price when owned.
        let status: StoreItemRow.Status = owned && item.kind != .skill ? .owned : .price
        return StoreBetaGate.rowStatus(status, kind: item.kind, betaFeatures: betaFeatures, owned: owned)
    }

    /// REL-B1: without beta features a hire or skill nobody here owns is not
    /// listed (it would only read "Coming soon"). Owned items stay.
    private func listed(_ item: LiveProductStoreItem) -> Bool {
        StoreBetaGate.listsRow(status(for: item), betaFeatures: betaFeatures)
    }

    private func sectionKey(_ kind: StoreSectionKind) -> String {
        switch kind {
        case .featured: StoreShelfCopyKey.featured
        case .apps: StoreShelfCopyKey.apps
        case .assistants: StoreShelfCopyKey.assistants
        case .skills: StoreShelfCopyKey.skills
        case .pets: StoreShelfCopyKey.pets
        }
    }

    private func copy(_ key: String, _ arguments: [AtumCopy.Argument] = []) -> String {
        design.text(key, arguments: arguments)
    }
}

/// One Store row, item or app: the 52 pt tile, name and summary, and one
/// trailing value in a single text style (a price, Owned, Open). At
/// accessibility sizes the value moves under the text.
private struct StoreRowLayout<Tile: View, Trailing: View>: View {
    let design: LiveDesign
    let title: String
    let summary: String?
    let summaryID: String
    var failure: String? = nil
    /// An app's verification seal, beside its name as in every app row.
    var seal: AppVerificationTier? = nil
    @ViewBuilder let tile: () -> Tile
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let kit = design.kit
        HStack(alignment: .center, spacing: kit.space(.s3)) {
            tile()
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                AppNameWithSeal(tier: seal) {
                    Text(verbatim: title)
                        .font(kit.font(.bodyStrong))
                        .foregroundStyle(kit.color(.ink, scheme: scheme))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }
                if let summary, !summary.isEmpty {
                    Text(verbatim: summary)
                        .font(.footnote)
                        .foregroundStyle(kit.color(.ink3, scheme: scheme))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)
                        .accessibilityIdentifier(summaryID)
                }
                if let failure {
                    Text(failure)
                        .font(.footnote)
                        .foregroundStyle(kit.color(.danger, scheme: scheme))
                }
                if dynamicTypeSize.isAccessibilitySize { trailing().padding(.top, kit.space(.s1)) }
            }
            Spacer(minLength: 8)
            if !dynamicTypeSize.isAccessibilitySize { trailing() }
        }
        .frame(minHeight: 60)
        .padding(.vertical, kit.space(.s3))
        .padding(.horizontal, kit.space(.s4))
        .contentShape(Rectangle())
    }
}

/// A full-width row press: the quiet fill, no system blue, no scale.
private struct StoreRowButtonStyle: ButtonStyle {
    let design: LiveDesign
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed
                ? design.kit.color(.fillPress, scheme: scheme) : Color.clear)
    }
}

/// The trailing value's one style, shared by every row in the Store.
/// The row's price button (desktop `ak-btn--sm`): a quiet capsule. The
/// whole row is the tap target and opens the item sheet, as on desktop.
private struct StoreRowPill<Label: View>: View {
    let design: LiveDesign
    @ViewBuilder let label: Label
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        label
            .font(design.kit.font(.callout).weight(.semibold))
            .foregroundStyle(design.kit.color(.ink, scheme: scheme))
            .lineLimit(1)
            .padding(.horizontal, design.kit.space(.s3))
            .padding(.vertical, 6) // design-lint: allow: Get pill height matches the system App Store pill
            .background(design.kit.color(.fillQuiet, scheme: scheme), in: Capsule())
    }
}

private struct StoreTrailingText: View {
    let design: LiveDesign
    let text: String
    var quiet = false
    var lineLimit: Int? = 1
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(text)
            .font(design.kit.font(.callout).weight(.semibold))
            .foregroundStyle(design.kit.color(quiet ? .ink3 : .ink, scheme: scheme))
            .lineLimit(lineLimit)
    }
}

private struct StorePurchasedEntry: View {
    let design: LiveDesign
    let checking: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let kit = design.kit
        let atum = AtumVisualSystem(design: design)
        StoreRowLayout(
            design: design,
            title: design.text(StoreCopyKey.purchasedTitle),
            summary: checking ? design.text(StoreCopyKey.deliveryUncertain) : nil,
            summaryID: "store.purchased.entry.summary"
        ) {
            ZStack {
                kit.color(.surface, scheme: scheme)
                Image(atum.symbol(.history))
                    .font(.title3.weight(.light))
                    .foregroundStyle(kit.color(.ink, scheme: scheme))
            }
            .frame(width: 36, height: 36)
            .clipShape(Circle())
            .accessibilityHidden(true)
        } trailing: {
            Image(atum.symbol(.chevronRight))
                .font(kit.font(.callout))
                .foregroundStyle(kit.color(.ink3, scheme: scheme))
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(checking
            ? [design.text(StoreCopyKey.purchasedTitle), design.text(StoreCopyKey.deliveryUncertain)]
                .joined(separator: ", ")
            : design.text(StoreCopyKey.purchasedTitle))
    }
}

struct StoreItemRow: View {
    enum Status: Equatable { case price, owned, pending, comingSoon }
    @Environment(\.colorScheme) private var scheme

    let design: LiveDesign
    let item: LiveProductStoreItem
    var status: Status = .price
    /// The Hatch card's regular price, struck through beside the first-hatch one.
    var regularOffer: StoreCatalogOffer? = nil

    var body: some View {
        StoreRowLayout(design: design, title: item.title, summary: item.summary,
                       summaryID: "store.item.\(item.id).summary") {
            StoreItemArt(item: item)
                .opacity(status == .comingSoon ? StoreBetaGate.dimmedOpacity : 1)
        } trailing: {
            trailing
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    /// Desktop `store-card.tsx`: one small button per row, the Proton mark
    /// and the first price ("Open" once owned, "Free" when it costs
    /// nothing). A monthly hire's "first month · then …/mo" terms belong to
    /// the item sheet, not the row; VoiceOver still reads them here.
    @ViewBuilder private var trailing: some View {
        switch status {
        case .owned:
            StoreRowPill(design: design) { Text(design.text(StoreCopyKey.open)) }
        case .comingSoon:
            StoreRowPill(design: design) { Text(design.text(StoreCopyKey.comingSoon)) }
                .opacity(StoreBetaGate.dimmedOpacity)
        case .pending:
            Image(AtumVisualSystem(design: design).symbol(.clock))
                .font(design.kit.font(.callout))
                .accessibilityHidden(true)
        case .price:
            if let amount = firstPrice {
                VStack(alignment: .trailing, spacing: design.kit.space(.s1)) {
                    StoreRowPill(design: design) {
                        HStack(spacing: design.kit.space(.s1)) {
                            ProtonMark(.small)
                            Text(verbatim: amount).monospacedDigit()
                        }
                    }
                    if let regularOffer {
                        // PENDING-COPY:store-copy.ts firstHatch / regularPrice labels.
                        Text(verbatim: StoreOutcomePresentation.protons(regularOffer.priceMicroProtons,
                                                                        locale: design.locale))
                            .font(design.kit.font(.caption))
                            .monospacedDigit()
                            .strikethrough()
                            .foregroundStyle(design.kit.color(.ink3, scheme: scheme))
                    }
                }
            } else if item.offer != nil || item.price == "0" {
                // PENDING-COPY: desktop says "Get" (store-copy.ts `get`), not yet exported.
                StoreRowPill(design: design) { Text(design.text(StoreCopyKey.free)) }
            }
        }
    }

    /// The first price, formatted the same way as every other amount on the
    /// screen; nil when the item is free or has no price.
    private var firstPrice: String? {
        if let offer = item.offer {
            return offer.priceMicroProtons > 0
                ? StoreOutcomePresentation.protons(offer.priceMicroProtons, locale: design.locale) : nil
        }
        guard let value = item.price, value != "0" else { return nil }
        return value
    }

    private var accessibilityLabel: String {
        var parts = [item.title, item.summary].filter { !$0.isEmpty }
        switch status {
        case .owned: parts.append(design.text(StoreCopyKey.owned))
        case .comingSoon: parts.append(design.text(StoreCopyKey.comingSoon))
        case .pending: parts.append(design.text(StoreCopyKey.detailPending))
        case .price:
            if let offer = item.offer, offer.billingInterval == .month {
                parts.append(StorePricePresentation.text(offer, design: design))
            } else if let value = firstPrice {
                // The spoken price is the drawn one, in the same format.
                parts.append(design.text(StoreCopyKey.protons, arguments: [.text(value)]))
            } else if item.offer != nil || item.price == "0" {
                parts.append(design.text(StoreCopyKey.free))
            }
        }
        return parts.joined(separator: ", ")
    }
}

struct StoreItemArt: View {
    let item: LiveProductStoreItem
    var base: CGFloat = 52
    @ScaledMetric(relativeTo: .body) private var scale = 1.0
    @Environment(\.atum) private var atum
    @Environment(\.colorScheme) private var scheme

    private var size: CGFloat { AtumAvatar.cappedPointSize(base: base, scaled: base * scale) }

    var body: some View {
        Group {
            if let atum {
                // FlowPhone › Store: a neutral `surface` tile with a light
                // glyph (the Kit allows no emoji tiles or accent fills); a pet
                // keeps its portrait.
                ZStack {
                    atum.kitColor(.surface, scheme: scheme)
                    if let art = item.art?.value {
                        art.image
                            .resizable()
                            .scaledToFill()
                    } else {
                        Image(atum.design.symbol(glyphAlias))
                            .font(.system(size: size * 0.42, weight: .light)) // design-lint: allow: monogram scales with the tile, not with text
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                    }
                }
                .frame(width: size, height: size)
                // Store items are apps: the squircle tile (Kit STYLE §5).
                .clipShape(AtumAvatar.shape(for: .app, size: size))
                .overlay(AtumAvatar.shape(for: .app, size: size)
                    .strokeBorder(atum.color(.avatarEdge, scheme: scheme), lineWidth: 0.5))
            }
        }
        .accessibilityHidden(true)
    }

    /// The item's own Phosphor glyph from its catalog emoji, else its kind's
    /// (desktop `storeGlyphIcon`, `store-card.tsx:92-97`).
    private var glyphAlias: String {
        let kind: StoreCatalogItem.Kind = switch item.kind {
        case .skill: .skill
        case .agent: .agent
        case .pet: .pet
        }
        return StoreGlyphs.alias(glyph: item.glyph, kind: kind)
    }
}

/// An app row is the same row as an item: one button (Open, or Start a chat)
/// with one trailing text value, not a capsule beside a price elsewhere in the
/// list (design review S1). An app that cannot open dims only its tile and
/// says why in place of its subtitle (desktop #191). A coming-soon catalog
/// app is never listed (owner, 30 Nov 2026).
private struct StoreAppRow: View {
    let design: LiveDesign
    let app: LiveProductStoreApp
    let open: () -> Void
    let start: (() -> Void)?
    let featuredID: String?
    @State private var art: AtumAvatarArt?
    @Environment(\.colorScheme) private var scheme

    private var verification: AppVerificationTier? {
        switch app.verification {
        case .official?: .official
        case .verified?: .verified
        case nil: nil
        }
    }

    private enum Action { case open, start }

    private var action: Action? {
        if app.roomID != nil { return .open }
        if app.canStartChat, start != nil { return .start }
        return nil
    }

    var body: some View {
        Group {
            switch action {
            case .open?:
                Button(action: open) { row(trailing: design.text("desktop.atum.discover.open")) }
                    .buttonStyle(StoreRowButtonStyle(design: design))
                    .accessibilityIdentifier(featuredID ?? "store.open.\(app.id)")
            case .start?:
                Button { start?() } label: { row(trailing: design.text("desktop.atum.roster.startChat")) }
                    .buttonStyle(StoreRowButtonStyle(design: design))
                    .accessibilityIdentifier(featuredID ?? "store.start.\(app.id)")
            case nil:
                // No action: an unavailable app already says why in its line.
                row(trailing: nil, quiet: true)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("store.app.\(app.id)")
            }
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        .accessibilityLabel(accessibilityLabel)
        .task(id: app.avatarCandidates) {
            art = nil
            art = await AtumAvatarCandidateLoader.load(
                remoteCandidates: app.avatarCandidates,
                pixelSide: AtumAvatar.thumbnailPixelSide(for: 44)
            )
        }
    }

    /// Desktop #191's reason line, drawn in place of the subtitle.
    private var reason: String? { app.unavailableReasonKey.map { design.text($0) } }

    private func row(trailing: String?, quiet: Bool = false) -> some View {
        StoreRowLayout(
            design: design, title: app.title, summary: reason ?? app.subtitle,
            summaryID: reason == nil ? "store.app.\(app.id).summary" : "store.app.\(app.id).reason",
            seal: verification
        ) {
            // Only the tile dims, as a Coming soon item's art does.
            AtumAvatar(kind: .app, name: app.title, art: art, size: 52)
                .opacity(reason == nil ? 1 : StoreBetaGate.dimmedOpacity)
        } trailing: {
            if let trailing {
                StoreTrailingText(design: design, text: trailing, quiet: quiet)
            }
        }
    }

    private var accessibilityLabel: String {
        var parts = [app.title]
        if let reason { parts.append(reason) }
        else if let subtitle = app.subtitle, !subtitle.isEmpty { parts.append(subtitle) }
        if let verification {
            parts.append(design.text(verification == .official
                ? "src.matrix.founder.founder-copy.FOUNDER_COPY.officialApp"
                : "desktop.atum.roster.verified"))
        }
        switch action {
        case .open?: parts.append(design.text("desktop.atum.discover.open"))
        case .start?: parts.append(design.text("desktop.atum.roster.startChat"))
        case nil: break
        }
        return parts.joined(separator: ", ")
    }
}
