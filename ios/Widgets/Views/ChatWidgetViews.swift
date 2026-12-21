import AtumExtensionCore
import SwiftUI
import WidgetKit

/// Lock-safe content of the configured chat: an opaque room key, its mark and freshness.
struct ChatGlyphContent: Equatable, Sendable {
    let roomKey: String
    let mark: WidgetSnapshot.Mark
    let isOld: Bool

    var route: WidgetRoute { .chat(roomKey: roomKey) }
}

/// What the Chat widget draws (widgets.md §2.5). Identity-free cases carry no name or face.
enum ChatLayout: Equatable {
    case signedOut(accessory: Bool)
    case missing(accessory: Bool)
    case glyph(ChatGlyphContent, accessory: Bool)
    case face(ChatGlyphContent, WidgetRosterChat)

    var showsIdentity: Bool {
        if case .face = self { return true }
        return false
    }

    var route: WidgetRoute {
        switch self {
        case .signedOut, .missing: .home
        case let .glyph(content, _), let .face(content, _): content.route
        }
    }

    static func resolve(family: WidgetFamily, showsContainerBackground: Bool, redactionReasons: RedactionReasons,
                        entry: ChatEntry) -> ChatLayout {
        let accessory = family.isAccessory
        guard entry.counts.status != .signedOut else { return .signedOut(accessory: accessory) }
        guard let target = entry.target else { return .missing(accessory: accessory) }
        let content = ChatGlyphContent(roomKey: target.roomKey, mark: target.mark, isOld: entry.counts.isOld)
        guard !accessory, showsContainerBackground, WidgetPrivacy.showsIdentity(redactionReasons: redactionReasons),
              let identity = target.identity else {
            return .glyph(content, accessory: accessory)
        }
        return .face(content, identity)
    }
}

struct ChatWidget: Widget {
    nonisolated static let kind = "com.atum.mobile.widget.chat"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: Self.kind, intent: SelectChatIntent.self, provider: ChatTimelineProvider()) { entry in
            ChatWidgetView(entry: entry)
        }
        .configurationDisplayName(WidgetCopy.chat)
        .description(WidgetCopy.chatDescription)
        .supportedFamilies([.systemSmall, .accessoryCircular])
    }
}

struct ChatWidgetView: View {
    let entry: ChatEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.showsWidgetContainerBackground) private var showsContainerBackground
    @Environment(\.redactionReasons) private var redactionReasons

    var body: some View {
        let layout = ChatLayout.resolve(family: family, showsContainerBackground: showsContainerBackground,
                                        redactionReasons: redactionReasons, entry: entry)
        ChatLayoutView(layout: layout)
            .redacted(reason: entry.isPlaceholder ? .placeholder : [])
            .widgetURL(layout.route.url)
            .containerBackground(for: .widget) {
                if family.isAccessory { Color.clear } else { WidgetPalette.cell }
            }
    }
}

struct ChatLayoutView: View {
    let layout: ChatLayout

    var body: some View {
        switch layout {
        case .signedOut(accessory: false):
            WidgetSignedOutView()
        case .signedOut(accessory: true):
            ZStack {
                AccessoryWidgetBackground()
                WidgetGlyph.chat.image(size: WidgetMetrics.accessoryStateGlyph)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(WidgetCopy.signedOut))
        case let .missing(accessory):
            ChatMissingView(accessory: accessory)
        case let .glyph(content, accessory: true):
            ZStack {
                AccessoryWidgetBackground()
                WidgetGlyphBadge(mark: content.mark, size: WidgetMetrics.accessoryChatGlyph, accessory: true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(WidgetAccessibility.chatLabel(mark: content.mark))
        case let .glyph(content, accessory: false):
            ChatGlyphView(content: content)
        case let .face(content, chat):
            PrivacyGate {
                ChatFaceView(content: content, chat: chat)
            } fallback: {
                ChatGlyphView(content: content)
            }
        }
    }
}

/// StandBy, locked or identity unreadable: glyph badge and the localized `Chat`, no name.
struct ChatGlyphView: View {
    let content: ChatGlyphContent

    var body: some View {
        VStack(spacing: WidgetMetrics.chatNameGap) {
            WidgetGlyphBadge(mark: content.mark, size: WidgetMetrics.chatGlyph, accessory: false)
                .foregroundStyle(WidgetPalette.ink)
            Text(WidgetCopy.chat)
                .font(WidgetType.caption)
                .foregroundStyle(WidgetPalette.muted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) { ChatStaleMark(isOld: content.isOld) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(WidgetAccessibility.chatLabel(mark: content.mark))
    }
}

struct ChatFaceView: View {
    let content: ChatGlyphContent
    let chat: WidgetRosterChat

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        VStack(spacing: WidgetMetrics.chatNameGap) {
            WidgetFace(chat: chat, size: WidgetMetrics.chatFace)
                .overlay(alignment: .topTrailing) {
                    WidgetBadgeView(mark: chat.mark).offset(WidgetMetrics.badgeOffset)
                }
            Text(verbatim: chat.name)
                .font(WidgetType.name)
                .foregroundStyle(renderingMode.contentStyle(WidgetPalette.ink))
                .lineLimit(2)
                .truncationMode(.tail)
                .multilineTextAlignment(.center)
                .privacySensitive()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) { ChatStaleMark(isOld: content.isOld) }
        .widgetChatAccessibility(name: chat.name, mark: chat.mark)
    }
}

struct ChatMissingView: View {
    let accessory: Bool

    var body: some View {
        Group {
            if accessory {
                ZStack {
                    AccessoryWidgetBackground()
                    WidgetGlyph.chat.image(size: WidgetMetrics.accessoryChatGlyph)
                }
            } else {
                VStack(spacing: WidgetMetrics.chatNameGap) {
                    WidgetGlyph.chat.image(size: WidgetMetrics.missingGlyph)
                    Text(WidgetCopy.chooseChat)
                        .font(WidgetType.caption)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(WidgetPalette.muted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(WidgetCopy.chooseChat))
    }
}

struct ChatStaleMark: View {
    let isOld: Bool

    var body: some View {
        if isOld {
            WidgetGlyph.clock.image(size: WidgetMetrics.staleGlyph)
                .foregroundStyle(WidgetPalette.muted)
        }
    }
}
