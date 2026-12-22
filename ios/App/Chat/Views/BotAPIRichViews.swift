import AtumChat
import SwiftUI

/// Deterministic, collision-safe identifiers for Bot API rich cards, keyboards,
/// buttons, and fields so SwiftUI diffs items by semantic identity instead of
/// unstable array offsets.
enum BotAPIRichStableID {
    struct Entry<Value>: Identifiable {
        let id: String
        let index: Int
        let value: Value
    }

    static func cards(_ cards: [BotAPIRichMessage.Card], rowID: String) -> [Entry<BotAPIRichMessage.Card>] {
        var counts = [String: Int]()
        return cards.enumerated().map { index, card in
            let base: String = if let declared = card.id, !declared.isEmpty {
                "id:\(declared)"
            } else {
                "card:\(card.title)|\(card.eyebrow ?? "")|\(card.subtitle ?? "")"
            }
            let seen = counts[base, default: 0]
            counts[base] = seen + 1
            return Entry(id: "\(rowID)|\(base)#\(seen)", index: index, value: card)
        }
    }

    static func buttons(_ buttons: [BotAPIRichMessage.VisibleButton],
                        scope: String) -> [Entry<BotAPIRichMessage.VisibleButton>] {
        var counts = [String: Int]()
        return buttons.enumerated().map { index, visible in
            let base = buttonKey(visible.button)
            let seen = counts[base, default: 0]
            counts[base] = seen + 1
            return Entry(id: "\(scope)|\(base)#\(seen)", index: index, value: visible)
        }
    }

    static func keyboardRows(_ rows: [[BotAPIRichMessage.VisibleButton]],
                             rowID: String) -> [Entry<[BotAPIRichMessage.VisibleButton]>] {
        var counts = [String: Int]()
        return rows.enumerated().map { index, buttons in
            let base = buttons.map { buttonKey($0.button) }.joined(separator: ",")
            let seen = counts[base, default: 0]
            counts[base] = seen + 1
            return Entry(id: "\(rowID)|row:\(base)#\(seen)", index: index, value: buttons)
        }
    }

    static func fields(_ fields: [BotAPIRichMessage.Field], scope: String) -> [Entry<BotAPIRichMessage.Field>] {
        var counts = [String: Int]()
        return fields.enumerated().map { index, field in
            let base = "\(field.label)=\(field.value)"
            let seen = counts[base, default: 0]
            counts[base] = seen + 1
            return Entry(id: "\(scope)|field:\(base)#\(seen)", index: index, value: field)
        }
    }

    private static func buttonKey(_ button: BotAPIRichMessage.Button) -> String {
        switch button {
        case let .url(label, url): "url:\(label):\(url.absoluteString)"
        case let .route(label, target): "route:\(label):\(target.routeID):\(target.startParam ?? "")"
        case let .reply(label, text): "reply:\(label):\(text)"
        }
    }
}

/// The facts a rich Bot API message's buttons and cards are judged against,
/// and what each tap does. The catalog app is trusted only when it is this
/// chat's app and the sender of this very message; every tap re-checks its
/// gate (`BotAPIRichMessage.availability`, `LinkPolicy` through the chat's
/// link router) rather than trusting what was drawn.
@MainActor
struct BotAPIRichTaps {
    let row: ChatRow
    let kind: RoomKind
    let app: AppBotPresentation?
    var isReplyActive = false
    var actions = ChatActions.none
    var presenter: AppBotPresenter?

    /// The chat's catalog app, when it sent this message.
    static func senderApp(row: ChatRow, kind: RoomKind, app: AppBotPresentation?) -> AppBotPresentation? {
        guard kind == .appBot, !row.item.isOwn, let app, !app.botUserID.isEmpty,
              app.botUserID == row.item.sender else { return nil }
        return app
    }

    var senderApp: AppBotPresentation? { Self.senderApp(row: row, kind: kind, app: app) }

    var context: BotAPIRichMessage.DisplayContext {
        let app = senderApp
        return .init(purchaseRouteID: app?.purchaseRouteID,
                     acceptsReplies: app != nil && isReplyActive,
                     knowsApp: app != nil)
    }

    func perform(_ button: BotAPIRichMessage.Button) {
        guard BotAPIRichMessage.availability(of: button, in: context) == .enabled else { return }
        switch button {
        case let .url(_, url): actions.openLink(url.absoluteString)
        case let .route(_, target): open(target)
        case let .reply(_, text): actions.sendBotReply(text)
        }
    }

    func perform(_ action: BotAPIRichMessage.Action) {
        switch action {
        case let .url(url):
            guard BotAPIRichMessage.opens(url) else { return }
            actions.openLink(url.absoluteString)
        case let .route(target):
            open(target)
        }
    }

    /// The app's signed route launch, with `start_param` as the launch's
    /// client-side fragment. When the route cannot launch here (the app is
    /// not linked, the route is not declared, no session), the bot's declared
    /// fallback page opens instead, through the chat's link router and
    /// without the parameter.
    private func open(_ target: BotAPIRichMessage.RouteTarget) {
        guard let app = senderApp,
              BotAPIRichMessage.opens(target, purchaseRouteID: app.purchaseRouteID) else { return }
        if presenter?.openRouteWithStartParam(app, target.routeID, target.startParam) == true { return }
        actions.openLink(target.fallbackURL.absoluteString)
    }
}

