import AtumChat
import AtumNativeAPI
import SwiftUI
import UIKit
import WidgetKit

/// The generated `WidgetColors` asset catalog (widgets.md §2.3). Values come from the
/// effective Atum Kit palette via `scripts/generate-widget-assets.py`; views never hard-code a colour.
enum WidgetPalette {
    enum Token: String, CaseIterable, Sendable {
        case cell = "WidgetCell"
        case ink = "WidgetInk"
        case onInk = "WidgetOnInk"
        case muted = "WidgetMuted"
        case danger = "WidgetDanger"
        case onDanger = "WidgetOnDanger"
        case separator = "WidgetSeparator"

        var color: Color { Color(rawValue) }
    }

    static var cell: Color { Token.cell.color }
    static var ink: Color { Token.ink.color }
    static var onInk: Color { Token.onInk.color }
    static var muted: Color { Token.muted.color }
    static var danger: Color { Token.danger.color }
    static var onDanger: Color { Token.onDanger.color }
    static var separator: Color { Token.separator.color }
}

/// The Phosphor symbolsets the foundation copied into the extension's catalog.
enum WidgetGlyph: String, CaseIterable, Sendable {
    case chats = "ph.chats-circle"
    case chat = "ph.chat-circle"
    case microphone = "ph.microphone"
    case check = "ph.check"
    case clock = "ph.clock"

    func image(size: CGFloat) -> some View {
        Image(rawValue)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Type tokens (widgets.md §2.3). System text styles keep Dynamic Type on.
enum WidgetType {
    static let title = Font.subheadline.weight(.semibold)
    static let count = Font.system(size: 40, weight: .semibold).monospacedDigit()
    static let name = Font.subheadline.weight(.semibold)
    static let tileName = Font.caption2.weight(.medium)
    static let caption = Font.caption
    static let pill = Font.caption.weight(.semibold).monospacedDigit()
    static let accessoryCount = Font.system(size: 20, weight: .semibold).monospacedDigit()
}

/// Every fixed number in the widget layouts, named after the plan's diagrams.
enum WidgetMetrics {
    static let headerHeight: CGFloat = 20
    static let headerGlyph: CGFloat = 16
    static let headerGap: CGFloat = 6
    static let staleGlyph: CGFloat = 12
    static let caughtUpGlyph: CGFloat = 14
    static let caughtUpGap: CGFloat = 4
    static let smallFace: CGFloat = 28
    static let smallFaceOverlap: CGFloat = -8
    static let faceRing: CGFloat = 2
    static let smallFacesTop: CGFloat = 8
    static let smallCountSpacer: CGFloat = 8
    static let mediumHeaderGap: CGFloat = 12
    static let mediumFace: CGFloat = 52
    static let mediumTileSpacing: CGFloat = 8
    static let mediumNameGap: CGFloat = 6
    static let largeHeaderGap: CGFloat = 8
    static let largeFace: CGFloat = 36
    static let largeRowHeight: CGFloat = 48
    static let largeRowGap: CGFloat = 12
    static let largeTrailingSpacing: CGFloat = 4
    static let largeSeparatorInset: CGFloat = 48
    static let hairline: CGFloat = 0.5
    static let chatFace: CGFloat = 64
    static let chatNameGap: CGFloat = 8
    static let chatGlyph: CGFloat = 40
    static let missingGlyph: CGFloat = 28
    static let badgeOffset = CGSize(width: 4, height: -4)
    static let pillPadding: CGFloat = 6
    static let pillMinimum: CGFloat = 20
    static let dot: CGFloat = 10
    static let quietDot: CGFloat = 8
    static let glyphDotInset: CGFloat = 2
    static let glyphDotAccessory: CGFloat = 8
    static let glyphDotSystem: CGFloat = 10
    static let signedOutSpacing: CGFloat = 10
    static let signedOutGlyph: CGFloat = 28
    static let signInHeight: CGFloat = 32
    static let signInPadding: CGFloat = 14
    static let accessoryGlyph: CGFloat = 14
    static let accessoryStateGlyph: CGFloat = 18
    static let accessoryChatGlyph: CGFloat = 22
    static let accessoryRowSpacing: CGFloat = 6
    static let countScale: CGFloat = 0.6
    static let accessoryCountScale: CGFloat = 0.5
    static let monogramFill: Double = 0.18
    static let monogramScale: CGFloat = 0.42
    static let accentedSeparatorOpacity: Double = 0.25
}

/// Display rules shared by every family.
enum WidgetFormat {
    /// The count is never truncated: 99 and under print as they are, anything more is `99+`.
    static func count(_ total: Int) -> String { Badge.pillText(total) }

    /// widgets.md §2.4: today → time, within 6 days → weekday, older → day + month. Never relative.
    enum TimeStyle: Equatable, Sendable { case time, weekday, dayMonth }

    static func timeStyle(for date: Date, now: Date, calendar: Calendar = .current) -> TimeStyle {
        if calendar.isDate(date, inSameDayAs: now) { return .time }
        let startOfToday = calendar.startOfDay(for: now)
        let startOfDate = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: startOfDate, to: startOfToday).day ?? .max
        return (0...6).contains(days) ? .weekday : .dayMonth
    }

    static func timeText(_ date: Date, now: Date) -> Text {
        switch timeStyle(for: date, now: now) {
        case .time: Text(date, format: .dateTime.hour().minute())
        case .weekday: Text(date, format: .dateTime.weekday(.abbreviated))
        case .dayMonth: Text(date, format: .dateTime.day().month(.abbreviated))
        }
    }

    static func timeString(_ date: Date, now: Date, locale: Locale = .current) -> String {
        switch timeStyle(for: date, now: now) {
        case .time: date.formatted(.dateTime.hour().minute().locale(locale))
        case .weekday: date.formatted(.dateTime.weekday(.abbreviated).locale(locale))
        case .dayMonth: date.formatted(.dateTime.day().month(.abbreviated).locale(locale))
        }
    }

    /// The first grapheme of a name for the monogram face.
    static func monogram(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? ""
    }
}

// MARK: - Shared components

/// Port of `HomeBadgeView` for the extension (widgets.md §2.3).
struct WidgetBadgeView: View {
    let mark: WidgetSnapshot.Mark

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        switch mark {
        case let .mention(count): pill(count, fill: WidgetPalette.danger, text: WidgetPalette.onDanger)
        case let .count(count): pill(count, fill: WidgetPalette.ink, text: WidgetPalette.onInk)
        case .dot:
            Circle().fill(WidgetPalette.ink)
                .frame(width: WidgetMetrics.dot, height: WidgetMetrics.dot)
                .widgetAccentable()
        case .quietDot:
            Circle().fill(WidgetPalette.muted)
                .frame(width: WidgetMetrics.quietDot, height: WidgetMetrics.quietDot)
        case .none:
            EmptyView()
        }
    }

