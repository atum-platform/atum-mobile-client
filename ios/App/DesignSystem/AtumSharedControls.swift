import Foundation
import os
import SwiftUI
import UIKit

/// Catalog verification is semantic data, not a name-based visual heuristic.
enum AppVerificationTier: Equatable, Sendable {
    case official
    case verified
}

/// The verification seal displayed after a catalog app's name.
struct AppSeal: View {
    enum Placement: Sendable {
        case row
        case chatTitle

        fileprivate var textStyle: Font {
            switch self {
            case .row: .footnote
            case .chatTitle: .caption
            }
        }
    }

    let tier: AppVerificationTier?
    let placement: Placement
    /// The semantic label for the filled mark: an app by default, the
    /// platform-named Founder account where supplied.
    let label: AtumCopyKey

    @Environment(\.atum) private var atum
    @Environment(\.colorScheme) private var scheme

    init(tier: AppVerificationTier?, placement: Placement = .row,
         label: AtumCopyKey = .officialApp) {
        self.tier = tier
        self.placement = placement
        self.label = label
    }

    @ViewBuilder var body: some View {
        if let atum, let tier {
            switch tier {
            case .official:
                Image(atum.symbol(.rosetteCheckFilled))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .accessibilityLabel(atum.text(label))
                    .font(placement.textStyle)
            case .verified:
                Image(atum.symbol(.rosetteCheck))
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .accessibilityLabel(atum.text(.verifiedApp))
                    .font(placement.textStyle)
            }
        }
    }
}

/// Places a semantic app seal after a supplied name with the prescribed gap.
/// Omit this component in combined accessibility rows, where the row reads the
/// app kind instead and the decorative seal must remain hidden.
struct AppNameWithSeal<Label: View>: View {
    let tier: AppVerificationTier?
    let placement: AppSeal.Placement
    let label: Label

    init(tier: AppVerificationTier?, placement: AppSeal.Placement = .row,
         @ViewBuilder label: @escaping () -> Label) {
        self.tier = tier
        self.placement = placement
        self.label = label()
    }

    var body: some View {
        HStack(spacing: 4) {
            label
            if tier != nil {
                AppSeal(tier: tier, placement: placement)
            }
        }
    }
}

/// The shared solid primary treatment. Busy labels are supplied by callers as
/// a 20 pt `AtomWait`, keeping the button's frame fixed and its action disabled.
struct AtumPrimaryButtonStyle: PrimitiveButtonStyle {
    let atum: AtumVisualSystem
    let scheme: ColorScheme

    init(atum: AtumVisualSystem, scheme: ColorScheme) {
        self.atum = atum
        self.scheme = scheme
    }

    func makeBody(configuration: Configuration) -> some View {
        Button(action: configuration.trigger) {
            configuration.label
                .font(.body.weight(.semibold))
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .tint(atum.color(.ink, scheme: scheme))
        .foregroundStyle(atum.color(.onInk, scheme: scheme))
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity, minHeight: 50)
    }
}

/// The shared quiet treatment for a secondary action.
struct AtumQuietButtonStyle: ButtonStyle {
    let atum: AtumVisualSystem
    let scheme: ColorScheme

    init(atum: AtumVisualSystem, scheme: ColorScheme) {
        self.atum = atum
        self.scheme = scheme
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .opacity(configuration.isPressed ? 0.65 : 1)
            .frame(minHeight: 44)
    }
}

/// The capsule action used for small row controls and empty-state actions.
struct AtumCompactButtonStyle: PrimitiveButtonStyle {
    enum Size: Sendable {
        case small
        case regular

        fileprivate var controlSize: ControlSize {
            switch self {
            case .small: .small
            case .regular: .regular
            }
        }
    }

    let atum: AtumVisualSystem
    let scheme: ColorScheme
    let size: Size

    init(atum: AtumVisualSystem, scheme: ColorScheme, size: Size = .small) {
        self.atum = atum
        self.scheme = scheme
        self.size = size
    }

