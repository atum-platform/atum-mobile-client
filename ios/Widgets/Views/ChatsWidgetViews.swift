import AtumExtensionCore
import SwiftUI
import WidgetKit

/// What a Chats family draws for an entry (widgets.md §2.4, §2.6, §2.7, §3.1). Resolution is
/// pure so tests can cover every family × state without a host. Every identity-free case carries
/// only `WidgetCountsContent`, which has no name, face or monogram.
enum ChatsLayout: Equatable {
    enum CountsStyle: Equatable, Sendable { case small, medium, large }

    case signedOut
    case empty(WidgetCountsContent)
    /// Identity-free system layout: StandBy, locked, identity unreadable or `.privacy` redaction.
    case counts(WidgetCountsContent, CountsStyle)
    case small(WidgetCountsContent, faces: [WidgetRosterChat])
    case medium(WidgetCountsContent, tiles: [WidgetRosterChat], slots: Int)
    case large(WidgetCountsContent, rows: [WidgetRosterChat])
    case accessoryInline(WidgetCountsContent)
    case accessoryCircular(WidgetCountsContent)
    case accessoryRectangular(WidgetCountsContent)

    var showsIdentity: Bool {
        switch self {
        case .small, .medium, .large: true
        default: false
        }
    }

    static func resolve(family: WidgetFamily, showsContainerBackground: Bool, redactionReasons: RedactionReasons,
                        dynamicTypeSize: DynamicTypeSize, entry: ChatsEntry) -> ChatsLayout {
        let counts = entry.counts
        switch family {
        case .accessoryInline: return .accessoryInline(counts)
        case .accessoryCircular: return .accessoryCircular(counts)
        case .accessoryRectangular: return .accessoryRectangular(counts)
        default: break
        }
        switch counts.status {
        case .signedOut: return .signedOut
        case .empty: return .empty(counts)
        case .ready: break
        }
        // StandBy: never a face, name or monogram.
        guard showsContainerBackground else { return .counts(counts, .small) }
        let style: CountsStyle = family == .systemLarge ? .large : family == .systemMedium ? .medium : .small
        // No readable roster, or unread counts with no Home rows (company-only unreads): the
        // identity-free counts layout shows the authoritative total instead of empty tiles.
        guard WidgetPrivacy.showsIdentity(redactionReasons: redactionReasons), let roster = entry.roster,
              !(roster.isEmpty && counts.total > 0) else {
            return .counts(counts, style)
        }
        let accessibilitySize = dynamicTypeSize >= .accessibility1
        switch style {
        case .small: return .small(counts, faces: Array(roster.prefix(3)))
        case .medium:
            let slots = accessibilitySize ? 3 : 4
            return .medium(counts, tiles: Array(roster.prefix(slots)), slots: slots)
        case .large: return .large(counts, rows: Array(roster.prefix(accessibilitySize ? 4 : 6)))
        }
    }
}

struct ChatsWidget: Widget {
    nonisolated static let kind = "com.atum.mobile.widget.chats"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: ChatsTimelineProvider()) { entry in
            ChatsWidgetView(entry: entry)
        }
        .configurationDisplayName(WidgetCopy.chats)
        .description(WidgetCopy.chatsDescription)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge,
                            .accessoryInline, .accessoryCircular, .accessoryRectangular])
    }
}

/// Reads the WidgetKit environment, then draws the resolved layout.
struct ChatsWidgetView: View {
    let entry: ChatsEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.showsWidgetContainerBackground) private var showsContainerBackground
    @Environment(\.redactionReasons) private var redactionReasons
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = ChatsLayout.resolve(family: family, showsContainerBackground: showsContainerBackground,
                                         redactionReasons: redactionReasons, dynamicTypeSize: dynamicTypeSize,
                                         entry: entry)
        ChatsLayoutView(layout: layout, now: entry.date)
            .redacted(reason: entry.isPlaceholder ? .placeholder : [])
            .widgetURL(WidgetRoute.home.url)
            .containerBackground(for: .widget) {
                if family.isAccessory { Color.clear } else { WidgetPalette.cell }
            }
    }
}

struct ChatsLayoutView: View {
    let layout: ChatsLayout
    let now: Date

