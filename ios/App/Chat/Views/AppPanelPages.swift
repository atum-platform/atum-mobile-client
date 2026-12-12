import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI
import UIKit

/// An app chat's side panel pages (AS-11): desktop `matrix/app-bots/panel.tsx`
/// `AppBotPanel`. Its home is the app's identity (the panel header) and then one
/// grouped list of its pages. Where desktop shows the page
/// in an embedded app view, the phone opens it in the in-app browser sheet
/// (`AppContentBrowser`, Stage A4-S1I): the sheet appears at once and mints the
/// page's signed launch itself, and closing it returns to the pages. A valid
/// declared `default_page` opens the same way once per panel open (T11).
struct AppPanelActions {
    /// The panel's state from what the phone holds now; no read. The flag says
    /// the last read failed.
    let current: @MainActor (Bool) -> AppPanelPagesPolicy.State
    /// Reads the app's manifest again; false when the read failed.
    let refresh: @MainActor () async -> Bool
    /// One page's signed launch URL; nil when it could not be opened.
    let launch: @MainActor (String) async -> URL?
    /// The declared `default_page` to open at once (`AppPanelPagesPolicy.defaultPage`),
    /// from what the phone holds now; the flag says the last read failed.
    var defaultPage: @MainActor (Bool) -> String? = { _ in nil }
    /// Stage A4-S2I: the live `{account, generation, app, binding}` authority
    /// the browser sheet's container continuity is checked against; nil when
    /// unavailable (the sheet then never reuses its container).
    var authority: @MainActor () -> AppContentContainerAuthority? = { nil }
    /// Account-settings slice 1 (review R1 P1-5): true while a Disconnect or
    /// Withdraw has closed the app's pages on this phone. An open page sheet
    /// closes when it turns true, instead of offering Retry.
    var withdrawn: @MainActor () -> Bool = { false }
}

/// Stage A4-S1I (T11): the panel host's once-per-open gate for the declared
/// `default_page` (`AppPanelDefaultPageGate`). The pages section offers its
/// current default (or nil); the host decides whether it opens.
struct AppPanelDefaultPageAction {
    let offer: @MainActor (String?) -> Void
}

extension EnvironmentValues {
    @Entry var appPanelDefaultPage: AppPanelDefaultPageAction? = nil
}

/// The panel's words from the pinned desktop export.
enum AppPanelCopy {
    static let connect = "src.matrix.app-copy.matrixAppCopy.connect"
    static let unavailable = "src.matrix.app-copy.matrixAppCopy.unavailable"
    static let retry = "src.matrix.app-copy.matrixAppCopy.retry"
    static let loading = "src.matrix.app-copy.matrixAppCopy.loading"
    static let openIn = "src.matrix.app-bots.panel-copy.panelCopy.openIn"
    static let noScreens = "src.matrix.app-bots.panel-copy.panelCopy.noScreens"
    /// A page that could not be opened (the browser sheet's failure notice).
    static let failed = "src.matrix.app-bots.panel-copy.panelCopy.failed"
}

/// A page's glyph: desktop `lib/atum-app-surface-icons.ts` maps a manifest or
/// declared name to a curated Phosphor name (curated name directly first, then
/// legacy alias, then `"app-window"`). The phone bundles the full curated
/// Phosphor Light collection in `Assets.xcassets/Phosphor`, with a defensive
/// `UIImage(named:)` guard falling back to the globe only if an asset is missing.
enum AppPanelGlyph {
    /// Desktop `APP_SURFACE_ALIASES`, minus its two commerce aliases: the phone
    /// never opens an app's purchase or balance route (`LinkPolicy.commerceRouteIDs`),
    /// so a page named for one falls back to `"app-window"` like any unknown name.
    static let aliases: [String: String] = [
        "app": "app-window", "book": "book", "calendar": "calendar-blank", "camera": "image",
        "chat": "chat-circle", "checklist": "list-checks", "file": "file-text",
        "folder": "folder-simple", "home": "house", "library": "folder-simple",
        "profile": "user", "search": "magnifying-glass", "settings": "gear", "shop": "package",
        "sparkles": "sparkle", "starmap": "graph", "tool": "wrench",
        "message": "chat-circle", "book-2": "book-open-text", "hearts": "heart",
        "clock-search": "clock", "report": "chart-line-up",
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

/// A grouped list in declaration order. Single actions and notices keep
/// their centered column, independent of the width of the list.
struct AppPanelPagesSection: View {
    let design: LiveDesign
    let appName: String
    let actions: AppPanelActions
    let open: (ChatPanelPolicy.Page) -> Void
    /// The connect card lives in the chat: Connect closes the panel.
    let backToChat: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.lookPanelAccent) private var accent
    @Environment(\.appPanelDefaultPage) private var defaultPageHost
    /// The row's leading glyph, grown with the text (20 pt at the default
    /// size) and capped so a long name keeps its room at the largest sizes.
    @ScaledMetric(relativeTo: .body) private var scaledGlyph: CGFloat = 20
    @State private var readFailed = false
    @State private var attempt = 0
    /// Bumped after each read so the state is computed again.
    @State private var revision = 0

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        let _ = revision
        let state = actions.current(readFailed)
        // One stable container: inside the panel's List each branch of
        // `content` is its own row, so `.task` on the switch itself would
        // restart on every state change (a read per loading/failed flip, so
        // Retry read twice). Anchored here it re-runs only when `attempt` does.
        VStack(spacing: 0) { content(state) }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(design.text(AppPanelCopy.openIn, arguments: [.text(appName)]))
            .accessibilityIdentifier("info.app.pages")
            .task(id: attempt) {
                let read = await actions.refresh()
                guard !Task.isCancelled else { return }
                readFailed = !read
                revision &+= 1
                // A4-S1I (T11): after the panel's fresh manifest read (never over
                // the panel's own presentation), offer the declared default page;
                // the host opens it at most once per panel open.
                defaultPageHost?.offer(actions.defaultPage(!read))
            }
    }

