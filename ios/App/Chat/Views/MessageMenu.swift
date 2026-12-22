import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI
import Textual
import UIKit

// TOUCH2 (docs/plans/touch2-element-x.md) adds the sender's face to the
// sheet's header and an "add reaction" button that opens the reaction picker
// (`EmojiReactionPicker`), and makes the Reduce Motion lift match Element X.
//
// The long-press menu (revamp plan B20–B22, §2.7, §3.5). TOUCH1 (owner,
// 1 Dec 2026) matches Element X's behaviour: a hold of 0.25 s that never runs
// beside the transcript's scroll lifts the bubble, the menu opens half a
// second later with a heavy tick, and the menu is a system sheet (medium and
// large detents) that any tap outside it, or a swipe down, closes. The
// behaviour spec, with Element X file:line citations, is
// docs/plans/touch1-element-x-gestures.md; no Element X code is used. The
// sheet carries the reaction row (desktop's set) and the items: "Trả lời",
// "Sao chép", "Chọn văn bản" on answers, "Sửa" on my messages in people
// chats, "Xóa" (danger) on my messages. Which items a row offers is
// `MessageMenuRules` (tested); every action goes through the frozen
// `ChatActions`, which the store enforces again.
//
// The sheets the menu and the failed-send mark open (select text, the delete
// confirmation, "Thử lại" / "Xóa") hang once on the chat screen
// (`messageActionSheets`), driven by one `MessageActionsPresenter`, so a row
// recycled by the lazy stack never owns a presentation.

/// What the menu and the failed-send mark ask the chat screen to present.
/// One per chat screen, handed to rows through the environment
/// (`messageActions`).
@MainActor
@Observable
final class MessageActionsPresenter {
    var selectText: SelectTextRequest?
    var deleteRequest: DeleteRequest?
    var failedSend: FailedSendRequest?
    /// "Báo cáo" on someone else's message: the report sheet (HC-2).
    var reportRequest: ReportMessageRequest?
    /// The message-actions sheet on screen, if any.
    var actionsOverlay: MessageOverlayRequest?
    /// TOUCH2: the reaction picker the sheet's "add reaction" button opened.
    var emojiPicker: EmojiPickerRequest?
    /// What a menu item still has to do once the sheet has gone: another sheet
    /// or the delete alert can only be presented then (the sheet's `onDismiss`).
    @ObservationIgnored var afterOverlay: (() -> Void)?

    /// The sheet has gone: run what waited for it.
    func overlayDismissed() {
        let after = afterOverlay
        afterOverlay = nil
        after?()
    }

    /// A link tapped in the select-text sheet (B17): the sheet closes first
    /// and the link is routed once it has gone, because the chat screen
    /// presents the in-app page or the held-link line, and SwiftUI presents
    /// nothing from under a presented sheet.
    @ObservationIgnored var linkAfterSelectText: String?
    /// "Reply in thread" (TS-6b, chat parity S4): opens the room's thread on
    /// this root. Set in a Team Space channel or conversation and in an
    /// eligible human group, never inside a thread; nil offers no item.
    var openThread: ((String) -> Void)?
    /// Team Space (wave 1): Reply opens the thread (Mattermost mobile
    /// collapsed reply threads) rather than quoting in the channel.
    var replyOpensThread = false

    /// The select-text sheet's link tap: close the sheet, then route.
    func openLinkFromSelectText(_ url: String) {
        linkAfterSelectText = url
        selectText = nil
    }

    /// A system menu, sheet or delete confirmation covers the chat: its bottom does
    /// not count as visible, so no receipt goes out meanwhile (B13).
    var covers: Bool {
        actionsOverlay != nil || selectText != nil || deleteRequest != nil || failedSend != nil
            || reportRequest != nil || emojiPicker != nil
    }

    /// B8: tapping "Chưa gửi được" under a failed bubble (the row view's
    /// mark) offers "Thử lại" and "Xóa".
    func showFailedSend(_ row: ChatRow) {
        failedSend = FailedSendRequest(itemID: row.id, body: row.item.body,
                                       kind: row.item.kind, media: row.item.media)
    }
}

/// TOUCH2 (spec R1): the reaction picker for one message.
struct EmojiPickerRequest: Identifiable, Equatable {
    let itemID: String
    var id: String { itemID }
}

/// "Báo cáo" on one message: the sheet asks for an optional reason first.
struct ReportMessageRequest: Identifiable, Equatable {
    let itemID: String
    var id: String { itemID }
}

/// "Xóa với mọi người?" for one of my messages (B20; desktop asks the same).
struct DeleteRequest: Identifiable, Equatable {
    let itemID: String
    /// My assistant's name in an assistant chat: it may still remember what
    /// it read (desktop's note).
    let assistantName: String?
    var id: String { itemID }
}

