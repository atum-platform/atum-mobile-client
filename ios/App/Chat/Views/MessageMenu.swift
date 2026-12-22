import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI
import Textual
import UIKit

/// Presentations owned once at `ChatScreen` level so recycled cells own no modal state.
@MainActor @Observable
final class MessageActionsPresenter {
    var selectText: SelectTextRequest?
    var deleteRequest: DeleteRequest?
    var failedSend: FailedSendRequest?
    var reportRequest: ReportMessageRequest?
    var actionsOverlay: MessageOverlayRequest?
    var emojiPicker: EmojiPickerRequest?
    @ObservationIgnored var afterOverlay: (() -> Void)?
    @ObservationIgnored var linkAfterSelectText: String?
    var openThread: ((String) -> Void)?
    var replyOpensThread = false

    func overlayDismissed() { let after = afterOverlay; afterOverlay = nil; after?() }
    func openLinkFromSelectText(_ url: String) { linkAfterSelectText = url; selectText = nil }
    var covers: Bool {
        actionsOverlay != nil || selectText != nil || deleteRequest != nil || failedSend != nil
            || reportRequest != nil || emojiPicker != nil
    }
    func showFailedSend(_ row: ChatRow) {
        failedSend = FailedSendRequest(itemID: row.id, body: row.item.body, kind: row.item.kind, media: row.item.media)
    }
}

struct EmojiPickerRequest: Identifiable, Equatable { let itemID: String; var id: String { itemID } }
struct ReportMessageRequest: Identifiable, Equatable { let itemID: String; var id: String { itemID } }
struct DeleteRequest: Identifiable, Equatable { let itemID: String; let assistantName: String?; var id: String { itemID } }
extension EnvironmentValues { @Entry var messageActions: MessageActionsPresenter? }

struct MessageOverlayRequest: Identifiable {
    let row: ChatRow; let kind: RoomKind; let roomTitle: String
    let ownUserID: String?; let parsedBody: AttributedString?; let items: [MessageMenuItem]
    var pins: ChatPinMenu? = nil; var forward: ChatForwardMenu? = nil
    var face: ChatFace? = nil; var loadMatrixThumbnail: ChatThumbnailLoader? = nil
    var id: String { row.id }
}

/// Collection-level long-press context menu contract (single recognizer on `UICollectionView`).
@MainActor
enum MessageMenuInteraction {
    static let holdThreshold: TimeInterval = 0.25
    static let openDelay: Duration = .milliseconds(500)
    static let liftedScale: CGFloat = 1.05

    static func items(for row: ChatRow, kind: RoomKind, presenter: MessageActionsPresenter,
                      pins: ChatPinMenu?, forward: ChatForwardMenu?) -> [MessageMenuItem] {
        MessageMenuRules.items(for: row.item, in: kind, threads: presenter.openThread != nil,
                               replyOpensThread: presenter.replyOpensThread,
                               pins: pins?.context, forward: forward?.context)
    }

    @discardableResult
    static func openOverlay(row: ChatRow, kind: RoomKind, roomTitle: String, ownUserID: String?,
                            parsedBody: AttributedString?, design: LiveDesign, presenter: MessageActionsPresenter,
                            pins: ChatPinMenu?, forward: ChatForwardMenu?, roomFace: ChatFace?,
                            members: [String: ChatInfoMember], loadMatrixThumbnail: ChatThumbnailLoader?) -> Bool {
        guard presenter.actionsOverlay == nil else { return false }
        let items = items(for: row, kind: kind, presenter: presenter, pins: pins, forward: forward)
        guard !items.isEmpty else { return false }
        let face = ChatFace.menuSender(row.item, kind: kind, roomTitle: roomTitle, roomFace: roomFace,
                                       members: members, ownName: ChatCopy.text(design, ChatCopy.Key.you))
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        presenter.actionsOverlay = MessageOverlayRequest(
            row: row, kind: kind, roomTitle: roomTitle, ownUserID: ownUserID, parsedBody: parsedBody,
            items: items, pins: pins, forward: forward, face: face, loadMatrixThumbnail: loadMatrixThumbnail
        )
        return true
    }
}

