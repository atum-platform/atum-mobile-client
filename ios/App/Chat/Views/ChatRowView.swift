import AtumChat
import SwiftUI
import UIKit
#if DEBUG
import OSLog
#endif

/// One display row (plan §2.2): picks the row view for the row's kind and
/// the room's kind (§2.7), and adds the spacing grouping decided (B16; the
/// run time is in the bubble's corner, TL-4, `BubbleMeta`). `Equatable`, so an
/// unchanged row is skipped.
///
/// The event rows carry WS3's long-press menu (B20–B22, `chatRowMenu`): on
/// a bubble, the bubble; on an answer, its quote and text.
struct ChatRowView: View, Equatable {
    let row: ChatRow
    let kind: RoomKind
    let roomTitle: String
    /// The store's off-main parse of this row's body (text, blocks and
    /// links), nil for my own messages and while the parse is pending.
    let parsed: ParsedBody?
    /// HC-6: the open search's matches in this row's words, if any.
    var searchHighlight: ChatSearchHighlight? = nil
    /// The agent may still be writing this message: it never folds.
    var isGrowing = false
    /// Per-row Bot API reply-button activity (replaces global environment
    /// invalidation so only previous & new latest bot rows re-render).
    var isBotReplyActive = false
    /// Deterministic per-notice app-bot display (replaces `AppBotNoticeWatcher`
    /// and global `.environment(\.appBotNoticeDisplays)`).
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
            EmptyView() // never projected (§2.3 rule 4)
        }
    }

    /// Tighter inside a sender run, normal between runs (B16).
    private var topSpacing: CGFloat {
        switch row.item.kind {
        case .message, .image, .file, .placeholder:
            switch row.grouping.position {
            case .middle?, .last?: return 2
            default: return 14
            }
        case .notice: return 10
        case .dayDivider: return 22
        case .readMarker: return 14
        case .timelineStart: return 0
        case .typing: return 12
        case .loadingEarlier: return 4
        case .roomState: return 0
        }
    }
}

#if DEBUG
/// Opt-in lifecycle and layout trace for the simulator fixture and live Debug
/// chats. Keep the lifetime token in SwiftUI state to distinguish a repeated
/// appearance from discarded row state.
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
                    // Report viewport position for the latest message and
                    // dimension changes for the other loaded event rows.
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
    /// B20: the long-press menu (WS3's `messageMenu`) on an event row's
    /// content, from what the chat screen put in the environment: the copy,
    /// the row actions (with the reaction tick and the link gate), my user ID
    /// for the palette's marks and the presenter for its sheets. Rows with
    /// nothing to act on (non-actionable notices, placeholders, virtual rows) get no menu.
    func chatRowMenu(_ row: ChatRow, kind: RoomKind, roomTitle: String,
                     parsedBody: AttributedString?) -> some View {
        modifier(ChatRowMenu(row: row, kind: kind, roomTitle: roomTitle, parsedBody: parsedBody))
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
    @Environment(\.chatPinMenu) private var pinMenu
    @Environment(\.chatForwardMenu) private var forwardMenu

    func body(content: Content) -> some View {
        if let theme, let presenter {
            // TOUCH2: the swipe replies wherever the menu offers "Trả lời".
            let items = MessageMenuRules.items(for: row.item, in: kind, threads: presenter.openThread != nil,
                                               pins: pinMenu?.context, forward: forwardMenu?.context)
            let actions = actions
            let rowID = row.id
            content.messageMenu(row: row, kind: kind, roomTitle: roomTitle,
                                ownUserID: ownUserID.isEmpty ? nil : ownUserID,
                                parsedBody: parsedBody,
                                design: theme.design, actions: actions, presenter: presenter)
                .messageSwipeToReply(enabled: SwipeToReply.isAvailable(menuItems: items), design: theme.design) {
                    actions.reply(rowID)
                }
        } else {
            content
        }
    }
}

// MARK: - Swipe to reply (TOUCH2)

extension View {
    /// TOUCH2 (docs/plans/touch2-element-x.md, spec S1–S5): swipe a message
    /// right to reply, as in Element X. The bubble follows the finger and
    /// slows as it goes (`SwipeToReply.offset`). A reply glyph fades in at
    /// the bubble's leading edge. Passing the threshold gives one heavy tick,
    /// and lifting the finger past it runs `reply` (the menu's own "Trả lời",
    /// so the composer shows the reply chip and focuses). The bubble then
    /// springs back.
    func messageSwipeToReply(enabled: Bool, design: LiveDesign,
                             reply: @escaping @MainActor () -> Void) -> some View {
        modifier(MessageSwipeToReply(enabled: enabled, design: design, reply: reply))
    }
}