    var body: some View {
        switch layout {
        case .signedOut:
            WidgetSignedOutView()
        case let .empty(counts):
            ChatsEmptyView(counts: counts, now: now)
        case let .counts(counts, style):
            ChatsCountsView(counts: counts, style: style, now: now)
        case let .small(counts, faces):
            PrivacyGate {
                ChatsSmallView(counts: counts, faces: faces)
            } fallback: {
                ChatsCountsView(counts: counts, style: .small, now: now)
            }
        case let .medium(counts, tiles, slots):
            PrivacyGate {
                ChatsMediumView(counts: counts, tiles: tiles, slots: slots, now: now)
            } fallback: {
                ChatsCountsView(counts: counts, style: .medium, now: now)
            }
        case let .large(counts, rows):
            PrivacyGate {
                ChatsLargeView(counts: counts, rows: rows, now: now)
            } fallback: {
                ChatsCountsView(counts: counts, style: .large, now: now)
            }
        case let .accessoryInline(counts):
            ChatsAccessoryInlineView(counts: counts)
        case let .accessoryCircular(counts):
            ChatsAccessoryCircularView(counts: counts)
        case let .accessoryRectangular(counts):
            ChatsAccessoryRectangularView(counts: counts)
        }
    }
}

// MARK: - Identity-free system layouts (take counts only)

/// The count block: `12 / Unread`, or `[check] All caught up` at zero.
struct ChatsCountBlock: View {
    let counts: WidgetCountsContent

    var body: some View {
        if counts.total == 0 {
            HStack(spacing: WidgetMetrics.caughtUpGap) {
                WidgetGlyph.check.image(size: WidgetMetrics.caughtUpGlyph)
                Text(WidgetCopy.allCaughtUp).font(WidgetType.caption).lineLimit(1)
            }
            .foregroundStyle(WidgetPalette.muted)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                WidgetCountText(total: counts.total)
                Text(WidgetCopy.unread)
                    .font(WidgetType.caption)
                    .foregroundStyle(WidgetPalette.muted)
                    .lineLimit(1)
            }
        }
    }
}

/// systemSmall in StandBy or without identity; medium stretches it; large centres it under a header.
struct ChatsCountsView: View {
    let counts: WidgetCountsContent
    let style: ChatsLayout.CountsStyle
    let now: Date