    @ViewBuilder private func content(_ state: AppPanelPagesPolicy.State) -> some View {
        switch state {
        case .connect:
            column {
                Button(action: backToChat) {
                    Text(design.text(AppPanelCopy.connect)).frame(maxWidth: .infinity)
                }
                .lookPanelPrimaryStyle(accent)
                .accessibilityIdentifier("info.app.connect")
            }
        case let .unavailable(retry):
            column {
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
            }
        case .loading:
            group {
                ForEach(0..<4, id: \.self) { index in
                    if index > 0 { separator }
                    placeholderRow
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(design.text(AppPanelCopy.loading))
            .accessibilityIdentifier("info.app.loading")
        case .empty:
            column {
                Text(design.text(AppPanelCopy.noScreens))
                    .font(.callout)
                    .foregroundStyle(atum.kitColor(.ink3, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("info.app.empty")
            }
        case let .pages(pages):
            group {
                ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                    if index > 0 { separator }
                    pageRow(page)
                }
            }
        }
    }

    private var glyphSide: CGFloat { min(scaledGlyph, 32) }

    /// A row's least height: a touch target, with the body line's breathing room.
    private var rowHeight: CGFloat { kit.phoneControlHeight(.regular) + kit.space(.s1) }

    /// The connect action and the notices: one centred column.
    private func column<Items: View>(@ViewBuilder _ items: () -> Items) -> some View {
        VStack(spacing: kit.space(.s2)) { items() }
            .frame(maxWidth: 288)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, kit.space(.s5))
    }

    /// The pages' group: the panel's own row material (the list's other
    /// groups take the same `cell`), clipped so a pressed row keeps the
    /// corners, and inset by the list's side margin so the edges line up.
    private func group<Rows: View>(@ViewBuilder _ rows: () -> Rows) -> some View {
        let shape = RoundedRectangle(cornerRadius: kit.phoneRadius(.lg), style: .continuous)
        return VStack(spacing: 0) { rows() }
            .background(atum.color(.cell, scheme: scheme))
            .clipShape(shape)
            .padding(.horizontal, kit.space(.s4))
    }

    /// A hairline between rows, starting under the names (the system list's inset).
    private var separator: some View {
        Divider()
            .padding(.leading, kit.space(.s4) + glyphSide + kit.space(.s3))
            .accessibilityHidden(true)
    }

    /// One page: the glyph in ink-2, the name at the leading edge (wrapping to
    /// a second line rather than truncating at the largest sizes) and a quiet
    /// chevron. One button; the glyph and the chevron are decoration.
    private func pageRow(_ page: AppPanelPagesPolicy.Page) -> some View {
        Button {
            open(.appPage(routeID: page.id))
        } label: {
            HStack(spacing: kit.space(.s3)) {
                Image(AppPanelGlyph.asset(page.glyph, design: design))
                    // A symbol: it follows the row's font, capped with its column.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(atum.kitColor(.ink2, scheme: scheme))
                    .frame(width: glyphSide)
                    .accessibilityHidden(true)
                Text(verbatim: page.label.localized(locale: design.locale))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(atum.symbol(.chevronRight))
                    .font(.footnote)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(atum.kitColor(.ink4, scheme: scheme))
                    .accessibilityHidden(true)
            }
            .font(.body)
            .padding(.horizontal, kit.space(.s4))
            .padding(.vertical, kit.space(.s2))
            .frame(minHeight: rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPanelPageRowStyle())
        .disabled(!page.opens)
        .accessibilityIdentifier("info.app.page." + page.id)
    }

    /// A loading row: the glyph's and a name's place in the quiet fill.
    private var placeholderRow: some View {
        let quiet = atum.kitColor(.fillQuiet, scheme: scheme)
        return HStack(spacing: kit.space(.s3)) {
            RoundedRectangle(cornerRadius: kit.radius(.xs), style: .continuous)
                .fill(quiet)
                .frame(width: glyphSide, height: glyphSide)
            Capsule()
                .fill(quiet)
                .frame(width: 120, height: 12)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, kit.space(.s4))
        .frame(minHeight: rowHeight)
    }
}

/// A page row's press: the Kit's pressed fill across the row, as the list's
/// own rows highlight, and the Kit's disabled opacity for a page that does
/// not open on the phone.
private struct AppPanelPageRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        AppPanelPageRowBody(configuration: configuration)
    }
}

private struct AppPanelPageRowBody: View {
    let configuration: ButtonStyleConfiguration

    @Environment(\.atumKit) private var kit
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .background {
                if configuration.isPressed, let kit {
                    kit.color(.fillPress, scheme: scheme)
                }
            }
            .opacity(isEnabled ? 1 : 0.38)
    }
}
