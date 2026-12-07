import AtumChat
import Combine
import SwiftUI
import UIKit

/// The signed-in shell: Personal chats, Drive, Store and Workplace remain
/// distinct destinations in the system tab bar; Account stays behind Home's
/// top-left avatar. Each root keeps its own navigation path on `Router` and
/// its own live view tree inside `TabView`, so changing tabs never rebuilds or
/// resets a different tab's navigation or view state.
struct RootTabs<HomeContent: View, DriveContent: View, StoreContent: View, TeamSpaceContent: View,
               AccountContent: View>: View {
    @Bindable var router: Router
    let design: LiveDesign
    let availability: PhoneTabAvailability
    let badges: PhoneTabBadges
    /// REL-B1: without the account's beta features there is no Team Space
    /// tab at all (`TeamSpaceBetaGate.hidden`); the bar has three tabs.
    let teamSpaceGate: TeamSpaceBetaGate
    private let home: () -> HomeContent
    private let drive: () -> DriveContent
    private let store: () -> StoreContent
    private let teamSpace: () -> TeamSpaceContent
    private let account: () -> AccountContent

    init(router: Router, design: LiveDesign,
         availability: PhoneTabAvailability = .none,
         badges: PhoneTabBadges = .none,
         teamSpaceGate: TeamSpaceBetaGate = .open,
         @ViewBuilder home: @escaping () -> HomeContent,
         @ViewBuilder drive: @escaping () -> DriveContent,
         @ViewBuilder store: @escaping () -> StoreContent,
         @ViewBuilder teamSpace: @escaping () -> TeamSpaceContent,
         @ViewBuilder account: @escaping () -> AccountContent) {
        self.router = router
        self.design = design
        self.availability = availability
        self.badges = badges
        self.teamSpaceGate = teamSpaceGate
        self.home = home
        self.drive = drive
        self.store = store
        self.teamSpace = teamSpace
        self.account = account
    }

    var body: some View {
        // The system tab bar (P1, UX polish audit issue 1). Every root keeps
        // its own live `NavigationStack`, so a tab switch no longer destroys
        // another tab's scroll position, search text or `@State`. A chat
        // destination hides the bar with `.toolbarVisibility(.hidden, for:
        // .tabBar)`, which UIKit animates as part of the push and the pop
        // (interactive swipe-back included). The bar sits behind the
        // keyboard, and content scrolls beneath its Liquid Glass.
        TabView(selection: selection) {
            tab(.home) { NavigationStack(path: $router.homePath) { home() } }
            tab(.drive) { NavigationStack(path: $router.drivePath) { drive() } }
            tab(.store) { NavigationStack(path: $router.storePath) { store() } }
            if !teamSpaceGate.isHidden {
                tab(.teamSpace) { NavigationStack(path: $router.teamSpacePath) { teamSpace() } }
            }
        }
        .atumDesign(design)
        // Settings › Team Space hands the company sheet off only once this
        // sheet has finished dismissing (both present from this root).
        .atumSheet(isPresented: accountPresentation, onDismiss: { router.accountSheetDismissed() }) {
            NavigationStack {
                // The sheet is Settings; Account is its first destination, as
                // on the desktop (2026-10-25 reorg).
                // FlowPhone2 › Settings: a trailing glass check (Done), not a
                // leading X. No drawn "Settings" title (owner, 29 Nov 2026).
                account()
                    .phoneScreenName(design.text("desktop.atum.settings.title"))
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button { router.dismissAccount() } label: {
                                AtumVisualSystem(design: design).barIcon(.check)
                            }
                            .accessibilityLabel(design.text("desktop.common.close"))
                            .accessibilityIdentifier("account.close")
                        }
                    }
            }
            .atumDesign(design)
        }
    }

    private var accountPresentation: Binding<Bool> {
        Binding(get: { router.isAccountPresented },
                set: { if !$0 { router.dismissAccount() } })
    }

    /// The bar writes through `Router.select(tab:)`, never `selectedTab`
    /// directly, so a user's tab choice still cancels an in-flight room open
    /// (`onUserSelectedTab`) and a re-tap of the selected tab still pops it
    /// or, on Home's root, scrolls the roster to its top. Programmatic routing
    /// (notifications, `open(roomId:)`) changes `selectedTab` and the bar
    /// follows through the getter.
    private var selection: Binding<Router.Tab> {
        Binding(get: { router.selectedTab }, set: { router.select(tab: $0) })
    }

    /// One icon-only system tab. The Kit's Phosphor glyphs stay the images
    /// (Light at rest, Fill when selected) and the exported title stays the
    /// accessibility label and the large-content-viewer title, as before.
    /// The system draws the selection (the tint is the app's ink) and the
    /// Liquid Glass. Only a mention earns a mark (gap spec §2), drawn by the
    /// system badge with the same "99+" cap as a Home row. An unavailable tab
    /// is never dimmed (STYLE: no silent gates); it opens its coming-soon
    /// destination and says so in its value. A Team Space tab hidden by the
    /// beta gate (REL-B1) is not drawn at all.
    private func tab<Content: View>(_ kind: Router.Tab,
                                    @ViewBuilder content: () -> Content) -> some TabContent<Router.Tab> {
        let title = PhoneTabCopy.title(for: kind, design: design)
        let atum = AtumVisualSystem(design: design)
        let selected = router.selectedTab == kind
        let destination = content()
            // The bar's bottom scroll edge is the system default (soft), so
            // rows fade under the Liquid Glass as in any iOS 26 system app.
            // The roster audit treats rows in that pocket as under the scroll
            // edge (`auditIgnoringScrollEdges`). Views that set their own
            // edge, such as the transcript, keep it.
            .background(TabBarItemIdentifiers(identifiers: barOrder.map { "phone.tab." + $0.identifier }))
        return Tab(value: kind) {
            destination
        } label: {
            // No title text in the bar: FlowPhone2's phone shell is four icon
            // tabs. A `.fill` custom symbol must not be picked up by the bar's
            // automatic fill variant, so variants are pinned off.
            tabIcon(atum.symbol(glyph(for: kind, selected: selected)))
                .environment(\.symbolVariants, .none)
        }
        .badge(badgeText(for: kind))
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: isAvailable(kind) ? badgeDescription(for: kind)
            : design.text("desktop.atum.discover.comingSoon")))
        .accessibilityIdentifier("phone.tab." + kind.identifier)
    }

    /// The tab glyph at the Kit's `icon.xl` (24 pt), the size the pre-P1 bar
    /// drew. The system bar draws a bare custom symbol at its own default
    /// (about 17 pt) and ignores `.font`, and `.imageScale(.large)` blanks it.
    /// A symbol image that already carries a point size keeps it, and stays a
    /// vector template symbol, so the system selection tint and dark mode
    /// still apply and the large-content viewer can still scale it
    /// (docs/ports/tabbar-icon-size.md).
    /// The Phosphor symbols are Regular-M only, so `.light` matches the old
    /// bar's font without changing the stroke.
    private func tabIcon(_ name: String) -> Image {
        let size = CGFloat(design.kit.tokens.icon["xl"] ?? 24)
        guard let image = UIImage(named: name)?
            .applyingSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: size, weight: .light)) else {
            return Image(name)
        }
        return Image(uiImage: image)
    }

    /// The bar's left-to-right order as drawn: Team Space only when the beta
    /// gate shows it.
    private var barOrder: [Router.Tab] { Router.Tab.barOrder(showingTeamSpace: !teamSpaceGate.isHidden) }

    private func badgeText(for tab: Router.Tab) -> Text? {
        guard case let .mention(count) = badge(for: tab) else { return nil }
        return Text(verbatim: Badge.pillText(count))
    }

    private func badge(for tab: Router.Tab) -> Badge {
        tab == .teamSpace ? teamSpaceGate.tabBadge(badges.teamSpace) : .none
    }

    /// The mark in words, with its numbers, from the exported copy
    /// (`CompanyCopy.tabMarkDescription`).
    private func badgeDescription(for tab: Router.Tab) -> String {
        CompanyCopy(design: design).tabMarkDescription(badge(for: tab))
    }

    /// The Kit's Phosphor chat-circle, folder-simple, compass and briefcase:
    /// Light at rest, Fill for the selected tab (STYLE §8).
    private func glyph(for tab: Router.Tab, selected: Bool) -> AtumGlyph {
        switch tab {
        case .home: selected ? .messageCircleFilled : .messageCircle
        case .drive: selected ? .folderFilled : .folder
        case .store: selected ? .compassFilled : .compass
        case .teamSpace: selected ? .briefcaseFilled : .briefcase
        }
    }

    private func isAvailable(_ tab: Router.Tab) -> Bool {
        switch tab {
        case .home, .store: true
        case .drive: availability.state(for: .drive) == .available
        case .teamSpace: availability.state(for: .teamSpace) == .available
        }
    }
}

