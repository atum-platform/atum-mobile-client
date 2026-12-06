import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI
import UIKit

/// An app chat's side panel pages (AS-11): desktop `matrix/app-bots/panel.tsx`
/// `AppBotPanel`. Its home is the app's identity (the panel header) and then one
/// column of page capsules centred on the panel; a page pushes inside the panel
/// under Atum's bar. Where desktop shows the page in an embedded app view, the
/// phone opens the page's signed launch in Safari over the panel, and closing
/// Safari returns to the pages (desktop's Back at a page's root).
struct AppPanelActions {
    /// The panel's state from what the phone holds now; no read. The flag says
    /// the last read failed.
    let current: @MainActor (Bool) -> AppPanelPagesPolicy.State
    /// Reads the app's manifest again; false when the read failed.
    let refresh: @MainActor () async -> Bool
    /// One page's signed launch URL; nil when it could not be opened.
    let launch: @MainActor (String) async -> URL?
}

/// The panel's words from the pinned desktop export.
enum AppPanelCopy {
    static let connect = "src.matrix.app-copy.matrixAppCopy.connect"
    static let unavailable = "src.matrix.app-copy.matrixAppCopy.unavailable"
    static let retry = "src.matrix.app-copy.matrixAppCopy.retry"
    static let loading = "src.matrix.app-copy.matrixAppCopy.loading"
    static let openIn = "src.matrix.app-bots.panel-copy.panelCopy.openIn"
    static let noScreens = "src.matrix.app-bots.panel-copy.panelCopy.noScreens"
    static let failed = "src.matrix.app-bots.panel-copy.panelCopy.failed"
}

/// A page's glyph: desktop `lib/atum-app-surface-icons.ts` maps a manifest or
/// declared name to a curated Phosphor name (curated name directly first, then
/// legacy alias, then `"app-window"`). The phone bundles the full curated
/// Phosphor Light collection in `Assets.xcassets/Phosphor`, with a defensive
/// `UIImage(named:)` guard falling back to the globe only if an asset is missing.
enum AppPanelGlyph {
    /// Desktop `APP_SURFACE_ALIASES`, verbatim.
    static let aliases: [String: String] = [
        "app": "app-window", "book": "book", "calendar": "calendar-blank", "camera": "image",
        "chat": "chat-circle", "checklist": "list-checks", "file": "file-text",
        "folder": "folder-simple", "home": "house", "library": "folder-simple",
        "profile": "user", "search": "magnifying-glass", "settings": "gear", "shop": "package",
        "sparkles": "sparkle", "starmap": "graph", "tool": "wrench", "wallet": "credit-card",
        "message": "chat-circle", "book-2": "book-open-text", "hearts": "heart",
        "clock-search": "clock", "coin": "coins", "report": "chart-line-up",
    ]

    static let fallbackName = "app-window"

    /// The Phosphor names to try, best first: the normalized name itself, then its alias.
    static func candidates(_ value: String) -> [String] {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return [name] + (aliases[name].map { [$0] } ?? [])
    }

    /// Resolves a manifest or declared glyph name to a curated Phosphor name,
    /// matching desktop `appSurfaceGlyph`:
    /// 1. Curated Phosphor name directly (`PhosphorSymbols.curatedNames`)
    /// 2. Legacy alias (`aliases`) whose target is in `PhosphorSymbols.curatedNames`
    /// 3. Deterministic fallback (`"app-window"`)
    static func resolvedName(_ value: String) -> String {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if PhosphorSymbols.curatedNames.contains(name) {
            return name
        }
        if let mapped = aliases[name], PhosphorSymbols.curatedNames.contains(mapped) {
            return mapped
        }
        return fallbackName
    }

    @MainActor
    static func asset(_ value: String, design: LiveDesign) -> String {
        let symbol = "ph." + resolvedName(value)
        if UIImage(named: symbol) != nil {
            return symbol
        }
        return design.symbol(AtumGlyph.globe.rawValue)
    }
}

/// The panel home's pages: one column of capsules, centred, at most 288 pt wide
/// (desktop `.app-panel-page-list`, `min(100%, 18rem)`).
struct AppPanelPagesSection: View {
    let design: LiveDesign
    let appName: String
    let actions: AppPanelActions
    let open: (ChatPanelPolicy.Page) -> Void
    /// The connect card lives in the chat: Connect closes the panel.
    let backToChat: () -> Void

