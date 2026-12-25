import SwiftUI

/// B5: a small static atom at the top while older history loads. The atom is
/// the only sign of work: no words and no accessibility label.
///
/// R16 L4-C: drawn in the transcript's fixed top overlay, not as a content
/// row, so it never adds or removes height above the anchored rows
/// (`TranscriptView.loadingEarlierOverlay`).
struct LoadingEarlierRow: View {
    @Environment(\.chatRowEnvironment.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    static let atom: CGFloat = 22
    static let verticalPadding: CGFloat = 6
    /// The atom and its padding.
    static let height: CGFloat = atom + 2 * verticalPadding
    /// The spacing the row took above it (`ChatRowView.topSpacing`).
    static let topSpacing: CGFloat = 4

    var body: some View {
        AtomWait()
            .foregroundStyle(theme?.color("muted", scheme) ?? .secondary)
            .frame(width: Self.atom, height: Self.atom)
            .frame(maxWidth: .infinity)
            .padding(.vertical, Self.verticalPadding)
            .accessibilityHidden(true)
    }
}
