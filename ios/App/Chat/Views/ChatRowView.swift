import AtumChat
import SwiftUI
import UIKit
#if DEBUG
import OSLog
#endif

/// One display row rendered inside a recycled `TranscriptRowCell`.
/// `Equatable` so unchanged rows skip body evaluation; touch gestures
/// (long-press menu and swipe-to-reply) live on the collection/cell layer.
struct ChatRowView: View, Equatable {
    let row: ChatRow
    let kind: RoomKind
    let roomTitle: String
    let parsed: ParsedBody?
    var searchHighlight: ChatSearchHighlight? = nil
    var isGrowing = false
    var isBotReplyActive = false
    var appBotNotice: AppBotNoticeDisplay? = nil

    private var parsedBody: AttributedString? { parsed?.attributed }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .padding(.top, topSpacing)
        .frame(maxWidth: .infinity)
        #if DEBUG
        .modifier(ChatBlipRowProbe(row: row))
        #endif
    }

    @ViewBuilder private var content: some View {
        switch row.item.kind {
        case .message, .image, .file, .placeholder:
            MessageBubbleRow(row: row, kind: kind, roomTitle: roomTitle, parsed: parsed,
                             searchHighlight: searchHighlight, isGrowing: isGrowing,
                             isBotReplyActive: isBotReplyActive)
        case .notice:
            NoticeRow(row: row, kind: kind, parsedBody: parsedBody, appBotNotice: appBotNotice)
                .chatRowMenu(row, kind: kind, roomTitle: roomTitle, parsedBody: parsedBody)
        case let .dayDivider(day):
            DayDividerRow(day: day)
        case .readMarker:
            ReadMarkerRow()
        case .timelineStart:
            TimelineStartRow()
        case .typing:
            TypingRow(row: row, kind: kind, roomTitle: roomTitle)
        case .loadingEarlier:
            LoadingEarlierRow()
        case .roomState:
            EmptyView()
        }
    }

    private var topSpacing: CGFloat {
        switch row.item.kind {
        case .message, .image, .file, .placeholder:
            switch row.grouping.position {
            case .middle?, .last?: 2
            default: 14
            }
        case .notice: 10
        case .dayDivider: 22
        case .readMarker: 14
        case .timelineStart, .roomState: 0
        case .typing: 12
        case .loadingEarlier: 4
        }
    }
}

#if DEBUG
private struct ChatBlipRowProbe: ViewModifier {
    let row: ChatRow
    @State private var lifetime = UUID()

    func body(content: Content) -> some View {
        if ChatBlipProbe.enabled, row.item.kind.isEventContent {
            content
                .onAppear { record("appear") }
                .onDisappear { record("disappear") }
                .onGeometryChange(for: CGRect.self) { proxy in
                    let frame = proxy.frame(in: .global)
                    return CGRect(x: 0, y: row.isLatest ? frame.minY.rounded() : 0,
                                  width: frame.width.rounded(), height: frame.height.rounded())
                } action: { bounds in
                    record("layout", detail: " y=\(Int(bounds.minY)) w=\(Int(bounds.width)) h=\(Int(bounds.height))")
                }
        } else {
            content
        }
    }

    private func record(_ event: String, detail: String = "") {
        let isScriptedFixture = AtumScriptedLaunch.selection?.name == ScriptedScenario.chatOpenBlip.rawValue
        let id = isScriptedFixture ? row.id : LiveFlowLog.fingerprint(row.id)
        ChatBlipProbe.record("\(event) id=\(id) lifetime=\(lifetime.uuidString)\(detail)")
    }
}

enum ChatBlipProbe {
    static let flag = "-AtumChatBlipProbe"
    static let enabled = ProcessInfo.processInfo.arguments.contains(flag)
    static let file = "chat-blip.txt"
    private static let logger = Logger(subsystem: "app.atum.mobile", category: "chat-blip")

    static func record(_ line: String) {
        guard enabled else { return }
        if UITestProbe.folder != nil {
            UITestProbe.append(line, to: file)
        } else {
            logger.notice("\(line, privacy: .public)")
        }
    }
}
#endif

extension View {
    /// A SwiftUI Button can share the hosting view with the message text.
    /// Exclude its bounds even when UIKit has no UIControl at the touch.
    func messageControl() -> some View {
        background(MessageGestureRegion(isControl: true))
    }

    /// Stateless VoiceOver actions for an event row (`MessageMenuAccessibilityModifier`).
    /// Touch long-press and swipe-to-reply live on the recycled `UICollectionView` cell layer.
    func chatRowMenu(_ row: ChatRow, kind: RoomKind, roomTitle: String,
                     parsedBody: AttributedString?) -> some View {
        modifier(ChatRowMenu(row: row, kind: kind, roomTitle: roomTitle, parsedBody: parsedBody))
            .background(MessageGestureRegion(isControl: false))
    }
}

