import QuickLook
import SwiftUI
import UIKit
import AtumNativeAPI
import AtumDrive

struct DriveBreadcrumb: Hashable {
    let itemID: String
    let name: String
}

struct DriveFolderRoute: Hashable {
    let driveID: String
    let path: [DriveBreadcrumb]

    var current: DriveBreadcrumb { path.last! }
}

struct DriveScreen: View {
    let design: LiveDesign
    @Bindable var router: Router
    @Bindable var model: DriveFeatureModel
    /// "Sign in again": the app's account re-authentication (the domain
    /// grant behind Drive's bearer). Without it, sign-in only reconnects.
    var reauthenticate: (@MainActor () async -> Bool)? = nil
    /// RD-9: the `+` flow, shared by the root and every pushed folder.
    @State private var createFlow = DriveCreateFlow()
    private var kit: AtumKit { design.kit }

    var body: some View {
        DriveDirectoryView(design: design, router: router, model: model, flow: createFlow, route: nil,
                           reauthenticate: reauthenticate)
            .navigationDestination(for: DriveFolderRoute.self) { route in
                DriveDirectoryView(design: design, router: router, model: model, flow: createFlow, route: route,
                                   reauthenticate: reauthenticate)
            }
            .modifier(DriveCreatePresentations(design: design, model: model, flow: createFlow,
                                               reauthenticate: reauthenticate))
            // Connecting the Drive is a connect that completes: one success haptic.
            .sensoryFeedback(.success, trigger: model.connection) { old, new in
                old == .connecting && new == .ready
            }
            .atumSheet(item: $model.preview, onDismiss: {
                model.dismissPreview()
                DriveShareFile.clear()
            }) { preview in
                Group {
                    switch preview.presentation {
                    case .quickLook:
                        VStack(spacing: 0) {
                            if preview.isStale {
                                Text(DriveCopy(design: design).stale)
                                    .font(.footnote)
                                    .frame(maxWidth: .infinity)
                                    .padding(.horizontal, kit.space(.s4))
                                    .padding(.vertical, kit.space(.s3))
                            }
                            DriveQuickLook(url: preview.url, name: preview.name)
                    }
                    case .export:
                        DriveActivityView(url: preview.url, name: preview.name)
                    }
                }
                .ignoresSafeArea(edges: .bottom)
            }
            // Pictures and PDFs: desktop's gallery as a swipeable preview.
            .atumSheet(item: $model.gallery, onDismiss: {
                model.dismissGallery()
                DriveShareFile.clear()
            }) { gallery in
                DriveGalleryView(design: design, model: model, gallery: gallery)
                    .atumDesign(design)
            }
            .alert(
                DriveCopy(design: design).failed,
                isPresented: Binding(
                    get: { model.notice != nil },
                    set: { if !$0 { model.notice = nil } }
                ),
                presenting: model.notice
            ) { _ in
                Button(DriveCopy(design: design).dismiss, role: .cancel) { model.notice = nil }
            } message: { notice in
                Text(DriveCopy(design: design).notice(notice))
            }
    }
}

/// The root header's "…": plain, ink, on Home's 44 pt glass circle
/// (`PhoneRootHeaderGlass`).
private struct DriveRootMenuGlass: ViewModifier {
    let design: LiveDesign
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content.modifier(PhoneRootHeaderGlass(design: design))
        } else {
            content
        }
    }
}

/// Curated Phosphor glyphs on disk (`Assets.xcassets/Phosphor`) that the
/// design bundle has no alias for yet. Follow-up: alias them in
/// `PhosphorSymbols` (DesignSystem lane) and read them through `symbol(_:)`.
private enum DriveAsset {
    /// Google Drive's grid button: shown in List, switches to Icons.
    static let grid = "ph.squares-four"
    /// Google Drive's list button: shown in Icons, switches to List.
    static let list = "ph.list"
    static let document = "ph.file-doc"
    static let code = "ph.file-code"
}

extension DriveKindFamily {
    /// One crisp glyph per broad kind, as Google Drive's list tells a PDF
    /// from a sheet at a glance; all drawn in the same quiet ink, so the
    /// listing reads as one calm column rather than a row of colours.
    @MainActor func glyph(_ design: LiveDesign) -> String {
        switch self {
        case .folder: design.symbol("FolderFilled")
        case .image: design.symbol("FileImage")
        case .pdf: design.symbol("FileTypePdf")
        case .document: DriveAsset.document
        case .text: design.symbol("FileText")
        case .spreadsheet: design.symbol("FileSpreadsheet")
        case .presentation: design.symbol("FileTypePpt")
        case .movie: design.symbol("Movie")
        case .music: design.symbol("FileMusic")
        case .archive: design.symbol("FileZip")
        case .code: DriveAsset.code
        case .other: design.symbol("File")
        }
    }
}

