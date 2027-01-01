import AtumChat
import AtumNativeAPI
import Combine
import SwiftUI
import UIKit

/// The signed-in shell: Personal chats, Drive, Store and Workplace remain
/// distinct destinations in the system tab bar; Account stays behind Home's
/// top-left avatar. Each root keeps its own navigation path on `Router` and
/// its own live view tree inside `TabView`, so changing tabs never rebuilds or
/// resets a different tab's navigation or view state.
struct RootTabs<HomeContent: View, DriveContent: View, StoreContent: View, TeamSpaceContent: View,
               WorkContent: View, AccountContent: View>: View {
    @Bindable var router: Router
    let design: LiveDesign
    let availability: PhoneTabAvailability
    let badges: PhoneTabBadges
    /// REL-B1: without the account's beta features there is no Team Space
    /// tab at all (`TeamSpaceBetaGate.hidden`); the bar has three tabs.
    let teamSpaceGate: TeamSpaceBetaGate
    /// Slice C (REQ-W5A-NAV-HERO): the voice capture hero in the bar. `nil`
    /// draws no hero and leaves the bar exactly as before; a closure adds one
    /// action slot (`RootTabSlot.voiceCapture`) that is never selected.
    let onVoiceCapture: (() -> Void)?
    /// RD-2 (`RedesignGate`, `.labelledBar`): the redesigned bar, which
    /// never minimises. Every bar is icon-only (owner,
    /// REQ-MOBILE-WORK-GRAFT-NAV-01, 20 Dec 2026: no names under the icons);
    /// the names stay the spoken labels and Large Content Viewer titles.
    let redesignedBar: Bool
    /// RD-3 (`RedesignGate`, `.floatingMark`): the hero becomes the bar's
    /// prominent tab, a detached circle alone on the trailing edge, where the
    /// running OS draws that role (`VoiceMarkRole`). False, or an OS without
    /// it, keeps today's hero. Tap, refusal, label and artwork are the hero's.
    let floatingMark: Bool
    /// RD-3/RD-4 (D7): the mark's waiting count and needs-action dot, and its
    /// ring only for the upload attempt being measured. Never processing.
    let markBadge: CaptureMarkBadge
    /// RD-3: the personal destinations the mark's hold offers; nil (or one
    /// destination) adds no hold.
    let voiceMarkDestinations: VoiceMarkDestinations?
    /// RD-4 (`RedesignGate`, `.statusAccessory`): the bar's bottom accessory,
    /// drawn only while a provider has something to say.
    let accessoryProviders: [any RootAccessoryProvider]
    let openAccessory: (RootAccessoryItem.Route) -> Void
    /// RD-7 (`RedesignGate`, `.work`, personal space only): whether the Work
    /// tab may appear once the legacy Team Space tab is absent. Defaults to
    /// `false` so existing callers and non-Work builds stay unchanged.
    let showsWorkTab: Bool
    /// REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: the open company's pages
    /// (`CompanySpaceTabs.ids`), drawn as the bar's tabs in a company space.
    /// Chats and Board are always there; Work and Marketplace only while the
    /// company has them. Ignored outside a company space.
    let companyPages: [CompanySpaceTab]
    /// Slice T: the open company's theme; its accent marks the bar's
    /// selection in a company space only. Nil keeps the app's ink.
    let companyTheme: CompanyWorkspaceThemeTokens?
    /// REQ-T3-MOBILE-LITERAL-GRAFT-01 P1-D2: the native T3 graft has pushed a
    /// screen or raised the keyboard (`WorkGraftController.hidesTabBar`). Feeds
    /// the iOS 26.2 fallback as the chat stacks' paths do.
    let workHidesTabBar: Bool
    private let home: () -> HomeContent
    private let drive: () -> DriveContent
    private let store: () -> StoreContent
    private let teamSpace: () -> TeamSpaceContent
    private let work: () -> WorkContent
    private let account: () -> AccountContent
    /// One hero tap fires once even if both the UIKit refusal and the
    /// SwiftUI binding see it.
    @State private var voiceHeroTap = VoiceHeroTap()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale

    init(router: Router, design: LiveDesign,
         availability: PhoneTabAvailability = .none,
         badges: PhoneTabBadges = .none,
         teamSpaceGate: TeamSpaceBetaGate = .open,
         onVoiceCapture: (() -> Void)? = nil,
         redesignedBar: Bool = false,
         floatingMark: Bool = false,
         markBadge: CaptureMarkBadge = .none,
         voiceMarkDestinations: VoiceMarkDestinations? = nil,
         accessoryProviders: [any RootAccessoryProvider] = [],
         openAccessory: @escaping (RootAccessoryItem.Route) -> Void = { _ in },
         showsWorkTab: Bool = false,
         companyPages: [CompanySpaceTab] = CompanySpaceTabs.ids(marketplaceAvailable: false),
         companyTheme: CompanyWorkspaceThemeTokens? = nil,
         workHidesTabBar: Bool = false,
         @ViewBuilder home: @escaping () -> HomeContent,
         @ViewBuilder drive: @escaping () -> DriveContent,
         @ViewBuilder store: @escaping () -> StoreContent,
         @ViewBuilder teamSpace: @escaping () -> TeamSpaceContent,
         @ViewBuilder work: @escaping () -> WorkContent,
         @ViewBuilder account: @escaping () -> AccountContent) {
        self.router = router
        self.design = design
        self.availability = availability
        self.badges = badges
        self.teamSpaceGate = teamSpaceGate
        self.onVoiceCapture = onVoiceCapture
        self.redesignedBar = redesignedBar
        self.floatingMark = floatingMark
        self.markBadge = markBadge
        self.voiceMarkDestinations = voiceMarkDestinations
        self.accessoryProviders = accessoryProviders
        self.openAccessory = openAccessory
        self.showsWorkTab = showsWorkTab
        self.companyPages = companyPages
        self.companyTheme = companyTheme
        self.workHidesTabBar = workHidesTabBar
        self.home = home
        self.drive = drive
        self.store = store
        self.teamSpace = teamSpace
        self.work = work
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
        //
        // The tabs are declared statically in `slots` order (matching
        // `RootTabSlot.slotOrder`), rather than through `ForEach`, so iOS 26
        // preserves each tab's `NavigationStack` identity and tab-bar
        // visibility across tab switches.
        //
        // RD-3: with a mark role the hero is declared last instead, so the
        // system draws it as the detached trailing circle.
        //
        // REQ-MOBILE-WORK-GRAFT-NAV-01 (owner, 20 Dec 2026): Work sits right
        // after Chats, as on the desktop, in both spaces: Personal is
        // Chats · Work · Drive · Discover, a company space Chats · Work ·
        // Board · Marketplace. The legacy Team Space bar keeps its order.
        let centresHero = drawsVoiceHero && markRole == nil
        TabView(selection: selection) {
            tab(.home) {
                if companyScope {
                    NavigationStack(path: $router.teamSpacePath) { companyPage(.chat) }
                        .tint(neutralTint)
                } else {
                    NavigationStack(path: $router.homePath) { home() }
                }
            }
            // Personal Work and company Work never show together (one is
            // personal-only, the other company-only), so they share one
            // branch; it also keeps the builder within its ten children.
            if drawsWorkTab {
                tab(.work) { NavigationStack(path: $router.workPath) { work() } }
                if centresHero {
                    voiceHeroTab()
                }
            } else if drawsCompanyPage(.work) {
                // REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: a company space's own pages
                // are the bar's tabs, each on its own stack, instead of a strip
                // under the header. Work and Marketplace only while the company
                // has them (`companyPages`).
                tab(.companyWork) {
                    NavigationStack(path: $router.companyWorkPath) { companyPage(.work) }
                        .tint(neutralTint)
                }
            }
            // RD-5 (A1): a company space has no Drive or Discover of its own
            // on the phone yet, so the personal ones are not drawn there.
            if !companyScope {
                tab(.drive) { NavigationStack(path: $router.drivePath) { drive() } }
            }
            if showsTeamSpaceTab, centresHero {
                voiceHeroTab()
            }
            if !companyScope {
                tab(.store) { NavigationStack(path: $router.storePath) { store() } }
            }
            if drawsCompanyPage(.board) {
                tab(.companyBoard) {
                    NavigationStack(path: $router.companyBoardPath) { companyPage(.board) }
                        .tint(neutralTint)
                }
            }
            if drawsCompanyPage(.marketplace) {
                tab(.companyMarketplace) {
                    NavigationStack(path: $router.companyMarketplacePath) { companyPage(.marketplace) }
                        .tint(neutralTint)
                }
            }
            if showsTeamSpaceTab {
                tab(.teamSpace) { NavigationStack(path: $router.teamSpacePath) { teamSpace() } }
            } else if !drawsWorkTab, centresHero {
                // Three destinations have no centre: the hero closes the bar.
                voiceHeroTab()
            }
            if drawsVoiceHero, let markRole {
                voiceMarkTab(role: markRole)
            }
        }
        // RD-2/RD-3 (plan A5): the redesigned bar never minimises, set
        // explicitly rather than left to the system default. Today's bar is
        // unchanged.
        .tabBarMinimizeBehavior(redesignedBar || markRole != nil ? .never : .automatic)
        // Slice T: a themed company's accent marks the bar's selection in its
        // own space only. Each company tab's content gets the app's neutral
        // ink back (`neutralTint`); its Team Space root re-applies the accent
        // itself (`companyWorkspaceTheme`). Personal keeps the app's tint.
        .tint(companyAccent ?? neutralTint)
        .modifier(RootAccessoryMount(design: design, providers: accessoryProviders,
                                     isSuppressed: activeTabHidesBar, open: openAccessory))
        .atumDesign(design)
        // RD-3: the mark's hold (and VoiceOver's "Choose destination") opens
        // the destination list. Router owns it so it is personal-only (A10)
        // and goes away on a space switch or an account reset.
        .atumSheet(isPresented: destinationChooserPresentation) {
            if let voiceMarkDestinations {
                VoiceMarkDestinationSheet(design: design, model: voiceMarkDestinations)
                    .atumDesign(design)
            }
        }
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

    /// Up only while Router says so, in Personal, with a real choice to make.
    private var destinationChooserPresentation: Binding<Bool> {
        Binding(get: {
                    router.isVoiceMarkChooserPresented && router.spaceScope == .personal
                        && voiceMarkDestinations?.offersChoice == true
                },
                set: { if !$0 { router.dismissVoiceMarkChooser() } })
    }

    /// The hold's and VoiceOver's way into the chooser.
    private func chooseVoiceDestination() {
        guard voiceMarkDestinations?.offersChoice == true else { return }
        router.presentVoiceMarkChooser()
    }

    /// The bar writes through `Router.select(tab:)`, never `selectedTab`
    /// directly, so a user's tab choice still cancels an in-flight room open
    /// (`onUserSelectedTab`) and a re-tap of the selected tab still pops it
    /// or, on Home's root, scrolls the roster to its top. Programmatic routing
    /// (notifications, `open(roomId:)`) changes `selectedTab` and the bar
    /// follows through the getter.
    ///
    /// The hero slot is never selected: the getter only ever returns a
    /// destination, and a write of `.voiceCapture` (the fallback if the
    /// UIKit refusal in `TabBarItemIdentifiers` was not installed) runs the
    /// action without touching `Router`, so no stack pops, Home does not
    /// scroll and an in-flight room open is not cancelled.
    private var selection: Binding<RootTabSlot> {
        Binding(get: { .destination(drawnSelection) },
                set: { RootTabSelection.select($0, router: router, voiceCapture: fireVoiceCapture) })
    }

    /// Whether the legacy separate Team Space tab is mounted in the bar.
    /// When RD-5 space switching is enabled, company chats mount inside the
    /// `.home` tab under `router.spaceScope == .company(id:)`.
    private var showsTeamSpaceTab: Bool {
        !teamSpaceGate.isHidden && !router.spaceSwitchEnabled
    }

    /// RD-5: the shell shows a company space (Chats re-scoped to it).
    private var companyScope: Bool {
        router.spaceSwitchEnabled && router.spaceScope.isCompany
    }

    /// REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: one company page's tab content, the
    /// shell's Team Space host told which page it draws (no strip under its
    /// header). Each tab mounts its own host, so each keeps its own state.
    private func companyPage(_ page: CompanySpaceTab) -> some View {
        teamSpace().environment(\.teamSpacePinnedPage, page)
    }

    /// A company page's tab is drawn in a company space while the company has
    /// that page (the same rule as `Router.Tab.barOrder`).
    private func drawsCompanyPage(_ page: CompanySpaceTab) -> Bool {
        companyScope && companyPages.contains(page)
    }

    /// The app's neutral tint (the shell root's ink), handed back to the
    /// company tabs' content under the bar's company accent.
    private var neutralTint: Color { design.color("ink", scheme: scheme) }

    /// Slice T: the company accent for the bar, only in a company space.
    private var companyAccent: Color? {
        guard companyScope, let companyTheme else { return nil }
        return companyTheme.palette(scheme).accent.color
    }

    /// RD-7 / REQ-SPACE-WORK-SPLIT-01: Work appears strictly in personal space
    /// when gated on and never alongside the legacy Team Space tab (A3).
    private var drawsWorkTab: Bool {
        showsWorkTab && !showsTeamSpaceTab && !companyScope && router.spaceScope == .personal
    }

    /// Ordered bar slots: the destinations, plus the hero when the shell has
    /// a capture action.
    private var slots: [RootTabSlot] {
        RootTabSlot.slotOrder(showingTeamSpace: showsTeamSpaceTab, showingVoiceHero: drawsVoiceHero,
                              placement: markPlacement, showingPersonalTabs: !companyScope,
                              showingWork: drawsWorkTab, companyPages: companyPages)
    }

    /// RD-3: where the hero sits. Trailing only when the gate is on and the
    /// OS draws the prominent role; otherwise today's slot.
    private var markPlacement: VoiceMarkPlacement {
        VoiceMarkPlacement(floatingMark: floatingMark, prominentRole: VoiceMarkRole.prominent != nil)
    }

    /// The role the trailing mark is declared with; nil keeps today's hero.
    private var markRole: TabRole? {
        markPlacement == .trailing ? VoiceMarkRole.prominent : nil
    }

    /// The selected destination as drawn: a company page this bar does not
    /// draw (in the moment before `Router.reconcileCompanyPages` runs) shows
    /// Chats, never a selection without a tab.
    private var drawnSelection: Router.Tab {
        let tab = router.selectedTab
        guard tab.companyPage != nil, !slots.contains(.destination(tab)) else { return tab }
        return .home
    }

    /// A10: the bar draws the voice hero (or mark) only with a capture
    /// action and never in a company space, whatever the host passes.
    private var drawsVoiceHero: Bool {
        onVoiceCapture != nil && !companyScope
    }

    private func fireVoiceCapture() {
        guard !companyScope else { return }
        voiceHeroTap.fire(onVoiceCapture)
    }

    /// Whether the currently selected tab has a pushed chat route that must
    /// hide the root tab bar (and voice hero).
    private var activeTabHidesBar: Bool {
        switch router.selectedTab {
        case .home: (router.spaceSwitchEnabled && router.spaceScope.isCompany) ? !router.teamSpacePath.isEmpty : !router.homePath.isEmpty
        case .teamSpace: !router.teamSpacePath.isEmpty
        case .work: workHidesTabBar
        case .drive, .store: false
        // Company rooms open on Chats; these stacks push no chat.
        case .companyBoard, .companyWork, .companyMarketplace: false
        }
    }

    /// What `TabBarItemIdentifiers` pins, refuses and syncs, from `slots`.
    private var barBridge: TabBarItemIdentifiers {
        let slots = slots
        return TabBarItemIdentifiers(
            inputs: .init(identifiers: slots.map { "phone.tab." + $0.identifier },
                          voiceHeroIndex: slots.firstIndex(of: .voiceCapture),
                          hidesTabBar: activeTabHidesBar,
                          selectedTab: router.selectedTab,
                          voiceHeroChoiceName: voiceMarkDestinations?.offersChoice == true
                              ? RedesignCopy.text(.voiceMarkChooseDestinationAction, design: design) : nil,
                          voiceHeroIsProminent: markRole != nil),
            onVoiceHero: fireVoiceCapture,
            onVoiceHeroChoice: chooseVoiceDestination)
    }

    /// The hero (plan Part 2): a plain system tab, so the bar stays wholly
    /// system-drawn (Liquid Glass, press lens, Reduce Transparency, Increased
    /// Contrast, Large Content Viewer, and leaving with the bar on a chat
    /// push and swipe-back). Its content is never shown: UIKit refuses the
    /// selection and the binding guard never selects it. It has no badge.
    private func voiceHeroTab() -> some TabContent<RootTabSlot> {
        Tab(value: RootTabSlot.voiceCapture) {
            voiceHeroContent()
        } label: {
            voiceHeroIcon()
        }
        .badge(markBadgeText)
        .accessibilityLabel(Text(verbatim: CaptureCopy(design: design).title))
        .accessibilityValue(Text(verbatim: markSpokenValue))
        .accessibilityHint(Text(verbatim: markSpokenHint))
        .accessibilityIdentifier("phone.tab." + RootTabSlot.voiceCapture.identifier)
    }

    /// RD-3 (plan A4, spike S1b on iOS 27): the same hero as the bar's
    /// prominent tab, declared last. The system draws it as a detached 62 pt
    /// circle after the capsule (mirrored in right-to-left) and takes it away
    /// with the bar on a chat push, a cancelled swipe-back included. The
    /// refusal, the one-tap guard, the spoken name (not "Search"), the pinned
    /// identifier, the button trait and the medallion are today's. The hold
    /// (`VoiceMarkHold`, a UIKit long press on the bar) opens the destination
    /// list; `TabContent.contextMenu` never fires on an iPhone bottom bar.
    private func voiceMarkTab(role: TabRole) -> some TabContent<RootTabSlot> {
        Tab(value: RootTabSlot.voiceCapture, role: role) {
            voiceHeroContent()
        } label: {
            voiceHeroIcon()
        }
        .badge(markBadgeText)
        .accessibilityLabel(Text(verbatim: CaptureCopy(design: design).title))
        .accessibilityValue(Text(verbatim: markSpokenValue))
        .accessibilityHint(Text(verbatim: markSpokenHint))
        .accessibilityIdentifier("phone.tab." + RootTabSlot.voiceCapture.identifier)
    }

    /// D7: the system badge carries the waiting count only; held recordings
    /// are a dot in the artwork, never counted as waiting.
    private var markBadgeText: Text? {
        markBadge.waiting > 0 ? Text(verbatim: Badge.pillText(markBadge.waiting)) : nil
    }

    /// The mark's spoken value: what waits and what needs the person.
    private var markSpokenValue: String {
        let copy = CaptureCopy(design: design)
        var parts: [String] = []
        if markBadge.waiting > 0 { parts.append(copy.statusWaiting(markBadge.waiting)) }
        if markBadge.needsAction > 0 { parts.append(copy.statusNeedsAction(markBadge.needsAction)) }
        return parts.joined(separator: ", ")
    }

    private var markSpokenHint: String {
        RedesignCopy.text(voiceMarkDestinations?.offersChoice == true ? .voiceMarkHint : .voiceMarkHintSingle,
                          design: design)
    }

    /// The hero's content is never shown (the selection is refused); it only
    /// carries the bar bridge.
    private func voiceHeroContent() -> some View {
        Color.clear
            .background(barBridge)
            .accessibilityHidden(true)
    }

    /// The hero's face (REQ-HERO-ATUM-MARK-GLASS-01): the real Atum Eclipse
    /// mark in an obsidian glass medallion (`AtumBrandTile.heroMedallion`),
    /// not a microphone on a flat disc. VoiceOver still says what it does
    /// (`CaptureCopy.title`). It is `icon.xl` × 1.5 (36 pt), half again the
    /// 24 pt destination glyphs, so it reads as the bar's one action. It is
    /// pre-drawn with original rendering so the bar never tints it, once per
    /// scheme and cut (Reduce Transparency and Increased Contrast both get the
    /// flat, opaque one; `AtumBrandTile.cachedHeroMedallion`). The bar around it
    /// stays system-drawn: Liquid Glass, the press lens, the Large Content
    /// Viewer and hiding on a chat push all come from UIKit, as before.
    private func voiceHeroIcon() -> Image {
        let side = CGFloat(design.kit.tokens.icon["xl"] ?? 24) * 1.5
        if let medallion = AtumBrandTile.cachedHeroMedallion(
            side: side, dark: scheme == .dark,
            solid: reduceTransparency || contrast == .increased, scale: displayScale) {
            let atum = AtumVisualSystem(design: design)
            let art = VoiceMarkArtwork.image(base: medallion, fraction: markBadge.uploadFraction,
                                             needsAction: markBadge.needsAction > 0,
                                             ring: UIColor(atum.kitColor(.ink, scheme: scheme)),
                                             dot: UIColor(atum.kitColor(.danger, scheme: scheme)),
                                             ground: UIColor(atum.kitColor(.ground, scheme: scheme)))
            return Image(uiImage: art).renderingMode(.original)
        }
        return tabIcon(design.symbol("Mic")).renderingMode(.template)
    }

    /// One system tab, icon-only (FlowPhone2's phone shell; owner,
    /// REQ-MOBILE-WORK-GRAFT-NAV-01: no names under the icons). The Kit's
    /// Phosphor glyphs are the images (Light at rest, Fill when selected) and
    /// the exported title stays the accessibility label and the
    /// large-content-viewer title, as before.
    /// The system draws the selection (the tint is the app's ink) and the
    /// Liquid Glass. Only a mention earns a mark (gap spec §2), drawn by the
    /// system badge with the same "99+" cap as a Home row. An unavailable tab
    /// is never dimmed (STYLE: no silent gates); it opens its coming-soon
    /// destination and says so in its value. A Team Space tab hidden by the
    /// beta gate (REL-B1) is not drawn at all.
    private func tab<Content: View>(_ kind: Router.Tab,
                                    @ViewBuilder content: () -> Content) -> some TabContent<RootTabSlot> {
        let title = PhoneTabCopy.title(for: kind, design: design)
        let atum = AtumVisualSystem(design: design)
        let selected = router.selectedTab == kind
        let destination = content()
            // The bar's bottom scroll edge is the system default (soft), so
            // rows fade under the Liquid Glass as in any iOS 26 system app.
            // The roster audit treats rows in that pocket as under the scroll
            // edge (`auditIgnoringScrollEdges`). Views that set their own
            // edge, such as the transcript, keep it.
            .background(barBridge)
        return Tab(value: RootTabSlot.destination(kind)) {
            destination
        } label: {
            // No title text under the icon. A `.fill` custom symbol must not
            // be picked up by the bar's automatic fill variant, so variants
            // are pinned off.
            tabIcon(symbolName(for: kind, selected: selected, atum: atum))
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
    /// bar's font without changing the stroke. `RootTabIcons` configures each
    /// one once.
    private func tabIcon(_ name: String) -> Image {
        let size = CGFloat(design.kit.tokens.icon["xl"] ?? 24)
        guard let image = RootTabIcons.image(named: name, pointSize: size) else {
            return Image(name)
        }
        return Image(uiImage: image)
    }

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

    /// The bar image's asset name: the tab's Kit glyph, else the company
    /// page's curated Phosphor symbol (it has no Fill cut; the system tint
    /// marks the selection).
    private func symbolName(for tab: Router.Tab, selected: Bool, atum: AtumVisualSystem) -> String {
        if let glyph = RootTabGlyph.glyph(for: tab, selected: selected) { return atum.symbol(glyph) }
        return CompanyPageGlyph.asset(for: tab.companyPage ?? .board, design: design)
    }

    private func isAvailable(_ tab: Router.Tab) -> Bool {
        switch tab {
        case .home, .store, .work, .companyBoard, .companyWork, .companyMarketplace: true
        case .drive: availability.state(for: .drive) == .available
        case .teamSpace: availability.state(for: .teamSpace) == .available
        }
    }
}

extension RootTabs where WorkContent == EmptyView {
    /// Preserves the five-closure call site for hosts that do not mount the
    /// personal Work tab.
    init(router: Router, design: LiveDesign,
         availability: PhoneTabAvailability = .none,
         badges: PhoneTabBadges = .none,
         teamSpaceGate: TeamSpaceBetaGate = .open,
         onVoiceCapture: (() -> Void)? = nil,
         redesignedBar: Bool = false,
         floatingMark: Bool = false,
         markBadge: CaptureMarkBadge = .none,
         voiceMarkDestinations: VoiceMarkDestinations? = nil,
         accessoryProviders: [any RootAccessoryProvider] = [],
         openAccessory: @escaping (RootAccessoryItem.Route) -> Void = { _ in },
         @ViewBuilder home: @escaping () -> HomeContent,
         @ViewBuilder drive: @escaping () -> DriveContent,
         @ViewBuilder store: @escaping () -> StoreContent,
         @ViewBuilder teamSpace: @escaping () -> TeamSpaceContent,
         @ViewBuilder account: @escaping () -> AccountContent) {
        self.init(router: router, design: design, availability: availability, badges: badges,
                  teamSpaceGate: teamSpaceGate, onVoiceCapture: onVoiceCapture, redesignedBar: redesignedBar,
                  floatingMark: floatingMark, markBadge: markBadge, voiceMarkDestinations: voiceMarkDestinations,
                  accessoryProviders: accessoryProviders, openAccessory: openAccessory, showsWorkTab: false,
                  home: home, drive: drive, store: store, teamSpace: teamSpace,
                  work: { EmptyView() }, account: account)
    }
}

#if DEBUG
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
#endif

/// Tab titles come only from the committed design export.
@MainActor
enum PhoneTabCopy {
    static func title(for tab: Router.Tab, design: LiveDesign) -> String {
        switch tab {
        case .home: design.text("desktop.atum.roster.title")
        case .drive: design.text("src.matrix.drive-copy.matrixDriveCopy.title")
        case .store: design.text("src.matrix.mobile-device-copy.mobileDeviceCopy.uiStore")
        case .teamSpace: teamTitle(design)
        case .work: design.text(MobileWorkPresentation.PinnedKey.work.rawValue)
        // REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: the company pages keep the names
        // their strip used (`TeamSpaceCopy.page`); Chats stays Chats.
        case .companyBoard: TeamSpaceCopy(design: design).page(.board)
        case .companyWork: TeamSpaceCopy(design: design).page(.work)
        case .companyMarketplace: TeamSpaceCopy(design: design).page(.marketplace)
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

/// The bar's destination glyphs, one source for `RootTabs` and its tests.
enum RootTabGlyph {
    /// The Kit's Phosphor chat-circle, folder-simple, compass, laptop and
    /// briefcase: Light at rest, Fill for the selected tab (STYLE §8). Work,
    /// personal and company, is the laptop, as on the desktop
    /// (REQ-MOBILE-WORK-GRAFT-NAV-01); the legacy Team Space tab keeps the
    /// briefcase. Nil for the company Board and Marketplace tabs, which use
    /// curated Phosphor Light names (`CompanyPageGlyph`).
    static func glyph(for tab: Router.Tab, selected: Bool) -> AtumGlyph? {
        switch tab {
        case .home: selected ? .messageCircleFilled : .messageCircle
        case .drive: selected ? .folderFilled : .folder
        case .store: selected ? .compassFilled : .compass
        case .work, .companyWork: selected ? .laptopFilled : .laptop
        case .teamSpace: selected ? .briefcaseFilled : .briefcase
        case .companyBoard, .companyMarketplace: nil
        }
    }
}

/// REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: the company Board and Marketplace tabs'
/// glyphs. The Kit export has no alias for either, so they are curated
/// Phosphor Light names bundled in `Assets.xcassets/Phosphor` (the same set
/// `AppPanelGlyph` reads): columns for the board's lanes, storefront for the
/// company Store. A missing asset falls back to the briefcase.
@MainActor
enum CompanyPageGlyph {
    static func name(for page: CompanySpaceTab) -> String? {
        switch page {
        case .board: "columns"
        case .marketplace: "storefront"
        case .chat, .work: nil
        }
    }

    static func asset(for page: CompanySpaceTab, design: LiveDesign) -> String {
        if let name = name(for: page), PhosphorSymbols.curatedNames.contains(name) {
            return "ph." + name
        }
        return design.symbol(AtumGlyph.briefcase.rawValue)
    }
}

/// The bar's symbol images (S2a), configured once per name and point size.
/// `RootTabs.body` used to build four new `UIImage`s on every shell pass, and
/// a new image makes UIKit update its bar item; the same instance does not.
@MainActor
enum RootTabIcons {
    private struct Key: Hashable {
        let name: String
        let pointSize: CGFloat
    }

    private static var images: [Key: UIImage] = [:]

    /// `nil` when the asset is missing; a miss is not remembered.
    static func image(named name: String, pointSize: CGFloat,
                      load: (String) -> UIImage? = { UIImage(named: $0) }) -> UIImage? {
        let key = Key(name: name, pointSize: pointSize)
        if let cached = images[key] { return cached }
        let image = load(name)?
            .applyingSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: pointSize, weight: .light))
        images[key] = image
        return image
    }
}

/// Pins the `phone.tab.*` accessibility identifiers on the UIKit tab bar
/// items. `TabContent.accessibilityIdentifier` reaches the bar's buttons, but
/// iOS 26 rebuilds those buttons (for example once content scrolls beneath
/// the glass) and the rebuilt ones carried the label and value without the
/// identifier. The item's own identifier survives a rebuild. Any loaded tab
/// can pin every slot, so tabs that were never opened are identified too.
///
/// With a voice hero it also makes that slot an action, never a selection
/// (Slice C, Astra P1 #5): it wraps the `UITabBarController`'s delegate in
/// `VoiceHeroTabBarDelegate`, which answers "no" to selecting the hero's
/// index and runs the capture instead. Refusing in `shouldSelect` is UIKit's
/// own way to make a tab item act as a button: the bar never highlights the
/// hero, never shows its empty content and never re-selects the current tab
/// (no pop, no scroll to top). Every other delegate call is forwarded to the
/// delegate SwiftUI installed. Without a hero nothing is wrapped.
///
/// S2a: the bridge works only when something changed. A shell pass or a
/// layout pass runs `apply()` only when `Inputs` differ or the bar itself is
/// not as `apply()` last left it (`Signature`); otherwise it costs a few reads.
struct TabBarItemIdentifiers: UIViewControllerRepresentable {
    struct Inputs: Equatable {
        var identifiers: [String] = []
        var voiceHeroIndex: Int?
        var hidesTabBar = false
        /// A tab switch swaps the bar's glyphs and hands the visibility sync
        /// to the bridge inside the newly selected tab.
        var selectedTab: Router.Tab = .home
        /// RD-3: the spoken name of the mark's "choose destination" custom
        /// action; nil offers none (one destination, or no hold).
        var voiceHeroChoiceName: String?
        /// RD-3 (Sol R2 P1 #2): true when the mark is drawn as the detached
        /// prominent trailing tab, which can sit outside `UITabBar`'s subtree.
        var voiceHeroIsProminent: Bool = false
    }

    let inputs: Inputs
    var onVoiceHero: @MainActor () -> Void = {}
    var onVoiceHeroChoice: @MainActor () -> Void = {}

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        // The action is this pass's closure, so it is always handed on; that
        // costs two stores and no bar work.
        controller.onVoiceHero = onVoiceHero
        controller.onVoiceHeroChoice = onVoiceHeroChoice
        controller.refreshVoiceHeroAction()
        controller.refreshVoiceHeroHold()
        let changed = controller.receive(inputs)
        guard changed || controller.needsApply else { return }
        // After SwiftUI has applied this pass's tab item changes.
        DispatchQueue.main.async { controller.apply() }
    }

    final class Controller: UIViewController {
        private(set) var inputs: Inputs?
        var onVoiceHero: @MainActor () -> Void = {}
        var onVoiceHeroChoice: @MainActor () -> Void = {}
        private var applied: Signature?

        /// The bar's own state that `apply()` settles. New items, another
        /// delegate or a bar shown again make it differ.
        private struct Signature: Equatable {
            let inputs: Inputs?
            let items: [ObjectIdentifier]
            let delegate: ObjectIdentifier?
            let inSelectedTab: Bool
            let barHidden: Bool
            let heroTraits: UInt64?
        }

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
            if needsApply { apply() }
        }

        /// The bar is not as `apply()` last left it. False outside a bar.
        var needsApply: Bool {
            guard let tabBarController else { return false }
            return signature(of: tabBarController) != applied
        }

        /// Stores `next`; true when it differs from the last pass, so the
        /// caller schedules `apply()`.
        func receive(_ next: Inputs) -> Bool {
            guard next != inputs else { return false }
            inputs = next
            return true
        }

        /// Keeps an installed hero proxy calling the current action.
        func refreshVoiceHeroAction() {
            (tabBarController?.delegate as? VoiceHeroTabBarDelegate)?.action = onVoiceHero
        }

        /// Keeps an installed hold calling the current chooser.
        func refreshVoiceHeroHold() {
            guard let tabBarController else { return }
            VoiceMarkHold.installed(on: tabBarController)?.choose = onVoiceHeroChoice
        }

        func apply() {
            guard let tabBarController, let inputs else { return }
            defer { applied = signature(of: tabBarController) }
            let identifiers = inputs.identifiers
            VoiceHeroTabBarDelegate.install(on: tabBarController, slotCount: identifiers.count,
                                            heroIndex: inputs.voiceHeroIndex, action: onVoiceHero)
            // RD-3: hold the mark to choose where the recording goes. Only
            // while there is a choice (the chooser's spoken name is set).
            VoiceMarkHold.install(on: tabBarController,
                                  heroIndex: inputs.voiceHeroChoiceName == nil ? nil : inputs.voiceHeroIndex,
                                  slotCount: identifiers.count,
                                  heroIdentifier: inputs.voiceHeroIndex.flatMap {
                                      identifiers.indices.contains($0) ? identifiers[$0] : nil
                                  },
                                  isProminent: inputs.voiceHeroIsProminent,
                                  choose: onVoiceHeroChoice)
            if isInSelectedTab(of: tabBarController) {
                TabBarVisibilityFallback.sync(on: tabBarController, hidesTabBar: inputs.hidesTabBar)
            }
            guard let items = tabBarController.tabBar.items, items.count == identifiers.count else { return }
            for (index, (item, identifier)) in zip(items, identifiers).enumerated() {
                if item.accessibilityIdentifier != identifier {
                    item.accessibilityIdentifier = identifier
                }
                // The hero is a button that is never a selected tab.
                // `TabContent` has no traits modifier, so the item carries
                // them; the bar may still count it as a tab ("3 of 5"),
                // which the plan accepts (Part 2.4).
                if index == inputs.voiceHeroIndex {
                    let desired = item.accessibilityTraits.union(.button).subtracting(.selected)
                    if item.accessibilityTraits != desired {
                        item.accessibilityTraits = desired
                    }
                    // RD-3: VoiceOver's way to the hold's destination list.
                    let names = item.accessibilityCustomActions?.map(\.name) ?? []
                    let wanted = inputs.voiceHeroChoiceName.map { [$0] } ?? []
                    if names != wanted {
                        item.accessibilityCustomActions = inputs.voiceHeroChoiceName.map { name in
                            [UIAccessibilityCustomAction(name: name) { [weak self] _ in
                                MainActor.assumeIsolated { self?.onVoiceHeroChoice() }
                                return true
                            }]
                        }
                    }
                }
            }
        }

        private func signature(of tabBarController: UITabBarController) -> Signature {
            let items = tabBarController.tabBar.items ?? []
            let hero = inputs?.voiceHeroIndex.flatMap { items.indices.contains($0) ? items[$0] : nil }
            return Signature(inputs: inputs,
                             items: items.map { ObjectIdentifier($0) },
                             delegate: tabBarController.delegate.map { ObjectIdentifier($0 as AnyObject) },
                             inSelectedTab: isInSelectedTab(of: tabBarController),
                             barHidden: TabBarVisibilityFallback.isHidden(tabBarController),
                             heroTraits: hero?.accessibilityTraits.rawValue)
        }

        private func isInSelectedTab(of tabBarController: UITabBarController) -> Bool {
            guard let selected = tabBarController.selectedViewController else { return false }
            var current: UIViewController? = self
            while let controller = current {
                if controller === selected { return true }
                current = controller.parent
            }
            return false
        }
    }
}

/// iOS 26.2 fallback for pushed chats whose `.toolbarVisibility(.hidden, for: .tabBar)`
/// stops hiding the root bar after a tab switch (`Home -> Team Space -> Home -> chat`).
/// Only intervenes when the bar is still visible on a pushed chat, and only unhides when
/// this fallback hid it, so independent hidden states (such as Home search) stay intact.
@MainActor
private enum TabBarVisibilityFallback {
    private static var key: UInt8 = 0

    static func isHidden(_ controller: UITabBarController) -> Bool {
        controller.isTabBarHidden || controller.tabBar.isHidden || controller.tabBar.alpha < 0.01
    }

    static func sync(on controller: UITabBarController, hidesTabBar: Bool) {
        let forced = (objc_getAssociatedObject(controller, &key) as? NSNumber)?.boolValue ?? false
        if hidesTabBar {
            guard !isHidden(controller) else { return }
            objc_setAssociatedObject(controller, &key, NSNumber(value: true), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            controller.setTabBarHidden(true, animated: false)
        } else if forced {
            objc_setAssociatedObject(controller, &key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            controller.setTabBarHidden(false, animated: false)
        }
    }
}

/// The hero's refusal (see `TabBarItemIdentifiers`). It sits in front of
/// the delegate SwiftUI gave the `UITabBarController`, forwards everything
/// it does not answer, and is retained by that controller (the delegate
/// property is weak). Both the iOS 18 `UITab` question and the classic
/// view-controller question are answered, since the system may ask either;
/// `VoiceHeroTap` keeps one tap to one capture if it asks both.
@MainActor
private final class VoiceHeroTabBarDelegate: NSObject, UITabBarControllerDelegate {
    private static var key: UInt8 = 0

    /// Read by the Objective-C forwarding hooks, which UIKit only calls on
    /// the main thread.
    nonisolated(unsafe) weak var original: UITabBarControllerDelegate?
    var slotCount = 0
    var heroIndex: Int?
    var action: @MainActor () -> Void = {}
    /// RD-3: a hold on the mark began; the selection UIKit may still report
    /// when the finger lifts is not a tap and records nothing.
    var holdSuppressesTap = false

    static func install(on controller: UITabBarController, slotCount: Int, heroIndex: Int?,
                        action: @escaping @MainActor () -> Void) {
        let current = controller.delegate as? VoiceHeroTabBarDelegate
        guard let heroIndex else {
            // No hero: hand the delegate back untouched.
            if let current {
                controller.delegate = current.original
                objc_setAssociatedObject(controller, &key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            }
            return
        }
        let proxy = current ?? VoiceHeroTabBarDelegate()
        proxy.slotCount = slotCount
        proxy.heroIndex = heroIndex
        proxy.action = action
        guard current == nil else { return }
        proxy.original = controller.delegate
        objc_setAssociatedObject(controller, &key, proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        controller.delegate = proxy
    }

    private func isHero(_ index: Int?, of count: Int) -> Bool {
        guard let index, let heroIndex, count == slotCount else { return false }
        return index == heroIndex
    }

    func tabBarController(_ tabBarController: UITabBarController,
                          shouldSelect viewController: UIViewController) -> Bool {
        let controllers = tabBarController.viewControllers ?? []
        if isHero(controllers.firstIndex(of: viewController), of: controllers.count) {
            let holding = VoiceMarkHold.installed(on: tabBarController)?.isHolding == true
            if !holdSuppressesTap, !holding { action() }
            return false
        }
        return original?.tabBarController?(tabBarController, shouldSelect: viewController) ?? true
    }

    func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
        let tabs = tabBarController.tabs
        if isHero(tabs.firstIndex(of: tab), of: tabs.count) {
            let holding = VoiceMarkHold.installed(on: tabBarController)?.isHolding == true
            if !holdSuppressesTap, !holding { action() }
            return false
        }
        return original?.tabBarController?(tabBarController, shouldSelectTab: tab) ?? true
    }

    nonisolated override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }

    nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
        if let original, original.responds(to: selector) { return original }
        return super.forwardingTarget(for: selector)
    }
}

/// RD-3 (Sol R1/R2 P1 #2): hold the voice mark to choose where the recording
/// goes. `TabContent.contextMenu` is a sidebar affordance and never fires on
/// an iPhone bottom bar, so the hold is a UIKit long press, one per
/// `UITabBarController` (every tab's bridge shares it).
///
/// For the standard hero slot the recognizer attaches to `UITabBar`. For the
/// detached prominent trailing mark (`isProminent`) UIKit can place the circle
/// outside `UITabBar`'s subtree, so the recognizer attaches to
/// `UITabBarController.view` with simultaneous recognition (matching S1b).
/// In both layouts `shouldReceive` restricts touches strictly to the mark's
/// rect (never tab content, never another tab), a quick tap still records, and
/// a hold suppresses any selection reported on lift so zero recordings fire.
@MainActor
final class VoiceMarkHold: NSObject, UIGestureRecognizerDelegate {
    private static var key: UInt8 = 0
    static let minimumPressDuration: TimeInterval = 0.4

    private weak var controller: UITabBarController?
    private let recognizer: UILongPressGestureRecognizer
    private weak var hostView: UIView?
    private var heroIndex: Int?
    private var slotCount = 0
    private var heroIdentifier: String?
    private var isProminent = false
    var choose: @MainActor () -> Void = {}

    var isHolding: Bool {
        recognizer.state == .began || recognizer.state == .changed
    }

    private init(controller: UITabBarController) {
        self.controller = controller
        recognizer = UILongPressGestureRecognizer()
        super.init()
        recognizer.addTarget(self, action: #selector(handle(_:)))
        recognizer.minimumPressDuration = Self.minimumPressDuration
        recognizer.cancelsTouchesInView = true
        recognizer.delegate = self
    }

    static func installed(on controller: UITabBarController) -> VoiceMarkHold? {
        objc_getAssociatedObject(controller, &key) as? VoiceMarkHold
    }

    /// Installs (or updates) the hold; a nil `heroIndex` disables it (no
    /// mark, or a single destination: there is nothing to choose).
    static func install(on controller: UITabBarController, heroIndex: Int?, slotCount: Int,
                        heroIdentifier: String?, isProminent: Bool = false,
                        choose: @escaping @MainActor () -> Void) {
        let hold: VoiceMarkHold
        if let current = installed(on: controller) {
            hold = current
        } else {
            guard heroIndex != nil else { return }
            hold = VoiceMarkHold(controller: controller)
            objc_setAssociatedObject(controller, &key, hold, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        hold.heroIndex = heroIndex
        hold.slotCount = slotCount
        hold.heroIdentifier = heroIdentifier
        hold.isProminent = isProminent
        hold.choose = choose
        let targetView: UIView = isProminent ? controller.view : controller.tabBar
        if hold.hostView !== targetView {
            hold.hostView?.removeGestureRecognizer(hold.recognizer)
            targetView.addGestureRecognizer(hold.recognizer)
            hold.hostView = targetView
        }
        hold.recognizer.cancelsTouchesInView = !isProminent
        hold.recognizer.isEnabled = heroIndex != nil
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let controller, let hostView, !TabBarVisibilityFallback.isHidden(controller) else { return false }
        if isProminent, let touched = touch.view, Self.isInsideChildContent(touched, of: controller) {
            return false
        }
        guard let frame = heroFrame(in: hostView, controller: controller) else { return false }
        return frame.contains(touch.location(in: hostView))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        isProminent
    }

    // MARK: Hold

    @objc private func handle(_ recognizer: UILongPressGestureRecognizer) {
        let delegate = controller?.delegate as? VoiceHeroTabBarDelegate
        switch recognizer.state {
        case .began:
            delegate?.holdSuppressesTap = true
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            choose()
        case .ended, .cancelled, .failed:
            // Past the lift's own selection report, taps record again.
            DispatchQueue.main.async { delegate?.holdSuppressesTap = false }
        default:
            break
        }
    }

    /// The mark's frame in `host`: the chrome view tagged with its identifier,
    /// else the item control at its slot, else (prominent detached layout only)
    /// the trailing strip beside `UITabBar`. Nil when none is certain.
    private func heroFrame(in host: UIView, controller: UITabBarController) -> CGRect? {
        guard let heroIndex else { return nil }
        let bar = controller.tabBar
        let excluded = Self.childContentViews(of: controller)
        let isRTL = host.effectiveUserInterfaceLayoutDirection == .rightToLeft
        if let heroIdentifier {
            if let tagged = Self.descendant(of: bar, excluding: [], where: {
                $0.accessibilityIdentifier == heroIdentifier && !$0.isHidden && $0.alpha > 0.01
            }) {
                return tagged.convert(tagged.bounds, to: host)
            }
            if isProminent, let tagged = Self.descendant(of: host, excluding: excluded, where: {
                $0.accessibilityIdentifier == heroIdentifier && !$0.isHidden && $0.alpha > 0.01
            }) {
                return tagged.convert(tagged.bounds, to: host)
            }
        }
        let barItems = Self.itemControls(in: bar, excluding: []).map { $0.convert($0.bounds, to: host) }
        if let frame = VoiceMarkHoldTarget.heroFrame(
            itemFrames: barItems, heroIndex: heroIndex, slotCount: slotCount, rightToLeft: isRTL
        ) {
            return frame
        }
        guard isProminent else { return nil }
        let barFrameInHost = bar.convert(bar.bounds, to: host)
        let chromeItems = Self.itemControls(in: host, excluding: excluded)
            .map { $0.convert($0.bounds, to: host) }
            .filter { $0.maxY >= barFrameInHost.minY - 24 }
        if let frame = VoiceMarkHoldTarget.heroFrame(
            itemFrames: chromeItems, heroIndex: heroIndex, slotCount: slotCount, rightToLeft: isRTL
        ) {
            return frame
        }
        return VoiceMarkHoldTarget.detachedTrailingFrame(
            containerBounds: host.bounds, barFrame: barFrameInHost, rightToLeft: isRTL
        )
    }

    private static func childContentViews(of controller: UITabBarController) -> [UIView] {
        (controller.viewControllers ?? []).compactMap { $0.isViewLoaded ? $0.view : nil }
    }

    private static func isInsideChildContent(_ view: UIView, of controller: UITabBarController) -> Bool {
        childContentViews(of: controller).contains { view.isDescendant(of: $0) }
    }

    private static func descendant(of view: UIView, excluding: [UIView],
                                   where match: (UIView) -> Bool) -> UIView? {
        for child in view.subviews {
            if excluding.contains(where: { $0 === child }) { continue }
            if match(child) { return child }
            if let found = descendant(of: child, excluding: excluding, where: match) { return found }
        }
        return nil
    }

    /// Outermost visible item controls under `view`, skipping child tab content.
    private static func itemControls(in view: UIView, excluding: [UIView]) -> [UIView] {
        var found: [UIView] = []
        for child in view.subviews where !child.isHidden && child.alpha > 0.01 {
            if excluding.contains(where: { $0 === child }) { continue }
            if child is UIControl, child.bounds.width >= 20, child.bounds.height >= 20 {
                found.append(child)
            } else {
                found.append(contentsOf: itemControls(in: child, excluding: excluding))
            }
        }
        return found
    }
}

/// One hero tap, one capture: a second report of the same tap in the same
/// main run-loop turn (the UIKit refusal and the binding guard) is dropped.
@MainActor
final class VoiceHeroTap {
    private var firedThisTurn = false

    func fire(_ action: (() -> Void)?) {
        guard let action, !firedThisTurn else { return }
        firedThisTurn = true
        DispatchQueue.main.async { [weak self] in self?.firedThisTurn = false }
        action()
    }
}

/// One slot of the bar as drawn. `Router.Tab` stays navigation-only (deep
/// links, badges, `Router.select(tab:)`); the hero is a shell-local action
/// slot that never becomes `Router.selectedTab`.
enum RootTabSlot: Hashable, Sendable {
    case destination(Router.Tab)
    case voiceCapture

    /// The bar's left-to-right slots, the one source for the drawn tabs and
    /// the pinned `phone.tab.*` identifiers. Without a hero it is exactly
    /// `Router.Tab.barOrder`. With one (plan Part 2.2, owner decision OD-1):
    /// four destinations put it in the true centre
    /// (`Home · Drive · ● · Store · Team Space`, `Home · Work · ● · Drive ·
    /// Store`); three have no centre, so it
    /// closes the bar as a trailing end-cap (`Home · Drive · Store · ●`).
    /// RD-3's trailing mark is always last, after every destination
    /// (`VoiceMarkPlacement.index`).
    static func slotOrder(showingTeamSpace: Bool, showingVoiceHero: Bool,
                          placement: VoiceMarkPlacement = .hero,
                          showingPersonalTabs: Bool = true,
                          showingWork: Bool = false,
                          companyPages: [CompanySpaceTab] = []) -> [RootTabSlot] {
        let destinations = Router.Tab.barOrder(showingTeamSpace: showingTeamSpace,
                                               showingPersonalTabs: showingPersonalTabs,
                                               showingWork: showingWork,
                                               companyPages: companyPages)
        var slots = destinations.map(RootTabSlot.destination)
        guard showingVoiceHero else { return slots }
        slots.insert(.voiceCapture, at: placement.index(destinationCount: destinations.count))
        return slots
    }

    /// The `phone.tab.<identifier>` suffix.
    var identifier: String {
        switch self {
        case let .destination(tab): tab.identifier
        case .voiceCapture: "voiceCapture"
        }
    }
}

/// RD-3: the tab role that makes the mark the bar's detached trailing circle.
enum VoiceMarkRole {
    /// `TabRole.prominent` (SwiftUI, `anyAppleOS 27.0`: "a separate, trailing
    /// position"), when this SDK declares it and this OS runs it. Nil on an
    /// older SDK or iOS 26.x, where nothing is verified (the search role
    /// stayed inline and did not mirror in spike S1), so the shell keeps
    /// today's hero there.
    static var prominent: TabRole? {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) { return .prominent }
        #endif
        return nil
    }
}

/// What a bar selection does. A destination goes through
/// `Router.select(tab:)` (a re-tap still pops or scrolls Home to top); the
/// hero runs the capture and leaves `Router` alone.
@MainActor
enum RootTabSelection {
    static func select(_ slot: RootTabSlot, router: Router, voiceCapture: () -> Void) {
        switch slot {
        case let .destination(tab): router.select(tab: tab)
        case .voiceCapture: voiceCapture()
        }
    }
}

extension Router.Tab {
    /// The bar's destination order, as declared in `RootTabs.body`. Without
    /// beta features Team Space is not in the bar (REL-B1). The drawn order,
    /// with the voice hero, is `RootTabSlot.slotOrder`.
    static func barOrder(showingTeamSpace: Bool, showingPersonalTabs: Bool = true,
                         showingWork: Bool = false,
                         companyPages: [CompanySpaceTab] = []) -> [Router.Tab] {
        // RD-5 / REQ-SPACE-WORK-SPLIT-01: a company space draws no personal
        // Drive, Discover, or Work. REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: it draws
        // its own pages instead, Chats first (`CompanySpaceTabs.ids` order).
        guard showingPersonalTabs else {
            return [.home] + companyPages.map(Router.Tab.company).filter { $0 != .home }
        }
        if showingTeamSpace {
            // A3: five destinations are never drawn; Work only appears once the
            // legacy Team Space tab is gone.
            return [.home, .drive, .store, .teamSpace]
        }
        // REQ-MOBILE-WORK-GRAFT-NAV-01: Work right after Chats, as on the desktop.
        return showingWork ? [.home, .work, .drive, .store] : [.home, .drive, .store]
    }

    fileprivate var identifier: String {
        switch self {
        case .home: PhoneTab.chats.rawValue
        case .drive: PhoneTab.drive.rawValue
        case .store: "store"
        case .teamSpace: PhoneTab.teamSpace.rawValue
        case .work: "work"
        case .companyBoard: "company.board"
        case .companyWork: "company.work"
        case .companyMarketplace: "company.marketplace"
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
    /// Told whenever searching starts or ends (focus, text or Cancel), for a
    /// root whose results are drawn outside SwiftUI (Work's T3 screen).
    var searchingChanged: ((Bool) -> Void)?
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
         submit: (() -> Void)? = nil, surface: Bool = true, searchingChanged: ((Bool) -> Void)? = nil,
         @ViewBuilder leading: @escaping () -> Leading, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.design = design
        _query = query
        self.prompt = prompt
        self.label = label
        self.identifier = identifier
        self.submit = submit
        self.surface = surface
        self.searchingChanged = searchingChanged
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
        .onChange(of: searching, initial: true) { _, value in searchingChanged?(value) }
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

/// RD-1/RD-1b: a root's Preferences, the sliders glyph on the 44 pt glass
/// circle after the search field, opening that screen's own Settings
/// section (`AccountSettingsRoute.Entrance`). The gear stays global Settings.
/// Spoken "Preferences" with the section it opens as the value.
struct PhoneRootHeaderPreferences: View {
    let design: LiveDesign
    let section: AccountSettingsSectionID
    let identifier: String
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            PhoneRootHeaderGlyph(design: design, glyph: .slidersHorizontal)
        }
        .buttonStyle(.plain)
        .foregroundStyle(AtumVisualSystem(design: design).color(.ink, scheme: scheme))
        .modifier(LiveGlass(design: design, radius: 22))
        .accessibilityLabel(RedesignCopy.text(.screenPreferences, design: design))
        .accessibilityValue(AccountSettingsCopy.sectionTitle(section, design: design))
        .accessibilityIdentifier(identifier)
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