extension View {
    func messageMenu(row: ChatRow, kind: RoomKind, roomTitle: String, ownUserID: String?,
                     parsedBody: AttributedString?, design: LiveDesign, actions: ChatActions,
                     presenter: MessageActionsPresenter) -> some View {
        modifier(MessageMenuAccessibilityModifier(row: row, kind: kind, roomTitle: roomTitle, ownUserID: ownUserID,
                                                  parsedBody: parsedBody, design: design, actions: actions, presenter: presenter))
    }

    func messageActionSheets(_ presenter: MessageActionsPresenter, design: LiveDesign, actions: ChatActions) -> some View {
        modifier(MessageActionSheets(presenter: presenter, design: design, actions: actions))
    }
}

private struct MessageMenuAccessibilityModifier: ViewModifier {
    let row: ChatRow; let kind: RoomKind; let roomTitle: String; let ownUserID: String?
    let parsedBody: AttributedString?; let design: LiveDesign; let actions: ChatActions; let presenter: MessageActionsPresenter
    @Environment(\.chatPinMenu) private var pinMenu
    @Environment(\.chatForwardMenu) private var forwardMenu
    @Environment(\.chatRoomFace) private var roomFace
    @Environment(\.chatMembers) private var members
    @Environment(\.chatLoadMatrixThumbnail) private var loadMatrixThumbnail

    func body(content: Content) -> some View {
        let items = MessageMenuInteraction.items(for: row, kind: kind, presenter: presenter, pins: pinMenu, forward: forwardMenu)
        if items.isEmpty { content } else {
            content.accessibilityActions {
                ForEach(items.filter { $0 != .react && MessageMenuRules.isEnabled($0, pins: pinMenu?.context, forward: forwardMenu?.context) },
                        id: \.self) { item in
                    Button(MessageMenuActions.title(item, design: design)) {
                        MessageMenuActions.perform(item, row: row, kind: kind, roomTitle: roomTitle, parsedBody: parsedBody,
                                                   actions: actions, presenter: presenter, pins: pinMenu, forward: forwardMenu)
                    }
                }
                if items.contains(.react) {
                    Button(ChatCopy.text(design, ChatCopy.Key.react)) {
                        MessageMenuInteraction.openOverlay(
                            row: row, kind: kind, roomTitle: roomTitle, ownUserID: ownUserID, parsedBody: parsedBody,
                            design: design, presenter: presenter, pins: pinMenu, forward: forwardMenu,
                            roomFace: roomFace, members: members, loadMatrixThumbnail: loadMatrixThumbnail
                        )
                    }
                }
            }
        }
    }
}

@MainActor enum MessageMenuActions {
    static func title(_ item: MessageMenuItem, design: LiveDesign) -> String {
        switch item {
        case .react: ChatCopy.text(design, .react)
        case .reply, .replyThread: ChatCopy.text(design, .reply)
        case .replyInThread: design.text("src.matrix.thread-copy.copy.replyInThread")
        case .copy: ChatCopy.text(design, .copy)
        case .selectText: ChatCopy.text(design, .selectText)
        case .pin: ChatCopy.text(design, .pin)
        case .unpin: ChatCopy.text(design, .unpin)
        case .forward: design.text("src.matrix.chat-copy.copies.forward")
        case .edit: ChatCopy.text(design, .edit)
        case .report: ChatCopy.text(design, .report)
        case .delete: ChatCopy.text(design, .delete)
        }
    }

    static func glyph(_ item: MessageMenuItem) -> AtumGlyph {
        switch item {
        case .react: .smiley
        case .reply, .replyThread: .arrowBackUp
        case .replyInThread: .messageCircle
        case .copy: .copy
        case .selectText: .fileText
        case .pin: .pin
        case .unpin: .pinOff
        case .forward: .arrowUpRight
        case .edit: .pencil
        case .report: .alertCircle
        case .delete: .trash
        }
    }

    static func waitsForCover(_ item: MessageMenuItem) -> Bool {
        switch item {
        case .copy, .react, .pin, .unpin: false
        case .reply, .replyInThread, .replyThread, .selectText, .forward, .edit, .report, .delete: true
        }
    }