/// A rich message's typed keyboard (`url`, `route`, `reply`), drawn in the
/// bubble where the v1.1 URL keyboard sits and instead of it. Held buttons
/// were removed before this view (`visibleKeyboard`).
struct BotAPIRichKeyboard: View {
    let row: ChatRow
    let kind: RoomKind
    let rows: [[BotAPIRichMessage.VisibleButton]]
    var isReplyActive = false

    @Environment(\.chatTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.chatActions) private var actions
    @Environment(\.appBotPresentation) private var app
    @Environment(\.appBotPresenter) private var presenter

    var body: some View {
        if let theme {
            keyboard(theme.design.kit)
        }
    }

    private func keyboard(_ kit: AtumKit) -> some View {
        let taps = BotAPIRichTaps(row: row, kind: kind, app: app, isReplyActive: isReplyActive,
                                  actions: actions, presenter: presenter)
        let context = taps.context
        let identifiedRows = BotAPIRichStableID.keyboardRows(rows, rowID: row.id)
        return VStack(spacing: kit.space(.s2)) {
            ForEach(identifiedRows) { rowEntry in
                HStack(spacing: kit.space(.s2)) {
                    ForEach(BotAPIRichStableID.buttons(rowEntry.value, scope: rowEntry.id)) { buttonEntry in
                        let visible = buttonEntry.value
                        // Re-judged with the per-row reply flag, so an older
                        // message's replies turn off as a newer one lands.
                        let enabled = BotAPIRichMessage.availability(of: visible.button, in: context) == .enabled
                        BotAPIRichButton(button: visible.button, enabled: enabled, compact: false) {
                            taps.perform(visible.button)
                        }
                        .accessibilityIdentifier("bot-api.button.\(row.id).\(rowEntry.index).\(buttonEntry.index)")
                    }
                }
            }
        }
        .tint(theme?.color("actionStrong", scheme))
        .padding(.horizontal, kit.space(.s2))
        .padding(.bottom, kit.space(.s2))
    }
}

/// One typed button, in the v1.1 keyboard's bordered style. A `url` or
/// `route` reads as a link to VoiceOver; a `reply` as a button.
private struct BotAPIRichButton: View {
    let button: BotAPIRichMessage.Button
    let enabled: Bool
    let compact: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: button.label)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(compact ? 1 : 2)
                .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 9))
        .disabled(!enabled)
        .accessibilityAddTraits(isLink ? .isLink : [])
    }

    private var isLink: Bool {
        if case .reply = button { return false }
        return true
    }
}

/// A rich message's cards under its bubble: a vertical stack, or a
/// horizontal carousel (a stack at accessibility text sizes, so nothing is
/// cut short). Calm Kit surfaces: `surface` with a hairline, ink words, the
/// app's accent only as a faint ring on a card that opens something.
struct BotAPIRichCardsAttachment: View {
    let row: ChatRow
    let kind: RoomKind
    var isReplyActive = false
    var leading: CGFloat = 0

    @Environment(\.chatTheme) private var theme
    @Environment(\.chatActions) private var actions
    @Environment(\.appBotPresentation) private var app
    @Environment(\.appBotPresenter) private var presenter
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static let cardWidth: CGFloat = 264
    static let stackWidth: CGFloat = 340

