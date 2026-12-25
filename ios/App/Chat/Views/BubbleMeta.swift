import AtumChat
import SwiftUI

/// Trailing corner metadata inside a bubble: "edited", timestamp, and sending clock.
struct BubbleMeta: View {
    let row: ChatRow
    var onOwnBubble = false
    var onMedia = false
    var ink: Color? = nil

    @Environment(\.chatRowEnvironment.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    static func shows(_ row: ChatRow) -> Bool {
        showsClock(row) || row.grouping.showsEdited
    }

    static func showsClock(_ row: ChatRow) -> Bool {
        row.grouping.showsTime || isSending(row)
    }

    static func isSending(_ row: ChatRow) -> Bool {
        row.item.isOwn && row.delivery == .sending
    }

    static let ownOpacity = 0.66
    static let font = Font.caption2.monospacedDigit()
    static let innerGap: CGFloat = 3 // design-lint: allow (desktop 0.1875rem; below the 4-pt grid)

    var body: some View {
        if let theme {
            let kit = theme.design.kit
            let label = ViewThatFits(in: .horizontal) {
                HStack(spacing: Self.innerGap) {
                    if row.grouping.showsEdited { Text(theme.copy.text(.edited)) }
                    clock(theme)
                }.fixedSize()
                VStack(alignment: .trailing, spacing: Self.innerGap) {
                    if row.grouping.showsEdited { Text(theme.copy.text(.edited)) }
                    clock(theme)
                }.fixedSize(horizontal: false, vertical: true)
            }
            .font(Self.font)
            .foregroundStyle(color(theme))
            Group {
                if onMedia {
                    label
                        .padding(.horizontal, kit.space(.s2))
                        .padding(.vertical, kit.space(.s1))
                        .background(.ultraThinMaterial, in: Capsule())
                        .background(kit.color(.glass, scheme: scheme), in: Capsule())
                        .padding(kit.space(.s2))
                } else {
                    label
                }
            }
            .chatMotion(.quick, value: Self.isSending(row))
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func clock(_ theme: ChatTheme) -> some View {
        if Self.showsClock(row) {
            HStack(spacing: Self.innerGap) {
                Text(verbatim: theme.time(row.item.timestamp))
                if Self.isSending(row) {
                    Image(theme.design.symbol("Clock")).transition(.opacity)
                }
            }
        }
    }

    private func color(_ theme: ChatTheme) -> Color {
        let kit = theme.design.kit
        if onMedia { return kit.color(.ink, scheme: scheme) }
        if let ink { return ink }
        return onOwnBubble ? kit.color(.onBubbleOwn, scheme: scheme).opacity(Self.ownOpacity)
                           : kit.color(.ink3, scheme: scheme)
    }

    /// Invisible trailing spacer matching the corner meta width so wrapped text
    /// never collides with the overlaid timestamp.
    static func room(_ row: ChatRow, theme: ChatTheme) -> AttributedString? {
        guard shows(row) else { return nil }
        var parts: [String] = []
        if row.grouping.showsEdited { parts.append(theme.copy.text(.edited)) }
        if showsClock(row) { parts.append(theme.time(row.item.timestamp)) }
        var glued = "\u{2007}" + parts.joined(separator: "\u{00A0}").replacingOccurrences(of: " ", with: "\u{00A0}")
        if isSending(row) { glued += "\u{2007}\u{2007}\u{2007}" }
        var room = AttributedString(" " + glued)
        let corner: Font = font
        room.font = corner
        room.foregroundColor = Color.clear
        return room
    }

    static func endsRightToLeft(_ text: String) -> Bool {
        let last = text.split(whereSeparator: \.isNewline).last(where: { !$0.allSatisfy(\.isWhitespace) }) ?? ""
        for scalar in last.unicodeScalars where scalar.properties.isAlphabetic {
            switch scalar.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF:
                return true
            default:
                return false
            }
        }
        return false
    }
}

extension AttributedString {
    func endingIn(_ room: AttributedString?) -> AttributedString {
        guard let room else { return self }
        var result = self
        result.append(room)
        return result
    }
}

/// Draws text with optional invisible corner room while preserving the clean
/// accessibility label without duplicate timestamp characters.
struct CornerRoomText: View {
    let text: AttributedString
    let room: AttributedString?

    init(_ text: AttributedString, room: AttributedString?) {
        self.text = text
        self.room = room
    }

    var shown: AttributedString { text.endingIn(room) }
    var spoken: AttributedString? { room == nil ? nil : text }

    var body: some View {
        if let spoken {
            Text(shown).accessibilityLabel(Text(spoken))
        } else {
            Text(text)
        }
    }
}

enum BubbleCornerPlacement: Equatable {
    case hidden
    case inline(rightToLeft: Bool)
    case row
}

/// Standard SwiftUI container placing `BubbleMeta` (and optional fold toggle
/// accessory) via overlay or footer `VStack`/`HStack`, replacing dual-pass
/// custom `Layout` baseline measurement.
struct BubbleCornerContainer<Content: View, Meta: View, Accessory: View>: View {
    let placement: BubbleCornerPlacement
    let edge: CGFloat
    let bottom: CGFloat
    let hasAccessory: Bool
    var accessoryInset: CGFloat = 14
    @ViewBuilder let content: () -> Content
    @ViewBuilder let meta: () -> Meta
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        if hasAccessory {
            VStack(alignment: .leading, spacing: 0) {
                content()
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: edge) {
                        accessory()
                        Spacer(minLength: 0)
                        if placement != .hidden { meta() }
                    }
                    VStack(alignment: .leading, spacing: bottom / 4) {
                        accessory()
                        if placement != .hidden {
                            meta().frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                }
                .padding(.leading, accessoryInset)
                .padding(.trailing, edge)
                .padding(.bottom, bottom)
            }
        } else {
            switch placement {
            case .hidden:
                content()
            case let .inline(rightToLeft):
                content()
                    .overlay(alignment: rightToLeft ? .bottomLeading : .bottomTrailing) {
                        meta()
                            .padding(.horizontal, edge)
                            .padding(.bottom, bottom)
                    }
            case .row:
                VStack(alignment: .trailing, spacing: 0) {
                    content()
                    meta()
                        .padding(.horizontal, edge)
                        .padding(.bottom, bottom)
                }
            }
        }
    }
}