    @Environment(\.colorScheme) private var scheme
    /// W4-AH2: on the app's panel ground the capsules take its material.
    @Environment(\.lookPanelTone) private var groundTone
    @Environment(\.lookPanelAccent) private var accent
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The capsule's leading glyph, grown with the text (20 pt at the default
    /// size) and capped so a long name keeps its room at the largest sizes.
    @ScaledMetric(relativeTo: .body) private var scaledGlyph: CGFloat = 20
    @State private var readFailed = false
    @State private var attempt = 0
    /// Bumped after each read so the state is computed again.
    @State private var revision = 0

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        let _ = revision
        let state = actions.current(readFailed)
        VStack(spacing: 8) {
            content(state)
        }
        .frame(maxWidth: 288)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(design.text(AppPanelCopy.openIn, arguments: [.text(appName)]))
        .accessibilityIdentifier("info.app.pages")
        .task(id: attempt) {
            let read = await actions.refresh()
            guard !Task.isCancelled else { return }
            readFailed = !read
            revision &+= 1
        }
    }

    @ViewBuilder private func content(_ state: AppPanelPagesPolicy.State) -> some View {
        switch state {
        case .connect:
            Button(action: backToChat) {
                Text(design.text(AppPanelCopy.connect)).frame(maxWidth: .infinity)
            }
            .lookPanelPrimaryStyle(accent)
            .accessibilityIdentifier("info.app.connect")
        case let .unavailable(retry):
            if retry {
                AtumNotice(glyph: .info, title: design.text(AppPanelCopy.unavailable)) {
                    Button(design.text(AppPanelCopy.retry)) {
                        readFailed = false
                        attempt &+= 1
                    }
                    .buttonStyle(.atumPlain)
                    .accessibilityIdentifier("info.app.retry")
                }
                .accessibilityIdentifier("info.app.unavailable")
            } else {
                AtumNotice(glyph: .info, title: design.text(AppPanelCopy.unavailable))
                    .accessibilityIdentifier("info.app.unavailable")
            }
        case .loading:
            VStack(spacing: 8) {
                ForEach(0..<4, id: \.self) { _ in
                    Capsule()
                        .fill(atum.kitColor(.fillQuiet, scheme: scheme))
                        .frame(height: 44)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(design.text(AppPanelCopy.loading))
            .accessibilityIdentifier("info.app.loading")
        case .empty:
            Text(design.text(AppPanelCopy.noScreens))
                .font(.callout)
                .foregroundStyle(atum.kitColor(.ink3, scheme: scheme))
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("info.app.empty")
        case let .pages(pages):
            ForEach(pages) { page in
                pageButton(page)
            }
        }
    }

    private var glyphSide: CGFloat { min(scaledGlyph, 32) }

    /// A Kit capsule: the glyph at the start and the name centred, so names of
    /// any length read as one centred stack (desktop `.app-panel-page`). At the
    /// accessibility sizes the name leads beside the glyph instead, with no
    /// balancing space, and wraps to a second line rather than truncating.
    private func pageButton(_ page: AppPanelPagesPolicy.Page) -> some View {
        let large = dynamicTypeSize.isAccessibilitySize
        return Button {
            open(.appPage(routeID: page.id))
        } label: {
            HStack(spacing: 8) {
                Image(AppPanelGlyph.asset(page.glyph, design: design))
                    // A symbol: it follows the label's font, capped with its column.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(atum.kitColor(.ink2, scheme: scheme))
                    .frame(width: glyphSide)
                    .accessibilityHidden(true)
                Text(verbatim: page.label.localized(locale: design.locale))
                    // Also under the Kit secondary (no look), whose label is one line.
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: large ? .leading : .center)
                    .multilineTextAlignment(large ? .leading : .center)
                if !large {
                    Color.clear.frame(width: glyphSide, height: 1)
                }
            }
        }
        .lookPanelPageStyle(groundTone)
        .disabled(!page.opens)
        .accessibilityIdentifier("info.app.page." + page.id)
    }
}

/// One app page, pushed inside the panel: Atum's bar names the page, and the
/// page itself opens in Safari over the panel. Closing Safari returns to the
/// app's pages; a page that could not be opened says so and offers Retry.
struct AppPanelPageView: View {
    let design: LiveDesign
    let actions: AppPanelActions
    let routeID: String
    let close: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var failed = false
    @State private var attempt = 0
    /// The attempt whose launch already ran: Safari covering the panel and
    /// uncovering it again must not ask for a second signed launch.
    @State private var launchedAttempt: Int?
    @State private var presented: AppContentPage?

    private var title: String {
        guard case let .pages(pages) = actions.current(false),
              let page = pages.first(where: { $0.id == routeID }) else { return "" }
        return page.label.localized(locale: design.locale)
    }

    var body: some View {
        Group {
            if failed {
                AtumNotice(glyph: .alertCircle, title: design.text(AppPanelCopy.failed)) {
                    Button(design.text(AppPanelCopy.retry)) {
                        failed = false
                        attempt &+= 1
                    }
                    .buttonStyle(.atumPlain)
                    .accessibilityIdentifier("info.app.page.retry")
                }
                .padding(.horizontal, 16)
                .accessibilityIdentifier("info.app.page.failed")
            } else {
                ProgressView()
                    .accessibilityLabel(design.text(AppPanelCopy.loading))
                    .accessibilityIdentifier("info.app.page.opening")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AtumVisualSystem(design: design).color(.ground, scheme: scheme).opacity(0.001))
        // W4-AH2: on a look the page's host is the declared page base.
        .modifier(AppPanelPageHost())
        .phoneScreenName(title)
        // A page pushed inside the panel: the system Back only (P6 rule).
        .task(id: attempt) {
            guard launchedAttempt != attempt else { return }
            launchedAttempt = attempt
            let url = await actions.launch(routeID)
            guard !Task.isCancelled else { return }
            if let url {
                presented = AppContentPage(url: url)
            } else {
                failed = true
            }
        }
        .atumFullScreenCover(item: $presented, onDismiss: { dismiss() }) { page in
            // REL-B4: the app's page in the browser that never reaches a checkout.
            AppContentBrowser(url: page.url, design: design) { presented = nil }.ignoresSafeArea()
        }
    }
}
