import AtumChat
import SwiftUI

/// The transcript's one typing footer in every joined chat, drawn as
/// desktop's `MatrixTypingIndicator` (`src/matrix/typing-indicator.tsx`):
/// an incoming three-dot bubble. A group or Team Space room also shows up to
/// three typers' faces beside it and their compact names above it
/// ("Lan, Minh +2"). While my assistant has a live `io.atum.progress` line,
/// the current step and its quiet step card sit under the bubble
/// (`WorkingLineSteps`), and Watch stays at the line's end. A retry or the
/// no-answer line hides the dots (`ChatRow.showsTypingDots`) and leaves only
/// the working line.
///
/// One status element, `AccessibilityID.rowTyping`, says who is typing with
/// the exported typing copy, then the working line's words.
struct TypingRow: View {
    let row: ChatRow
    let kind: RoomKind
    let roomTitle: String

    @Environment(\.chatTheme) private var theme
    @Environment(\.chatRoomFace) private var roomFace
    @Environment(\.chatMembers) private var members
    @Environment(\.chatFlatRuns) private var flat
    @Environment(\.chatNeutralPeerFace) private var neutralPeerFace
    @Environment(\.agentScreenWatch) private var watch
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let theme {
            let kit = theme.design.kit
            let working = WorkingLineSteps.text(for: row, design: theme.design)
            let faces = typingFaces
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    if row.showsTypingDots {
                        if !faces.isEmpty, !row.typingCompactNames.isEmpty {
                            namesLine(kit, faceCount: faces.count)
                        }
                        HStack(alignment: faces.count == 1 ? .bottom : .center, spacing: Self.faceGap) {
                            if !faces.isEmpty {
                                TypingFaces(faces: faces)
                            }
                            TypingBubble()
                        }
                    }
                    if let working {
                        WorkingLineSteps(text: working)
                            .padding(.leading, row.showsTypingDots && !faces.isEmpty
                                ? TypingFaces.width(count: faces.count) + Self.faceGap : 0)
                    }
                }
                .padding(.vertical, kit.space(.s2))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityLabel(theme, working: working))
                .accessibilityAddTraits(.updatesFrequently)
                .accessibilityIdentifier(AccessibilityID.rowTyping)
                .modifier(TypingDebugValue(faces: faces.count, names: row.typingCompactNames))
                // Watch sits at the line's end, outside the status element
                // (desktop `typing-indicator.tsx`), level with the bubble.
                if watch != nil {
                    AgentScreenWatchButton()
                        .frame(minHeight: TypingBubble.minHeight)
                        .padding(.top, kit.space(.s2))
                }
            }
        }
    }

    /// Desktop's `gap-2` between the faces and the bubble.
    static let faceGap: CGFloat = 8

    /// Senders show in groups and in Team Space's flat runs only. Faces come
    /// from the first three live typers; a 1:1 chat, an app bot or my
    /// assistant shows the bubble alone.
    private var typingFaces: [ChatFace] {
        guard row.showsTypingDots, kind.showsSenderFace || flat else { return [] }
        return row.typingParticipants.prefix(TypingFaces.maximum).map {
            var face = ChatFace.typing($0, kind: kind, roomTitle: roomTitle, roomFace: roomFace, members: members)
            if neutralPeerFace {
                face.matrixAvatarURI = nil
                face.avatar = nil
                face.sha256 = nil
                face.candidates = []
            }
            return face
        }
    }

    /// Above the bubble: past a single face at the bubble's inner edge, or
    /// over a cluster of faces, as desktop insets it (`ps-11` / `ps-1`).
    private func namesLine(_ kit: AtumKit, faceCount: Int) -> some View {
        Text(verbatim: row.typingCompactNames)
            .font(kit.font(.caption).weight(.medium))
            .foregroundStyle(theme?.color("soft", scheme) ?? .secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.leading, faceCount == 1
                ? TypingFaces.width(count: 1) + Self.faceGap + kit.space(.s2) : kit.space(.s1))
    }

    private func accessibilityLabel(_ theme: ChatTheme, working: WorkingLineText?) -> String {
        var parts: [String] = []
        if row.showsTypingDots, let typing = typingLabel(theme) { parts.append(typing) }
        if let working {
            if let current = working.current { parts.append(current) }
            parts.append(contentsOf: working.steps.map(\.text))
        }
        return parts.joined(separator: ", ")
    }

    /// Desktop's `roomTyping` rule: a 1:1 chat, an app bot or my assistant
    /// says the one other side is typing; a group names its typers with the
    /// one/some/many copy (`ChatRow.typingAccessibilityLine`).
    private func typingLabel(_ theme: ChatTheme) -> String? {
        let design = theme.design
        guard kind.showsSenderFace || flat else {
            let name = row.typingParticipants.first?.name ?? typingNames.first ?? roomTitle
            return ChatCopy.text(design, ChatCopy.Key.typingOne, [.text(name)])
        }
        return TypingCopyText.text(row.typingAccessibilityLine, design: design)
    }

    private var typingNames: [String] {
        if case let .typing(names) = row.item.kind { return names }
        return []
    }
}