    static func perform(_ item: MessageMenuItem, row: ChatRow, kind: RoomKind, roomTitle: String,
                        parsedBody: AttributedString?, actions: ChatActions, presenter: MessageActionsPresenter,
                        pins: ChatPinMenu? = nil, forward: ChatForwardMenu? = nil) {
        switch item {
        case .react: break
        case .forward:
            guard let forward, MessageMenuRules.isEnabled(item, pins: nil, forward: forward.context),
                  let eventID = MessageMenuRules.forwardEventID(for: row.item) else { return }
            forward.open(eventID, row, roomTitle)
        case .reply: actions.reply(row.id)
        case .replyInThread, .replyThread:
            if let rootID = MessageMenuRules.threadRootID(for: row.item) { presenter.openThread?(rootID) }
        case .copy: actions.copy(row.id)
        case .pin, .unpin:
            guard let pins, MessageMenuRules.isEnabled(item, pins: pins.context),
                  let eventID = MessageMenuRules.pinEventID(for: row.item, in: pins.context.scope, canChange: pins.context.canChange) else { return }
            pins.setPinned(item == .pin, eventID)
        case .selectText: presenter.selectText = SelectTextRequest(itemID: row.id, body: row.item.markdownBody, parsed: parsedBody)
        case .edit: actions.edit(row.id)
        case .report: presenter.reportRequest = ReportMessageRequest(itemID: row.id)
        case .delete:
            if MessageMenuRules.deleteNeedsConfirmation(row.item) {
                presenter.deleteRequest = DeleteRequest(itemID: row.id, assistantName: kind == .assistant ? roomTitle : nil)
            } else { actions.delete(row.id) }
        }
    }
}

struct MessageActionsSheet: View {
    let request: MessageOverlayRequest; let design: LiveDesign; let actions: ChatActions; let presenter: MessageActionsPresenter
    @Environment(\.colorScheme) private var scheme
    @State private var reactionsWidth: CGFloat = 0
    @ScaledMetric(relativeTo: .title2) private var emojiSize: CGFloat = 26
    @ScaledMetric(relativeTo: .title2) private var reactionTarget: CGFloat = 44

    private var kit: AtumKit { design.kit }
    private var primaryItems: [MessageMenuItem] { request.items.filter { $0 != .react && !Self.isSecondary($0) } }
    private var secondaryItems: [MessageMenuItem] { request.items.filter(Self.isSecondary) }
    static func isSecondary(_ item: MessageMenuItem) -> Bool { item == .report || item == .delete }
    static let headerFace: CGFloat = 32
    static let reactionsID = "menu.reactions", addReactionID = "menu.addReaction", previewID = "menu.preview", menuID = "menu.items"