extension EnvironmentValues {
    /// The chat screen's presenter, for row views (the failed-send mark).
    @Entry var messageActions: MessageActionsPresenter?
}

extension View {
    /// B20: the long-press menu for one row. Rows with nothing to act on
    /// (non-actionable notices, placeholders, virtual rows) get no menu. `ownUserID` marks
    /// the reactions I already gave (nil: none marked); `parsedBody` is the
    /// store's parse of an answer (`ConversationStore.parsedBody(for:)`), so
    /// the preview and the select-text sheet never parse again.
    func messageMenu(row: ChatRow, kind: RoomKind, roomTitle: String, ownUserID: String?,
                     parsedBody: AttributedString?, design: LiveDesign, actions: ChatActions,
                     presenter: MessageActionsPresenter) -> some View {
        modifier(MessageMenuModifier(row: row, kind: kind, roomTitle: roomTitle, ownUserID: ownUserID,
                                     parsedBody: parsedBody, design: design, actions: actions, presenter: presenter))
    }

    /// The menu's and the failed-send mark's presentations, once per chat
    /// screen: the select-text sheet, the delete confirmation and the
    /// failed-send sheet.
    func messageActionSheets(_ presenter: MessageActionsPresenter, design: LiveDesign,
                             actions: ChatActions) -> some View {
        modifier(MessageActionSheets(presenter: presenter, design: design, actions: actions))
    }
}

/// One long press on an event row opens the actions sheet for it.
struct MessageOverlayRequest: Identifiable {
    let row: ChatRow
    let kind: RoomKind
    let roomTitle: String
    let ownUserID: String?
    let parsedBody: AttributedString?
    let items: [MessageMenuItem]
    /// The chat's shared pins when the menu opened (S5): what Pin and Unpin
    /// do, and whether they may run now. Nil where the chat has none.
    var pins: ChatPinMenu? = nil
    /// The chat's Forward route when the menu opened (S10). Nil where it has none.
    var forward: ChatForwardMenu? = nil
    /// TOUCH2 (spec H1): the sender's face for the header, and the chat's
    /// Matrix thumbnail loader. The sheet is presented outside the chat's
    /// environment, so the row hands both over when it opens the menu.
    var face: ChatFace? = nil
    var loadMatrixThumbnail: ChatThumbnailLoader? = nil
    var id: String { row.id }
}

/// TOUCH1 (docs/plans/touch1-element-x-gestures.md, spec X1–X3): the row's
/// hold. Nothing shows on touch-down. Once a finger has stayed still for
/// `holdThreshold`, the bubble lifts (a little larger, with a soft shadow);
/// `openDelay` later the menu opens with a heavy tick. A lift before then
/// cancels it, and the bubble settles back when the finger lifts.
private struct MessageMenuModifier: ViewModifier {
    let row: ChatRow
    let kind: RoomKind
    let roomTitle: String
    let ownUserID: String?
    let parsedBody: AttributedString?
    let design: LiveDesign
    let actions: ChatActions
    let presenter: MessageActionsPresenter

    @Environment(\.chatPinMenu) private var pinMenu
    @Environment(\.chatForwardMenu) private var forwardMenu
    @Environment(\.chatReducesMotion) private var reduceMotion
    @Environment(\.chatRoomFace) private var roomFace
    @Environment(\.chatMembers) private var members
    @Environment(\.chatLoadMatrixThumbnail) private var loadMatrixThumbnail
    /// The hold was recognised and the finger is still down.
    @State private var holding = false
    /// Opens the menu once the hold has lasted `openDelay`.
    @State private var opening: Task<Void, Never>?

    /// How long a finger stays still before the bubble lifts.
    static let holdThreshold: Double = 0.25
    /// How long the lifted bubble is held before the menu opens.
    static let openDelay: Duration = .milliseconds(500)
    /// The lifted bubble's size.
    static let liftedScale: CGFloat = 1.05