/// The exported typing sentences for a `TypingLine` (B11): one name, two or
/// three joined in the app's language, or "many". Nil for nobody.
@MainActor
enum TypingCopyText {
    static func text(_ line: TypingLine, design: LiveDesign) -> String? {
        guard let copy = ComposerRules.typingCopy(line, locale: Locale(identifier: design.locale)) else {
            return nil
        }
        switch copy {
        case let .one(name): return ChatCopy.text(design, ChatCopy.Key.typingOne, [.text(name)])
        case let .some(names): return ChatCopy.text(design, ChatCopy.Key.typingSome, [.text(names)])
        case .many: return ChatCopy.text(design, ChatCopy.Key.typingMany)
        }
    }
}

/// Up to three typers' faces (desktop `data-matrix-typing-avatars`): one
/// 28 pt face, or 24 pt faces overlapping by 8 pt, each ringed in the chat's
/// ground so the overlap reads. Decorative: the row's label names them.
struct TypingFaces: View {
    let faces: [ChatFace]

    @Environment(\.chatTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    static let maximum = 3
    static let single: CGFloat = 28
    static let cluster: CGFloat = 24
    static let overlap: CGFloat = 8
    static let ring: CGFloat = 2

    static func width(count: Int) -> CGFloat {
        guard count > 1 else { return count == 1 ? single : 0 }
        return cluster + CGFloat(count - 1) * (cluster - overlap)
    }

    var body: some View {
        let size = faces.count == 1 ? Self.single : Self.cluster
        let ground = theme?.design.kit.color(.ground, scheme: scheme) ?? .clear
        HStack(spacing: faces.count == 1 ? 0 : -Self.overlap) {
            ForEach(Array(faces.enumerated()), id: \.offset) { _, face in
                ChatFaceView(face: face, size: size)
                    .background {
                        if faces.count > 1 {
                            Circle()
                                .fill(ground)
                                .frame(width: size + 2 * Self.ring, height: size + 2 * Self.ring)
                        }
                    }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Desktop `TypingBubble` (`.atum-typing-bubble`): an incoming bubble just
/// big enough for the dots: 18 pt continuous corners, at least 36 pt tall,
/// 10 pt by 14 pt inside, the incoming bubble's fill and lift, dots in muted
/// ink.
struct TypingBubble: View {
    @Environment(\.chatTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    static let minHeight: CGFloat = 36
    static let radius: CGFloat = 18
    static let verticalInset: CGFloat = 10
    static let horizontalInset: CGFloat = 14

    var body: some View {
        if let kit = theme?.design.kit {
            let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
            TypingDots(size: .md, color: kit.color(.ink3, scheme: scheme))
                .padding(.vertical, Self.verticalInset)
                .padding(.horizontal, Self.horizontalInset)
                .frame(minHeight: Self.minHeight)
                .background(kit.color(.surface, scheme: scheme), in: shape)
                .atumKitElevation(.one, in: shape)
                .accessibilityHidden(true)
        }
    }
}

/// Desktop `TypingDots`: three dots in a staggered wave (`TypingDotsMotion`).
/// `md` is the transcript's (6 pt dots, 4 pt apart), `sm` the roster's (4 pt,
/// 3 pt apart). Reduce Motion, and Debug UI tests (`-AtumUITestNoAnimations`,
/// so XCUITest sees an idle app), hold them still.
struct TypingDots: View {
    enum Size {
        case sm, md

        var diameter: CGFloat { self == .md ? 6 : 4 }
        var gap: CGFloat { self == .md ? 4 : 3 }
    }

    let size: Size
    let color: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion || ChatMotion.disabledForUITests {
                dots { _ in .reducedMotion }
            } else {
                TimelineView(.animation) { context in
                    let time = context.date.timeIntervalSinceReferenceDate
                    dots { TypingDotsMotion.frame(index: $0, at: time) }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func dots(_ frame: (Int) -> TypingDotsMotion.Frame) -> some View {
        let frames = (0..<TypingDotsMotion.dotCount).map(frame)
        return HStack(spacing: size.gap) {
            ForEach(frames.indices, id: \.self) { index in
                Circle()
                    .fill(color)
                    .frame(width: size.diameter, height: size.diameter)
                    .scaleEffect(CGFloat(frames[index].scale))
                    .offset(y: CGFloat(frames[index].offsetY))
                    .opacity(frames[index].opacity)
            }
        }
        // The peak's 2 pt rise stays inside the row's own height.
        .frame(height: size.diameter + 2 * CGFloat(abs(TypingDotsMotion.Frame.peak.offsetY)))
    }
}

/// Desktop `RosterTypingIndicator`: the roster's small dots in place of the
/// preview line, then a group's compact typer names ("Lan, Minh +1"),
/// truncated. Decorative: the row's own label says who is typing.
struct RosterTypingIndicator: View {
    let design: LiveDesign
    let typing: RosterTypingState
    var lineLimit = 1

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let muted = AtumVisualSystem(design: design).color(.muted, scheme: scheme)
        HStack(alignment: .center, spacing: Self.gap) {
            TypingDots(size: .sm, color: muted)
                .fixedSize()
            // A blank keeps the preview line's height when no names show.
            Text(verbatim: typing.compactNames ?? " ")
                .font(.subheadline)
                .foregroundStyle(muted)
                .lineLimit(lineLimit)
                .truncationMode(.tail)
        }
        .accessibilityHidden(true)
    }

    /// Desktop's `gap-1.5`.
    static let gap: CGFloat = 6
}

private struct TypingDebugValue: ViewModifier {
    let faces: Int
    let names: String

    @ViewBuilder func body(content: Content) -> some View {
        #if DEBUG
        content.accessibilityValue("faces:\(faces);names:\(names)")
        #else
        content
        #endif
    }
}
