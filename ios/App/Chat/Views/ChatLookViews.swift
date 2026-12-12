import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI
import UIKit

// W4-AH2: look packs on the phone. The engine (W4-AH1) resolves what a
// chat's background, bubbles and app panel are; these views draw them the
// way desktop `look/look.css`, `look/look-picker.tsx` and
// `app-bots/panel.css` do. The pure decisions are `LookPresentation.swift`.

/// What a chat screen reads and writes about its look. Live chats get it
/// from `LiveAppModel.chatLookActions(roomID:)`, scripted ones from
/// `ScriptedLook` (Debug).
struct ChatLookActions {
    /// The room's look in an appearance; a selection overrides the room's own
    /// (the picker's preview and the Default tile).
    var resolve: @MainActor (LookAppearance, RoomLookSelection?) -> ResolvedConversationLook?
    /// Gallery then app choices, named in the app's language. The argument
    /// names a gallery pack that has no name of its own.
    var choices: @MainActor (String) -> [LookPickerChoice]
    /// Decoded layers for a ground at a viewport size in device pixels.
    var materialize: @MainActor (ResolvedLookGround, CGSize) async -> MaterializedLookGround?
    /// Sends the selection; true when the session accepted it.
    var save: @MainActor (RoomLookSelection) async -> Bool
    /// After a successful save: the room's selection as the server holds it
    /// now, read once with a bound, and applied as the room's own (review
    /// r1). Nil when it could not be read; the next sync then decides.
    var confirm: (@MainActor () async -> RoomLookSelection?)? = nil
    /// The app side panel's own ground and page treatment (app chats only).
    var panel: (@MainActor (LookAppearance) -> ResolvedAppPanelLook?)? = nil
    var warm: (@MainActor (ResolvedLookGround, Bool) async -> Void)? = nil
}

/// The chat's preview while the picker saves (`LookSelectionSession`), owned
/// by the chat screen so the panel's picker and the transcript share it.
@MainActor
@Observable
final class ChatLookModel {
    private(set) var session = LookSelectionSession()
    @ObservationIgnored private var scope: String?

    /// A new room or account starts with no preview.
    func enter(scope: String) {
        guard self.scope != scope else { return }
        self.scope = scope
        session.reset()
    }

    func observe(current: RoomLookSelection) { session.observe(current: current) }

    func pickerClosed() { session.dismissed() }

    fileprivate func begin(_ selection: RoomLookSelection, current: RoomLookSelection) -> Bool {
        session.begin(selection, current: current)
    }

    fileprivate func finish(saved: Bool, current: RoomLookSelection, confirmed: Bool) {
        session.finish(saved: saved, current: current, confirmed: confirmed)
    }

    fileprivate func echoExpired(save: UInt64) { session.echoExpired(save: save) }
}

/// The actions and the shared preview together: what the panel's picker needs.
@MainActor
struct ChatLookContext {
    let actions: ChatLookActions
    let model: ChatLookModel

    /// The room's own selection, as sync reports it.
    func current(_ appearance: LookAppearance) -> RoomLookSelection {
        actions.resolve(appearance, nil)?.selection ?? .default
    }

    /// What the chat shows: the preview while one is held, else the room's.
    func shown(_ appearance: LookAppearance) -> ResolvedConversationLook? {
        guard let preview = model.session.preview else { return actions.resolve(appearance, nil) }
        return actions.resolve(appearance, preview)
    }

    /// How long an unconfirmed save may keep its preview before the room's
    /// own selection shows again (review r1): the poll's 2 s, three times.
    static let echoBound: Duration = .seconds(6)

    /// Desktop `look-picker.tsx` `apply`. A save is reconciled at once with
    /// the server's value (`confirm`); when that read fails, the next sync
    /// change is authoritative, and past `echoBound` the room's own shows.
    func choose(_ selection: RoomLookSelection, appearance: LookAppearance) async {
        guard model.begin(selection, current: current(appearance)) else { return }
        let save = model.session.save
        let saved = await actions.save(selection)
        let confirmed = saved ? await actions.confirm?() : nil
        model.finish(saved: saved, current: current(appearance), confirmed: confirmed != nil)
        guard saved, confirmed == nil else { return }
        let model = model
        Task { @MainActor in
            guard (try? await Task.sleep(for: Self.echoBound)) != nil else { return }
            model.echoExpired(save: save)
        }
    }
}