/// Drive in Google Drive's iPhone layout, drawn in Atum's own language
/// (owner, 7 Dec 2026, REQ-MOBILE-DRIVE-GDRIVE-01): the search pill on top
/// (`PhoneRootHeader`), an underline tab strip for Drive's two places, a
/// sort and view bar ("Name ↑ … grid"), then borderless rows with a "•••"
/// each. Only actions the Drive really has are offered: open, preview,
/// share and keep offline, and (RD-9) a "+" for new folders, documents,
/// spreadsheets, uploads and scans while the Drive is writable.
private struct DriveDirectoryView: View {
    let design: LiveDesign
    @Bindable var router: Router
    @Bindable var model: DriveFeatureModel
    let flow: DriveCreateFlow
    let route: DriveFolderRoute?
    let reauthenticate: (@MainActor () async -> Bool)?

    @Environment(\.atum) private var atum
    /// RD-5: the person's face leads the root header while space switching is on.
    @Environment(\.spaceSwitch) private var spaceSwitch
    private var kit: AtumKit { design.kit }
    private var visual: AtumVisualSystem { AtumVisualSystem(design: design) }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Namespace private var tabIndicator
    /// Google Drive's "My Drive | Computers" strip in Drive's own places:
    /// All files ("Atum Drive") first, where Drive opens, then Recents.
    @State private var destination = DriveDestination.all
    /// Desktop keeps Recents' order for the visit only (`sortChoice`).
    @State private var recentsSort = DriveSort.recent
    @State private var query = ""
    /// Desktop's view and Group By, kept on this iPhone under desktop's keys;
    /// the folder sort is kept too. The phone opens in List (`fallback`).
    @AppStorage(DriveLayout.storageKey) private var storedLayout = DriveLayout.fallback.rawValue
    @AppStorage(DriveGroupBy.storageKey) private var storedGroupBy = DriveGroupBy.none.rawValue
    @AppStorage(DriveSort.storageKey) private var storedSort = DriveSort.name.storedValue

    private var copy: DriveCopy { DriveCopy(design: design) }
    private var locale: Locale { Locale(identifier: design.locale) }
    private var parentID: String { route?.current.itemID ?? DrivePage.rootParentID }
    private var presentation: DriveDirectoryPresentation { model.directory(parentID: parentID) }
    private var showsRecents: Bool { route == nil && destination == .recents }
    private var layout: DriveLayout { DriveLayout.parse(storedLayout) }
    private var groupBy: DriveGroupBy { DriveGroupBy.parse(storedGroupBy) }
    private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var ink: Color { visual.color(.ink, scheme: scheme) }
    private var soft: Color { visual.color(.soft, scheme: scheme) }
    private var muted: Color { visual.color(.muted, scheme: scheme) }

    /// Recents opens newest first and All files by name; either can be
    /// re-sorted from the sort bar.
    private var sort: DriveSort { showsRecents ? recentsSort : DriveSort.parse(storedSort) }

    /// The listing as desktop's Finder draws it: matched, sorted, then grouped.
    private var shownItems: [DriveItem] {
        DriveArrangement.sort(DriveArrangement.filter(presentation.items, query: query, locale: locale),
                              by: sort, locale: locale)
    }

    private func groups(_ items: [DriveItem]) -> [DriveGroup] {
        DriveArrangement.groups(items, by: groupBy, now: Date(), locale: locale,
                                label: { copy.groupLabel($0) })
    }