    func body(content: Content) -> some View {
        let items = MessageMenuRules.items(for: row.item, in: kind, threads: presenter.openThread != nil,
                                           replyOpensThread: presenter.replyOpensThread,
                                           pins: pinMenu?.context, forward: forwardMenu?.context)
        if items.isEmpty {
            content
        } else {
            let opened = presenter.actionsOverlay?.id == row.id
            content
                // Gate offscreen compositing + dual lift shadows strictly to active
                // hold so normal scrolling executes zero offscreen CoreAnimation
                // render passes per bubble.
                .modifier(HoldLiftModifier(holding: holding, radius: design.kit.phoneRadius(.lg)))
                // TOUCH2 (spec M1): under Reduce Motion the bubble still lifts,
                // but at once, with no spring, as Element X does.
                .scaleEffect(holding ? Self.liftedScale : 1)
                .animation(liftAnimation, value: holding)
                .gesture(MessageHoldRecognizer(threshold: Self.holdThreshold) { held in
                    hold(held, items: items)
                })
                // One heavy tick when the menu opens, never when it closes.
                .sensoryFeedback(.impact(weight: .heavy), trigger: opened) { _, now in now }
                // VoiceOver: every item is an action on the message itself.
                .accessibilityActions {
                    ForEach(items.filter { $0 != .react && MessageMenuRules.isEnabled($0, pins: pinMenu?.context,
                                                                                    forward: forwardMenu?.context) },
                            id: \.self) { item in
                        Button(MessageMenuActions.title(item, design: design)) {
                            MessageMenuActions.perform(item, row: row, kind: kind, roomTitle: roomTitle,
                                                       parsedBody: parsedBody, actions: actions,
                                                       presenter: presenter, pins: pinMenu, forward: forwardMenu)
                        }
                    }
                    if items.contains(.react) {
                        Button(ChatCopy.text(design, ChatCopy.Key.react)) { open(items) }
                    }
                }
        }
    }

    /// A slow spring, starting a beat after the hold is recognised; back
    /// without the beat. No animation under Reduce Motion (the lift and the
    /// shadow just appear, as in Element X) or the UI-test flag.
    private var liftAnimation: Animation? {
        // Element X's hold spring, matched for TOUCH1 (spec X2).
        ChatMotion.disabledForUITests || reduceMotion
            ? nil : .spring(response: 0.7).delay(holding ? 0.1 : 0) // design-lint: allow: TOUCH1 X2
    }

    private func hold(_ held: Bool, items: [MessageMenuItem]) {
        holding = held
        opening?.cancel()
        opening = nil
        guard held else { return }
        opening = Task { @MainActor in
            try? await Task.sleep(for: Self.openDelay)
            guard !Task.isCancelled else { return }
            open(items)
        }
    }

    private func open(_ items: [MessageMenuItem]) {
        guard presenter.actionsOverlay == nil else { return }
        let face = ChatFace.menuSender(row.item, kind: kind, roomTitle: roomTitle, roomFace: roomFace,
                                       members: members, ownName: ChatCopy.text(design, ChatCopy.Key.you))
        presenter.actionsOverlay = MessageOverlayRequest(row: row, kind: kind, roomTitle: roomTitle,
                                                         ownUserID: ownUserID, parsedBody: parsedBody,
                                                         items: items, pins: pinMenu, forward: forwardMenu,
                                                         face: face, loadMatrixThumbnail: loadMatrixThumbnail)
    }
}

/// Applies `.compositingGroup()` and the dual lift shadows ONLY while `holding`
/// is true so normal scrolling executes zero offscreen CoreAnimation passes.
private struct HoldLiftModifier: ViewModifier {
    let holding: Bool
    let radius: CGFloat

    func body(content: Content) -> some View {
        // Keep the gesture's target and its state in one structural position.
        // Only the shadow silhouette enters and leaves the view hierarchy.
        content.background {
            if holding {
                let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
                shape.fill(.black)
                    .shadow(color: .black.opacity(0.2), radius: 12)
                    .shadow(color: .black.opacity(0.1), radius: 3)
                    .overlay { shape.fill(.black).blendMode(.destinationOut) }
                    .compositingGroup()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// A finger held still on a row (TOUCH1, spec X1): UIKit's long press at
/// `threshold`, which never recognises beside another recognizer. A scroll
/// that starts first fails it, so a finger resting on a bubble while the chat
/// scrolls shows nothing; a hold that starts first keeps the transcript still
/// until the finger lifts. `changed(true)` once the hold is recognised,
/// `changed(false)` when it ends, is cancelled or fails. UIKit rather than
/// SwiftUI's `LongPressGesture`, which on iOS 18 and later fights the scroll
/// view.
private struct MessageHoldRecognizer: UIGestureRecognizerRepresentable {
    let threshold: Double
    let changed: @MainActor (Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = threshold
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        recognizer.minimumPressDuration = threshold
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began: changed(true)
        case .ended, .cancelled, .failed: changed(false)
        default: break
        }
    }

    /// Refuses every simultaneous recognition it is asked about.
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            false
        }
    }
}

/// What each menu item says, shows and does; shared by the sheet and the
/// VoiceOver actions.
@MainActor
enum MessageMenuActions {
    static func title(_ item: MessageMenuItem, design: LiveDesign) -> String {
        switch item {
        case .react: ChatCopy.text(design, ChatCopy.Key.react)
        case .reply: ChatCopy.text(design, ChatCopy.Key.reply)
        case .replyInThread: design.text("src.matrix.thread-copy.copy.replyInThread")
        // Team Space: Mattermost mobile's one "Reply", which opens the thread.
        case .replyThread: ChatCopy.text(design, ChatCopy.Key.reply)
        case .copy: ChatCopy.text(design, ChatCopy.Key.copy)
        case .selectText: ChatCopy.text(design, ChatCopy.Key.selectText)
        case .pin: ChatCopy.text(design, ChatCopy.Key.pin)
        case .unpin: ChatCopy.text(design, ChatCopy.Key.unpin)
        case .forward: design.text("src.matrix.chat-copy.copies.forward")
        case .edit: ChatCopy.text(design, ChatCopy.Key.edit)
        case .report: ChatCopy.text(design, ChatCopy.Key.report)
        case .delete: ChatCopy.text(design, ChatCopy.Key.delete)
        }
    }