private struct MessageSwipeToReply: ViewModifier {
    let enabled: Bool
    let design: LiveDesign
    let reply: @MainActor () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.chatReducesMotion) private var reduceMotion
    /// How far the bubble has moved right, in points.
    @State private var offset: Double = 0
    /// A finger is on the bubble and moving it.
    @State private var dragging = false
    @State private var tracker = SwipeToReply.Tracker()

    /// One generator for every row: the tick at the threshold (spec S2).
    @MainActor private static let haptic = UIImpactFeedbackGenerator(style: .heavy)

    func body(content: Content) -> some View {
        if enabled {
            content
                .offset(x: offset)
                .overlay(alignment: .leading) { glyph }
                .animation(followAnimation, value: offset)
                .gesture(MessageSwipeRecognizer { pan in handle(pan) })
        } else {
            content
        }
    }

    /// The reply glyph sits just left of the bubble's resting place. It
    /// slides out with the bubble and fades in over the threshold distance.
    private var glyph: some View {
        Image(design.symbol(MessageMenuActions.glyph(.reply).rawValue))
            .font(.body)
            .foregroundStyle(design.kit.color(.ink, scheme: scheme))
            .frame(width: SwipeToReply.threshold)
            .opacity(SwipeToReply.iconOpacity(offset: offset))
            .offset(x: -SwipeToReply.threshold + min(offset, SwipeToReply.threshold))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// Element X's follow spring (spec S3). Under Reduce Motion the bubble
    /// tracks the finger directly and returns with the short Reduce Motion
    /// ease, so nothing springs. Nothing animates under the UI-test flag.
    private var followAnimation: Animation? {
        if ChatMotion.disabledForUITests { return nil }
        if reduceMotion { return dragging ? nil : Motion.standard.animation(reduceMotion: true) }
        return .interactiveSpring().speed(0.5) // design-lint: allow: TOUCH2 S3
    }

    private func handle(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            Self.haptic.prepare()
            tracker.reset()
            dragging = true
            follow(pan)
        case .changed:
            follow(pan)
        case .ended:
            let replies = SwipeToReply.replies(offset: offset)
            settle()
            if replies { reply() }
        case .cancelled, .failed:
            settle()
        default:
            break
        }
    }

    private func follow(_ pan: UIPanGestureRecognizer) {
        let translation = pan.translation(in: nil)
        offset = SwipeToReply.offset(translationX: translation.x, translationY: translation.y)
        if tracker.update(offset: offset) {
            Self.haptic.impactOccurred()
        }
    }

    private func settle() {
        dragging = false
        tracker.reset()
        offset = 0
    }
}

/// The swipe's UIKit pan (spec S4). It never recognises beside another
/// recognizer, and it starts only for a rightward, mostly sideways move, so a
/// vertical scroll always wins (`SwipeToReply.shouldBegin`). A touch in the
/// leading edge strip is never taken, and the pan waits for the system's
/// edge back swipe to fail, so swiping back from the edge always works. The
/// iOS 26 content back swipe waits for this pan to fail instead: on a
/// message, a sideways swipe replies; anywhere else it still goes back.
/// UIKit rather than SwiftUI's `DragGesture`, which fights the scroll view
/// on iOS 18 and later.
private struct MessageSwipeRecognizer: UIGestureRecognizerRepresentable {
    let changed: @MainActor (UIPanGestureRecognizer) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = ReplyPan()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        changed(recognizer)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            !SwipeToReply.startsInBackSwipeEdge(x: touch.location(in: nil).x)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            let translation = pan.translation(in: pan.view)
            return SwipeToReply.shouldBegin(velocityX: velocity.x, velocityY: velocity.y,
                                            translationX: translation.x, translationY: translation.y)
        }
    }

    /// Keep failure ordering on the UIKit recognizer itself so UIKit can
    /// resolve it across the SwiftUI and navigation controller view hierarchies.
    private final class ReplyPan: UIPanGestureRecognizer {
        override func shouldRequireFailure(of other: UIGestureRecognizer) -> Bool {
            Self.navigationController(for: other)?.interactivePopGestureRecognizer === other
                || super.shouldRequireFailure(of: other)
        }

        override func shouldBeRequiredToFail(by other: UIGestureRecognizer) -> Bool {
            Self.navigationController(for: other)?.interactiveContentPopGestureRecognizer === other
                || super.shouldBeRequiredToFail(by: other)
        }

        /// UIKit installs the navigation pans on the controller's view.
        private static func navigationController(for recognizer: UIGestureRecognizer) -> UINavigationController? {
            var responder: UIResponder? = recognizer.view
            while let current = responder {
                if let navigation = current as? UINavigationController {
                    return navigation
                }
                responder = current.next
            }
            return nil
        }
    }
}