    var body: some View {
        // One container, not a `Group`, so the header bar below attaches
        // once: a search with no matches, or a layout change, never
        // rebuilds the field (that would drop the keyboard).
        ZStack {
            if presentation.items.isEmpty {
                emptyState
            } else {
                let items = shownItems
                switch layout {
                case .list: listBody(items)
                case .icons: gridBody(items)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(visual.color(.ground, scheme: scheme).ignoresSafeArea())
        // No drawn title at the root or in a folder (owner, 29 Nov 2026: no
        // screen titles on the phone). The folder's name is spoken, and the
        // path strip under the bar shows where it is.
        .phoneScreenName(Text(verbatim: route?.current.name ?? copy.title))
        // HDR1: at Drive's root, one header row, Google Drive's search pill
        // beside the "…". A folder keeps the system bar for its back button.
        // The "…" stays mounted on an empty Drive too, so its Settings
        // entrance is always there (review r1).
        .modifier(PhoneHeaderChrome(isRoot: route == nil, query: $query, prompt: copy.search,
                                    rootHeader: { header }, barItems: {
                                        ToolbarItemGroup(placement: .topBarTrailing) {
                                            headerMenu(inBar: true)
                                            newButton(inBar: true)
                                        }
                                    }))
        // RD-9: the upload queue, over the files in every folder.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            DriveUploadBanner(design: design, model: model) { flow.openUploads(model: model) }
        }
        .refreshable { await refresh() }
        .sensoryFeedback(.selection, trigger: storedLayout)
        .sensoryFeedback(.selection, trigger: destination)
        .onAppear {
            // Back from a folder, the folder on screen is again `+`'s target.
            syncCurrentFolder()
            // Settings › Drive reads the same key with its own Icons default;
            // storing the phone's List fallback once keeps both on one view.
            if UserDefaults.standard.string(forKey: DriveLayout.storageKey) == nil {
                storedLayout = DriveLayout.fallback.rawValue
            }
        }
        .task(id: parentID) {
            syncCurrentFolder()
            if route == nil { await model.start() }
            else {
                await model.load(parentID: parentID,
                                 driveID: route?.driveID ?? model.rootDriveID)
            }
        }
    }

    // MARK: List and Icons

    /// Google Drive's list: borderless rows on the app's ground, no
    /// separators, an icon, the name, one quiet line, and a "•••".
    private func listBody(_ items: [DriveItem]) -> some View {
        List {
            Group {
                if searching {
                    scopeLine.listRowInsets(textInsets)
                } else {
                    if route == nil {
                        scopeTabs.listRowInsets(EdgeInsets())
                    } else {
                        breadcrumbs.listRowInsets(textInsets)
                    }
                    utilityBar.listRowInsets(barInsets)
                    if hasStatusLines {
                        VStack(alignment: .leading, spacing: kit.space(.s1)) { statusLines }
                            .listRowInsets(textInsets)
                    }
                }
                if items.isEmpty { noMatches }
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            ForEach(groups(items)) { group in
                if group.label.isEmpty {
                    ForEach(group.items) { row($0) }
                } else {
                    Section {
                        ForEach(group.items) { row($0) }
                    } header: {
                        groupHeader(group)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .accessibilityIdentifier("drive.list")
    }

    /// Google Drive's grid: two columns, folders first as quiet pills, then
    /// each file as a card with its glyph on a plate and its name and "•••"
    /// under it.
    private func gridBody(_ items: [DriveItem]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if searching {
                    scopeLine
                        .padding(.horizontal, kit.space(.s4))
                        .padding(.vertical, kit.space(.s2))
                } else {
                    if route == nil {
                        scopeTabs
                    } else {
                        breadcrumbs.padding(.horizontal, kit.space(.s4))
                    }
                    utilityBar
                        .padding(.leading, kit.space(.s4))
                        .padding(.trailing, kit.space(.s2))
                    if hasStatusLines {
                        VStack(alignment: .leading, spacing: kit.space(.s1)) { statusLines }
                            .padding(.horizontal, kit.space(.s4))
                            .padding(.bottom, kit.space(.s2))
                    }
                }
                if items.isEmpty { noMatches }
                ForEach(groups(items)) { group in
                    gridGroup(group)
                        .padding(.horizontal, kit.space(.s4))
                        .padding(.top, kit.space(.s3))
                }
            }
            .padding(.bottom, kit.space(.s6))
        }
        .accessibilityIdentifier("drive.grid")
    }

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: kit.space(.s3), alignment: .top), count: 2)
    }

    /// One group's folders, then its files, each in the listing's order; the
    /// gallery's order (files only) is the list's.
    private func gridGroup(_ group: DriveGroup) -> some View {
        let folders = group.items.filter { $0.kind == .folder }
        let files = group.items.filter { $0.kind != .folder }
        return VStack(alignment: .leading, spacing: kit.space(.s3)) {
            if !group.label.isEmpty { groupHeader(group) }
            if !folders.isEmpty {
                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: kit.space(.s3)) {
                    ForEach(folders) { folderCard($0) }
                }
            }
            if !files.isEmpty {
                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: kit.space(.s3)) {
                    ForEach(files) { fileCard($0) }
                }
            }
        }
    }

    private var textInsets: EdgeInsets {
        EdgeInsets(top: 0, leading: kit.space(.s4), bottom: 0, trailing: kit.space(.s4))
    }

    private var barInsets: EdgeInsets {
        EdgeInsets(top: 0, leading: kit.space(.s4), bottom: 0, trailing: kit.space(.s2))
    }

    private func groupHeader(_ group: DriveGroup) -> some View {
        Text(verbatim: group.label)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(ink)
            .textCase(nil)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("drive.group." + group.id)
    }

    private var noMatches: some View {
        Text(copy.searchEmpty)
            .font(.subheadline)
            .foregroundStyle(soft)
            .frame(maxWidth: .infinity)
            .padding(.vertical, kit.space(.s6))
            .accessibilityIdentifier("drive.search.empty")
    }