/// Non-interactive markers use the actual hosted layout. Only the bubble or
/// notice owns gestures, never adjacent cards, reactions or delivery buttons.
struct MessageGestureRegion: UIViewRepresentable {
    let isControl: Bool
    final class Marker: UIView { var isControl = false }

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        marker.isAccessibilityElement = false
        return marker
    }

    func updateUIView(_ marker: Marker, context: Context) { marker.isControl = isControl }

    static func accepts(_ point: CGPoint, in view: UIView) -> Bool {
        var insideMessage = false
        var stack = [view]
        while let next = stack.popLast() {
            guard !next.isHidden else { continue }
            if let marker = next as? Marker, marker.bounds.contains(marker.convert(point, from: view)) {
                if marker.isControl { return false }
                insideMessage = true
            }
            stack.append(contentsOf: next.subviews)
        }
        return insideMessage
    }
}

private struct ChatRowMenu: ViewModifier {
    let row: ChatRow
    let kind: RoomKind
    let roomTitle: String
    let parsedBody: AttributedString?

    @Environment(\.chatTheme) private var theme
    @Environment(\.chatActions) private var actions
    @Environment(\.chatOwnUserID) private var ownUserID
    @Environment(\.messageActions) private var presenter

    func body(content: Content) -> some View {
        if let theme, let presenter {
            content.messageMenu(row: row, kind: kind, roomTitle: roomTitle,
                                ownUserID: ownUserID.isEmpty ? nil : ownUserID,
                                parsedBody: parsedBody,
                                design: theme.design, actions: actions, presenter: presenter)
        } else {
            content
        }
    }
}

// MARK: - Motion

extension ChatMotion {
    static func animation(_ motion: Motion, reduceMotion: Bool) -> Animation? {
        disabledForUITests ? nil : motion.animation(reduceMotion: reduceMotion)
    }

    static func transition(_ base: AnyTransition, reduceMotion: Bool) -> AnyTransition {
        Motion.transition(base, reduceMotion: reduceMotion)
    }

    static var controlSwap: AnyTransition { .scale(scale: 0.6).combined(with: .opacity) }
}

extension View {
    func chatMotion<Value: Equatable>(_ motion: Motion, value: Value) -> some View {
        modifier(ChatMotionModifier(motion: motion, value: value))
    }

    func chatMotionTransition(_ base: AnyTransition) -> some View {
        modifier(ChatMotionTransitionModifier(base: base))
    }
}

private struct ChatMotionModifier<Value: Equatable>: ViewModifier {
    let motion: Motion
    let value: Value
    @Environment(\.chatReducesMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(ChatMotion.animation(motion, reduceMotion: reduceMotion), value: value)
    }
}

private struct ChatMotionTransitionModifier: ViewModifier {
    let base: AnyTransition
    @Environment(\.chatReducesMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.transition(ChatMotion.transition(base, reduceMotion: reduceMotion))
    }
}

enum ChatRowStyle {
    static func isAnswer(_ item: ChatItem, kind: RoomKind) -> Bool { false }
}

enum ChatLayout {
    static let sideMargin: CGFloat = 16
    static let bubbleRadius: CGFloat = 20
    static let runRadius: CGFloat = 6
}

@MainActor
enum ChatRowText {
    static func senderName(_ row: ChatRow, roomTitle: String, copy: ChatCopy) -> String {
        if row.item.isOwn { return copy.text(.you) }
        if let name = row.item.senderName, !name.isEmpty { return name }
        return roomTitle
    }

    static func spokenBody(_ row: ChatRow, copy: ChatCopy) -> String {
        switch row.item.kind {
        case .message, .notice: row.item.body
        case .image: copy.text(.photo)
        case let .file(name): name.isEmpty ? copy.text(.file) : name
        case let .placeholder(reason): placeholder(reason, copy: copy)
        default: ""
        }
    }

    static func placeholder(_ reason: ChatItem.PlaceholderReason, copy: ChatCopy) -> String {
        switch reason {
        case .redacted: copy.text(.redacted)
        case .undecryptableOldHistory: copy.text(.undecryptableOldHistory)
        case .undecryptable: copy.text(.undecryptable)
        case .unsupported: copy.text(.unsupported)
        }
    }

    static func delivery(_ mark: DeliveryMark, kind: RoomKind, copy: ChatCopy) -> String? {
        switch mark {
        case .none: nil
        case .sending: copy.text(.pending)
        case .failed: copy.text(.notSent)
        case let .seen(readerCount):
            kind == .assistant ? copy.text(.seen) : copy.text(.seenBy, .number(Int64(max(readerCount, 1))))
        }
    }

    static func speech(_ row: ChatRow, kind: RoomKind, roomTitle: String, theme: ChatTheme) -> RowSpeech {
        let body = spokenBody(row, copy: theme.copy)
        let edited = row.item.isEdited && (kind == .person || kind == .group || row.item.isOwn)
        return RowSpeech(sender: senderName(row, roomTitle: roomTitle, copy: theme.copy),
                         time: theme.time(row.item.timestamp),
                         body: body.isEmpty ? nil : body,
                         edited: edited ? theme.copy.text(.edited) : nil,
                         delivery: delivery(row.delivery, kind: kind, copy: theme.copy),
                         noAnswer: nil)
    }
}