    static func glyph(_ item: MessageMenuItem) -> AtumGlyph {
        switch item {
        case .react: .smiley
        case .reply: .arrowBackUp
        // The vendored Phosphor subset has no Messages glyph (desktop's thread mark).
        case .replyInThread: .messageCircle
        case .replyThread: .arrowBackUp
        case .copy: .copy
        case .selectText: .fileText
        case .pin: .pin
        case .unpin: .pinOff
        case .forward: .arrowUpRight
        case .edit: .pencil
        // The vendored Phosphor subset has no flag (desktop's Flag); the
        // warning circle is the Kit's nearest mark.
        case .report: .alertCircle
        case .delete: .trash
        }
    }

    /// Whether an item runs only once the menu's sheet has gone: everything
    /// that presents (a sheet, the delete alert, the thread panel) or moves the
    /// keyboard on to the composer (Reply, Edit). Copy runs at once.
    static func waitsForCover(_ item: MessageMenuItem) -> Bool {
        switch item {
        case .copy, .react, .pin, .unpin: false
        case .reply, .replyInThread, .replyThread, .selectText, .forward, .edit, .report, .delete: true
        }
    }

    static func perform(_ item: MessageMenuItem, row: ChatRow, kind: RoomKind, roomTitle: String,
                        parsedBody: AttributedString?, actions: ChatActions,
                        presenter: MessageActionsPresenter, pins: ChatPinMenu? = nil,
                        forward: ChatForwardMenu? = nil) {
        switch item {
        case .react: break
        case .forward:
            // Re-derived once the sheet has gone; the SDK adapter checks the
            // original event and its displayed revision again.
            guard let forward, MessageMenuRules.isEnabled(item, pins: nil, forward: forward.context),
                  let eventID = MessageMenuRules.forwardEventID(for: row.item) else { return }
            forward.open(eventID, row, roomTitle)
        case .reply: actions.reply(row.id)
        case .replyInThread, .replyThread:
            if let rootID = MessageMenuRules.threadRootID(for: row.item) { presenter.openThread?(rootID) }
        case .copy: actions.copy(row.id)
        case .pin, .unpin:
            // Re-derived from the row and the snapshot the menu opened with;
            // the SDK checks power and the current list again before writing.
            guard let pins, MessageMenuRules.isEnabled(item, pins: pins.context),
                  let eventID = MessageMenuRules.pinEventID(for: row.item, in: pins.context.scope,
                                                            canChange: pins.context.canChange) else { return }
            pins.setPinned(item == .pin, eventID)
        case .selectText:
            presenter.selectText = SelectTextRequest(itemID: row.id, body: row.item.markdownBody,
                                                     parsed: parsedBody)
        case .edit: actions.edit(row.id)
        case .report: presenter.reportRequest = ReportMessageRequest(itemID: row.id)
        case .delete:
            if MessageMenuRules.deleteNeedsConfirmation(row.item) {
                presenter.deleteRequest = DeleteRequest(itemID: row.id,
                                                        assistantName: kind == .assistant ? roomTitle : nil)
            } else {
                actions.delete(row.id)
            }
        }
    }
}

/// TOUCH1 (docs/plans/touch1-element-x-gestures.md, spec X5–X8): the
/// message's actions as a system sheet, at half height and draggable to full
/// height. The system dims the chat behind it, and any tap on the dim, a
/// swipe down or an action closes it. Top to bottom: who sent the message,
/// what it is and when; the reaction row; the items, with Report and Delete
/// apart at the end.
struct MessageActionsSheet: View {
    let request: MessageOverlayRequest
    let design: LiveDesign
    let actions: ChatActions
    let presenter: MessageActionsPresenter

    @Environment(\.colorScheme) private var scheme
    /// The reaction row's own width, so a row that fits sits centred.
    @State private var reactionsWidth: CGFloat = 0
    /// Review A2: the reactions follow Dynamic Type, within limits that keep
    /// them at least 44 pt to tap.
    @ScaledMetric(relativeTo: .title2) private var emojiSize: CGFloat = 26
    @ScaledMetric(relativeTo: .title2) private var reactionTarget: CGFloat = 44