extension LookAppearance {
    init(_ scheme: ColorScheme) { self = scheme == .dark ? .dark : .light }

    var colorScheme: ColorScheme { self == .dark ? .dark : .light }
}

extension Color {
    /// A validated look colour; the engine only passes `#RRGGBB` / `#RRGGBBAA`.
    init(lookHex hex: String) {
        if let value = LookColorComponents(hex: hex) {
            self.init(.sRGB, red: value.red, green: value.green, blue: value.blue, opacity: value.alpha)
        } else {
            self = .clear
        }
    }
}

// MARK: - Ground

/// A resolved ground: the opaque base, then each decoded layer at its
/// declared fit, position and opacity (desktop `look.css` `::before`/`::after`).
/// The base shows at once; the layers arrive from the materializer, which is
/// asked for the view's size in device pixels and cancelled with the view's
/// task. Increase Contrast halves the art, Reduce Transparency hides it.
struct LookGroundView: View {
    let ground: ResolvedLookGround
    let materialize: (@MainActor (ResolvedLookGround, CGSize) async -> MaterializedLookGround?)?
    /// Debug UI tests: names this ground in `look.txt` once it is drawn (a
    /// decorative ground is hidden from the accessibility tree).
    var probe: String? = nil

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var loaded: Loaded?

    /// The load's identity. Reduce Transparency is part of it, so turning it
    /// off loads the art that was skipped while it was on (review r1).
    private struct Request: Equatable {
        let ground: ResolvedLookGround
        let pixels: CGSize
        let reduceTransparency: Bool
    }

    private struct Loaded {
        let request: Request
        let layers: [MaterializedLookGround.Layer]
    }

