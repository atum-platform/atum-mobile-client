import AtumChat
import SwiftUI

/// Live `io.atum.progress` working line and step checklist rendered inside `TypingRow`.
struct WorkingLineSteps: View {
    let text: WorkingLineText

    @Environment(\.chatRowEnvironment.theme) private var theme
    @Environment(\.colorScheme) private var scheme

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
                    VStack(alignment: .leading, spacing: kit.space(.s1)) {
                        ForEach(Array(text.steps.enumerated()), id: \.offset) { _, step in
                            HStack(spacing: kit.space(.s2)) {
                                if step.done {
                                    Image(theme.design.symbol("Check")).font(.caption).frame(width: 16, height: 16)
                                } else {
                                    Circle()
                                        .strokeBorder(kit.color(.ink3, scheme: scheme),
                                                      style: StrokeStyle(lineWidth: 1, dash: [1, 2]))
                                        .frame(width: 16, height: 16)
                                }
                                Text(verbatim: step.text).font(kit.font(.caption))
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
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