/// The simple one-line placeholder an unavailable destination opens. It is a
/// real tab destination, never a dead tap; the tab itself is never dimmed.
struct PhoneComingSoonView: View {
    let design: LiveDesign
    let tab: PhoneTab

    @Environment(\.atum) private var atum
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 12) {
            if let atum {
                // Kit state: one light glyph in ink-4, one line.
                Image(atum.symbol(tab == .drive ? .folder : .briefcase))
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(atum.kitColor(.ink4, scheme: scheme))
                Text(design.text("desktop.atum.discover.comingSoon"))
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if let atum {
                atum.color(.ground, scheme: scheme).ignoresSafeArea()
            }
        }
        // No drawn title (owner, 29 Nov 2026), and the bar holds nothing
        // here, so it is hidden and its height goes to the page. The selected
        // tab still says where VoiceOver is.
        .phoneScreenName(Text(verbatim: PhoneTabCopy.title(for: tab, design: design)))
        .toolbarVisibility(.hidden, for: .navigationBar)
        .accessibilityIdentifier("phone.comingSoon." + tab.rawValue)
    }
}

/// Tab titles come only from the committed design export.
@MainActor
enum PhoneTabCopy {
    static func title(for tab: Router.Tab, design: LiveDesign) -> String {
        switch tab {
        case .home: design.text("desktop.atum.roster.title")
        case .drive: design.text("src.matrix.drive-copy.matrixDriveCopy.title")
        case .store: design.text("src.matrix.mobile-device-copy.mobileDeviceCopy.uiStore")
        case .teamSpace: teamTitle(design)
        }
    }