    var body: some View {
        GeometryReader { proxy in
            let request = Request(ground: ground,
                                  pixels: CGSize(width: (proxy.size.width * displayScale).rounded(),
                                                 height: (proxy.size.height * displayScale).rounded()),
                                  reduceTransparency: reduceTransparency)
            // A resize keeps the current art until the new size is decoded.
            let layers = loaded?.request.ground == ground && !reduceTransparency ? loaded?.layers ?? [] : []
            ZStack {
                Color(lookHex: ground.base)
                if !layers.isEmpty {
                    Canvas { context, size in
                        for layer in layers { draw(layer, in: &context, size: size) }
                    }
                    .transition(.opacity)
                }
            }
            .motion(.standard, value: layers.isEmpty)
            .task(id: request) {
                guard !reduceTransparency, !ground.layers.isEmpty, let materialize,
                      request.pixels.width >= 1, request.pixels.height >= 1 else { return }
                guard let result = await materialize(ground, request.pixels), !Task.isCancelled else { return }
                loaded = Loaded(request: request, layers: result.layers)
                #if DEBUG
                if let probe {
                    // `pt=` is the drawn area in points, so a test can check
                    // the ground reaches the window's edges (no ledge).
                    let points = "\(Int((request.pixels.width / displayScale).rounded()))x"
                        + "\(Int((request.pixels.height / displayScale).rounded()))"
                    UITestProbe.append("ground \(probe) \(ground.base) \(ground.tone.rawValue) "
                                       + "layers=\(result.layers.count) pt=\(points)", to: "look.txt")
                }
                #endif
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func draw(_ layer: MaterializedLookGround.Layer, in context: inout GraphicsContext, size: CGSize) {
        let placement = layer.placement
        let opacity = LookLayerGeometry.opacity(placement.opacity, increasedContrast: contrast == .increased,
                                                reduceTransparency: reduceTransparency)
        guard opacity > 0 else { return }
        let image = context.resolve(Image(decorative: layer.image, scale: 1))
        let first = LookLayerGeometry.frame(fit: placement.fit, tilePoints: placement.tilePixels.map { CGFloat($0) },
                                            position: placement.position,
                                            imageSize: CGSize(width: layer.image.width, height: layer.image.height),
                                            in: size)
        var layerContext = context
        layerContext.opacity = opacity
        layerContext.clip(to: Path(CGRect(origin: .zero, size: size)))
        if placement.fit == .tile {
            for rect in LookLayerGeometry.tiles(first: first, in: size) { layerContext.draw(image, in: rect) }
        } else {
            layerContext.draw(image, in: first)
        }
    }
}

/// The chat's ground: Atum's own, or the look's, edge to edge. On iPhone the
/// navigation bar is Liquid Glass, so the ground runs under it and the status
/// bar, and the system's soft top scroll edge is the only transition (owner,
/// 30 Nov 2026). Desktop's opaque title band keeps the window's theme; stopping
/// the art at the bar left a hard ledge under the glass.
struct ChatLookBackdrop: View {
    let design: LiveDesign
    let look: ResolvedConversationLook?
    let materialize: (@MainActor (ResolvedLookGround, CGSize) async -> MaterializedLookGround?)?
    var warm: (@MainActor (ResolvedLookGround, Bool) async -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private struct WarmRequest: Equatable {
        let ground: ResolvedLookGround?
        let reduceTransparency: Bool
    }

    var body: some View {
        ZStack {
            design.color("ground", scheme: scheme).ignoresSafeArea()
            if let ground = look?.ground {
                LookGroundView(ground: ground, materialize: materialize, probe: "chat")
                    .ignoresSafeArea()
            }
        }
        .task(id: WarmRequest(ground: look?.ground, reduceTransparency: reduceTransparency)) {
            if let ground = look?.ground { await warm?(ground, reduceTransparency) }
        }
    }
}

// MARK: - Bubbles and the chat column

/// How a look restyles the transcript's text bubbles (desktop PR #188).
enum ChatBubbleLook: Equatable {
    /// A ground with no identity bubbles: Kit `bubbleOwn`/`onBubbleOwn` and
    /// `sunk`/`ink`, opaque, in the ground's tone (the column's scheme).
    case opaque
    /// The app identity's own fills, text, border and corners, unchanged.
    case pack(owner: ResolvedLookBubbles.Bubble, app: ResolvedLookBubbles.Bubble)

    init?(_ bubbles: ResolvedLookBubbles?) {
        guard let bubbles else { return nil }
        switch bubbles {
        case .standard: return nil
        case .opaqueAtum: self = .opaque
        case let .pack(owner, app): self = .pack(owner: owner, app: app)
        }
    }

    /// The declared corners as a bubble shape (logical: start is leading).
    static func shape(_ corners: LookBubbleCorners, kit: AtumKit) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: radius(corners.top, kit),
                               bottomLeadingRadius: radius(corners.bottomStart, kit),
                               bottomTrailingRadius: radius(corners.bottomEnd, kit),
                               topTrailingRadius: radius(corners.top, kit), style: .continuous)
    }

    static func radius(_ name: LookBubbleCorners.Radius, _ kit: AtumKit) -> CGFloat {
        switch name {
        case .zero: 0
        case .xs: kit.radius(.xs)
        case .sm: kit.radius(.sm)
        case .md: kit.radius(.md)
        case .lg: kit.radius(.lg)
        case .xl: kit.radius(.xl)
        // A pill: SwiftUI caps a corner at half the bubble's shorter side.
        case .full: kit.radius(.full)
        }
    }
}

extension EnvironmentValues {
    /// The open chat's bubble look; nil keeps the phone's own bubbles.
    @Entry var chatBubbleLook: ChatBubbleLook? = nil
    /// The look's send accent (desktop `--look-accent` on the composer's send),
    /// with the ink that reads on it (`LookAccentFill`, review r1).
    @Entry var chatSendAccent: LookAccentFill? = nil
    /// The open chat's resolved look, for the composer chips' colours
    /// (`LookChipColors`); nil keeps the Kit chips.
    @Entry var chatLook: ResolvedConversationLook? = nil
    /// An app panel's ground tone: its page capsules take the ground's material.
    @Entry var lookPanelTone: LookAppearance? = nil
    /// An app panel's accent for its one primary action, with its ink.
    @Entry var lookPanelAccent: LookAccentFill? = nil
    /// An open app page's host: the declared page base and its own tone.
    @Entry var lookPanelPage: LookPanelPage? = nil
}

struct LookPanelPage: Equatable {
    let base: String
    let tone: LookAppearance
}

/// The preview holds until sync reports the same choice (desktop `app.tsx`);
/// another room or account starts without one.
struct ChatLookSync: ViewModifier {
    let context: ChatLookContext?
    let model: ChatLookModel
    let scope: String

    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .onChange(of: context?.current(LookAppearance(scheme))) { _, current in
                if let current { model.observe(current: current) }
            }
            .onChange(of: scope, initial: true) { _, scope in model.enter(scope: scope) }
    }
}

/// The chat column on a ground takes the Kit theme of the ground's tone
/// (desktop `app.tsx`: `ak-dark`/`ak-light` on `[data-atum-chat]`), so dates,
/// names, notices and the composer's glass read on it. The bar is not inside.
///
/// The root's foreground and tint are concrete colours of the window's
/// appearance (near white in Dark Mode), so on a ground they are replaced by
/// the ground's ink (`LookGroundInk`): text and links that inherit them read
/// on the ground in either appearance. `ink` is what the chat uses without
/// a ground (the root's own); passing it keeps the modifier unbranched, so
/// choosing or clearing a background never rebuilds the transcript.
struct ChatLookScope: ViewModifier {
    let look: ResolvedConversationLook?
    let ink: Color

    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shown = look.flatMap(LookGroundInk.resolve).map { Color(lookHex: $0) } ?? ink
        content
            .environment(\.colorScheme, look?.ground.map { $0.tone.colorScheme } ?? scheme)
            .foregroundStyle(shown)
            .tint(shown)
            .environment(\.chatBubbleLook, ChatBubbleLook(look?.bubbles))
            .environment(\.chatSendAccent, LookAccentFill(accentHex: look?.accent))
            .environment(\.chatLook, look)
    }
}