    private var kit: AtumKit { design.kit }
    private var hasReactions: Bool { request.items.contains(.react) }
    private var primaryItems: [MessageMenuItem] {
        request.items.filter { $0 != .react && !Self.isSecondary($0) }
    }
    private var secondaryItems: [MessageMenuItem] { request.items.filter(Self.isSecondary) }

    /// Report and Delete close the list, after a divider.
    static func isSecondary(_ item: MessageMenuItem) -> Bool { item == .report || item == .delete }

    var body: some View {
        VStack(spacing: kit.space(.s2)) {
            header
                .padding(.horizontal, kit.space(.s4))
                .padding(.top, 32)
                .padding(.bottom, kit.space(.s1))
            divider
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if hasReactions {
                        reactions
                            .padding(.bottom, kit.space(.s2))
                        divider
                    }
                    VStack(spacing: 0) {
                        rows(primaryItems)
                        if !primaryItems.isEmpty, !secondaryItems.isEmpty { divider }
                        rows(secondaryItems)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(Self.menuID)
                }
            }
        }
        .presentationSizing(.page)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(kit.color(.surface, scheme: scheme))
        .accessibilityAction(.escape) { close() }
        .atumDesign(design)
    }

    private var divider: some View {
        Rectangle()
            .fill(kit.color(.line, scheme: scheme))
            .frame(height: 0.5)
            .accessibilityHidden(true)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: kit.space(.s2)) {
            // TOUCH2 (spec H1): the sender's face, as Element X's header has.
            if let face = request.face {
                ChatFaceView(face: face, size: Self.headerFace)
                    .environment(\.chatLoadMatrixThumbnail, request.loadMatrixThumbnail)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 0) {
                if let senderName {
                    Text(verbatim: senderName)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(kit.color(.ink, scheme: scheme))
                }
                Text(verbatim: summary)
                    .font(.subheadline)
                    .foregroundStyle(design.color("soft", scheme: scheme))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: time)
                .font(.caption2)
                .foregroundStyle(design.color("soft", scheme: scheme))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(Self.previewID)
    }

    /// The sender's name; in a 1:1 chat with no name on the event, the chat's
    /// title. My own message without a name on the event says "Bạn" beside my
    /// face (TOUCH2: Element X always names the sender).
    private var senderName: String? {
        let item = request.row.item
        if let name = item.senderName, !name.isEmpty { return name }
        if item.isOwn { return ChatCopy.text(design, ChatCopy.Key.you) }
        guard request.kind != .group, !request.roomTitle.isEmpty else { return nil }
        return request.roomTitle
    }

    /// Element X's timeline avatar size in its menu header.
    static let headerFace: CGFloat = 32

    /// One line saying what the message is.
    private var summary: String {
        let item = request.row.item
        let text: String
        switch item.kind {
        case .image:
            text = item.body.isEmpty ? ChatCopy.text(design, ChatCopy.Key.photo) : item.body
        case let .file(name):
            text = item.media?.filename ?? name
        default:
            text = request.parsedBody.map { String($0.characters) } ?? item.body
        }
        return text.replacingOccurrences(of: "\n", with: " ")
    }

    private var time: String {
        request.row.item.timestamp.formatted(
            Date.FormatStyle(date: .omitted, time: .shortened).locale(Locale(identifier: design.locale)))
    }

    // MARK: Reactions

    /// The quick reactions, then the "add reaction" button that opens the
    /// emoji picker (TOUCH2, spec R1), as Element X lays out its row.
    private var reactions: some View {
        let target = min(reactionTarget, 52)
        return HStack(spacing: kit.space(.s2)) {
            quickReactions(target: target)
            Button(action: openPicker) {
                Image(design.symbol(AtumGlyph.smiley.rawValue))
                    .font(.title2)
                    .foregroundStyle(design.color("soft", scheme: scheme))
                    .frame(width: target, height: target)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, kit.space(.s2))
            .accessibilityLabel(ChatCopy.text(design, ChatCopy.Key.react))
            .accessibilityIdentifier(Self.addReactionID)
        }
    }