    private func pill(_ count: Int, fill: Color, text: Color) -> some View {
        Text(verbatim: Badge.pillText(count))
            .font(WidgetType.pill)
            .foregroundStyle(renderingMode.contentStyle(text))
            .lineLimit(1)
            .padding(.horizontal, WidgetMetrics.pillPadding)
            .frame(minWidth: WidgetMetrics.pillMinimum, minHeight: WidgetMetrics.pillMinimum)
            .background {
                Capsule().fill(fill).widgetAccentable()
            }
    }
}

/// Identity-free glyph with an unread dot. It never shows a number of its own.
/// Lock Screen accessories render `.vibrant`, so the accessory dot stays monochrome
/// (`.primary` / `.secondary`) instead of using explicit palette colours (widgets.md §2.6).
struct WidgetGlyphBadge: View {
    let mark: WidgetSnapshot.Mark
    let size: CGFloat
    let accessory: Bool

    var body: some View {
        WidgetGlyph.chat.image(size: size)
            .overlay(alignment: .topTrailing) {
                if mark != .none {
                    let dot = accessory ? WidgetMetrics.glyphDotAccessory : WidgetMetrics.glyphDotSystem
                    Circle()
                        .fill(dotStyle)
                        .frame(width: dot, height: dot)
                        .padding(WidgetMetrics.glyphDotInset)
                        .widgetAccentable()
                }
            }
            .widgetAccentable()
    }

    private var dotStyle: AnyShapeStyle {
        let quiet = mark == .quietDot
        if accessory { return quiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary) }
        return AnyShapeStyle(quiet ? WidgetPalette.muted : WidgetPalette.ink)
    }
}