    func makeBody(configuration: Configuration) -> some View {
        Button(action: configuration.trigger) {
            configuration.label
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(size.controlSize)
        .tint(atum.color(.ink, scheme: scheme))
    }
}

/// Shared native iOS share sheet for imperative shares needing completion
/// callbacks or staged-file cleanup (declarative buttons use `ShareLink`).
struct AtumActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    var onComplete: (@MainActor @Sendable (Bool) -> Void)? = nil

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let finish = onComplete {
            controller.completionWithItemsHandler = { _, completed, _, _ in Task { @MainActor in finish(completed) } }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Activity item source supplying a Mail subject alongside message + URL body.
final class AtumShareMessage: NSObject, UIActivityItemSource {
    let url: URL; let subject: String; let message: String
    init(url: URL, subject: String, message: String) { self.url = url; self.subject = subject; self.message = message }
    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { url }
    func activityViewController(_ controller: UIActivityViewController, itemForActivityType _: UIActivity.ActivityType?) -> Any? {
        "\(message)\n\(url.absoluteString)"
    }
    func activityViewController(_ controller: UIActivityViewController, subjectForActivityType _: UIActivity.ActivityType?) -> String { subject }
}

/// Shared wrapping chip/tag layout supporting leading, center, and trailing
/// alignment while constraining oversized items to the container width at large
/// Dynamic Type sizes.
struct AtumFlowLayout: Layout {
    var spacing: CGFloat
    var alignment: HorizontalAlignment = .leading

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = lines.map(\.width).max() ?? 0
        let height = lines.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, lines.count - 1))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in arrange(width: bounds.width, subviews: subviews) {
            var x: CGFloat = switch alignment {
            case .trailing: bounds.maxX - line.width
            case .center: bounds.minX + (bounds.width - line.width) / 2
            default: bounds.minX
            }
            for index in line.indices {
                let size = fitted(subviews[index], width: bounds.width)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += line.height + spacing
        }
    }

    private struct Line {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func fitted(_ subview: LayoutSubview, width: CGFloat) -> CGSize {
        let natural = subview.sizeThatFits(.unspecified)
        guard width.isFinite, natural.width > width else { return natural }
        return subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Line] {
        var lines: [Line] = []
        var current = Line()
        for index in subviews.indices {
            let size = fitted(subviews[index], width: width)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                lines.append(current)
                current = Line()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { lines.append(current) }
        return lines
    }
}

/// Shared thread-safe cached Foundation formatters for scrolled list rows and
/// locale-sensitive relative/duration strings where Swift `FormatStyle` cannot
/// take a custom reference date or relative `DateComponents`.
enum AtumCachedFormatters {
    private struct RelativeKey: Hashable {
        let localeID: String
        let unitsStyle: Int
        let dateTimeStyle: Int
    }

    private struct DurationKey: Hashable {
        let localeID: String
        let hours: Bool
    }

    private final class State: @unchecked Sendable {
        var relative = [RelativeKey: RelativeDateTimeFormatter]()
        var medium = [MediumKey: DateFormatter]()
        let localWhole = ISO8601DateFormatter()
        let localFractional = ISO8601DateFormatter()
        let bytes = ByteCountFormatter()

        init() {
            localFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            bytes.countStyle = .file
            bytes.allowedUnits = [.useKB, .useMB, .useGB]
        }
        var duration = [DurationKey: DateComponentsFormatter]()
    }

    private static let lock = OSAllocatedUnfairLock(initialState: State())

    static func relativeString(for date: Date, relativeTo now: Date, locale: Locale,
                               unitsStyle: RelativeDateTimeFormatter.UnitsStyle,
                               dateTimeStyle: RelativeDateTimeFormatter.DateTimeStyle = .numeric) -> String {
        let key = RelativeKey(localeID: locale.identifier, unitsStyle: unitsStyle.rawValue,
                              dateTimeStyle: dateTimeStyle.rawValue)
        return lock.withLock { state in
            let formatter = state.relative[key] ?? {
                let f = RelativeDateTimeFormatter()
                f.locale = locale
                f.unitsStyle = unitsStyle
                f.dateTimeStyle = dateTimeStyle
                state.relative[key] = f
                return f
            }()
            return formatter.localizedString(for: date, relativeTo: now)
        }
    }

