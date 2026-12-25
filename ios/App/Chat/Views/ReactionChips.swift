import AtumChat
import SwiftUI

/// B22: one chip per reaction with its count under the message. Tapping a
/// chip toggles mine; the screen's actions tick on the tap (B26,
/// `ChatHaptics`), never when someone else's reaction or my reaction from
/// another device arrives. Chips need no words: the emoji, the count and the
/// selected trait.
struct ReactionChips: View {
    let row: ChatRow
    let trailing: Bool

    @Environment(\.chatRowEnvironment) private var chat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let theme = chat.theme {
            AtumFlowLayout(spacing: 6, alignment: trailing ? .trailing : .leading) {
                ForEach(row.item.reactions, id: \.key) { reaction in
                    chip(reaction, theme: theme)
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private func chip(_ reaction: ChatReaction, theme: ChatTheme) -> some View {
        let mine = reaction.includes(chat.ownUserID)
        let ink = theme.color("ink", scheme)
        return Button {
            chat.actions.toggleReaction(row.id, reaction.key)
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: reaction.key)
                Text(verbatim: String(reaction.count))
                    .font(.footnote.weight(.medium).monospacedDigit())
            }
            .font(.footnote)
            .padding(.horizontal, 9)
            .frame(minHeight: 28)
            .background(mine ? ink.opacity(0.12) : theme.color("cell", scheme), in: Capsule())
            .overlay(Capsule().strokeBorder(mine ? ink.opacity(0.6) : theme.color("frame", scheme), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(mine ? .isSelected : [])
        .accessibilityIdentifier("reaction." + reaction.key)
    }
}
