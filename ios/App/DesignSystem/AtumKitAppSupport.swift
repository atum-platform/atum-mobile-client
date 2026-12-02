import AtumDesign
import SwiftUI

extension AtumKit {
    /// The tokens in the committed app design bundle.
    static func vendored() throws -> AtumKit {
        try AtumKit(data: AtumDesign.data(for: resource))
    }
}

extension View {
    /// Installs both the typed legacy projection and the Kit tokens.
    @MainActor
    func atumDesign(_ design: LiveDesign) -> some View {
        atumDesign(visual: AtumVisualSystem(design: design))
    }

    /// Reinstalls an existing projection, for example in an app sheet.
    ///
    /// HDR1: it also pins the system soft scroll edge, top and bottom, for
    /// every scroll view in the hierarchy (the tabs, pushed screens and each
    /// sheet that installs the design). Left `automatic`, iOS 26 resolved the
    /// top edge under a bar to the hard style: a divider and a flat opaque
    /// band that cut the content in a straight line (the ledge the owner
    /// reported on Discover and in chats, TestFlight r17a). A view that
    /// sets its own style still wins (innermost modifier).
    @MainActor
    func atumDesign(visual atum: AtumVisualSystem?) -> some View {
        environment(\.atum, atum)
            .environment(\.atumKit, atum?.kit)
            .scrollEdgeEffectStyle(.soft, for: .vertical)
    }
}

// MARK: - Notice

/// A notice's tone. Only the icon takes it; the panel stays neutral.
enum AtumNoticeTone: Sendable {
    case neutral, warning, danger

    var iconRole: AtumKit.ColorRole {
        switch self {
        case .neutral: .ink2
        case .warning: .warn
        case .danger: .danger
        }
    }
}

/// An inline notice: a quiet neutral panel (never tinted). Only the icon takes the tone.
struct AtumNotice<Actions: View>: View {
    typealias Tone = AtumNoticeTone

    let glyph: AtumGlyph
    let title: String
    let message: String?
    let tone: Tone
    let actions: Actions

    @Environment(\.atumKit) private var kit
    @Environment(\.atum) private var atum
    @Environment(\.colorScheme) private var scheme

    init(glyph: AtumGlyph, title: String, message: String? = nil, tone: Tone = .neutral,
         @ViewBuilder actions: () -> Actions) {
        self.glyph = glyph
        self.title = title
        self.message = message
        self.tone = tone
        self.actions = actions()
    }

    var body: some View {
        if let kit {
            HStack(alignment: .top, spacing: kit.space(.s3)) {
                if let atum {
                    Image(atum.symbol(glyph))
                        .font(kit.font(.headline))
                        .foregroundStyle(kit.color(tone.iconRole, scheme: scheme))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(kit.font(.bodyStrong))
                        .foregroundStyle(kit.color(.ink, scheme: scheme))
                    if let message {
                        Text(message)
                            .font(kit.font(.body))
                            .foregroundStyle(kit.color(.ink2, scheme: scheme))
                    }
                    if Actions.self != EmptyView.self {
                        actions
                            .padding(.top, kit.space(.s2))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, kit.space(.s3))
            .padding(.leading, 14)
            .padding(.trailing, kit.space(.s3))
            .background(kit.color(.fillQuiet, scheme: scheme),
                        in: RoundedRectangle(cornerRadius: kit.radius(.lg), style: .continuous))
            .accessibilityElement(children: .contain)
        }
    }
}

extension AtumNotice where Actions == EmptyView {
    init(glyph: AtumGlyph, title: String, message: String? = nil, tone: Tone = .neutral) {
        self.init(glyph: glyph, title: title, message: message, tone: tone) { EmptyView() }
    }
}

// MARK: - Atum asks

/// Atum asking the person for something: a mark, a title and body, optional detail rows,
/// and a primary action beside "Not now".
struct AtumAskCard: View {
    struct Detail: Identifiable, Sendable {
        let id: String
        let glyph: AtumGlyph
        let text: String

        init(id: String? = nil, glyph: AtumGlyph, text: String) {
            self.id = id ?? text
            self.glyph = glyph
            self.text = text
        }
    }

    let glyph: AtumGlyph
    let title: String
    let message: String
    let details: [Detail]
    let primaryTitle: String
    let primary: () -> Void
    let notNow: () -> Void

    @Environment(\.atumKit) private var kit
    @Environment(\.atum) private var atum
    @Environment(\.colorScheme) private var scheme

    /// Detail rows and actions align with the text column: the 32 pt mark plus a 12 pt gap.
    static let textInset: CGFloat = 44

    init(glyph: AtumGlyph, title: String, message: String, details: [Detail] = [],
         primaryTitle: String, primary: @escaping () -> Void, notNow: @escaping () -> Void) {
        self.glyph = glyph
        self.title = title
        self.message = message
        self.details = details
        self.primaryTitle = primaryTitle
        self.primary = primary
        self.notNow = notNow
    }

    var body: some View {
        if let kit, let atum {
            let shape = RoundedRectangle(cornerRadius: kit.radius(.xl), style: .continuous)
            VStack(alignment: .leading, spacing: kit.space(.s3)) {
                HStack(alignment: .top, spacing: kit.space(.s3)) {
                    Image(atum.symbol(glyph))
                        .font(kit.font(.body))
                        .foregroundStyle(kit.color(.ink, scheme: scheme))
                        .frame(width: 32, height: 32)
                        .background(kit.color(.fillQuiet, scheme: scheme), in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(kit.font(.headline))
                            .foregroundStyle(kit.color(.ink, scheme: scheme))
                            .accessibilityAddTraits(.isHeader)
                        Text(message)
                            .font(kit.font(.body))
                            .foregroundStyle(kit.color(.ink2, scheme: scheme))
                    }
                }
                if !details.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(details) { detail in
                            HStack(spacing: kit.space(.s2)) {
                                Image(atum.symbol(detail.glyph))
                                    .font(kit.font(.callout))
                                    .foregroundStyle(kit.color(.ink3, scheme: scheme))
                                    .accessibilityHidden(true)
                                Text(detail.text)
                                    .font(kit.font(.body))
                                    .foregroundStyle(kit.color(.ink2, scheme: scheme))
                            }
                        }
                    }
                    .padding(.leading, Self.textInset)
                }
                HStack(spacing: kit.space(.s2)) {
                    Button(primaryTitle, action: primary)
                        .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .regular))
                    Button(atum.text(.notNow), action: notNow)
                        .buttonStyle(.atumPlain)
                }
                .padding(.leading, Self.textInset)
            }
            .padding(kit.space(.s4))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(kit.color(.surface, scheme: scheme), in: shape)
            .atumKitElevation(.one, in: shape)
        }
    }
}