    static func relativeString(from components: DateComponents, locale: Locale,
                               unitsStyle: RelativeDateTimeFormatter.UnitsStyle,
                               dateTimeStyle: RelativeDateTimeFormatter.DateTimeStyle = .numeric) -> String {
        let key = RelativeKey(localeID: locale.identifier, unitsStyle: unitsStyle.rawValue,
                              dateTimeStyle: dateTimeStyle.rawValue)
        return lock.withLock { state in
            let formatter = state.relative[key] ?? {
                let f = RelativeDateTimeFormatter()
                f.locale = locale
                f.unitsStyle = unitsStyle
                f.dateTimeStyle = dateTimeStyle
                state.relative[key] = f
                return f
            }()
            return formatter.localizedString(from: components)
        }
    }

    private struct MediumKey: Hashable {
        let locale: Locale
        let relative: Bool
        let includeTime: Bool
    }

    static func mediumDate(_ date: Date, locale: Locale, relative: Bool = false,
                           includeTime: Bool = false, timeZone: TimeZone = .current) -> String {
        let key = MediumKey(locale: locale, relative: relative, includeTime: includeTime)
        return lock.withLock { state in
            let formatter = state.medium[key] ?? {
                let f = DateFormatter()
                f.locale = locale
                f.dateStyle = .medium
                f.timeStyle = includeTime ? .short : .none
                f.doesRelativeDateFormatting = relative
                state.medium[key] = f
                return f
            }()
            if formatter.timeZone != timeZone { formatter.timeZone = timeZone }
            return formatter.string(from: date)
        }
    }

    static func localTimestamp(_ date: Date, fractional: Bool) -> String {
        lock.withLock { state in
            let formatter = fractional ? state.localFractional : state.localWhole
            let zone = TimeZone.current
            if formatter.timeZone != zone { formatter.timeZone = zone }
            return formatter.string(from: date)
        }
    }

    static func fileSize(_ count: Int64) -> String {
        lock.withLock { $0.bytes.string(fromByteCount: count) }
    }

    static func abbreviatedDuration(milliseconds: Int64, locale: Locale) -> String {
        let hours = milliseconds >= 3_600_000
        let key = DurationKey(localeID: locale.identifier, hours: hours)
        return lock.withLock { state in
            let formatter = state.duration[key] ?? {
                let f = DateComponentsFormatter()
                var calendar = Calendar.current
                calendar.locale = locale
                f.calendar = calendar
                f.unitsStyle = .abbreviated
                f.allowedUnits = hours ? [.hour, .minute] : [.minute, .second]
                f.maximumUnitCount = 2
                state.duration[key] = f
                return f
            }()
            return formatter.string(from: TimeInterval(milliseconds) / 1000) ?? ""
        }
    }
}

/// Shared compact capsule pill/badge used across Team Space, Work, Board,
/// Marketplace, and rich bot cards.
struct AtumCapsulePill: View {
    enum Lead {
        case none
        case dot(Color)
        case glyph(String, scale: Image.Scale = .medium)
    }

    let text: String
    var lead: Lead = .none
    let font: Font
    let foreground: Color
    let background: Color
    var border: Color? = nil
    var horizontalPadding: CGFloat = 8
    var verticalPadding: CGFloat = 4
    var leadSpacing: CGFloat = 4
    var lineLimit: Int? = 1
    var fixedSizeHorizontal = true

    var body: some View {
        content
            .font(font)
            .foregroundStyle(foreground)
            .lineLimit(lineLimit)
            .fixedSize(horizontal: fixedSizeHorizontal, vertical: true)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(background, in: Capsule())
            .overlay {
                if let border {
                    Capsule().strokeBorder(border, lineWidth: 0.5)
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch lead {
        case .none:
            Text(verbatim: text)
        case let .dot(color):
            HStack(spacing: leadSpacing) {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(verbatim: text)
            }
        case let .glyph(symbol, scale):
            HStack(spacing: leadSpacing) {
                Image(symbol)
                    .imageScale(scale)
                    .accessibilityHidden(true)
                Text(verbatim: text)
            }
        }
    }
}
