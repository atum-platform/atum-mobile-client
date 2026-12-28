import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI
import UIKit

/// REQ-T3-MOBILE-LITERAL-GRAFT-01 P1-D2: the Work tab when the generated T3
/// runtime is linked (`WorkGraftNativeLink.host`). T3's own React Native UI
/// fills the tab under Atum's own root header, the same `PhoneRootHeader` row
/// as Drive and Discover; the per-Mac states (no Mac, asleep, unreachable, signed out,
/// clock, verification) are drawn by T3 itself. Native draws only what belongs
/// to the account: loading, finishing sign-out, cleanup that could not finish,
/// relaunch required, unavailable, and the link notices.
struct WorkT3NativeGraftView: View {
    let design: LiveDesign
    let host: WorkGraftHost
    /// The Work tab is the selected tab: only then may T3 hide the tab bar.
    let workSelected: Bool
    /// Settings › Devices & Macs, reachable whatever state the graft is in.
    let openDevicesSettings: @MainActor () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.spaceSwitch) private var spaceSwitch
    /// The header row's height: what it adds below the system's top safe area.
    @State private var headerHeight = 0.0

    private var kit: AtumKit { design.kit }
    private var copy: WorkCopyResolver { WorkCopyResolver(design: design) }
    private var controller: WorkGraftController { host.controller }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaBar(edge: .top, spacing: 0) {
                if controller.showsRootHeader(workSelected: workSelected) { header }
            }
            // Behind the bar's own subtree on purpose: the bar never widens the
            // safe area T3 reads, so T3's `insets.top` stays the status bar and
            // `topHeaderInset` is not counted twice.
            .background { runtime }
            .background(kit.color(.ground, scheme: scheme))
            .toolbar(.hidden, for: .navigationBar)
            .toolbarVisibility(controller.hidesTabBar(workSelected: workSelected) ? .hidden : .visible, for: .tabBar)
            .accessibilityIdentifier("work.graft.native")
            // Mount for the current account whenever the tab shows an idle graft.
            .task(id: controller.phase == .idle) {
                if controller.phase == .idle { await controller.appear() }
            }
            .onChange(of: workSelected) { _, selected in
                if !selected {
                    controller.leaveWork()
                    controller.clearSearch()
                }
            }
            .onDisappear { controller.leaveWork() }
            .alert(copy.pinned(.reconnect), isPresented: Binding(
                get: { workSelected && controller.reconnectPrompt != nil },
                set: { _ in } // Both buttons resolve their own request, including cancel.
            ), presenting: controller.reconnectPrompt) { prompt in
                Button(copy.pinned(.reconnect)) { controller.resolveReconnect(prompt.id, approved: true) }
                Button(copy.pinned(.cancel), role: .cancel) { controller.resolveReconnect(prompt.id, approved: false) }
            } message: { prompt in
                Text(verbatim: prompt.displayName)
            }
            .atumSheet(item: Binding(
                get: { controller.browserURL.map(BrowserPage.init) },
                set: { if $0 == nil { controller.dismissBrowser() } }
            )) { page in
                SafariView(url: page.url).ignoresSafeArea()
            }
            .alert(copy.pinned(.linkHeld), isPresented: notice(.linkHeld)) {
                Button(copy.pinned(.dismiss), role: .cancel) { controller.dismissNotice() }
            }
            .alert(copy.pending(.graftPreviewOnMacTitle), isPresented: notice(.previewOnMac)) {
                Button(copy.pinned(.dismiss), role: .cancel) { controller.dismissNotice() }
            } message: {
                Text(verbatim: copy.pending(.graftPreviewOnMacBody))
            }
    }

    @ViewBuilder
    private var content: some View {
        switch controller.phase {
        case .idle, .mounting:
            progress(title: copy.pinned(.loading), body: nil)
        case .mounted:
            // `runtime` draws and takes touches behind this.
            Color.clear
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        case .finishingSignOut:
            progress(title: copy.pending(.graftSignOutFinishingTitle), body: copy.pending(.graftSignOutFinishingBody))
        case .cleanupIncomplete:
            card(title: copy.pinned(.signOutPendingTitle), body: copy.pending(.graftSignOutIncompleteBody),
                 retry: true)
        case .relaunchRequired:
            card(title: copy.pending(.graftRelaunchRequiredTitle), body: copy.pending(.graftRelaunchRequiredBody),
                 retry: false)
        case .unavailable:
            card(title: copy.pending(.errorFeatureUnavailableTitle), body: copy.pending(.errorFeatureUnavailableBody),
                 retry: false)
        }
    }

    /// T3's screen, edge to edge: its lists scroll beneath the header's veil and
    /// the tab bar, as Drive's and Discover's do.
    @ViewBuilder
    private var runtime: some View {
        if case let .mounted(generation, _) = controller.phase {
            GeometryReader { proxy in
                WorkGraftRuntimeView(host: host, generation: generation,
                                     bottomTabBarInset: Double(proxy.safeAreaInsets.bottom),
                                     topHeaderInset: controller.chrome.depth > 0 ? 0 : headerHeight)
                    .ignoresSafeArea(.container, edges: [.top, .bottom])
            }
            // Outside the reader, so the header's search keyboard is never
            // measured as a tab bar.
            .ignoresSafeArea(.keyboard)
            .id(generation)
        }
    }

    // MARK: Header

    private var header: some View {
        PhoneRootHeader(design: design,
                        query: Binding(get: { controller.searchQuery }, set: { controller.setSearchQuery($0) }),
                        prompt: copy.pending(.searchPrompt), label: copy.pinned(.search), identifier: "work.search",
                        searchingChanged: { controller.setSearchEditing($0) }) {
            if let spaceSwitch {
                SpaceSwitchPersonFace(design: design, context: spaceSwitch, identifier: "work.account")
            }
        } trailing: {
            PhoneRootHeaderPreferences(design: design, section: .devices, identifier: "work.preferences") {
                openInWork(.openSettings)
            }
            if controller.phase.isMounted { createMenu }
        }
        .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { headerHeight = $0 }
        // A pushed screen takes the header, and any editing in it, away.
        .onDisappear { controller.setSearchEditing(false) }
        // Read before T3's screen, which sits behind it in the tree.
        .accessibilitySortPriority(1)
    }

    /// "+", drawn as Drive's and Chats' plus, only while T3 can answer it.
    private var createMenu: some View {
        Menu {
            Section {
                menuItem(copy.pending(.actionStartTask), .composePencil, "work.create.task") {
                    controller.perform(.newTask)
                }
                .disabled(!controller.rootState.canNewTask)
                if controller.rootState.canNewProject {
                    menuItem(design.text("shared.matrix-company-copy.copy.createProject"), .folder,
                             "work.create.project") { controller.perform(.newProject) }
                }
            }
            Section {
                menuItem(copy.pending(.hostsSectionTitle), .laptop, "work.create.environments") {
                    openInWork(.openEnvironments)
                }
                menuItem(AccountSettingsCopy.sectionTitle(.devices, design: design), .settings,
                         "work.create.devices", action: openDevicesSettings)
            } header: {
                // Why nothing can be started, beside the way to another Mac.
                if let banner = controller.rootState.connectionBanner { Text(verbatim: banner) }
            }
        } label: {
            PhoneRootHeaderGlyph(design: design, glyph: .plus)
        }
        .modifier(PhoneRootHeaderGlass(design: design))
        .accessibilityLabel(DriveCopy(design: design).create(.newButtonAccessibility))
        .accessibilityIdentifier("work.create")
    }

    private func menuItem(_ title: String, _ glyph: AtumGlyph, _ identifier: String,
                          action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            Label { Text(verbatim: title) } icon: { design.barIcon(glyph.rawValue) }
        }
        .accessibilityIdentifier(identifier)
    }

    /// T3's own screen for it, or Settings › Devices & Macs while T3's root is
    /// not there to answer, so the control never does nothing.
    private func openInWork(_ action: WorkGraftChromeAction) {
        if !controller.perform(action) { openDevicesSettings() }
    }

    private func notice(_ kind: WorkGraftController.Notice) -> Binding<Bool> {
        Binding(get: { controller.notice == kind }, set: { if !$0, controller.notice == kind { controller.dismissNotice() } })
    }

    private func progress(title: String, body: String?) -> some View {
        VStack(spacing: kit.space(.s3)) {
            ProgressView()
            Text(verbatim: title)
                .font(kit.font(body == nil ? .callout : .bodyStrong))
                .foregroundStyle(kit.color(body == nil ? .ink2 : .ink, scheme: scheme))
            if let body {
                Text(verbatim: body)
                    .font(kit.font(.callout))
                    .foregroundStyle(kit.color(.ink2, scheme: scheme))
                    .multilineTextAlignment(.center)
            }
        }
        .padding(kit.space(.s4))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func card(title: String, body: String, retry: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: kit.space(.s3)) {
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    Text(verbatim: title)
                        .font(kit.font(.bodyStrong))
                        .foregroundStyle(kit.color(.ink, scheme: scheme))
                    Text(verbatim: body)
                        .font(kit.font(.callout))
                        .foregroundStyle(kit.color(.ink2, scheme: scheme))
                }
                .padding(kit.space(.s4))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(kit.color(retry ? .warnFill : .surface, scheme: scheme),
                            in: RoundedRectangle(cornerRadius: kit.phoneRadius(.lg), style: .continuous))
                if retry {
                    Button(copy.pinned(.tryAgain)) { controller.retry(.beforeMount) }
                        .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .regular))
                        .accessibilityIdentifier("work.graft.cleanup.retry")
                }
            }
            .padding(kit.space(.s4))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct BrowserPage: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// The React Native root. Both insets reach JS in `initialProps` and, when one
/// changes (rotation, text size, a bar shown again), as `chrome.update`.
private struct WorkGraftRuntimeView: UIViewControllerRepresentable {
    let host: WorkGraftHost
    let generation: UInt64
    let bottomTabBarInset: Double
    let topHeaderInset: Double

    private var insets: [Double] { [bottomTabBarInset, topHeaderInset] }

    func makeUIViewController(context: Context) -> UIViewController {
        // SwiftUI can evaluate an outgoing representation after invalidation.
        // Expo traps if viewDidLoad runs after cleanupPreviousInstance().
        guard host.controller.bridge.generation == generation,
              let props = host.controller.initialProps(bottomTabBarInset: bottomTabBarInset,
                                                           topHeaderInset: topHeaderInset) else {
            return UIViewController()
        }
        let controller = host.makeViewController(initialProps: props)
        sendInsets(context)
        return controller
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        guard host.controller.bridge.generation == generation, context.coordinator.insets != insets else { return }
        sendInsets(context)
    }

    private func sendInsets(_ context: Context) {
        context.coordinator.insets = insets
        host.controller.bridge.sendHostChrome(bottomTabBarInset: bottomTabBarInset, topHeaderInset: topHeaderInset)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var insets: [Double] = []
    }
}