    private func quickReactions(target: CGFloat) -> some View {
        let choices = MessageMenuRules.reactionChoices(for: request.row.item, ownUserID: request.ownUserID)
        return ScrollView(.horizontal) {
            HStack(spacing: kit.space(.s2)) {
                ForEach(choices, id: \.key) { choice in
                    Button {
                        react(choice.key)
                    } label: {
                        Text(verbatim: choice.key)
                            .font(.system(size: min(emojiSize, 34)))
                            // At least 44 pt to tap (the Kit's phone control height).
                            .frame(width: target, height: target)
                            .background {
                                if choice.isSelected {
                                    Circle().fill(kit.color(.fillSelected, scheme: scheme))
                                }
                            }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ChatCopy.text(design, ChatCopy.Key.reactWith, [.text(choice.key)]))
                    .accessibilityAddTraits(choice.isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, kit.space(.s4))
            .frame(minWidth: reactionsWidth, alignment: .center)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { reactionsWidth = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(Self.reactionsID)
    }

    private func react(_ key: String) {
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        actions.toggleReaction(request.row.id, key)
        close()
    }

    /// The menu closes first; the picker opens from its `onDismiss`, once it
    /// has gone (Element X waits a fixed beat instead).
    private func openPicker() {
        let presenter = presenter
        let itemID = request.row.id
        close { presenter.emojiPicker = EmojiPickerRequest(itemID: itemID) }
    }

    // MARK: Items

    @ViewBuilder
    private func rows(_ items: [MessageMenuItem]) -> some View {
        ForEach(items, id: \.self) { item in
            let enabled = MessageMenuRules.isEnabled(item, pins: request.pins?.context,
                                                     forward: request.forward?.context)
            let title = MessageMenuActions.title(item, design: design)
            Button(role: item == .delete ? .destructive : nil) {
                perform(item)
            } label: {
                HStack(spacing: kit.space(.s4)) {
                    Group {
                        if enabled {
                            Image(design.symbol(MessageMenuActions.glyph(item).rawValue))
                                .font(.body)
                        } else {
                            // A pin write is still reaching sync (S5): the
                            // item waits instead of writing a stale list.
                            ProgressView().controlSize(.small)
                        }
                    }
                    .frame(width: 24)
                    .accessibilityHidden(true)
                    Text(title)
                        .font(.body)
                }
            }
            .buttonStyle(MenuSheetRowStyle(color: kit.color(item == .delete ? .danger : enabled ? .ink : .ink3,
                                                            scheme: scheme)))
            .disabled(!enabled)
            .accessibilityLabel(title)
        }
    }

    /// Items that present something or move the keyboard run once the sheet
    /// has gone (`waitsForCover`); the rest run at once.
    private func perform(_ item: MessageMenuItem) {
        let request = request
        let actions = actions
        let presenter = presenter
        let run = {
            MessageMenuActions.perform(item, row: request.row, kind: request.kind,
                                       roomTitle: request.roomTitle, parsedBody: request.parsedBody,
                                       actions: actions, presenter: presenter, pins: request.pins,
                                       forward: request.forward)
        }
        if MessageMenuActions.waitsForCover(item) {
            close(then: run)
        } else {
            run()
            close()
        }
    }

    /// Dismisses the sheet; `then` runs from its `onDismiss`, once it has gone.
    private func close(then after: (() -> Void)? = nil) {
        if let after { presenter.afterOverlay = after }
        presenter.actionsOverlay = nil
    }

    /// The sheet's parts, for UI tests (beside the frozen row IDs).
    static let reactionsID = "menu.reactions"
    static let addReactionID = "menu.addReaction"
    static let previewID = "menu.preview"
    static let menuID = "menu.items"
}

/// A row of the actions sheet (spec X7): icon and title across the sheet,
/// fading while pressed rather than scaling.
private struct MenuSheetRowStyle: ButtonStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.3 : 1)
    }
}

extension LiveDesign {
    /// Textual's inline style for the chat's markdown outside the transcript
    /// (the menu preview, the select-text sheet): links ink and underlined,
    /// as `NativeRichText` draws them. Textual's default link colour is its
    /// own blue and ignores `.tint` (§0.2: monochrome ink accent, never iOS
    /// blue; seen in the S1 review's screenshots).
    func chatInlineStyle(_ scheme: ColorScheme) -> InlineStyle {
        InlineStyle.default.link(.foregroundColor(color("ink", scheme: scheme)), .underlineStyle(.single))
    }
}

/// Hands Textual the store's parse when it is current, so the preview and
/// the select-text sheet never parse on the main actor; parses only when the
/// store has none yet (an answer opened before its parse landed).
struct ParsedOrFreshMarkdown: MarkupParser {
    let parsed: AttributedString?

    func attributedString(for input: String) throws -> AttributedString {
        parsed ?? MessageMarkup.parse(input)
    }
}

/// The presentations, once per chat screen.
private struct MessageActionSheets: ViewModifier {
    @Bindable var presenter: MessageActionsPresenter
    let design: LiveDesign
    let actions: ChatActions