    var body: some View {
        Group {
            switch style {
            case .small, .medium:
                VStack(alignment: .leading, spacing: 0) {
                    WidgetHeader {
                        if counts.isOld { WidgetGlyph.clock.image(size: WidgetMetrics.staleGlyph).foregroundStyle(WidgetPalette.muted) }
                    }
                    Spacer(minLength: WidgetMetrics.smallCountSpacer)
                    ChatsCountBlock(counts: counts)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            case .large:
                VStack(spacing: 0) {
                    ChatsTotalHeader(counts: counts, now: now, showsUpdated: false)
                    Spacer(minLength: WidgetMetrics.largeHeaderGap)
                    ChatsCountBlock(counts: counts)
                    Spacer(minLength: 0)
                    if counts.isOld { WidgetUpdatedLabel(observedAt: counts.observedAt, now: now) }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(WidgetCopy.a11yChatsUnread(counts.total)))
    }
}

struct ChatsEmptyView: View {
    let counts: WidgetCountsContent
    let now: Date

    var body: some View {
        VStack(spacing: 0) {
            WidgetHeader { EmptyView() }
            Spacer(minLength: 0)
            Text(WidgetCopy.noMessages)
                .font(WidgetType.caption)
                .foregroundStyle(WidgetPalette.muted)
                .multilineTextAlignment(.center)
            Spacer(minLength: 0)
        }
    }
}

/// The header with the total pill (hidden at 0), or `Updated <time>` when old (medium).
struct ChatsTotalHeader: View {
    let counts: WidgetCountsContent
    let now: Date
    let showsUpdated: Bool

    var body: some View {
        WidgetHeader {
            if showsUpdated && counts.isOld {
                WidgetUpdatedLabel(observedAt: counts.observedAt, now: now)
            } else if counts.total > 0 {
                WidgetBadgeView(mark: .count(counts.total))
            }
        }
    }
}

/// Signed out, shared by every system family of both widgets.
struct WidgetSignedOutView: View {
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        VStack(spacing: WidgetMetrics.signedOutSpacing) {
            WidgetGlyph.chats.image(size: WidgetMetrics.signedOutGlyph)
                .foregroundStyle(WidgetPalette.ink)
                .widgetAccentable()
            Text(WidgetCopy.signIn)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(renderingMode.contentStyle(WidgetPalette.onInk))
                .lineLimit(1)
                .padding(.horizontal, WidgetMetrics.signInPadding)
                .frame(height: WidgetMetrics.signInHeight)
                .background { Capsule().fill(WidgetPalette.ink).widgetAccentable() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .widgetURL(WidgetRoute.home.url)
    }
}

// MARK: - Home Screen layouts (identity, privacy-sensitive)

struct ChatsSmallView: View {
    let counts: WidgetCountsContent
    let faces: [WidgetRosterChat]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WidgetHeader {
                if counts.isOld { WidgetGlyph.clock.image(size: WidgetMetrics.staleGlyph).foregroundStyle(WidgetPalette.muted) }
            }
            Spacer(minLength: WidgetMetrics.smallCountSpacer)
            ChatsCountBlock(counts: counts)
            if !faces.isEmpty {
                // Faces give way from 3 to 2 to 1 before the count is ever squeezed.
                ViewThatFits(in: .horizontal) {
                    faceRow(faces.prefix(3))
                    faceRow(faces.prefix(2))
                    faceRow(faces.prefix(1))
                }
                .padding(.top, WidgetMetrics.smallFacesTop)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        // One element, like `ChatsCountsView`: the header's `Chats` is not announced twice.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(WidgetCopy.a11yChatsUnread(counts.total)))
    }

    private func faceRow(_ faces: ArraySlice<WidgetRosterChat>) -> some View {
        HStack(spacing: WidgetMetrics.smallFaceOverlap) {
            ForEach(faces) { WidgetFace(chat: $0, size: WidgetMetrics.smallFace, ring: true) }
        }
    }
}

struct ChatsMediumView: View {
    let counts: WidgetCountsContent
    let tiles: [WidgetRosterChat]
    let slots: Int
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ChatsTotalHeader(counts: counts, now: now, showsUpdated: true)
            Spacer(minLength: WidgetMetrics.mediumHeaderGap)
            HStack(alignment: .top, spacing: WidgetMetrics.mediumTileSpacing) {
                ForEach(0..<slots, id: \.self) { index in
                    if index < tiles.count {
                        ChatsTile(chat: tiles[index])
                    } else {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }
}

struct ChatsTile: View {
    let chat: WidgetRosterChat

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        Link(destination: chat.route.url) {
            VStack(spacing: WidgetMetrics.mediumNameGap) {
                WidgetFace(chat: chat, size: WidgetMetrics.mediumFace)
                    .overlay(alignment: .topTrailing) {
                        WidgetBadgeView(mark: chat.mark)
                            .offset(WidgetMetrics.badgeOffset)
                    }
                Text(verbatim: chat.name)
                    .font(WidgetType.tileName)
                    .foregroundStyle(renderingMode.contentStyle(WidgetPalette.ink))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.center)
                    .privacySensitive()
                    .layoutPriority(0)
            }
            .frame(maxWidth: .infinity)
        }
        .widgetChatAccessibility(name: chat.name, mark: chat.mark)
    }
}

struct ChatsLargeView: View {
    let counts: WidgetCountsContent
    let rows: [WidgetRosterChat]
    let now: Date

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ChatsTotalHeader(counts: counts, now: now, showsUpdated: false)
                .padding(.bottom, WidgetMetrics.largeHeaderGap)
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, chat in
                if index > 0 {
                    Rectangle()
                        .fill(renderingMode == .accented
                              ? AnyShapeStyle(.primary.opacity(WidgetMetrics.accentedSeparatorOpacity))
                              : AnyShapeStyle(WidgetPalette.separator))
                        .frame(height: WidgetMetrics.hairline)
                        .padding(.leading, WidgetMetrics.largeSeparatorInset)
                }
                ChatsRow(chat: chat, now: now)
            }
            Spacer(minLength: 0)
            if counts.isOld { WidgetUpdatedLabel(observedAt: counts.observedAt, now: now) }
        }
    }
}

struct ChatsRow: View {
    let chat: WidgetRosterChat
    let now: Date

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        Link(destination: chat.route.url) {
            HStack(spacing: WidgetMetrics.largeRowGap) {
                WidgetFace(chat: chat, size: WidgetMetrics.largeFace)
                Text(verbatim: chat.name)
                    .font(WidgetType.name)
                    .foregroundStyle(renderingMode.contentStyle(WidgetPalette.ink))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .privacySensitive()
                    .layoutPriority(0)
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: WidgetMetrics.largeTrailingSpacing) {
                    if let latest = chat.latestEventAt {
                        WidgetFormat.timeText(latest, now: now)
                            .font(WidgetType.caption)
                            .foregroundStyle(WidgetPalette.muted)
                            .lineLimit(1)
                    }
                    WidgetBadgeView(mark: chat.mark)
                }
            }
            .frame(height: WidgetMetrics.largeRowHeight)
        }
        .widgetChatAccessibility(name: chat.name, mark: chat.mark)
    }
}

// MARK: - Lock Screen accessories (take counts only)

struct ChatsAccessoryInlineView: View {
    let counts: WidgetCountsContent