struct RowSpeech: Equatable {
    var sender: String
    var time: String
    var body: String?
    var edited: String?
    var delivery: String?
    var noAnswer: String?
}

extension View {
    func rowSpeech(_ speech: RowSpeech) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel { _ in
                Text(verbatim: speech.sender)
                Text(verbatim: speech.time)
                if let body = speech.body { Text(verbatim: body) }
                if let edited = speech.edited { Text(verbatim: edited) }
                if let delivery = speech.delivery { Text(verbatim: delivery) }
                if let noAnswer = speech.noAnswer { Text(verbatim: noAnswer) }
            }
    }
}

/// Stacks a bubble's parts at the narrowest width that hugs its text while
/// allowing stretchy subviews (code blocks, tables, Bot API buttons) to fill it.
struct BubbleStack: Layout {
    var alignment: HorizontalAlignment = .leading
    var spacing: CGFloat = 0
    var tightens = false

    struct Frame {
        var width: CGFloat
        var sizes: [CGSize]
        var heights: [CGFloat] { sizes.map(\.height) }
    }

    struct Cache {
        var entries: [(limit: CGFloat?, frame: Frame)] = []

        func frame(for limit: CGFloat?) -> Frame? {
            entries.first { BubbleCornerLayout.same($0.limit, limit) }?.frame
        }

        mutating func store(_ frame: Frame, for limit: CGFloat?) {
            entries.removeAll { BubbleCornerLayout.same($0.limit, limit) || BubbleCornerLayout.same($0.limit, frame.width) }
            entries.append((limit, frame))
            entries.append((frame.width, frame))
            if entries.count > 8 { entries.removeFirst(entries.count - 8) }
        }
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let frame = frame(limit: proposal.width, subviews: subviews, cache: &cache)
        let gaps = spacing * CGFloat(max(0, frame.heights.count - 1))
        return CGSize(width: frame.width, height: frame.heights.reduce(0, +) + gaps)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let width = bounds.width
        let frame = frame(limit: width, subviews: subviews, cache: &cache)
        var y = bounds.minY
        for (subview, size) in zip(subviews, frame.sizes) {
            let x: CGFloat = switch alignment {
            case .center: bounds.minX + (width - size.width) / 2
            case .trailing: bounds.maxX - size.width
            default: bounds.minX
            }
            subview.place(at: CGPoint(x: x, y: y),
                          proposal: ProposedViewSize(width: min(size.width, width), height: size.height))
            y += size.height + spacing
        }
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout Cache) -> CGFloat? {
        guard !subviews.isEmpty, guide == .firstTextBaseline || guide == .lastTextBaseline else { return nil }
        let width = bounds.width
        let frame = frame(limit: width, subviews: subviews, cache: &cache)
        let child = ProposedViewSize(width: width, height: nil)
        if guide == .firstTextBaseline, let first = subviews.first {
            return bounds.minY + first.dimensions(in: child)[VerticalAlignment.firstTextBaseline]
        }
        let last = subviews[subviews.count - 1]
        let above = frame.heights.dropLast().reduce(0, +) + spacing * CGFloat(max(0, frame.heights.count - 1))
        return bounds.minY + above + last.dimensions(in: child)[VerticalAlignment.lastTextBaseline]
    }

    private func frame(limit: CGFloat?, subviews: Subviews, cache: inout Cache) -> Frame {
        if let frame = cache.frame(for: limit) { return frame }
        let width = contentWidth(limit: limit, subviews: subviews)
        let frame = Frame(width: width,
                          sizes: subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)) })
        cache.store(frame, for: limit)
        return frame
    }

    private func contentWidth(limit: CGFloat?, subviews: Subviews) -> CGFloat {
        let natural = subviews.map { Double($0.sizeThatFits(.unspecified).width) }
        if let limit, limit.isFinite {
            let fitted = subviews.map { Double($0.sizeThatFits(ProposedViewSize(width: limit, height: nil)).width) }
            let hug = BubbleGeometry.hugWidth(fitted: fitted, natural: natural, limit: Double(limit))
            let wrapped = zip(fitted, natural).contains { $0 + 0.5 < $1 }
            return CGFloat(tightens && wrapped ? tight(hug, subviews: subviews) : hug)
        }
        return CGFloat(natural.max() ?? 0)
    }

    private func tight(_ width: Double, subviews: Subviews) -> Double {
        func heights(_ width: Double) -> [CGFloat] {
            subviews.map { $0.sizeThatFits(ProposedViewSize(width: CGFloat(width), height: nil)).height }
        }
        let reference = heights(width)
        return BubbleGeometry.tightWidth(from: width, slack: Double(Self.spaceSlack)) { candidate in
            zip(heights(candidate), reference).allSatisfy { abs($0 - $1) < 0.5 }
        }
    }

    static var spaceSlack: CGFloat {
        let font = UIFont.preferredFont(forTextStyle: .body)
        return (" " as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 1
    }
}
