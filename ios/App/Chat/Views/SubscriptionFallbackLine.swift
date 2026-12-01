import AtumChat
import AtumDesign
import SwiftUI

/// The one faint line under an answer a fallback model gave (agent-turns/1.7,
/// desktop `apps/desktop/src/matrix/subscription-fallback-line.tsx`): "Answered
/// with a fallback", in the reader's words. Desktop names which plan could not
/// answer in a hover tip; the phone shows the same words in a popover on tap,
/// and VoiceOver reads them as the line's value. Never the model that answered
/// (`servedBy`), a cost or a price (owner, 2026-11-11).
struct SubscriptionFallbackLine: View {
    let fallback: ChatSubscriptionFallback
    let rowID: String

    @Environment(\.chatTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @State private var showsWhy = false

    var body: some View {
        if let theme {
            let words = Self.words(fallback, design: theme.design)
            Button { showsWhy = true } label: {
                Text(verbatim: words.line)
                    .font(.caption)
                    .foregroundStyle(theme.quiet(scheme))
                    .multilineTextAlignment(.leading)
                    .padding(.vertical, ReaderAvatarMarks.hitSlop.top)
                    .padding(.horizontal, theme.design.kit.space(.s1))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // The line keeps its quiet height; the hit area reaches into the
            // space around it (as the Seen faces do, `DeliveryLine`).
            .padding(.vertical, -ReaderAvatarMarks.hitSlop.top)
            .popover(isPresented: $showsWhy, arrowEdge: .top) {
                Text(verbatim: words.why)
                    .font(.footnote)
                    .foregroundStyle(theme.design.kit.color(.ink, scheme: scheme))
                    .padding(.horizontal, theme.design.kit.space(.s3))
                    .padding(.vertical, theme.design.kit.space(.s2))
                    .presentationCompactAdaptation(.popover)
                    .accessibilityIdentifier("fallback.why.\(rowID)")
            }
            .accessibilityLabel(words.line)
            .accessibilityValue(words.why)
            .accessibilityIdentifier("fallback.line.\(rowID)")
        }
    }

    /// The line and its reason from the pinned catalog
    /// (`COPY.fallbackAnswer`, `COPY.fallbackWhy.*`).
    @MainActor static func words(_ fallback: ChatSubscriptionFallback, design: LiveDesign) -> (line: String, why: String) {
        let phrases = RelayTurnLine.answeredByFallback(fallback)
        let text: (String, [RelayTurnLine.Phrase.Argument]) -> String = { key, arguments in
            design.text(key, arguments: arguments.map { argument -> AtumCopy.Argument in
                switch argument {
                case let .text(value): .text(value)
                case let .number(value): .number(value)
                case let .phrase(inner): .text(inner.resolve { key, _ in design.text(key) })
                }
            })
        }
        return (phrases.line.resolve(text), phrases.why.resolve(text))
    }
}