    @Environment(\.locale) private var locale

    var body: some View {
        Label {
            switch counts.status {
            case .signedOut: Text(WidgetCopy.atum)
            case .empty: Text(WidgetCopy.allCaughtUp)
            case .ready:
                counts.total == 0 ? Text(WidgetCopy.allCaughtUp) : Text(WidgetCopy.unreadCount(counts.total, locale: locale))
            }
        } icon: {
            Image(WidgetGlyph.chats.rawValue).renderingMode(.template)
        }
        .accessibilityLabel(WidgetAccessibility.chatsLabel(counts))
    }
}

struct ChatsAccessoryCircularView: View {
    let counts: WidgetCountsContent

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            switch counts.status {
            case .signedOut:
                WidgetGlyph.chats.image(size: WidgetMetrics.accessoryStateGlyph)
            case .empty:
                WidgetGlyph.check.image(size: WidgetMetrics.accessoryStateGlyph)
            case .ready where counts.total == 0:
                WidgetGlyph.check.image(size: WidgetMetrics.accessoryStateGlyph)
            case .ready:
                VStack(spacing: 0) {
                    WidgetGlyph.chats.image(size: WidgetMetrics.accessoryGlyph)
                    Text(verbatim: WidgetFormat.count(counts.total))
                        .font(WidgetType.accessoryCount)
                        .lineLimit(1)
                        .minimumScaleFactor(WidgetMetrics.accessoryCountScale)
                        .layoutPriority(2)
                }
            }
        }
        .widgetAccentable()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(WidgetAccessibility.chatsLabel(counts))
    }
}

struct ChatsAccessoryRectangularView: View {
    let counts: WidgetCountsContent

    @Environment(\.locale) private var locale

    var body: some View {
        HStack(alignment: .top, spacing: WidgetMetrics.accessoryRowSpacing) {
            WidgetGlyph.chats.image(size: WidgetMetrics.accessoryGlyph)
                .widgetAccentable()
            VStack(alignment: .leading, spacing: 0) {
                Text(counts.status == .signedOut ? WidgetCopy.atum : WidgetCopy.chats)
                    .font(.headline)
                    .lineLimit(1)
                    .widgetAccentable()
                Group {
                    switch counts.status {
                    case .signedOut: Text(WidgetCopy.signedOut)
                    case .empty: Text(WidgetCopy.noMessages)
                    case .ready:
                        counts.total == 0 ? Text(WidgetCopy.allCaughtUp) : Text(WidgetCopy.unreadCount(counts.total, locale: locale))
                    }
                }
                .font(.caption)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(WidgetAccessibility.chatsLabel(counts))
    }
}

// MARK: - Accessibility copy

/// Identity-free labels name no person (widgets.md §2.6).
enum WidgetAccessibility {
    static func chatsLabel(_ counts: WidgetCountsContent) -> Text {
        switch counts.status {
        case .signedOut: Text(WidgetCopy.signedOut)
        case .empty, .ready: Text(WidgetCopy.a11yChatsUnread(counts.total))
        }
    }

    static func chatLabel(mark: WidgetSnapshot.Mark) -> Text {
        mark == .none ? Text(WidgetCopy.chat) : Text(WidgetCopy.a11yChatUnread)
    }

    /// Home Screen tiles, rows and the Chat face: "{name}, {n} unread" (export key `a11yNamedUnread`).
    static func namedUnread(_ name: String, _ count: Int, locale: Locale = .current) -> String {
        String(localized: LocalizedStringResource(
            "shared.matrix-phone-widget-copy.copy.a11yNamedUnread", defaultValue: "\(name), \(count) unread",
            table: "WidgetLocalizable", locale: locale
        ))
    }
}

extension View {
    /// One accessibility element per Home Screen chat. Only Home Screen families call this.
    func widgetChatAccessibility(name: String, mark: WidgetSnapshot.Mark) -> some View {
        modifier(WidgetChatAccessibility(name: name, mark: mark))
    }
}

private struct WidgetChatAccessibility: ViewModifier {
    let name: String
    let mark: WidgetSnapshot.Mark

    func body(content: Content) -> some View {
        switch mark {
        case let .mention(count), let .count(count):
            content.accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(WidgetAccessibility.namedUnread(name, count)))
        case .dot, .quietDot:
            content.accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: name))
                .accessibilityValue(Text(WidgetCopy.unread))
        case .none:
            content.accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: name))
        }
    }
}

extension WidgetFamily {
    var isAccessory: Bool {
        switch self {
        case .accessoryInline, .accessoryCircular, .accessoryRectangular: true
        default: false
        }
    }
}