    var body: some View {
        if let theme, let rich = row.item.botAPI?.rich, !rich.cards.isEmpty, !row.item.isOwn,
           !row.item.isRedacted {
            let taps = BotAPIRichTaps(row: row, kind: kind, app: app, isReplyActive: isReplyActive,
                                      actions: actions, presenter: presenter)
            let accent = taps.senderApp?.brandAccentColor
            let identifiedCards = BotAPIRichStableID.cards(rich.cards, rowID: row.id)
            Group {
                if rich.layout == .carousel, rich.cards.count > 1, !dynamicTypeSize.isAccessibilitySize {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: theme.design.kit.space(.s2)) {
                            ForEach(identifiedCards) { entry in
                                BotAPIRichCardView(card: entry.value, cardKey: entry.id, index: entry.index,
                                                   rowID: row.id, taps: taps, accent: accent, design: theme.design)
                                    .frame(width: Self.cardWidth)
                            }
                        }
                        .scrollTargetLayout()
                        .padding(.leading, leading)
                    }
                    .scrollTargetBehavior(.viewAligned)
                    .scrollClipDisabled()
                } else {
                    VStack(alignment: .leading, spacing: theme.design.kit.space(.s2)) {
                        ForEach(identifiedCards) { entry in
                            BotAPIRichCardView(card: entry.value, cardKey: entry.id, index: entry.index,
                                               rowID: row.id, taps: taps, accent: accent, design: theme.design)
                        }
                    }
                    .frame(maxWidth: Self.stackWidth, alignment: .leading)
                    .padding(.leading, leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("bot-api.cards.\(row.id)")
        }
    }
}

private struct BotAPIRichCardView: View {
    let card: BotAPIRichMessage.Card
    let cardKey: String
    let index: Int
    let rowID: String
    let taps: BotAPIRichTaps
    let accent: Color?
    let design: LiveDesign

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var kit: AtumKit { design.kit }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: kit.phoneRadius(.lg), style: .continuous)
    }

    var body: some View {
        let context = taps.context
        let action = BotAPIRichMessage.visibleAction(of: card, in: context)
        let buttons = BotAPIRichMessage.visible(card.buttons, in: context)
        VStack(alignment: .leading, spacing: kit.space(.s3)) {
            if let action {
                Button { taps.perform(action) } label: { words }
                    .buttonStyle(BotAPIRichCardPressStyle(kit: kit, scheme: scheme))
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isLink)
                    .accessibilityIdentifier("bot-api.card.\(rowID).\(index)")
            } else {
                words
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("bot-api.card.\(rowID).\(index)")
            }
            if !buttons.isEmpty {
                VStack(spacing: kit.space(.s2)) {
                    ForEach(BotAPIRichStableID.buttons(buttons, scope: cardKey)) { buttonEntry in
                        let visible = buttonEntry.value
                        let enabled = BotAPIRichMessage.availability(of: visible.button, in: context) == .enabled
                        BotAPIRichButton(button: visible.button, enabled: enabled, compact: false) {
                            taps.perform(visible.button)
                        }
                        .accessibilityIdentifier("bot-api.card.\(rowID).\(index).button.\(buttonEntry.index)")
                    }
                }
                .tint(design.color("actionStrong", scheme: scheme))
            }
        }
        .padding(kit.space(.s3))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(kit.color(.surface, scheme: scheme)))
        .overlay(shape.strokeBorder(ring(hasAction: action != nil), lineWidth: 1))
        .atumKitElevation(.one, in: shape)
    }

    private func ring(hasAction: Bool) -> Color {
        if hasAction, let accent { return accent.opacity(0.55) }
        return kit.color(.line, scheme: scheme)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            if card.eyebrow != nil || card.badge != nil {
                HStack(alignment: .firstTextBaseline, spacing: kit.space(.s2)) {
                    if let eyebrow = card.eyebrow {
                        Text(verbatim: eyebrow)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(kit.color(.ink2, scheme: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if let badge = card.badge { BotAPIRichBadge(badge: badge, kit: kit) }
                }
            }
            Text(verbatim: card.title)
                .font(.headline)
                .foregroundStyle(kit.color(.ink, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle = card.subtitle {
                Text(verbatim: subtitle)
                    .font(.subheadline)
                    .foregroundStyle(kit.color(.ink2, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !card.fields.isEmpty {
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    ForEach(BotAPIRichStableID.fields(card.fields, scope: cardKey)) { fieldEntry in
                        fieldRow(fieldEntry.value)
                    }
                }
                .padding(.top, kit.space(.s1))
            }
            if let footer = card.footer {
                Text(verbatim: footer)
                    .font(.footnote)
                    .foregroundStyle(kit.color(.ink2, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
    }

    /// Label and value on one line; under each other at accessibility sizes.
    @ViewBuilder private func fieldRow(_ field: BotAPIRichMessage.Field) -> some View {
        let label = Text(verbatim: field.label)
            .font(.subheadline)
            .foregroundStyle(kit.color(.ink2, scheme: scheme))
        let value = Text(verbatim: field.value)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(kit.color(.ink, scheme: scheme))
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                label.fixedSize(horizontal: false, vertical: true)
                value.fixedSize(horizontal: false, vertical: true)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: kit.space(.s3)) {
                label.lineLimit(2)
                Spacer(minLength: 0)
                value.multilineTextAlignment(.trailing).lineLimit(3)
            }
        }
    }
}

/// A card's status capsule: one of four semantic tones from the Kit (`ok`,
/// `warn`, `danger`; neutral is the quiet fill), never an app colour.
private struct BotAPIRichBadge: View {
    let badge: BotAPIRichMessage.Badge
    let kit: AtumKit

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(verbatim: badge.text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(kit.color(ink, scheme: scheme))
            .padding(.horizontal, kit.space(.s2))
            .padding(.vertical, 2) // design-lint: allow: a badge capsule's half-step inset, as the Kit chip
            .background(Capsule().fill(kit.color(fill, scheme: scheme)))
            .fixedSize()
    }

    private var ink: AtumKit.ColorRole {
        switch badge.tone {
        case .neutral: .ink2
        case .positive: .ok
        case .warning: .warn
        case .critical: .danger
        }
    }

    private var fill: AtumKit.ColorRole {
        switch badge.tone {
        case .neutral: .fillQuiet
        case .positive: .okFill
        case .warning: .warnFill
        case .critical: .dangerFill
        }
    }
}

private struct BotAPIRichCardPressStyle: ButtonStyle {
    let kit: AtumKit
    let scheme: ColorScheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
