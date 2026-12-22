import AtumChat
import SwiftUI

/// Deterministic, collision-safe identifiers for Bot API rich cards, keyboards,
/// buttons, and fields.
enum BotAPIRichStableID {
    struct Entry<Value>: Identifiable {
        let id: String
        let index: Int
        let value: Value
    }

    static func cards(_ cards: [BotAPIRichMessage.Card], rowID: String) -> [Entry<BotAPIRichMessage.Card>] {
        indexed(cards, prefix: rowID) { card in
            if let declared = card.id, !declared.isEmpty { return "id:\(declared)" }
            return "card:\(card.title)|\(card.eyebrow ?? "")|\(card.subtitle ?? "")"
        }
    }

    static func buttons(_ buttons: [BotAPIRichMessage.VisibleButton],
                        scope: String) -> [Entry<BotAPIRichMessage.VisibleButton>] {
        indexed(buttons, prefix: scope) { buttonKey($0.button) }
    }

    static func keyboardRows(_ rows: [[BotAPIRichMessage.VisibleButton]],
                             rowID: String) -> [Entry<[BotAPIRichMessage.VisibleButton]>] {
        indexed(rows, prefix: rowID) { "row:" + $0.map { buttonKey($0.button) }.joined(separator: ",") }
    }

    static func fields(_ fields: [BotAPIRichMessage.Field], scope: String) -> [Entry<BotAPIRichMessage.Field>] {
        indexed(fields, prefix: scope) { "field:\($0.label)=\($0.value)" }
    }