/// The chat's navigation bar on a look's ground. The ground runs under the
/// Liquid Glass bar (`ChatLookBackdrop`), so the bar's glass takes the
/// ground's tone, and the title, its subtitle and the bar's controls take
/// the ground's ink (`LookGroundInk`) instead of the window's. Applied
/// outside `.toolbar` so the bar's items inherit it, and before the chat's
/// panel and sheets are attached, so those keep the window's appearance.
/// Off a look it re-applies the root's values, unbranched (see
/// `ChatLookScope`).
struct ChatLookBar: ViewModifier {
    let look: ResolvedConversationLook?
    let ink: Color

    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let tone = look?.ground?.tone.colorScheme
        let shown = look.flatMap(LookGroundInk.resolve).map { Color(lookHex: $0) } ?? ink
        content
            .toolbarColorScheme(tone, for: .navigationBar)
            .environment(\.colorScheme, tone ?? scheme)
            .foregroundStyle(shown)
            .tint(shown)
    }
}

// MARK: - App side panel

/// Desktop `panel.css`: on a dark ground a page capsule is a translucent tint
/// of white over the art; on a light ground solid white with the Kit's first
/// shadow. The panel's primary takes the pack's accent with the ink the
/// accent policy chose for it (review r1: forced white read 3.70:1 on Moon).
struct LookPanelButtonStyle: ButtonStyle {
    enum Kind { case page(LookAppearance), primary(LookAccentFill) }

    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        LookPanelButtonBody(configuration: configuration, kind: kind)
    }
}

private struct LookPanelButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: LookPanelButtonStyle.Kind

    @Environment(\.atumKit) private var kit
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        if let kit {
            let pressed = configuration.isPressed
            configuration.label
                .font(kit.font(.bodyStrong))
                .lineLimit(lineLimit)
                .foregroundStyle(foreground(kit))
                .padding(.horizontal, kit.space(.s5))
                .frame(minHeight: kit.phoneControlHeight(isPrimary ? .primary : .regular))
                .background { background(kit, pressed: pressed) }
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.38)
                .motion(.quick, value: pressed)
        } else {
            configuration.label
        }
    }

    private var isPrimary: Bool {
        if case .primary = kind { return true }
        return false
    }

    /// A page capsule's name may wrap to a second line (long localized names
    /// at the accessibility sizes); the one primary action stays one line.
    private var lineLimit: Int { isPrimary ? 1 : 2 }

    private func foreground(_ kit: AtumKit) -> Color {
        switch kind {
        case .page: kit.color(.ink, scheme: scheme)
        case let .primary(accent): Color(lookHex: accent.ink)
        }
    }

    @ViewBuilder private func background(_ kit: AtumKit, pressed: Bool) -> some View {
        switch kind {
        case .page(.dark):
            Capsule().fill(Color.white.opacity(pressed ? 0.24 : 0.12))
        case .page(.light):
            Capsule().fill(pressed ? Color.white.mix(with: kit.color(.ink, scheme: scheme), by: 0.06) : .white)
                .atumKitElevation(.one, in: Capsule())
        case let .primary(accent):
            // Pressed moves away from the ink, so it never reads worse.
            Capsule().fill(Color(lookHex: pressed ? accent.pressedFill : accent.fill))
        }
    }
}