// MARK: - Motion (polish P3)

extension ChatMotion {
    /// A motion token's curve inside the chat: none under the UI-test flag (XCUITest must
    /// see the screen settle at once), the token's Reduce Motion ease when `reduceMotion`
    /// (`\.chatReducesMotion`, which folds both in), else the token itself.
    static func animation(_ motion: Motion, reduceMotion: Bool) -> Animation? {
        disabledForUITests ? nil : motion.animation(reduceMotion: reduceMotion)
    }

    /// An insert or removal transition inside the chat: `base`, or a plain fade under
    /// Reduce Motion, so nothing slides or scales.
    static func transition(_ base: AnyTransition, reduceMotion: Bool) -> AnyTransition {
        Motion.transition(base, reduceMotion: reduceMotion)
    }

    /// How a control the composer swaps in and out (send, Stop, Stopping…) appears:
    /// it grows out of its own centre while it fades, as the system's buttons do.
    static var controlSwap: AnyTransition { .scale(scale: 0.6).combined(with: .opacity) }
}

extension View {
    /// Animates changes to `value` with a motion token, honouring the chat's reduce
    /// flag (`\.chatReducesMotion`) and the UI-test flag. The chat's own `.motion`.
    func chatMotion<Value: Equatable>(_ motion: Motion, value: Value) -> some View {
        modifier(ChatMotionModifier(motion: motion, value: value))
    }

    /// Inserts and removes this view with `base`, or a fade under the chat's reduce flag.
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

/// Which look an event row gets (§9.1: agent chat like a person's).
enum ChatRowStyle {
    /// Flipped by the owner's 2026-10-20 direction: agent and bot messages
    /// are left bubbles like a person's, never bare full-width answers.
    static func isAnswer(_ item: ChatItem, kind: RoomKind) -> Bool {
        false
    }
}

enum ChatLayout {
    static let sideMargin: CGFloat = 16
    /// The widest bubble stops `BubbleGeometry.farSideGap` short of the
    /// screen's far edge (Telegram's geometry, owner 2026-11-11), and hugs its
    /// content below that (`BubbleGeometry`, `BubbleStack`).
    static let bubbleRadius: CGFloat = 20
    /// The inner corner between two bubbles of one run.
    static let runRadius: CGFloat = 6
}

/// Words for rows: sender names and what a row says when read aloud.
@MainActor
enum ChatRowText {
    /// The sender as the chat shows it: "Bạn" for me, the profile name, or
    /// the room's title (an agent, a bot or the other person); never a raw
    /// Matrix ID.
    static func senderName(_ row: ChatRow, roomTitle: String, copy: ChatCopy) -> String {
        if row.item.isOwn { return copy.text(.you) }
        if let name = row.item.senderName, !name.isEmpty { return name }
        return roomTitle
    }

    /// The row's content in words (VoiceOver, the incoming announcement).
    static func spokenBody(_ row: ChatRow, copy: ChatCopy) -> String {
        switch row.item.kind {
        case .message, .notice: return row.item.body
        case .image: return copy.text(.photo)
        case let .file(name): return name.isEmpty ? copy.text(.file) : name
        case let .placeholder(reason): return placeholder(reason, copy: copy)
        default: return ""
        }
    }

    /// B19: one line per reason, from the exported copy.
    static func placeholder(_ reason: ChatItem.PlaceholderReason, copy: ChatCopy) -> String {
        switch reason {
        case .redacted: copy.text(.redacted)
        case .undecryptableOldHistory: copy.text(.undecryptableOldHistory)
        case .undecryptable: copy.text(.undecryptable)
        case .unsupported: copy.text(.unsupported)
        }
    }