    /// Desktop's scope bar, honestly: the phone searches the listing it has
    /// for this folder, never the whole Drive, so there is one scope and no
    /// "This Drive" choice. Whole-Drive search waits on a platform route.
    private var scopeLine: some View {
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            HStack(spacing: kit.space(.s1)) {
                Text(copy.searchScopeTitle)
                    .foregroundStyle(soft)
                Text(verbatim: route?.current.name ?? copy.driveName)
                    .fontWeight(.semibold)
                    .foregroundStyle(ink)
            }
            .font(.footnote)
            Text(copy.searchFolderOnly)
                .font(.caption)
                .foregroundStyle(muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("drive.search.scope")
    }

    // MARK: Header, tabs and the sort bar

    /// Drive's root header row (`PhoneRootHeader`): the full-width search
    /// pill, as Google Drive's "Search in Drive", and the "…".
    private var header: some View {
        PhoneRootHeader(design: design, query: $query, prompt: copy.search, label: copy.search,
                        identifier: "drive.search") {
            if let spaceSwitch {
                SpaceSwitchPersonFace(design: design, context: spaceSwitch, identifier: "drive.account")
            }
        } trailing: {
            headerMenu(inBar: false)
            newButton(inBar: false)
        }
    }

    // MARK: RD-9 +

    /// The folder on screen: the target of every `+` action.
    private var parentPath: [String] { route?.path.map(\.name) ?? [] }
    private var parentDriveID: String? { route?.driveID ?? model.rootDriveID }

    private func syncCurrentFolder() {
        model.setCurrentFolder(parentID: parentID, parentPath: parentPath, driveID: parentDriveID)
    }

    /// "+" last in the header (Search, then its options, then +); only
    /// while the Drive is ready and writable, so an old or read-only Drive
    /// shows none.
    @ViewBuilder private func newButton(inBar: Bool) -> some View {
        if model.canWrite {
            DriveNewButton(design: design, inBar: inBar) {
                flow.begin(parentID: parentID, parentPath: parentPath, driveID: parentDriveID,
                           folderName: route?.current.name, model: model)
            }
        }
    }

    /// The header's "…" holds only what is secondary: Refresh (while the
    /// Drive is connected) and Drive's own settings (desktop's
    /// `SETTINGS_ENTRANCES.driveGear`, Settings › Drive). The view, sort and
    /// Group By live in the sort bar over the files, as in Google Drive.
    private func headerMenu(inBar: Bool) -> some View {
        Menu {
            if model.connection == .ready {
                Section {
                    Button { Task { await refresh() } } label: {
                        Label {
                            Text(copy.refresh)
                        } icon: {
                            design.barIcon("Refresh")
                        }
                    }
                    .accessibilityIdentifier("drive.refresh")
                }
            }
            Section {
                Button { router.presentSettings(entrance: .drive) } label: {
                    Label {
                        // RD-1b: the screen's Preferences (locked copy), the
                        // gear's "Settings" staying global.
                        Text(RedesignCopy.text(.screenPreferences, design: design))
                    } icon: {
                        // RD-1 (owner, 12 Dec 2026): a screen's own settings
                        // wear the sliders; the gear is global Settings only.
                        design.barIcon(AtumGlyph.slidersHorizontal.rawValue)
                    }
                }
                .accessibilityIdentifier("drive.settings")
            }
        } label: {
            if inBar {
                (atum?.barIcon(.moreHorizontal) ?? Image("ph.dots-three"))
                    .accessibilityLabel(copy.more)
            } else {
                PhoneRootHeaderGlyph(design: design, glyph: .moreHorizontal)
                    .accessibilityLabel(copy.more)
            }
        }
        .modifier(DriveRootMenuGlass(design: design, enabled: !inBar))
        .accessibilityIdentifier("drive.viewOptions")
    }

    /// Google Drive's top tab strip, in Atum's ink: two equal tabs, the
    /// chosen one in ink with a short ink bar under it, the other soft, all
    /// over one hairline. Reflows cleanly at accessibility text sizes so long
    /// localized tab labels never truncate on a 390 pt iPhone.
    private var scopeTabs: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                ForEach([DriveDestination.all, .recents]) { place in
                    scopeTab(place, singleLine: true)
                }
            }
            VStack(spacing: 0) {
                ForEach([DriveDestination.all, .recents]) { place in
                    scopeTab(place, singleLine: false)
                }
            }
        }
        .background(alignment: .bottom) {
            Rectangle()
                .fill(kit.color(.line, scheme: scheme))
                .frame(height: 0.5)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("drive.destination")
    }

    private func scopeTab(_ place: DriveDestination, singleLine: Bool) -> some View {
        let active = destination == place
        return Button {
            withMotion(.quick) { destination = place }
        } label: {
            Text(place == .all ? copy.driveName : copy.recents)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(active ? ink : soft)
                .lineLimit(singleLine ? 1 : 2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: singleLine, vertical: true)
                .padding(.horizontal, kit.space(.s3))
                .padding(.vertical, kit.space(.s3))
                .overlay(alignment: .bottom) {
                    if active {
                        Capsule()
                            .fill(ink)
                            .frame(height: 3)
                            .matchedGeometryEffect(id: "drive.tab.indicator", in: tabIndicator)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// Google Drive's "Name ↑ … grid" bar: the sort's name opens the sort and
    /// Group By menu, the round arrow flips the order at once, and the
    /// button at the end switches List and Icons in one tap.
    private var utilityBar: some View {
        HStack(spacing: 0) {
            Menu {
                sortMenuContent
            } label: {
                Text(copy.sortLabel(sort.key))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("drive.sortMenu")
            Button {
                withMotion(.quick) { setSort(DriveSort(key: sort.key, ascending: !sort.ascending)) }
            } label: {
                Image(design.symbol(sort.ascending ? "ArrowUp" : "ArrowDown"))
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(ink)
                    .frame(width: 30, height: 30)
                    .background(kit.color(.fillSelected, scheme: scheme), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(copy.sortLabel(sort.key)))
            .accessibilityValue(Text(verbatim: sort.ascending ? "↑" : "↓"))
            .accessibilityIdentifier("drive.sortDirection")
            Spacer(minLength: kit.space(.s2))
            Button {
                withMotion(.quick) { storedLayout = layout.toggled.rawValue }
            } label: {
                Image(layout == .list ? DriveAsset.grid : DriveAsset.list)
                    .font(.title3)
                    .foregroundStyle(ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(layout == .list ? copy.gridView : copy.listView)
            .accessibilityIdentifier("drive.layoutToggle")
        }
    }

    /// The sort's three columns (the chosen one checked) and Group By.
    @ViewBuilder private var sortMenuContent: some View {
        Section {
            Picker(selection: sortKey) {
                ForEach(DriveSortKey.allCases, id: \.self) { key in
                    Text(copy.sortLabel(key)).tag(key)
                }
            } label: {
                Text(copy.sortLabel(sort.key))
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        Section {
            Picker(selection: $storedGroupBy) {
                ForEach(DriveGroupBy.allCases, id: \.self) { choice in
                    Text(copy.groupChoice(choice)).tag(choice.rawValue)
                }
            } label: {
                Text(copy.groupTitle)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("drive.group")
        }
    }

    /// A new column starts where Finder starts it (`DriveSort.next`); the
    /// chosen column keeps its order, which only the round arrow flips.
    private var sortKey: Binding<DriveSortKey> {
        Binding(get: { sort.key }, set: { key in
            if key != sort.key { setSort(sort.next(key)) }
        })
    }

    private func setSort(_ next: DriveSort) {
        if showsRecents { recentsSort = next } else { storedSort = next.storedValue }
    }

    // MARK: Opening

    /// A folder pushes; a picture or PDF opens the swipeable preview over the
    /// folder's others, in the order shown (grouped); anything else opens as
    /// before.
    private func activate(_ item: DriveItem) {
        if item.kind == .folder { openFolder(item) } else { open(item) }
    }

    private func openFolder(_ item: DriveItem) {
        guard let driveID = route?.driveID ?? model.rootDriveID else { return }
        router.drivePath.append(childRoute(item, driveID: driveID))
    }

    private func open(_ item: DriveItem) {
        if DriveGalleryPolicy.kind(item) != nil {
            // The order the screen draws: group by group, each sorted.
            model.openGallery(DriveGalleryPolicy.items(in: groups(shownItems)), startingAt: item)
        } else {
            Task { await model.open(item) }
        }
    }

    /// A row's or card's real actions: Open for everything; Share and Keep
    /// offline for files (the reader downloads files, never folders).
    @ViewBuilder private func itemActions(_ item: DriveItem) -> some View {
        Button { activate(item) } label: {
            Label(copy.open, image: visual.symbol(item.kind == .folder ? .folder : .eye))
        }
        .accessibilityIdentifier("drive.open." + item.id)
        if item.kind == .file {
            Button { Task { await model.share(item) } } label: {
                Label(copy.share, image: design.symbol("Share"))
            }
            .accessibilityIdentifier("drive.share." + item.id)
            Button {
                Task { await model.toggleKeepOffline(item) }
            } label: {
                Label(
                    model.keptItemIDs.contains(item.id) ? copy.removeOffline : copy.keepOffline,
                    image: visual.symbol(model.keptItemIDs.contains(item.id) ? .pinOff : .pin)
                )
            }
        }
    }

    /// The trailing "•••", or while a file downloads, its cancel.
    @ViewBuilder private func trailingControl(_ item: DriveItem) -> some View {
        if model.busyItemIDs.contains(item.id) {
            Button { model.cancelTransfer(itemID: item.id) } label: {
                Image(visual.symbol(.close))
                    .foregroundStyle(soft)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(copy.cancel)
        } else {
            Menu {
                Section(item.name) { itemActions(item) }
            } label: {
                (atum?.barIcon(.moreHorizontal) ?? Image("ph.dots-three"))
                    .foregroundStyle(soft)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(copy.more)
            .accessibilityIdentifier("drive.more." + item.id)
        }
    }

    private func row(_ item: DriveItem) -> some View {
        HStack(spacing: 0) {
            Button { activate(item) } label: {
                DriveFileRow(design: design, copy: copy, model: model, item: item)
            }
            .buttonStyle(.plain)
            .disabled(model.busyItemIDs.contains(item.id))
            trailingControl(item)
        }
        // The whole name, which the row may cut in the middle.
        .contextMenu { Section(item.name) { itemActions(item) } }
        .listRowInsets(EdgeInsets(top: 0, leading: kit.space(.s4), bottom: 0, trailing: kit.space(.s2)))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    private func folderCard(_ item: DriveItem) -> some View {
        Button { openFolder(item) } label: {
            DriveFolderCard(design: design, item: item)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) { trailingControl(item) }
        .contextMenu { Section(item.name) { itemActions(item) } }
    }

    private func fileCard(_ item: DriveItem) -> some View {
        Button { open(item) } label: {
            DriveFileCard(design: design, copy: copy, model: model, item: item)
        }
        .buttonStyle(.plain)
        .disabled(model.busyItemIDs.contains(item.id))
        .overlay(alignment: .bottomTrailing) { trailingControl(item) }
        .contextMenu { Section(item.name) { itemActions(item) } }
    }

    // MARK: Empty and status

    @ViewBuilder private var emptyState: some View {
        VStack(spacing: kit.space(.s4)) {
            switch DrivePresentationPolicy.emptyState(
                connection: model.connection,
                directory: presentation.condition
            ) {
            case .loading:
                AtomWait().frame(width: 28, height: 28)
                    .accessibilityLabel(copy.refreshing)
                Text(copy.refreshing)
            case .connect:
                Image(visual.symbol(.folder))
                    .font(.largeTitle).imageScale(.large)
                Text(copy.connectTitle).font(.headline)
                Text(copy.connectBody).font(.subheadline).multilineTextAlignment(.center)
                Button(copy.connect) { Task { await model.connect() } }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .disabled(model.connection == .connecting)
            case .signInAgain:
                stateMessage(copy.signInProblem, action: copy.signInAgain)
            case .provisioning:
                AtomWait().frame(width: 28, height: 28)
                    .accessibilityLabel(copy.provisioning)
                Text(copy.provisioning).multilineTextAlignment(.center)
            case .denied:
                stateMessage(copy.denied, action: copy.retry)
            case .offline:
                stateMessage(copy.offline, action: copy.retry)
            case .unavailable:
                stateMessage(copy.unavailable, action: copy.retry)
            case .empty:
                if route == nil {
                    // The Drive itself, still empty: what it is for.
                    Image(design.symbol("Folder"))
                        .font(.largeTitle.weight(.light)).imageScale(.large)
                        .foregroundStyle(muted)
                        .accessibilityHidden(true)
                    Text(copy.emptyRootTitle).font(.headline)
                    Text(model.canWrite ? copy.create(.emptyRootCreateBody) : copy.emptyRootBody)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(soft)
                } else {
                    Text(copy.empty).font(.headline)
                }
            }
        }
        .foregroundStyle(ink)
        .padding(kit.space(.s8))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("drive.empty")
    }

    @ViewBuilder private func stateMessage(_ message: String, action: String) -> some View {
        Text(message).font(.subheadline).multilineTextAlignment(.center)
        Button(action) { Task { await refresh() } }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
    }

    private var hasStatusLines: Bool {
        if statusMessage != nil || presentation.isTruncated { return true }
        if case .upToDate = DriveStatusLine.decide(connection: model.connection,
                                                   directory: presentation) { return true }
        return false
    }

    @ViewBuilder private var statusLines: some View {
        if statusMessage == nil,
           case let .upToDate(at) = DriveStatusLine.decide(connection: model.connection,
                                                            directory: presentation) {
            Label {
                Text(copy.upToDate(at: at)).font(.footnote)
            } icon: {
                Image(design.symbol("CheckCircle2")).font(.footnote)
            }
            .foregroundStyle(soft)
            .accessibilityIdentifier("drive.status")
        } else if let message = statusMessage {
            HStack(alignment: .firstTextBaseline, spacing: kit.space(.s2)) {
                Image(visual.symbol(.alertCircle))
                Text(message).font(.footnote)
                Spacer(minLength: kit.space(.s2))
                if model.connection == .disconnected
                    || model.connection == .reauthenticationRequired {
                    Button(model.connection == .reauthenticationRequired
                           ? copy.signInAgain : copy.connect) {
                        Task { await refresh() }
                    }
                    .font(.footnote.weight(.semibold))
                }
            }
            .foregroundStyle(soft)
        }
        if presentation.isTruncated { truncatedNote }
    }

    private var truncatedNote: some View {
        Text(copy.truncated)
            .font(.footnote)
            .foregroundStyle(soft)
    }

    private var statusMessage: String? {
        switch DrivePresentationPolicy.connectionCopy(
            connection: model.connection,
            hasItems: !presentation.items.isEmpty,
            directory: presentation.condition
        ) {
        case .none: nil
        case .refreshing: copy.refreshing
        case .provisioning: copy.provisioning
        case .denied: copy.denied
        case .signInAgain: copy.signInProblem
        case .offline: copy.offline
        case .unavailable: copy.unavailable
        case .stale: copy.stale
        }
    }

    /// In a folder, Google Drive's path in one quiet strip under the bar:
    /// Drive › … › this folder, the folder itself in ink, each step above it
    /// a tap back up. The native back and its long-press menu still work.
    private var breadcrumbs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: kit.space(.s1)) {
                Button(copy.title) { router.drivePath = NavigationPath() }
                    .foregroundStyle(soft)
                if let route {
                    ForEach(Array(route.path.enumerated()), id: \.offset) { index, crumb in
                        Image(visual.symbol(.chevronRight))
                            .font(.caption2)
                            .foregroundStyle(muted)
                            .accessibilityHidden(true)
                        if index == route.path.count - 1 {
                            Text(verbatim: crumb.name)
                                .fontWeight(.semibold)
                                .foregroundStyle(ink)
                        } else {
                            Button(crumb.name) { pop(to: index, route: route) }
                                .foregroundStyle(soft)
                        }
                    }
                }
            }
            .font(.subheadline)
            .buttonStyle(.plain)
            .lineLimit(1)
            .frame(minHeight: 44)
        }
        .defaultScrollAnchor(.trailing)
        .accessibilityIdentifier("drive.breadcrumbs")
    }

    private func childRoute(_ item: DriveItem, driveID: String) -> DriveFolderRoute {
        DriveFolderRoute(
            driveID: driveID,
            path: (route?.path ?? []) + [DriveBreadcrumb(itemID: item.id, name: item.name)]
        )
    }

    private func pop(to index: Int, route: DriveFolderRoute) {
        let routes = route.path.indices.map { offset in
            DriveFolderRoute(driveID: route.driveID,
                             path: Array(route.path.prefix(offset + 1)))
        }
        router.drivePath = NavigationPath(Array(routes.prefix(index + 1)))
    }

    private func refresh() async {
        if model.connection == .reauthenticationRequired {
            // Sign in again: repair the account, reconnect, and requeue the
            // uploads that stopped for sign-in (same account only).
            let renew = reauthenticate
            await model.reauthenticate(renewing: { await renew?() ?? false })
        } else if model.connection == .ready {
            await model.load(parentID: parentID,
                             driveID: route?.driveID ?? model.rootDriveID)
        } else {
            await model.connect()
        }
    }
}

/// One Google Drive list row in Atum's ink: the kind's glyph, the name on
/// one line, and one quiet line under it ("Modified 25 Apr · 2.4 MB"). No
/// card and no separator; the rhythm is the row's own height.
private struct DriveFileRow: View {
    let design: LiveDesign
    let copy: DriveCopy
    @Bindable var model: DriveFeatureModel
    let item: DriveItem

    private var kit: AtumKit { design.kit }
    private var visual: AtumVisualSystem { AtumVisualSystem(design: design) }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var detail: String? {
        DriveRowDetail.line(
            isFolder: item.kind == .folder,
            modifiedLabel: copy.modified,
            modified: item.modifiedAt.map {
                DriveTimeFormat.modified($0, now: Date(), locale: Locale(identifier: design.locale))
            },
            size: item.kind == .file
                ? ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file) : nil
        )
    }

    var body: some View {
        HStack(spacing: kit.space(.s3)) {
            Image(DriveKindFamily.of(item).glyph(design))
                .font(.title2.weight(item.kind == .folder ? .regular : .light))
                .foregroundStyle(visual.color(.soft, scheme: scheme))
                .frame(width: 40)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                Text(verbatim: item.name)
                    .font(.body)
                    .foregroundStyle(visual.color(.ink, scheme: scheme))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                let kept = model.keptItemIDs.contains(item.id)
                if detail != nil || kept {
                    HStack(spacing: kit.space(.s1)) {
                        if kept {
                            Image(visual.symbol(.pinFilled))
                                .accessibilityLabel(copy.keptOffline)
                        }
                        if let detail { Text(verbatim: detail) }
                    }
                    .font(.subheadline)
                    .foregroundStyle(visual.color(.soft, scheme: scheme))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }
            }
            Spacer(minLength: kit.space(.s2))
            if model.busyItemIDs.contains(item.id) {
                if let progress = model.transferProgress[item.id] {
                    ProgressView(value: progress)
                        .progressViewStyle(.circular)
                        .accessibilityLabel(Text(verbatim: item.name))
                        .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(Text(verbatim: item.name))
                }
            }
        }
        .padding(.vertical, kit.space(.s3))
        .frame(minHeight: 64)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("drive.item." + item.id)
    }
}

/// Google Drive's grid folder: a quiet pill with the folder glyph and the
/// name; the "•••" sits over its end (`DriveDirectoryView.folderCard`).
private struct DriveFolderCard: View {
    let design: LiveDesign
    let item: DriveItem

    private var kit: AtumKit { design.kit }
    private var visual: AtumVisualSystem { AtumVisualSystem(design: design) }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: kit.space(.s3)) {
            Image(DriveKindFamily.folder.glyph(design))
                .font(.title3)
                .foregroundStyle(visual.color(.soft, scheme: scheme))
                .accessibilityHidden(true)
            Text(verbatim: item.name)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(visual.color(.ink, scheme: scheme))
                .lineLimit(1)
                .truncationMode(.middle)
            // Room for the "•••" drawn over the pill's end.
            Spacer(minLength: 44)
        }
        .padding(.leading, kit.space(.s3))
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .background(visual.color(.cell, scheme: scheme),
                    in: RoundedRectangle(cornerRadius: kit.phoneRadius(.sm), style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: kit.phoneRadius(.sm), style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: item.name))
        .accessibilityIdentifier("drive.item." + item.id)
    }
}

/// Google Drive's grid file: the kind's glyph large on a quiet plate (the
/// reader lists no thumbnails, so none is faked), then the name with its
/// small glyph; the "•••" sits over the name row's end. Busy and kept-offline
/// marks sit on the plate's corner.
private struct DriveFileCard: View {
    let design: LiveDesign
    let copy: DriveCopy
    @Bindable var model: DriveFeatureModel
    let item: DriveItem

    private var kit: AtumKit { design.kit }
    private var visual: AtumVisualSystem { AtumVisualSystem(design: design) }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: kit.phoneRadius(.sm), style: .continuous)
        let glyph = DriveKindFamily.of(item).glyph(design)
        VStack(spacing: 0) {
            Image(glyph)
                .font(.largeTitle.weight(.light))
                .foregroundStyle(visual.color(.soft, scheme: scheme))
                .frame(maxWidth: .infinity)
                .frame(height: 112)
                .background(kit.color(.fillQuiet, scheme: scheme))
                .overlay(alignment: .topTrailing) { badge.padding(kit.space(.s2)) }
            HStack(spacing: kit.space(.s2)) {
                Image(glyph)
                    .font(.footnote)
                    .foregroundStyle(visual.color(.soft, scheme: scheme))
                Text(verbatim: item.name)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(visual.color(.ink, scheme: scheme))
                    .lineLimit(1)
                    .truncationMode(.middle)
                // Room for the "•••" drawn over the row's end.
                Spacer(minLength: 40)
            }
            .padding(.leading, kit.space(.s3))
            .frame(minHeight: 44)
        }
        .background(visual.color(.cell, scheme: scheme))
        .clipShape(shape)
        .overlay(shape.strokeBorder(visual.color(.frame, scheme: scheme), lineWidth: 0.5))
        .contentShape(shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: item.name))
        .accessibilityValue(model.keptItemIDs.contains(item.id) ? Text(copy.keptOffline) : Text(""))
        .accessibilityIdentifier("drive.item." + item.id)
    }

    @ViewBuilder private var badge: some View {
        if model.busyItemIDs.contains(item.id) {
            if let progress = model.transferProgress[item.id] {
                ProgressView(value: progress).progressViewStyle(.circular).controlSize(.small)
            } else {
                ProgressView().controlSize(.small)
            }
        } else if model.keptItemIDs.contains(item.id) {
            Image(visual.symbol(.pinFilled))
                .font(.caption2)
                .foregroundStyle(visual.color(.muted, scheme: scheme))
        }
    }
}

extension DriveFileFamily {
    /// The Phosphor alias for the desktop glyph of the same family
    /// (`file-glyph.tsx`: FileText, FileSpreadsheet, Presentation, FileImage,
    /// FileMusic, Movie, FileZip, File).
    var glyphAlias: String {
        switch self {
        case .folder: "Folder"
        case .document: "FileText"
        case .spreadsheet: "FileSpreadsheet"
        case .presentation: "FileTypePpt"
        case .image: "FileImage"
        case .audio: "FileMusic"
        case .video: "Movie"
        case .archive: "FileZip"
        case .other: "File"
        }
    }
}

private struct DriveQuickLook: UIViewControllerRepresentable {
    let url: URL
    let name: String

    func makeCoordinator() -> Coordinator { Coordinator(url: url, name: name) }

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return UINavigationController(rootViewController: controller)
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let item: Item
        init(url: URL, name: String) { item = Item(url: url, name: name) }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController,
                               previewItemAt index: Int) -> any QLPreviewItem { item }
    }

    final class Item: NSObject, QLPreviewItem {
        let url: URL
        let name: String
        init(url: URL, name: String) { self.url = url; self.name = name }
        var previewItemURL: URL? { url }
        var previewItemTitle: String? { name }
    }
}

private struct DriveActivityView: UIViewControllerRepresentable {
    let url: URL
    let name: String

    final class Coordinator {
        var staged: URL?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Shares the file under its own name, not the cache's key. The staged
    /// copy is removed when the sheet goes away, whatever its binding says.
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let staged = DriveShareFile.make(from: url, name: name)
        context.coordinator.staged = staged
        return UIActivityViewController(activityItems: [staged ?? url], applicationActivities: nil)
    }

    static func dismantleUIViewController(_ controller: UIActivityViewController,
                                          coordinator: Coordinator) {
        if let staged = coordinator.staged { DriveShareFile.discard(staged) }
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