extension View {
    /// An app panel page capsule on a look's ground, else the Kit secondary.
    @ViewBuilder func lookPanelPageStyle(_ tone: LookAppearance?) -> some View {
        if let tone {
            buttonStyle(LookPanelButtonStyle(kind: .page(tone)))
        } else {
            buttonStyle(.atumSecondary)
        }
    }

    /// The panel's one primary action, in the pack's accent when it has one.
    @ViewBuilder func lookPanelPrimaryStyle(_ accent: LookAccentFill?) -> some View {
        if let accent {
            buttonStyle(LookPanelButtonStyle(kind: .primary(accent)))
        } else {
            buttonStyle(.atumPrimary)
        }
    }
}

/// The app panel on its ground: the panel takes the ground's Kit theme and
/// the art fills it behind every page (desktop `.app-panel[data-atum-look]`).
struct AppPanelLookScope: ViewModifier {
    let design: LiveDesign
    let look: ResolvedAppPanelLook?
    let materialize: (@MainActor (ResolvedLookGround, CGSize) async -> MaterializedLookGround?)?

    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if let look, let ground = look.ground {
            content
                // The bar's glass, its × and its Back chevrons take the
                // ground's tone and ink (REQ-2026-12-06-03); each page also
                // sets the bar's scheme itself (`AppPanelBarScope`).
                .toolbarColorScheme(ground.tone.colorScheme, for: .navigationBar)
                .tint(AtumVisualSystem(design: design).kitColor(.ink, scheme: ground.tone.colorScheme))
                .environment(\.colorScheme, ground.tone.colorScheme)
                .environment(\.lookPanelTone, ground.tone)
                .environment(\.lookPanelAccent, LookAccentFill(accentHex: look.accent))
                .environment(\.lookPanelPage, look.pageBase.flatMap { base in
                    look.pageTone.map { LookPanelPage(base: base, tone: $0) }
                })
                .presentationBackground {
                    LookGroundView(ground: ground, materialize: materialize, probe: "panel")
                }
        } else {
            content
        }
    }
}

/// A panel page's navigation bar on an app's look: the bar's glass takes the
/// tone of what stands under it and its controls that tone's ink, so the ×
/// and Back read at 3:1 or better on light and dark grounds alike. Off a look
/// it changes nothing. The toolbar scheme is a preference the stack reads
/// from its pages, so every page in the panel applies it once.
struct AppPanelBarScope: ViewModifier {
    enum Surface {
        /// The panel's ground (the home and its pushed native pages).
        case ground
        /// An open app page, whose host is the declared page base
        /// (`AppPanelPageHost`) when the look has one.
        case appPage
        /// Atum's own sheet (the look picker): leaves the bar alone.
        case window
    }

    let design: LiveDesign
    var surface: Surface = .ground

    @Environment(\.lookPanelTone) private var groundTone
    @Environment(\.lookPanelPage) private var page

    private var tone: LookAppearance? {
        switch surface {
        case .ground: groundTone
        case .appPage: groundTone == nil ? nil : (page?.tone ?? groundTone)
        case .window: nil
        }
    }

    func body(content: Content) -> some View {
        if let tone {
            content
                .toolbarColorScheme(tone.colorScheme, for: .navigationBar)
                .tint(AtumVisualSystem(design: design).kitColor(.ink, scheme: tone.colorScheme))
        } else {
            content
        }
    }
}

/// Under Atum's bar an open app page's host is the declared page base,
/// opaque, in its own tone (desktop `[data-app-panel-view]`).
struct AppPanelPageHost: ViewModifier {
    @Environment(\.lookPanelPage) private var page

    func body(content: Content) -> some View {
        if let page {
            content
                .environment(\.colorScheme, page.tone.colorScheme)
                .background(Color(lookHex: page.base).ignoresSafeArea())
        } else {
            content
        }
    }
}

// MARK: - Picker