    /// "Team space" (`teamSpaceTitle`). The board's short "Team" has no exported
    /// key yet (gap F12); "Nơi làm việc" is the retired Workplace name.
    private static func teamTitle(_ design: LiveDesign) -> String {
        design.text("src.matrix.mobile-device-copy.mobileDeviceCopy.teamSpaceTitle")
    }

    static func title(for tab: PhoneTab, design: LiveDesign) -> String {
        switch tab {
        case .chats: design.text("desktop.atum.roster.title")
        case .drive: design.text("src.matrix.drive-copy.matrixDriveCopy.title")
        case .teamSpace: teamTitle(design)
        }
    }
}

/// Pins the `phone.tab.*` accessibility identifiers on the UIKit tab bar
/// items. `TabContent.accessibilityIdentifier` reaches the bar's buttons, but
/// iOS 26 rebuilds those buttons (for example once content scrolls beneath
/// the glass) and the rebuilt ones carried the label and value without the
/// identifier. The item's own identifier survives a rebuild. Any loaded tab
/// can pin all four, so tabs that were never opened are identified too.
private struct TabBarItemIdentifiers: UIViewControllerRepresentable {
    let identifiers: [String]

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.identifiers = identifiers
        // After SwiftUI has applied this pass's tab item changes.
        DispatchQueue.main.async { controller.apply() }
    }

    final class Controller: UIViewController {
        var identifiers: [String] = []

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            apply()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            apply()
        }

        func apply() {
            guard let items = tabBarController?.tabBar.items, items.count == identifiers.count else { return }
            for (item, identifier) in zip(items, identifiers) where item.accessibilityIdentifier != identifier {
                item.accessibilityIdentifier = identifier
            }
        }
    }
}

extension Router.Tab {
    /// The bar's left-to-right order, as declared in `RootTabs.body`. Without
    /// beta features Team Space is not in the bar (REL-B1).
    static func barOrder(showingTeamSpace: Bool) -> [Router.Tab] {
        showingTeamSpace ? [.home, .drive, .store, .teamSpace] : [.home, .drive, .store]
    }

    fileprivate var identifier: String {
        switch self {
        case .home: PhoneTab.chats.rawValue
        case .drive: PhoneTab.drive.rawValue
        case .store: "store"
        case .teamSpace: PhoneTab.teamSpace.rawValue
        }
    }
}

// MARK: - No visible screen titles

/// Owner, 29 Nov 2026: "no i don't want the screen titles on any screen on
/// mobile; just takes up valuable space". Every phone screen names itself
/// through this one modifier instead of a drawn title:
/// - the name stays the screen's `navigationTitle`, which VoiceOver, the
///   back button's history menu and the app switcher read;
/// - the bar does not draw it (`toolbar(removing: .title)`), and the bar is
///   the compact inline bar, never the large title. Back, Close, Done and the
///   screen's own bar buttons are unchanged.
/// A chat's face and name in its bar are the conversation's identity, not a
/// screen title, and are drawn as before (`ChatScreen`).
extension View {
    func phoneScreenName<S: StringProtocol>(_ name: S) -> some View {
        navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(removing: .title)
    }