    private static func indexed<T>(_ items: [T], prefix: String, key: (T) -> String) -> [Entry<T>] {
        var counts = [String: Int]()
        return items.enumerated().map { index, item in
            let base = key(item)
            let seen = counts[base, default: 0]
            counts[base] = seen + 1
            return Entry(id: "\(prefix)|\(base)#\(seen)", index: index, value: item)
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

@MainActor
struct BotAPIRichTaps {
    let row: ChatRow
    let kind: RoomKind
    let app: AppBotPresentation?
    var isReplyActive = false
    var actions = ChatActions.none
    var presenter: AppBotPresenter?

    static func senderApp(row: ChatRow, kind: RoomKind, app: AppBotPresentation?) -> AppBotPresentation? {
        guard kind == .appBot, !row.item.isOwn, let app, !app.botUserID.isEmpty,
              app.botUserID == row.item.sender else { return nil }
        return app
    }

    var senderApp: AppBotPresentation? { Self.senderApp(row: row, kind: kind, app: app) }

    var context: BotAPIRichMessage.DisplayContext {
        let app = senderApp
        return .init(purchaseRouteID: app?.purchaseRouteID, acceptsReplies: app != nil && isReplyActive, knowsApp: app != nil)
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
        case let .route(target): open(target)
        }
    }

    private func open(_ target: BotAPIRichMessage.RouteTarget) {
        guard let app = senderApp, BotAPIRichMessage.opens(target, purchaseRouteID: app.purchaseRouteID) else { return }
        if presenter?.openRouteWithStartParam(app, target.routeID, target.startParam) == true { return }
        actions.openLink(target.fallbackURL.absoluteString)
    }
}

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
            let kit = theme.design.kit
            let taps = BotAPIRichTaps(row: row, kind: kind, app: app, isReplyActive: isReplyActive,
                                      actions: actions, presenter: presenter)
            let context = taps.context
            VStack(spacing: kit.space(.s2)) {
                ForEach(BotAPIRichStableID.keyboardRows(rows, rowID: row.id)) { rowEntry in
                    HStack(spacing: kit.space(.s2)) {
                        ForEach(BotAPIRichStableID.buttons(rowEntry.value, scope: rowEntry.id)) { buttonEntry in
                            let visible = buttonEntry.value
                            let enabled = BotAPIRichMessage.availability(of: visible.button, in: context) == .enabled
                            BotAPIRichButton(button: visible.button, enabled: enabled, compact: false) {
                                taps.perform(visible.button)
                            }
                            .accessibilityIdentifier("bot-api.button.\(row.id).\(rowEntry.index).\(buttonEntry.index)")
                        }
                    }
                }
            }
            .tint(theme.color("actionStrong", scheme))
            .padding(.horizontal, kit.space(.s2))
            .padding(.bottom, kit.space(.s2))
        }
    }
}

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

    private var isLink: Bool { if case .reply = button { return false }; return true }
}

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
        if let theme, let rich = row.item.botAPI?.rich, !rich.cards.isEmpty, !row.item.isOwn, !row.item.isRedacted {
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
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: kit.phoneRadius(.lg), style: .continuous) }

    var body: some View {
        let context = taps.context
        let action = BotAPIRichMessage.visibleAction(of: card, in: context)
        let buttons = BotAPIRichMessage.visible(card.buttons, in: context)
        VStack(alignment: .leading, spacing: kit.space(.s3)) {
            if let action {
                Button { taps.perform(action) } label: { words }
                    .buttonStyle(BotAPIRichCardPressStyle())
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
        .overlay(shape.strokeBorder(action != nil ? (accent?.opacity(0.55) ?? kit.color(.line, scheme: scheme))
                                                  : kit.color(.line, scheme: scheme), lineWidth: 1))
        .atumKitElevation(.one, in: shape)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            if card.eyebrow != nil || card.badge != nil {
                HStack(alignment: .firstTextBaseline, spacing: kit.space(.s2)) {
                    if let eyebrow = card.eyebrow {
                        Text(verbatim: eyebrow).font(.caption.weight(.semibold))
                            .foregroundStyle(kit.color(.ink2, scheme: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if let badge = card.badge { BotAPIRichBadge(badge: badge, kit: kit) }
                }
            }
            Text(verbatim: card.title).font(.headline).foregroundStyle(kit.color(.ink, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle = card.subtitle {
                Text(verbatim: subtitle).font(.subheadline).foregroundStyle(kit.color(.ink2, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !card.fields.isEmpty {
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    ForEach(BotAPIRichStableID.fields(card.fields, scope: cardKey)) { fieldRow($0.value) }
                }
                .padding(.top, kit.space(.s1))
            }
            if let footer = card.footer {
                Text(verbatim: footer).font(.footnote).foregroundStyle(kit.color(.ink2, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
    }

    @ViewBuilder private func fieldRow(_ field: BotAPIRichMessage.Field) -> some View {
        let label = Text(verbatim: field.label).font(.subheadline).foregroundStyle(kit.color(.ink2, scheme: scheme))
        let value = Text(verbatim: field.value).font(.subheadline.weight(.semibold)).foregroundStyle(kit.color(.ink, scheme: scheme))
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                label.fixedSize(horizontal: false, vertical: true)
                value.fixedSize(horizontal: false, vertical: true)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: kit.space(.s3)) {
                label.lineLimit(2); Spacer(minLength: 0); value.multilineTextAlignment(.trailing).lineLimit(3)
            }
        }
    }
}

private struct BotAPIRichBadge: View {
    let badge: BotAPIRichMessage.Badge
    let kit: AtumKit
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let (ink, fill): (AtumKit.ColorRole, AtumKit.ColorRole) = switch badge.tone {
        case .neutral: (.ink2, .fillQuiet)
        case .positive: (.ok, .okFill)
        case .warning: (.warn, .warnFill)
        case .critical: (.danger, .dangerFill)
        }
        Text(verbatim: badge.text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(kit.color(ink, scheme: scheme))
            .padding(.horizontal, kit.space(.s2))
            .padding(.vertical, 2) // design-lint: allow: a badge capsule's half-step inset, as the Kit chip
            .background(Capsule().fill(kit.color(fill, scheme: scheme)))
            .fixedSize()
    }
}

private struct BotAPIRichCardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle()).opacity(configuration.isPressed ? 0.6 : 1)
    }
}