/// The panel's "Background" row (desktop conversation menu, Palette glyph).
struct ChatLookOptionsRow: View {
    let design: LiveDesign

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        NavigationLink(value: ChatPanelPolicy.Page.background) {
            HStack(spacing: design.kit.space(.s3)) {
                Image("ph.palette")
                    .accessibilityHidden(true)
                Text(ChatCopy.text(design, .background))
            }
            .foregroundStyle(AtumVisualSystem(design: design).color(.ink, scheme: scheme))
        }
        .accessibilityIdentifier("info.background")
    }
}

/// The background picker, pushed inside the chat's panel (desktop
/// `look/look-picker.tsx`): Default, Atum and From apps, each a grid of
/// thumbnails; the choice shows on the chat at once and is saved to the
/// room's private account data. The private note leads the list. A
/// refused save shows the failure band. The system Back returns to the panel.
struct ChatLookPickerPage: View {
    let design: LiveDesign
    let look: ChatLookContext
    /// The window's own scheme: the picker is Atum's sheet, never the ground's.
    let windowScheme: ColorScheme

    @Environment(\.dynamicTypeSize) private var typeSize

    private var appearance: LookAppearance { LookAppearance(windowScheme) }
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    private var tiles: [LookPickerTile] {
        LookPickerLayout.tiles(
            defaultTitle: ChatCopy.text(design, .backgroundDefault),
            defaultPack: look.actions.resolve(appearance, .default)?.backgroundPack,
            choices: look.actions.choices(ChatCopy.text(design, .backgroundAtum)))
    }