    func phoneScreenName(_ name: Text) -> some View {
        navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(removing: .title)
    }
}

// MARK: - One root header row (HDR1)

/// Owner, 1 Dec 2026 (TestFlight r17a): Discover and Drive should fit their
/// search and buttons "together on one row", as Chats does. Home set the
/// pattern (`HomeScreen.header`): no navigation bar at a root, one row with
/// the Kit search field (`HomeSearchField`) and the root's own 44 pt glass
/// controls beside it, mounted with `safeAreaBar(edge: .top)` so content
/// scrolls beneath it under the system soft scroll edge (`atumDesign`). The
/// row never draws an opaque band (the ledge the owner reported); its only
/// surface is the translucent ground veil (`PhoneRootHeaderSurface`, through
/// `phoneRootHeaderInsets`), invisible at rest. While the field has focus or a
/// query, Cancel replaces the root's controls, as on Home.
struct PhoneRootHeader<Leading: View, Trailing: View>: View {
    let design: LiveDesign
    @Binding var query: String
    let prompt: String
    /// The field's spoken name.
    let label: String
    /// The field's accessibility identifier; Clear and Cancel extend it.
    let identifier: String
    /// What Return does before editing ends (Team Space: company message
    /// search); nil only ends editing.
    var submit: (() -> Void)?
    /// Whether this row lays its own `PhoneRootHeaderSurface` veil; false when
    /// an outer multi-row sticky header (Team Space's row + page tabs) applies
    /// one shared veil around the whole `safeAreaBar`.
    var surface = true
    /// Before the field, like Home's account face (Team Space's company
    /// switcher); hidden while searching, as Home hides the face.
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    /// The field's focus lives here, in the bar's own view tree; no caller
    /// reads or sets it from outside.
    @FocusState private var focused: Bool
    /// UIKit's own word on whether the field is being edited. Inside a root
    /// `safeAreaBar` a tap gives the field the keyboard but no SwiftUI focus
    /// state turned true, owned by the screen (r19 hosted, run 46717868773)
    /// or by this header (run 46764152270): Team Space kept its switcher and
    /// menus with no Cancel until text was typed. The text input's begin and
    /// end editing notifications are the reliable signal.
    @State private var editing = false
    /// The field's frame in the window, to tell its notifications from any
    /// other text input's (a sheet's, a pushed screen's).
    @State private var fieldFrame = CGRect.null
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var searching: Bool { focused || editing || !query.isEmpty }

    init(design: LiveDesign, query: Binding<String>, prompt: String, label: String, identifier: String,
         submit: (() -> Void)? = nil, surface: Bool = true,
         @ViewBuilder leading: @escaping () -> Leading, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.design = design
        _query = query
        self.prompt = prompt
        self.label = label
        self.identifier = identifier
        self.submit = submit
        self.surface = surface
        self.leading = leading
        self.trailing = trailing
    }

    var body: some View {
        // The field is one stable child of the row in every state; only the
        // controls beside it change (Home: rebuilding it on focus dropped
        // the keyboard).
        HStack(spacing: 10) { // design-lint: allow: Home header's control gap, moved unchanged
            if !searching {
                leading()
            }
            HomeSearchField(query: $query, prompt: prompt, label: label, focused: $focused,
                            identifier: identifier, submit: submit)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { fieldFrame = $0 }
            if searching {
                Button(design.text("src.matrix.chat-copy.copies.cancel")) {
                    query = ""
                    focused = false
                    editing = false
                    // Inside the root `safeAreaBar` the focus binding alone
                    // left the field first responder: the keyboard stayed
                    // up, and the next tap ("…") handed focus back, swapping
                    // the menu out for Cancel (r18 shard 3, Drive capture).
                    Self.endEditing()
                }
                .buttonStyle(.plain)
                .font(.body)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .frame(minHeight: 44)
                .accessibilityIdentifier(identifier + ".cancel")
            } else {
                trailing()
            }
        }
        .phoneRootHeaderInsets(atum.kit, surface: surface)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("phone.rootHeader")
        .motion(.quick, value: searching)
        .onReceive(TextInputEditing.changes) { change in
            guard ownsField(change.input) else { return }
            editing = change.began
        }
    }