extension WidgetRenderingMode {
    /// widgets.md §2.6: text drawn in an explicit palette colour loses contrast over tinted and
    /// clear Liquid Glass, so `.accented` rendering uses `.primary` instead.
    var usesPrimaryContent: Bool { self == .accented }

    func contentStyle(_ fullColor: Color) -> AnyShapeStyle {
        usesPrimaryContent ? AnyShapeStyle(.primary) : AnyShapeStyle(fullColor)
    }
}

/// A Home Screen face: the app-drawn PNG, or a monogram when the face is missing.
struct WidgetFace: View {
    let chat: WidgetRosterChat
    let size: CGFloat
    var ring: Bool = false

    var body: some View {
        face
            .frame(width: size, height: size)
            .overlay {
                if ring { Circle().stroke(WidgetPalette.cell, lineWidth: WidgetMetrics.faceRing) }
            }
            .privacySensitive()
            .accessibilityHidden(true)
    }

    @ViewBuilder private var face: some View {
        if let image = chat.face {
            // Faces stay desaturated in tinted and clear rendering (widgets.md §2.6).
            if chat.clipsFace {
                Image(uiImage: image).resizable().widgetAccentedRenderingMode(.desaturated)
                    .scaledToFill().clipShape(Circle())
            } else {
                Image(uiImage: image).resizable().widgetAccentedRenderingMode(.desaturated).scaledToFit()
            }
        } else {
            Circle()
                .fill(WidgetPalette.muted.opacity(WidgetMetrics.monogramFill))
                .overlay {
                    Text(verbatim: WidgetFormat.monogram(chat.name))
                        .font(.system(size: size * WidgetMetrics.monogramScale, weight: .semibold))
                        .foregroundStyle(WidgetPalette.ink)
                }
        }
    }
}

/// The never-truncated count (layout priority 2, scale to 0.6, `99+` cap).
struct WidgetCountText: View {
    let total: Int

    var body: some View {
        Text(verbatim: WidgetFormat.count(total))
            .font(WidgetType.count)
            .foregroundStyle(WidgetPalette.ink)
            .lineLimit(1)
            .minimumScaleFactor(WidgetMetrics.countScale)
            .layoutPriority(2)
            .widgetAccentable()
    }
}

/// `[ph.clock 12] Updated <time>` for old data (widgets.md §2.7). Dropped first when space runs out.
struct WidgetUpdatedLabel: View {
    let observedAt: Date?
    let now: Date

    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: WidgetMetrics.caughtUpGap) {
            WidgetGlyph.clock.image(size: WidgetMetrics.staleGlyph)
            if let observedAt {
                Text(WidgetCopy.updatedAt(WidgetFormat.timeString(observedAt, now: now, locale: locale), locale: locale))
                    .font(.caption2)
                    .lineLimit(1)
            }
        }
        .foregroundStyle(WidgetPalette.muted)
        .layoutPriority(-1)
    }
}

/// The header row shared by system families: glyph + `Chats`, optional trailing content.
struct WidgetHeader<Trailing: View>: View {
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: WidgetMetrics.headerGap) {
            WidgetGlyph.chats.image(size: WidgetMetrics.headerGlyph)
                .foregroundStyle(WidgetPalette.ink)
                .widgetAccentable()
            Text(WidgetCopy.chats)
                .font(WidgetType.title)
                .foregroundStyle(WidgetPalette.ink)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 0)
            trailing
        }
        .frame(height: WidgetMetrics.headerHeight)
    }
}

/// widgets.md §3.1: identity-bearing content shows only while the system is not applying its
/// `.privacy` placeholder; otherwise the identity-free layout renders in its place.
struct PrivacyGate<Identity: View, Fallback: View>: View {
    @Environment(\.redactionReasons) private var redactionReasons
    @ViewBuilder var identity: Identity
    @ViewBuilder var fallback: Fallback

    var body: some View {
        if WidgetPrivacy.showsIdentity(redactionReasons: redactionReasons) {
            identity.privacySensitive()
        } else {
            fallback
        }
    }
}

enum WidgetPrivacy {
    static func showsIdentity(redactionReasons: RedactionReasons) -> Bool {
        !redactionReasons.contains(.privacy)
    }
}