    var body: some View {
        VStack(spacing: kit.space(.s2)) {
            header.padding(.horizontal, kit.space(.s4)).padding(.top, kit.space(.s6)).padding(.bottom, kit.space(.s1))
            divider
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if request.items.contains(.react) { reactions.padding(.bottom, kit.space(.s2)); divider }
                    VStack(spacing: 0) {
                        rows(primaryItems)
                        if !primaryItems.isEmpty, !secondaryItems.isEmpty { divider }
                        rows(secondaryItems)
                    }.accessibilityElement(children: .contain).accessibilityIdentifier(Self.menuID)
                }
            }
        }
        .presentationSizing(.page).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .presentationBackground(kit.color(.surface, scheme: scheme))
        .accessibilityAction(.escape) { close() }
        .atumDesign(design)
    }

    private var divider: some View { Rectangle().fill(kit.color(.line, scheme: scheme)).frame(height: 0.5).accessibilityHidden(true) }

    private var header: some View {
        HStack(alignment: .top, spacing: kit.space(.s2)) {
            if let face = request.face {
                ChatFaceView(face: face, size: Self.headerFace)
                    .environment(\.chatLoadMatrixThumbnail, request.loadMatrixThumbnail).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 0) {
                if let name = senderName { Text(verbatim: name).font(.footnote.weight(.semibold)).foregroundStyle(kit.color(.ink, scheme: scheme)) }
                Text(verbatim: summary).font(.subheadline).foregroundStyle(design.color("soft", scheme: scheme)).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: request.row.item.timestamp.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(Locale(identifier: design.locale))))
                .font(.caption2).foregroundStyle(design.color("soft", scheme: scheme))
        }.accessibilityElement(children: .combine).accessibilityIdentifier(Self.previewID)
    }

    private var senderName: String? {
        let item = request.row.item
        if let name = item.senderName, !name.isEmpty { return name }
        if item.isOwn { return ChatCopy.text(design, .you) }
        return request.kind != .group && !request.roomTitle.isEmpty ? request.roomTitle : nil
    }

    private var summary: String {
        let item = request.row.item
        let text: String = switch item.kind {
        case .image: item.body.isEmpty ? ChatCopy.text(design, .photo) : item.body
        case let .file(name): item.media?.filename ?? name
        default: request.parsedBody.map { String($0.characters) } ?? item.body
        }
        return text.replacingOccurrences(of: "\n", with: " ")
    }

    private var reactions: some View {
        let target = min(reactionTarget, 52)
        return HStack(spacing: kit.space(.s2)) {
            ScrollView(.horizontal) {
                HStack(spacing: kit.space(.s2)) {
                    ForEach(MessageMenuRules.reactionChoices(for: request.row.item, ownUserID: request.ownUserID), id: \.key) { choice in
                        Button {
                            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                            actions.toggleReaction(request.row.id, choice.key); close()
                        } label: {
                            Text(verbatim: choice.key).font(.system(size: min(emojiSize, 34)))
                                .frame(width: target, height: target)
                                .background { if choice.isSelected { Circle().fill(kit.color(.fillSelected, scheme: scheme)) } }
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(ChatCopy.text(design, .reactWith, [.text(choice.key)]))
                        .accessibilityAddTraits(choice.isSelected ? .isSelected : [])
                    }
                }.padding(.horizontal, kit.space(.s4)).frame(minWidth: reactionsWidth, alignment: .center)
            }
            .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { reactionsWidth = $0 }
            .accessibilityElement(children: .contain).accessibilityIdentifier(Self.reactionsID)

            Button { let id = request.row.id; close { presenter.emojiPicker = EmojiPickerRequest(itemID: id) } } label: {
                Image(design.symbol(AtumGlyph.smiley.rawValue)).font(.title2)
                    .foregroundStyle(design.color("soft", scheme: scheme)).frame(width: target, height: target).contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.trailing, kit.space(.s2))
            .accessibilityLabel(ChatCopy.text(design, .react)).accessibilityIdentifier(Self.addReactionID)
        }
    }

    @ViewBuilder private func rows(_ items: [MessageMenuItem]) -> some View {
        ForEach(items, id: \.self) { item in
            let enabled = MessageMenuRules.isEnabled(item, pins: request.pins?.context, forward: request.forward?.context)
            let title = MessageMenuActions.title(item, design: design)
            Button(role: item == .delete ? .destructive : nil) { perform(item) } label: {
                HStack(spacing: kit.space(.s4)) {
                    Group {
                        if enabled { Image(design.symbol(MessageMenuActions.glyph(item).rawValue)).font(.body) }
                        else { ProgressView().controlSize(.small) }
                    }.frame(width: 24).accessibilityHidden(true)
                    Text(title).font(.body)
                }
            }
            .buttonStyle(MenuSheetRowStyle(color: kit.color(item == .delete ? .danger : enabled ? .ink : .ink3, scheme: scheme), inset: kit.space(.s4)))
            .disabled(!enabled).accessibilityLabel(title)
        }
    }

    private func perform(_ item: MessageMenuItem) {
        let run = { [request, actions, presenter] in
            MessageMenuActions.perform(item, row: request.row, kind: request.kind, roomTitle: request.roomTitle,
                                       parsedBody: request.parsedBody, actions: actions, presenter: presenter,
                                       pins: request.pins, forward: request.forward)
        }
        if MessageMenuActions.waitsForCover(item) { close(then: run) } else { run(); close() }
    }

    private func close(then after: (() -> Void)? = nil) {
        if let after { presenter.afterOverlay = after }
        presenter.actionsOverlay = nil
    }
}