    /// The field's own input: it carries the field's identifier, or sits
    /// where the field is drawn.
    private func ownsField(_ input: UIView) -> Bool {
        if input.accessibilityIdentifier == identifier { return true }
        guard !fieldFrame.isNull, let window = input.window else { return false }
        let frame = input.convert(input.bounds, to: window)
        let mid = CGPoint(x: frame.midX, y: frame.midY)
        return fieldFrame.insetBy(dx: -8, dy: -8).contains(mid)
    }

    /// Ends editing in the root header's field: the keyboard goes down and
    /// the field gives up first responder, as the focus binding intends.
    @MainActor static func endEditing() {
        HomeSearchField.endEditing()
    }
}

extension PhoneRootHeader where Leading == EmptyView {
    /// A root header with nothing before the field (Discover, Drive).
    init(design: LiveDesign, query: Binding<String>, prompt: String, label: String, identifier: String,
         submit: (() -> Void)? = nil, surface: Bool = true,
         @ViewBuilder trailing: @escaping () -> Trailing) {
        self.init(design: design, query: query, prompt: prompt, label: label, identifier: identifier,
                  submit: submit, surface: surface, leading: { EmptyView() }, trailing: trailing)
    }
}

/// Begin and end editing of any text input in the app (UITextView backs the
/// search field's vertical axis, UITextField the rest). Not in
/// `PhoneRootHeader`, which is generic and cannot hold a static.
@MainActor enum TextInputEditing {
    struct Change {
        let input: UIView
        let began: Bool
    }

    static let changes: AnyPublisher<Change, Never> = {
        let center = NotificationCenter.default
        func publisher(_ name: Notification.Name, began: Bool) -> AnyPublisher<Change, Never> {
            center.publisher(for: name)
                .compactMap { ($0.object as? UIView).map { Change(input: $0, began: began) } }
                .eraseToAnyPublisher()
        }
        return Publishers.MergeMany([
            publisher(UITextView.textDidBeginEditingNotification, began: true),
            publisher(UITextField.textDidBeginEditingNotification, began: true),
            publisher(UITextView.textDidEndEditingNotification, began: false),
            publisher(UITextField.textDidEndEditingNotification, began: false),
        ]).eraseToAnyPublisher()
    }()
}

/// A root header's own control on Home's 44 pt glass: plain, ink, and on
/// `LiveGlass` (opaque under Reduce Transparency). Drive's "…" and Team
/// Space's menus.
struct PhoneRootHeaderGlass: ViewModifier {
    let design: LiveDesign
    var radius: Double = 22
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .buttonStyle(.plain)
            .foregroundStyle(AtumVisualSystem(design: design).color(.ink, scheme: scheme))
            .modifier(LiveGlass(design: design, radius: radius))
    }
}

/// HDR1's header rule in one place. A tab's root draws `PhoneRootHeader`
/// in a top `safeAreaBar` and hides the navigation bar; the header row brings
/// its own glass veil (`PhoneRootHeaderSurface`). The same screen
/// pushed (a Drive folder, Settings › Store) keeps the system bar and its
/// back button, so the swipe back stays native; its controls are bar items
/// and the search asks for the bar's principal slot, on the back button's
/// row. Where the system declines that placement it falls back to its own
/// default search placement, never to no search.
struct PhoneHeaderChrome<RootHeader: View, BarItems: ToolbarContent>: ViewModifier {
    let isRoot: Bool
    @Binding var query: String
    let prompt: String
    @ViewBuilder let rootHeader: () -> RootHeader
    @ToolbarContentBuilder let barItems: () -> BarItems

    @ViewBuilder func body(content: Content) -> some View {
        if isRoot {
            content
                .toolbar(.hidden, for: .navigationBar)
                .safeAreaBar(edge: .top, spacing: 0) { rootHeader() }
        } else {
            content
                .toolbar { barItems() }
                .searchable(text: $query, placement: .toolbarPrincipal, prompt: Text(verbatim: prompt))
        }
    }
}

/// A root header's 44 pt glass circle around one glyph (Home's plus and
/// funnel): the Kit glyph at a text style, held to the circle.
struct PhoneRootHeaderGlyph: View {
    let design: LiveDesign
    let glyph: AtumGlyph

    var body: some View {
        Image(AtumVisualSystem(design: design).symbol(glyph))
            .font(.title3.weight(.light))
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }
}

