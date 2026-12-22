import AtumChat
import SwiftUI

/// Transcript typing footer: three-dot bubble, optional group/Team Space typer
/// faces & compact names, inline `WorkingLineSteps`, and optional Watch button.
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

    static let faceGap: CGFloat = 8

    var body: some View {
        if let theme {
            let kit = theme.design.kit
            let working = WorkingLineSteps.text(for: row, design: theme.design)
            let faces = typingFaces
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    if row.showsTypingDots {
                        if !faces.isEmpty, !row.typingCompactNames.isEmpty {
                            Text(verbatim: row.typingCompactNames)
                                .font(kit.font(.caption).weight(.medium))
                                .foregroundStyle(theme.color("soft", scheme))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .padding(.leading, faces.count == 1
                                    ? TypingFaces.width(count: 1) + Self.faceGap + kit.space(.s2) : kit.space(.s1))
                        }
                        HStack(alignment: faces.count == 1 ? .bottom : .center, spacing: Self.faceGap) {
                            if !faces.isEmpty { TypingFaces(faces: faces) }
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
                if watch != nil {
                    AgentScreenWatchButton()
                        .frame(minHeight: TypingBubble.minHeight)
                        .padding(.top, kit.space(.s2))
                }
            }
        }
    }

    private var typingFaces: [ChatFace] {
        guard row.showsTypingDots, kind.showsSenderFace || flat else { return [] }
        return row.typingParticipants.prefix(TypingFaces.maximum).map {
            var face = ChatFace.typing($0, kind: kind, roomTitle: roomTitle, roomFace: roomFace, members: members)
            if neutralPeerFace {
                face.matrixAvatarURI = nil; face.avatar = nil; face.sha256 = nil; face.candidates = []
            }
            return face
        }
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

    private func typingLabel(_ theme: ChatTheme) -> String? {
        guard kind.showsSenderFace || flat else {
            let names: [String] = if case let .typing(values) = row.item.kind { values } else { [] }
            let name = row.typingParticipants.first?.name ?? names.first ?? roomTitle
            return ChatCopy.text(theme.design, .typingOne, [.text(name)])
        }
        return TypingCopyText.text(row.typingAccessibilityLine, design: theme.design)
    }
}

@MainActor
enum TypingCopyText {
    static func text(_ line: TypingLine, design: LiveDesign) -> String? {
        guard let copy = ComposerRules.typingCopy(line, locale: Locale(identifier: design.locale)) else { return nil }
        switch copy {
        case let .one(name): return ChatCopy.text(design, .typingOne, [.text(name)])
        case let .some(names): return ChatCopy.text(design, .typingSome, [.text(names)])
        case .many: return ChatCopy.text(design, .typingMany)
        }
    }
}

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
                            Circle().fill(ground).frame(width: size + 2 * Self.ring, height: size + 2 * Self.ring)
                        }
                    }
            }
        }
        .accessibilityHidden(true)
    }
}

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
        .frame(height: size.diameter + 2 * CGFloat(abs(TypingDotsMotion.Frame.peak.offsetY)))
    }
}

struct RosterTypingIndicator: View {
    let design: LiveDesign
    let typing: RosterTypingState
    var lineLimit = 1
    @Environment(\.colorScheme) private var scheme
    static let gap: CGFloat = 6

    var body: some View {
        let muted = AtumVisualSystem(design: design).color(.muted, scheme: scheme)
        HStack(alignment: .center, spacing: Self.gap) {
            TypingDots(size: .sm, color: muted).fixedSize()
            Text(verbatim: typing.compactNames ?? " ")
                .font(.subheadline)
                .foregroundStyle(muted)
                .lineLimit(lineLimit)
                .truncationMode(.tail)
        }
        .accessibilityHidden(true)
    }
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