    func body(content: Content) -> some View {
        content
            // TOUCH1: a system sheet (spec X5); its own dim closes it on any tap.
            .atumSheet(item: $presenter.actionsOverlay, onDismiss: { presenter.overlayDismissed() }) { request in
                MessageActionsSheet(request: request, design: design, actions: actions, presenter: presenter)
            }
            // TOUCH2: the reaction picker, once the menu has gone.
            .atumSheet(item: $presenter.emojiPicker) { request in
                EmojiReactionPicker(request: request, design: design, actions: actions)
            }
            .atumSheet(item: $presenter.selectText, onDismiss: {
                guard let link = presenter.linkAfterSelectText else { return }
                presenter.linkAfterSelectText = nil
                actions.openLink(link)
            }) { request in
                SelectTextSheet(request: request, design: design) { url in
                    presenter.openLinkFromSelectText(url)
                }
            }
            .atumSheet(item: $presenter.failedSend) { request in
                FailedSendSheet(request: request, design: design, actions: actions)
            }
            .atumSheet(item: $presenter.reportRequest) { request in
                ReportSheet(design: design, subject: .message) { reason in
                    await actions.report(request.itemID, reason)
                }
            }
            .alert(ChatCopy.text(design, ChatCopy.Key.deleteMessageTitle),
                   isPresented: Binding(get: { presenter.deleteRequest != nil },
                                        set: { if !$0 { presenter.deleteRequest = nil } }),
                   presenting: presenter.deleteRequest) { request in
                Button(ChatCopy.text(design, ChatCopy.Key.delete), role: .destructive) {
                    actions.delete(request.itemID)
                }
                Button(ChatCopy.text(design, ChatCopy.Key.cancel), role: .cancel) {}
            } message: { request in
                Text(message(request))
            }
    }

    private func message(_ request: DeleteRequest) -> String {
        let body = ChatCopy.text(design, ChatCopy.Key.deleteMessageBody)
        guard let name = request.assistantName, !name.isEmpty else { return body }
        // Two exported sentences, one per line: no separator is written here.
        return body + "\n" + ChatCopy.text(design, ChatCopy.Key.deleteMessageAssistantNote, [.text(name)])
    }
}

/// TOUCH2 (docs/plans/touch2-element-x.md, spec R1–R4): the reaction picker
/// that the menu's "add reaction" button opens. Element X shows its own emoji
/// grid in a sheet, with search and frequently used emoji first. We use the
/// system emoji keyboard instead. It has the same parts (search, frequently
/// used first, categories, skin tones), the person already knows it, and
/// Apple's own Messages opens it from its tapback row. So the sheet is only a
/// bar with Cancel (its name is not drawn, as on every phone screen) over the
/// keyboard. The emoji picked toggles my reaction through the chat's reaction
/// action, with Element X's heavy tick, and the sheet closes. Text typed from
/// another keyboard is ignored (`EmojiReactionInput`).
struct EmojiReactionPicker: View {
    let request: EmojiPickerRequest
    let design: LiveDesign
    let actions: ChatActions

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    /// The bar's height grows with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var barHeight: CGFloat = 88

    private var kit: AtumKit { design.kit }
    private var title: String { ChatCopy.text(design, ChatCopy.Key.react) }

    var body: some View {
        NavigationStack {
            EmojiKeyboardField(label: title) { pick($0) }
                .frame(width: 1, height: 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .phoneScreenName(title)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(ChatCopy.text(design, ChatCopy.Key.cancel)) { dismiss() }
                            .accessibilityIdentifier(Self.cancelID)
                    }
                }
        }
        .presentationDetents([.height(barHeight)])
        .presentationDragIndicator(.visible)
        .presentationBackground(kit.color(.surface, scheme: scheme))
        .atumDesign(design)
        .accessibilityIdentifier(Self.sheetID)
    }

    private func pick(_ emoji: String) {
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        actions.toggleReaction(request.itemID, emoji)
        dismiss()
    }

    static let sheetID = "emojiPicker.sheet"
    static let fieldID = "emojiPicker.field"
    static let cancelID = "emojiPicker.cancel"
}

/// The picker's input: a caretless text field that takes focus as soon as
/// it is on screen and asks for the system emoji keyboard. Each emoji typed
/// is handed to `picked` at once, and the field is cleared.
private struct EmojiKeyboardField: UIViewRepresentable {
    let label: String
    let picked: @MainActor (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(picked: picked) }

    func makeUIView(context: Context) -> EmojiKeyboardTextField {
        let field = EmojiKeyboardTextField()
        field.tintColor = .clear
        field.textColor = .clear
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartInsertDeleteType = .no
        field.accessibilityLabel = label
        field.accessibilityIdentifier = EmojiReactionPicker.fieldID
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: EmojiKeyboardTextField, context: Context) {
        context.coordinator.picked = picked
        field.accessibilityLabel = label
    }

    final class Coordinator: NSObject {
        var picked: @MainActor (String) -> Void
        /// One pick per opening: a second emoji typed while the sheet closes
        /// would toggle another reaction.
        private var done = false

        init(picked: @escaping @MainActor (String) -> Void) {
            self.picked = picked
        }

        @MainActor @objc func changed(_ field: UITextField) {
            let text = field.text ?? ""
            field.text = ""
            guard !done, let emoji = EmojiReactionInput.reaction(in: text) else { return }
            done = true
            picked(emoji)
        }
    }
}