extension View {
    /// Home's header insets, shared by every root header row, and the row's
    /// glass veil (`phoneRootHeaderSurface`). Every root header calls this
    /// one modifier (Home, `PhoneRootHeader` for Discover, Drive and Team
    /// Space, and Team Space's Board row), so the veil reaches each of them
    /// without a change at the call sites.
    @ViewBuilder
    func phoneRootHeaderInsets(_ kit: AtumKit, surface: Bool = true) -> some View {
        let inset = padding(.horizontal, kit.space(.s4))
            .padding(.top, 2) // design-lint: allow: Home header's top inset, moved unchanged
            .padding(.bottom, kit.space(.s2))
        if surface {
            inset.phoneRootHeaderSurface()
        } else {
            inset
        }
    }

    /// UI-HEADERS-GLASS: the root header's veil (`PhoneRootHeaderSurface`).
    /// Applied once per header row; `phoneRootHeaderInsets` already does.
    func phoneRootHeaderSurface() -> some View {
        modifier(PhoneRootHeaderSurface())
    }
}

// MARK: - The root header's glass veil (UI-HEADERS-GLASS)

/// Owner, 7 Dec 2026: the sticky header wants "some visual separation" from
/// the screen beneath it, "liquid glass friendly", without the "weird ledge"
/// HDR1/HDR2 removed (a divider over a flat opaque band: iOS 26's hard scroll
/// edge, `docs/plans/hdr2-ledge-inventory.md`).
///
/// The veil is the page's own ground, drawn behind the header row and up
/// through the status bar, translucent, and fading out a little below the row
/// on a smoothstep curve. Three properties keep it from ever becoming the
/// ledge:
/// - **Invisible at rest.** It is the screen's ground colour over the screen's
///   ground, so a list resting at its top shows no band, line or tint. It
///   appears only as content scrolls beneath it, where it lays a calm frosted
///   field under the floating glass controls: rows fade into it instead of
///   colliding with the search capsule and the 44 pt glass circles.
/// - **No edge.** No hairline and no stop: the body eases into a tail whose
///   slope starts flat, so there is no straight cut anywhere. It deepens the
///   system soft scroll edge (`atumSoftScrollEdges`, which still blurs the
///   content) rather than replacing it.
/// - **Never in the way.** It does not take touches or VoiceOver focus, and
///   its tail (16 pt) stays inside the audit's top scroll edge pocket (24 pt,
///   `isUnderTopScrollEdge`).
///
/// Light and dark follow the ground role. Under Reduce Transparency or
/// Increased Contrast (as `LiveGlass`) the body is the solid ground, with the
/// same soft fade below it, so content stops cleanly under the header without
/// showing through and without a boxed edge. Dynamic Type grows the row, and
/// the veil follows the row's height.
struct PhoneRootHeaderSurface: ViewModifier {
    @Environment(\.atum) private var atum
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    /// The ground's opacity at the top of the screen and at the row's bottom.
    /// Translucent so scrolled content ghosts through the glass; solid when
    /// transparency is reduced.
    private var opacity: (top: Double, bottom: Double) {
        reduceTransparency || contrast == .increased ? (1, 1) : (0.92, 0.72)
    }

    func body(content: Content) -> some View {
        content.background(alignment: .top) {
            if let atum {
                veil(ground: atum.color(.ground, scheme: scheme), tail: atum.kit.space(.s4))
            }
        }
    }

    private func veil(ground: Color, tail: CGFloat) -> some View {
        let (top, bottom) = opacity
        // 1 − smoothstep(t) at t = 0, ¼, ½, ¾, 1: a flat start that matches
        // the body's gentle slope, so the hand-off draws no line.
        let fade: [(Double, CGFloat)] = [(1, 0), (0.844, 0.25), (0.5, 0.5), (0.156, 0.75), (0, 1)]
        return VStack(spacing: 0) {
            LinearGradient(colors: [ground.opacity(top), ground.opacity(bottom)],
                           startPoint: .top, endPoint: .bottom)
            LinearGradient(stops: fade.map { Gradient.Stop(color: ground.opacity(bottom * $0.0), location: $0.1) },
                           startPoint: .top, endPoint: .bottom)
                .frame(height: tail)
        }
        // The tail hangs below the row; the body reaches up through the
        // status bar (and the sides, in landscape).
        .padding(.bottom, -tail)
        .ignoresSafeArea(.container, edges: [.top, .horizontal])
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