    var body: some View {
        let tiles = self.tiles
        let shown = look.shown(appearance)?.selection ?? look.current(appearance)
        let session = look.model.session
        ScrollView {
            VStack(alignment: .leading, spacing: kit.space(.s4)) {
                privateNote
                ForEach(LookPickerLayout.sections(tiles), id: \.self) { section in
                    VStack(alignment: .leading, spacing: kit.space(.s2)) {
                        if let header = header(section) {
                            Text(header)
                                .font(.caption)
                                .foregroundStyle(atum.color(.soft, scheme: windowScheme))
                                .accessibilityAddTraits(.isHeader)
                                .padding(.horizontal, kit.space(.s1))
                        }
                        grid(tiles.filter { $0.section == section }, shown: shown, pending: session.pending)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("look.section." + Self.sectionID(section))
                }
                if session.failed {
                    AtumNotice(glyph: .alertCircle, title: ChatCopy.text(design, .backgroundSaveFailed),
                               tone: .danger)
                        .accessibilityIdentifier("look.saveFailed")
                }
            }
            .padding(.horizontal, kit.space(.s4))
            .padding(.vertical, kit.space(.s3))
        }
        .background(atum.color(.ground, scheme: windowScheme).ignoresSafeArea())
        .environment(\.colorScheme, windowScheme)
        // Atum's sheet, not the app's ground: its bar keeps the window scheme
        // and ink even inside an app panel's look.
        .toolbarColorScheme(windowScheme, for: .navigationBar)
        .tint(atum.kitColor(.ink, scheme: windowScheme))
        .phoneScreenName(ChatCopy.text(design, .background))
        .accessibilityIdentifier("look.picker")
        .onChange(of: session.failed) { _, failed in
            // Desktop's band is `role="alert"`.
            if failed {
                AccessibilityNotification.Announcement(ChatCopy.text(design, .backgroundSaveFailed)).post()
            }
        }
        .onDisappear { look.model.pickerClosed() }
    }

    private var privateNote: some View {
        HStack(alignment: .firstTextBaseline, spacing: kit.space(.s2)) {
            Image(atum.symbol(.info))
                .accessibilityHidden(true)
            Text(ChatCopy.text(design, .backgroundPrivate))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .foregroundStyle(atum.color(.soft, scheme: windowScheme))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("look.private")
        .padding(.horizontal, kit.space(.s1))
    }

    private func header(_ section: LookPickerTile.Section) -> String? {
        switch section {
        case .default: nil
        case .atum: ChatCopy.text(design, .backgroundAtum)
        case .apps: ChatCopy.text(design, .backgroundApps)
        }
    }

    static func sectionID(_ section: LookPickerTile.Section) -> String {
        switch section {
        case .default: "default"
        case .atum: "atum"
        case .apps: "apps"
        }
    }

    /// Three across, as on desktop; two at the accessibility sizes so the
    /// names keep room to wrap.
    private func grid(_ tiles: [LookPickerTile], shown: RoomLookSelection, pending: Bool) -> some View {
        let count = typeSize.isAccessibilitySize ? 2 : 3
        let columns = Array(repeating: GridItem(.flexible(), spacing: kit.space(.s2), alignment: .top), count: count)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: kit.space(.s3)) {
            ForEach(tiles) { tile in
                LookPickerTileButton(design: design, tile: tile, appearance: appearance,
                                     selected: LookPickerLayout.isSelected(tile, current: shown),
                                     pending: pending, materialize: look.actions.materialize) {
                    Task { await look.choose(tile.selection, appearance: appearance) }
                }
            }
        }
    }
}

/// One choice: a 4:3 thumbnail of its ground with two sample bubbles, the
/// check when chosen, and its name (desktop `LookPreview`).
private struct LookPickerTileButton: View {
    let design: LiveDesign
    let tile: LookPickerTile
    let appearance: LookAppearance
    let selected: Bool
    let pending: Bool
    let materialize: @MainActor (ResolvedLookGround, CGSize) async -> MaterializedLookGround?
    let choose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        let ground = tile.pack.flatMap { LookResolver.preview($0, appearance: appearance, use: .thumb) }
        Button(action: choose) {
            VStack(spacing: kit.space(.s1)) {
                preview(ground)
                Text(verbatim: tile.title)
                    .font(.caption)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .padding(kit.space(.s1))
            .contentShape(RoundedRectangle(cornerRadius: kit.radius(.md), style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(pending)
        .opacity(pending ? 0.6 : 1)
        .accessibilityLabel(Text(verbatim: tile.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("look.tile." + tile.id)
    }

    private func preview(_ ground: ResolvedLookGround?) -> some View {
        let shape = RoundedRectangle(cornerRadius: kit.radius(.md), style: .continuous)
        let dark = ground?.tone == .dark
        return Color.clear
            .aspectRatio(4 / 3, contentMode: .fit)
            .background {
                if let ground {
                    LookGroundView(ground: ground, materialize: materialize)
                } else {
                    atum.color(.ground, scheme: scheme)
                }
            }
            .overlay {
                GeometryReader { proxy in
                    let width = proxy.size.width
                    let height = proxy.size.height
                    Capsule().fill(Color.white.opacity(0.95))
                        .frame(width: width * 0.54, height: 10)
                        .position(x: width * 0.09 + width * 0.27, y: height * 0.22 + 5)
                    Capsule().fill(dark ? Color.white.opacity(0.35) : Color.black.opacity(0.14))
                        .frame(width: width * 0.40, height: 10)
                        .position(x: width * 0.91 - width * 0.20, y: height * 0.54 + 5)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if selected {
                    Image(atum.symbol(.check))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(atum.color(.onInk, scheme: scheme))
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(atum.color(.ink, scheme: scheme)))
                        .padding(kit.space(.s1) + 2) // design-lint: allow (desktop's 6 px badge inset)
                        .accessibilityHidden(true)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(atum.color(selected ? .ink : .frame, scheme: scheme),
                                        lineWidth: selected ? 2 : 0.5))
    }
}

// MARK: - Live

extension LiveAppModel {
    /// The open chat's look seams (W4-AH1 "UI handoff"), or nil signed out.
    func chatLookActions(roomID: String) -> ChatLookActions? {
        guard case .signedIn = stage else { return nil }
        return ChatLookActions(
            resolve: { [weak self] appearance, selection in
                self?.conversationLook(roomID: roomID, appearance: appearance, selection: selection)
            },
            choices: { [weak self] atum in self?.chatLookChoices(atumTitle: atum) ?? [] },
            materialize: { [weak self] ground, pixels in
                await self?.materializeLookGround(ground, viewportPixels: pixels)
            },
            save: { [weak self] selection in
                await self?.setConversationLook(roomID: roomID, selection: selection) ?? false
            },
            confirm: { [weak self] in await self?.confirmConversationLook(roomID: roomID) },
            panel: { [weak self] appearance in self?.appPanelLook(roomID: roomID, appearance: appearance) },
            warm: { [weak self] ground, reduceTransparency in
                await self?.warmLookGround(ground, roomID: roomID, reduceTransparency: reduceTransparency)
            })
    }
}