private struct MenuSheetRowStyle: ButtonStyle {
    let color: Color; let inset: CGFloat
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(color).frame(maxWidth: .infinity, alignment: .leading)
            .padding(inset).contentShape(Rectangle()).opacity(configuration.isPressed ? 0.3 : 1)
    }
}

extension LiveDesign {
    func chatInlineStyle(_ scheme: ColorScheme) -> InlineStyle {
        InlineStyle.default.link(.foregroundColor(color("ink", scheme: scheme)), .underlineStyle(.single))
    }
}

struct ParsedOrFreshMarkdown: MarkupParser {
    let parsed: AttributedString?
    func attributedString(for input: String) throws -> AttributedString { parsed ?? MessageMarkup.parse(input) }
}

private struct MessageActionSheets: ViewModifier {
    @Bindable var presenter: MessageActionsPresenter; let design: LiveDesign; let actions: ChatActions

    func body(content: Content) -> some View {
        content
            .atumSheet(item: $presenter.actionsOverlay, onDismiss: { presenter.overlayDismissed() }) {
                MessageActionsSheet(request: $0, design: design, actions: actions, presenter: presenter)
            }
            .atumSheet(item: $presenter.emojiPicker) { EmojiReactionPicker(request: $0, design: design, actions: actions) }
            .atumSheet(item: $presenter.selectText, onDismiss: {
                guard let link = presenter.linkAfterSelectText else { return }
                presenter.linkAfterSelectText = nil; actions.openLink(link)
            }) { SelectTextSheet(request: $0, design: design) { presenter.openLinkFromSelectText($0) } }
            .atumSheet(item: $presenter.failedSend) { FailedSendSheet(request: $0, design: design, actions: actions) }
            .atumSheet(item: $presenter.reportRequest) { req in
                ReportSheet(design: design, subject: .message) { await actions.report(req.itemID, $0) }
            }
            .alert(ChatCopy.text(design, .deleteMessageTitle),
                   isPresented: Binding(get: { presenter.deleteRequest != nil }, set: { if !$0 { presenter.deleteRequest = nil } }),
                   presenting: presenter.deleteRequest) { req in
                Button(ChatCopy.text(design, .delete), role: .destructive) { actions.delete(req.itemID) }
                Button(ChatCopy.text(design, .cancel), role: .cancel) {}
            } message: { req in
                let body = ChatCopy.text(design, .deleteMessageBody)
                Text(req.assistantName.flatMap { $0.isEmpty ? nil : body + "\n" + ChatCopy.text(design, .deleteMessageAssistantNote, [.text($0)]) } ?? body)
            }
    }
}

struct EmojiReactionPicker: View {
    let request: EmojiPickerRequest; let design: LiveDesign; let actions: ChatActions
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .body) private var barHeight: CGFloat = 88
    static let sheetID = "emojiPicker.sheet", fieldID = "emojiPicker.field", cancelID = "emojiPicker.cancel"

    var body: some View {
        let title = ChatCopy.text(design, .react)
        NavigationStack {
            EmojiKeyboardField(label: title) { emoji in
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                actions.toggleReaction(request.itemID, emoji); dismiss()
            }
            .frame(width: 1, height: 1).frame(maxWidth: .infinity, maxHeight: .infinity)
            .phoneScreenName(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ChatCopy.text(design, .cancel)) { dismiss() }.accessibilityIdentifier(Self.cancelID)
                }
            }
        }
        .presentationDetents([.height(barHeight)]).presentationDragIndicator(.visible)
        .presentationBackground(design.kit.color(.surface, scheme: scheme))
        .atumDesign(design).accessibilityIdentifier(Self.sheetID)
    }
}

private struct EmojiKeyboardField: UIViewRepresentable {
    let label: String; let picked: @MainActor (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(picked: picked) }
    func makeUIView(context: Context) -> EmojiKeyboardTextField {
        let f = EmojiKeyboardTextField()
        f.tintColor = .clear; f.textColor = .clear; f.autocorrectionType = .no; f.spellCheckingType = .no
        f.smartInsertDeleteType = .no; f.accessibilityLabel = label; f.accessibilityIdentifier = EmojiReactionPicker.fieldID
        f.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return f
    }
    func updateUIView(_ field: EmojiKeyboardTextField, context: Context) { context.coordinator.picked = picked; field.accessibilityLabel = label }