/// A text field whose keyboard is the system emoji keyboard when the person
/// has it (it is on by default), else their current keyboard. It takes focus
/// once it is in a window.
private final class EmojiKeyboardTextField: UITextField {
    override var textInputMode: UITextInputMode? {
        UITextInputMode.activeInputModes.first { $0.primaryLanguage == "emoji" } ?? super.textInputMode
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, !isFirstResponder { becomeFirstResponder() }
    }
}

/// Report words the export does not carry yet (`ReportPendingCopy`): the key
/// once the pin has it, else its closest exported stand-in.
@MainActor
enum ReportCopy {
    static func text(_ design: LiveDesign, _ key: ReportPendingCopy) -> String {
        if let text = try? design.copy.text(key.rawValue, locale: design.locale) { return text }
        return ChatCopy.text(design, key.fallback)
    }
}

/// The report sheet (desktop `MatrixReportDialog`), for a message or a
/// person: its title, one line, an optional one-line reason and Report.
/// Nothing else is asked; the reason is the person's own words, sent with the
/// Matrix report and never with message content. A failure says so and the
/// sheet stays open; a sent report says "Report sent." for a beat, then the
/// sheet closes.
struct ReportSheet: View {
    enum Subject: Equatable {
        case message
        case person
    }

    let design: LiveDesign
    let subject: Subject
    /// Sends the report with the reason as typed (`ReportPolicy.reason`
    /// trims it); true once the homeserver took it.
    let send: @MainActor (String?) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var reason = ""
    @State private var status = Status.idle
    @State private var failed = false
    @FocusState private var reasonFocused: Bool

    private enum Status { case idle, sending, sent }

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    private var title: String {
        switch subject {
        case .message: ChatCopy.text(design, .reportTitle)
        // PENDING-COPY:src.matrix.chat-copy.copies.reportPersonTitle
        case .person: ReportCopy.text(design, .reportPersonTitle)
        }
    }

    private var line: String {
        switch subject {
        case .message: ChatCopy.text(design, .reportBody)
        // PENDING-COPY:src.matrix.chat-copy.copies.reportPersonBody
        case .person: ReportCopy.text(design, .reportPersonBody)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(verbatim: line)
                        .font(.subheadline)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                    // PENDING-COPY:src.matrix.chat-copy.copies.reportReason
                    TextField(ReportCopy.text(design, .reportReason), text: $reason)
                        .focused($reasonFocused)
                        .submitLabel(.send)
                        .onSubmit(submit)
                        .disabled(status != .idle)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48)
                        .background(atum.color(.cell, scheme: scheme),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .onChange(of: reason) { _, new in
                            if new.count > ReportPolicy.reasonLimit {
                                reason = String(new.prefix(ReportPolicy.reasonLimit))
                            }
                        }
                        .accessibilityIdentifier("report.reason")
                    if failed {
                        Label { Text(ChatCopy.text(design, .errorGeneric)) } icon: {
                            Image(atum.symbol(.alertCircle))
                        }
                        .font(.footnote)
                        .foregroundStyle(atum.color(.danger, scheme: scheme))
                        .accessibilityIdentifier("report.failed")
                    }
                    if status == .sent {
                        Label { Text(ChatCopy.text(design, .reportSent)) } icon: {
                            Image(atum.symbol(.checkCircle))
                        }
                        .font(.footnote)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .accessibilityIdentifier("report.sent")
                    }
                }
                .padding(16)
            }
            .scrollBounceBehavior(.basedOnSize)
            .phoneScreenName(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ChatCopy.text(design, .cancel)) { dismiss() }
                        .disabled(status == .sending)
                        .accessibilityIdentifier("report.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: submit) {
                        if status == .sending {
                            ProgressView()
                        } else {
                            Text(ChatCopy.text(design, .report))
                        }
                    }
                    .disabled(status != .idle)
                    .accessibilityIdentifier("report.send")
                }
            }
        }
        .atumDesign(design)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(status == .sending)
        .sensoryFeedback(.success, trigger: status == .sent)
        .onAppear { reasonFocused = true }
        .accessibilityIdentifier("report.sheet")
    }

    private func submit() {
        guard status == .idle else { return }
        status = .sending
        failed = false
        let typed = reason
        Task { @MainActor in
            let sent = await send(ReportPolicy.reason(typed))
            guard sent else {
                status = .idle
                failed = true
                AccessibilityNotification.Announcement(ChatCopy.text(design, .errorGeneric)).post()
                return
            }
            status = .sent
            AccessibilityNotification.Announcement(ChatCopy.text(design, .reportSent)).post()
            try? await Task.sleep(for: .milliseconds(900))
            dismiss()
        }
    }
}