    /// B7: the delivery mark in words; nil when it shows nothing. A settled,
    /// unread message says nothing here (desktop #89: no "Sent" receipt);
    /// the read state is the faces' own label, said the same way here as
    /// desktop's `MatrixSendState` `aria-label` and `ReaderAvatarMarks`:
    /// "Đã xem" in my assistant's chat, "Đã xem · N" in every other room.
    static func delivery(_ mark: DeliveryMark, kind: RoomKind, copy: ChatCopy) -> String? {
        switch mark {
        case .none: nil
        case .sending: copy.text(.pending)
        case .failed: copy.text(.notSent)
        case let .seen(readerCount):
            kind == .assistant ? copy.text(.seen) : copy.text(.seenBy, .number(Int64(max(readerCount, 1))))
        }
    }

    /// B16: every event row's accessibility label carries sender, time and
    /// delivery state with the content, as separate parts the system joins
    /// (`RowSpeech`), so no separator is written here (WS-C inventory).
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

/// The parts of one row's accessibility label, in reading order.
struct RowSpeech: Equatable {
    var sender: String
    var time: String
    var body: String?
    var edited: String?
    var delivery: String?
    var noAnswer: String?
}

extension View {
    /// One accessibility element whose label is the row's parts, joined by
    /// the system (`accessibilityLabel(content:)`), never by a separator
    /// written in Swift.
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

/// Places one bubble at most the widest bubble wide
/// (`BubbleGeometry.maxWidth`), on the leading or trailing side. A `Layout`,
/// so no geometry reader sits in the lazy stack.
struct BubbleColumn: Layout {
    var trailing: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 360
        let height = subviews.map { $0.sizeThatFits(childProposal(width)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            let size = subview.sizeThatFits(childProposal(bounds.width))
            let x = trailing ? bounds.maxX - size.width : bounds.minX
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(size))
        }
    }

    private func childProposal(_ width: CGFloat) -> ProposedViewSize {
        ProposedViewSize(width: CGFloat(BubbleGeometry.maxWidth(row: Double(width), margin: Double(ChatLayout.sideMargin))),
                         height: nil)
    }
}

/// A bubble's parts stacked top to bottom, as wide as the widest part needs
// Preserve user-visible identity, state and recovery behavior across connection changes.
/// whole offered width as soon as one part is stretchy (a code block, a table,
/// a rule, a row of Bot API buttons), so one short line with a button would
/// fill the widest bubble. Here each part counts the narrower of its width at
/// the offered width and its natural width (`BubbleGeometry.hugWidth`), then
/// every part is laid out at the result, so stretchy parts fill the bubble the
/// text set. A `Layout`: no geometry feedback in the lazy transcript (G-scroll).
///
/// With `tightens` (a bubble's own stack), wrapped text also loses the one
/// trailing space SwiftUI counts in its longest line, so the bubble ends at
/// the words (`BubbleGeometry.tightWidth`): Telegram's tight hug.
struct BubbleStack: Layout {
    var alignment: HorizontalAlignment = .leading
    var spacing: CGFloat = 0
    var tightens = false

    /// The width and the parts' heights worked out for an offered width,
    /// kept under that width and under the resulting one: SwiftUI offers a
    /// bubble its own width again (and places it at that width) after
    /// sizing it at the row's, and a single-width cache measured every part
    /// twice per pass, alternating. A few entries cover the widths a row
    /// meets (its own, the row's, an ideal-size probe); SwiftUI drops the
    /// cache when the parts change.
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
            let x: CGFloat
            switch alignment {
            case .center: x = bounds.minX + (width - size.width) / 2
            case .trailing: x = bounds.maxX - size.width
            default: x = bounds.minX
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(size.width, width),
                                                                              height: size.height))
            y += size.height + spacing
        }
    }

    /// The first part's first text baseline and the last part's last one,
    /// so a bubble's corner (`BubbleCornerLayout`) meets the last line of
    /// text inside it.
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

    /// The narrowest width, at most one space below `width`, at which every
    /// part keeps its height.
    private func tight(_ width: Double, subviews: Subviews) -> Double {
        func heights(_ width: Double) -> [CGFloat] {
            subviews.map { $0.sizeThatFits(ProposedViewSize(width: CGFloat(width), height: nil)).height }
        }
        let reference = heights(width)
        return BubbleGeometry.tightWidth(from: width, slack: Double(Self.spaceSlack)) { candidate in
            zip(heights(candidate), reference).allSatisfy { abs($0 - $1) < 0.5 }
        }
    }

    /// One space of body text at the current text size, and a point over.
    static var spaceSlack: CGFloat {
        let font = UIFont.preferredFont(forTextStyle: .body)
        return (" " as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 1
    }
}