    final class Coordinator: NSObject {
        var picked: @MainActor (String) -> Void; private var done = false
        init(picked: @escaping @MainActor (String) -> Void) { self.picked = picked }
        @MainActor @objc func changed(_ field: UITextField) {
            let text = field.text ?? ""; field.text = ""
            guard !done, let emoji = EmojiReactionInput.reaction(in: text) else { return }
            done = true; picked(emoji)
        }
    }
}

private final class EmojiKeyboardTextField: UITextField {
    override var textInputMode: UITextInputMode? { UITextInputMode.activeInputModes.first { $0.primaryLanguage == "emoji" } ?? super.textInputMode }
    override func didMoveToWindow() { super.didMoveToWindow(); if window != nil, !isFirstResponder { becomeFirstResponder() } }
}

@MainActor enum ReportCopy {
    static func text(_ design: LiveDesign, _ key: ReportPendingCopy) -> String {
        (try? design.copy.text(key.rawValue, locale: design.locale)) ?? ChatCopy.text(design, key.fallback)
    }
}

struct ReportSheet: View {
    enum Subject: Equatable { case message, person }
    let design: LiveDesign; let subject: Subject; let send: @MainActor (String?) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var reason = ""; @State private var status = Status.idle; @State private var failed = false
    @FocusState private var reasonFocused: Bool
    private enum Status { case idle, sending, sent }
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: kit.space(.s4)) {
                    Text(verbatim: subject == .message ? ChatCopy.text(design, .reportBody) : ReportCopy.text(design, .reportPersonBody))
                        .font(.subheadline).foregroundStyle(atum.color(.soft, scheme: scheme)).fixedSize(horizontal: false, vertical: true)
                    TextField(ReportCopy.text(design, .reportReason), text: $reason)
                        .focused($reasonFocused).submitLabel(.send).onSubmit(submit).disabled(status != .idle)
                        .padding(.horizontal, kit.space(.s3)).frame(minHeight: kit.phoneControlHeight(.regular))
                        .background(atum.color(.cell, scheme: scheme), in: RoundedRectangle(cornerRadius: kit.phoneRadius(.md), style: .continuous))
                        .onChange(of: reason) { _, new in if new.count > ReportPolicy.reasonLimit { reason = String(new.prefix(ReportPolicy.reasonLimit)) } }
                        .accessibilityIdentifier("report.reason")
                    if failed {
                        Label { Text(ChatCopy.text(design, .errorGeneric)) } icon: { Image(atum.symbol(.alertCircle)) }
                            .font(.footnote).foregroundStyle(atum.color(.danger, scheme: scheme)).accessibilityIdentifier("report.failed")
                    }
                    if status == .sent {
                        Label { Text(ChatCopy.text(design, .reportSent)) } icon: { Image(atum.symbol(.checkCircle)) }
                            .font(.footnote).foregroundStyle(atum.color(.ink, scheme: scheme)).accessibilityIdentifier("report.sent")
                    }
                }.padding(kit.space(.s4))
            }
            .scrollBounceBehavior(.basedOnSize)
            .phoneScreenName(subject == .message ? ChatCopy.text(design, .reportTitle) : ReportCopy.text(design, .reportPersonTitle))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ChatCopy.text(design, .cancel)) { dismiss() }.disabled(status == .sending).accessibilityIdentifier("report.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: submit) { if status == .sending { ProgressView() } else { Text(ChatCopy.text(design, .report)) } }
                        .disabled(status != .idle).accessibilityIdentifier("report.send")
                }
            }
        }
        .atumDesign(design).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .interactiveDismissDisabled(status == .sending).sensoryFeedback(.success, trigger: status == .sent)
        .onAppear { reasonFocused = true }.accessibilityIdentifier("report.sheet")
    }

    private func submit() {
        guard status == .idle else { return }
        status = .sending; failed = false
        let typed = reason
        Task { @MainActor in
            guard await send(ReportPolicy.reason(typed)) else {
                status = .idle; failed = true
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
