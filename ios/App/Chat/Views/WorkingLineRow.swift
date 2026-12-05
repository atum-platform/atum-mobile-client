import AtumChat
import SwiftUI

/// agent-turns/1.4 §3: the one live `io.atum.progress` working line, drawn
/// under the typing bubble as desktop's `MatrixTypingIndicator` draws it
/// (`src/matrix/typing-indicator.tsx`, `data-matrix-progress-line`): the
/// current step in body type ("Đang chạy tác vụ…") and any checklist lines
/// in the quiet step card under it. It is part of the synthetic typing
/// footer (`TypingRow`), updated in place as the turn moves on. The progress
/// event itself is never a transcript row. It never notifies, never says
/// "(đã sửa)" and disappears when its turn ends (the projection hides it;
/// this view only draws what survived).
///
/// Kit tokens as desktop uses them: `--ak-s1`/`--ak-s2` gaps, `ink-2` line,
/// `ink-3` caption steps on `fill-quiet` with the `lg` radius.
struct WorkingLineSteps: View {
    let text: WorkingLineText

    @Environment(\.chatTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    /// The footer's working words, or nil while it carries typing alone.
    /// A coded status reads through the exported copy (the Agent Desk's
    /// `AgentDeskPolicy.now` uses the same lookup).
    static func text(for row: ChatRow, design: LiveDesign) -> WorkingLineText? {
        guard !row.item.body.isEmpty || row.item.progress?.presentation != nil else { return nil }
        let text = WorkingLineText(body: row.item.body, presentation: row.item.progress?.presentation) { key, minutes in
            guard design.copy.contains(key) else { return nil }
            return design.text(key, arguments: minutes.map { [.number(Int64($0))] } ?? [])
        }
        return text.current == nil ? nil : text
    }

    var body: some View {
        if let theme, let current = text.current {
            let kit = theme.design.kit
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                Text(verbatim: current)
                    .font(kit.font(.body))
                    .foregroundStyle(kit.color(.ink2, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                if !text.steps.isEmpty {
                    steps(kit, theme: theme)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func steps(_ kit: AtumKit, theme: ChatTheme) -> some View {
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            ForEach(Array(text.steps.enumerated()), id: \.offset) { _, step in
                HStack(spacing: kit.space(.s2)) {
                    if step.done {
                        Image(theme.design.symbol("Check"))
                            .font(.caption)
                            .frame(width: 16, height: 16)
                    } else {
                        Circle()
                            .strokeBorder(kit.color(.ink3, scheme: scheme),
                                          style: StrokeStyle(lineWidth: 1, dash: [1, 2]))
                            .frame(width: 16, height: 16)
                    }
                    Text(verbatim: step.text)
                        .font(kit.font(.caption))
                }
                .foregroundStyle(kit.color(.ink3, scheme: scheme))
            }
        }
        .padding(kit.space(.s2))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(kit.color(.fillQuiet, scheme: scheme),
                    in: RoundedRectangle(cornerRadius: kit.radius(.lg), style: .continuous))
    }
}
