import AtumChat
import AtumNativeAPI
import SwiftUI

/// Bubble and Team Space flat-run message row with Atum Design Kit tokens,
/// look-pack bubble styling, inline voice notes, Matrix HTML rich text, fold
/// toggles, Bot API keyboards/cards, and Dynamic Type support.
struct MessageBubbleRow: View {
    let row: ChatRow
    let kind: RoomKind
    let roomTitle: String
    let parsed: ParsedBody?
    var searchHighlight: ChatSearchHighlight? = nil
    var isGrowing = false
    var isBotReplyActive = false

    @Environment(\.chatRowEnvironment) private var chat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var foldTick = 0
    @State private var disclosure = RichTextDisclosure()

    private var theme: ChatTheme? { chat.theme }
    private var actions: ChatActions { chat.actions }
    private var roomFace: ChatFace? { chat.roomFace }
    private var members: [String: ChatInfoMember] { chat.members }
    private var flat: Bool { chat.flatRuns }
    private var neutralPeerFace: Bool { chat.neutralPeerFace }
    private var companyBot: CompanyBotChatRows? { chat.companyBot }
    private var loadMatrixThumbnail: ChatThumbnailLoader? { chat.loadMatrixThumbnail }
    private var seenSlotRowID: String? { chat.seenSlotRowID }
    private var interactions: ChatRowInteractions { chat.interactions }
    private var bubbleLook: ChatBubbleLook? { chat.bubbleLook }
    private var appBot: AppBotPresentation? { chat.appBot }

    static let avatarSize: CGFloat = 24
    static let avatarGap: CGFloat = 7
    static let flatFace: CGFloat = 36
    static let flatGap: CGFloat = 10

    private var trailing: Bool { row.item.isOwn && !flat }
    private var showsAvatar: Bool { !trailing && row.grouping.showsFace }
    private var reservesAvatar: Bool { !trailing && kind.showsSenderFace }
    private var avatarSlot: CGFloat { reservesAvatar ? Self.avatarSize + Self.avatarGap : 0 }
    private var farSidePadding: CGFloat { max(0, CGFloat(BubbleGeometry.farSideGap) - ChatLayout.sideMargin) }
    private var parsedBody: AttributedString? { parsed?.attributed }
    private var rendersOwnRichText: Bool { row.item.isOwn && parsed != nil && searchHighlight == nil }
    private var showsMeta: Bool { !flat && BubbleMeta.shows(row) }

    private var face: ChatFace? {
        guard flat ? row.grouping.position?.startsRun ?? true : showsAvatar else { return nil }
        if row.item.isOwn {
            return ChatFace.menuSender(row.item, kind: kind, roomTitle: roomTitle,
                                       roomFace: roomFace, members: members, ownName: theme?.copy.text(.you) ?? "")
        }
        var incoming = ChatFace.incoming(row.item, kind: kind, roomTitle: roomTitle,
                                         roomFace: roomFace, members: members)
        if neutralPeerFace {
            incoming.matrixAvatarURI = nil
            incoming.avatar = nil
            incoming.sha256 = nil
            incoming.candidates = []
        }
        return incoming
    }

    private var botSender: CompanyBotChatRows? {
        guard flat, let companyBot, companyBot.isBot(row.item, neutralRoomFace: neutralPeerFace) else { return nil }
        return companyBot
    }

    private func links(_ blocks: [MarkdownBlocks.Block]) -> [(text: String, url: URL)] {
        guard !trailing || rendersOwnRichText, case .message = row.item.kind else { return [] }
        let source = RichTextDisclosure.source(of: blocks)
        if source != 0 { return disclosure.links(in: blocks, source: source) }
        if let parsed { return parsed.links }
        return MarkdownBlocks.links(in: MessageMarkup.parse(row.item.markdownBody))
    }

    var body: some View {
        if let theme, flat {
            flatRun(theme)
        } else if let theme {
            VStack(alignment: trailing ? .trailing : .leading, spacing: 4) {
                if row.showsSender {
                    SenderLine(name: ChatRowText.senderName(row, roomTitle: roomTitle, copy: theme.copy),
                               showsAvatar: false, avatarKind: .person)
                        .padding(.leading, avatarSlot)
                }
                bubbleRow(theme)
                rowAttachments(leading: avatarSlot, flat: false)
            }
            .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(row.accessibilityID)
            .modifier(SendEntrance(row: row))
        }
    }

    @ViewBuilder private func bubbleRow(_ theme: ChatTheme) -> some View {
        let content = bubble(theme)
            .chatRowMenu(row, kind: kind, roomTitle: roomTitle, parsedBody: parsedBody)
            .modifier(LinkPreviewLoading(item: row.item))
        if trailing {
            content
                .frame(maxWidth: CGFloat(BubbleGeometry.widest), alignment: .trailing)
                .padding(.leading, farSidePadding)
        } else {
            HStack(alignment: .bottom, spacing: Self.avatarGap) {
                if reservesAvatar {
                    if showsAvatar, let face {
                        ChatFaceView(face: face, size: Self.avatarSize)
                    } else {
                        Color.clear.frame(width: Self.avatarSize, height: 1)
                    }
                }
                content
                    .frame(maxWidth: CGFloat(BubbleGeometry.widest), alignment: .leading)
            }
            .padding(.trailing, farSidePadding)
        }
    }

    private func flatRun(_ theme: ChatTheme) -> some View {
        let startsRun = row.grouping.position?.startsRun ?? true
        let kit = theme.design.kit
        let bot = botSender
        return HStack(alignment: .top, spacing: Self.flatGap) {
            if let face, let bot {
                Button { bot.open() } label: {
                    CompanyBotFace(identity: bot.identity, name: flatName(theme), size: Self.flatFace,
                                   companyID: bot.companyID, loadMatrixThumbnail: loadMatrixThumbnail?.load)
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
                .accessibilityIdentifier("message.bot.face.\(row.id)")
            } else if let face {
                ChatFaceView(face: face, size: Self.flatFace)
            } else {
                Color.clear.frame(width: Self.flatFace, height: 1)
            }
            VStack(alignment: .leading, spacing: 2) {
                if startsRun {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let bot {
                            Button { bot.open() } label: { flatNameText(theme) }
                                .buttonStyle(.plain)
                                .accessibilityLabel(flatName(theme))
                                .accessibilityHint(ChatCopy.text(theme.design, .infoOpen))
                                .accessibilityIdentifier("message.bot.name.\(row.id)")
                        } else {
                            flatNameText(theme).accessibilityHidden(true)
                        }
                        Text(verbatim: theme.time(row.item.timestamp))
                            .font(.caption2)
                            .foregroundStyle(kit.color(.ink3, scheme: scheme))
                            .accessibilityHidden(true)
                    }
                }
                flatContent(theme)
                    .chatRowMenu(row, kind: kind, roomTitle: roomTitle, parsedBody: parsedBody)
                    .modifier(LinkPreviewLoading(item: row.item))
                rowAttachments(leading: 0, flat: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(row.accessibilityID)
        .modifier(SendEntrance(row: row))
    }

    @ViewBuilder private func rowAttachments(leading: CGFloat, flat: Bool) -> some View {
        BotAPIRichCardsAttachment(row: row, kind: kind, isReplyActive: isBotReplyActive, leading: leading)
        LinkPreviewAttachment(row: row, leading: leading, trailing: !flat && trailing)
        if !row.item.reactions.isEmpty {
            ReactionChips(row: row, trailing: !flat && trailing)
                .padding(.leading, leading)
        }
        if !flat {
            ThreadSummaryAttachment(row: row, leading: leading)
        }
        if let fallback = row.item.answeredByFallback, !row.item.isRedacted {
            SubscriptionFallbackLine(fallback: fallback, rowID: row.id)
                .padding(.leading, leading)
        }
        if let served = row.item.visibleServedOnMac {
            ServedOnMacLine(served: served, rowID: row.id)
                .padding(.leading, leading)
        }
        if DeliveryLine.shows(row, flat: flat) {
            DeliveryLine(row: row, kind: kind)
                .padding(.leading, leading)
        } else if !flat, seenSlotRowID == row.id {
            DeliveryLine.ReservedSeenSlot()
        }
    }

    private func flatName(_ theme: ChatTheme) -> String {
        if let bot = botSender {
            return bot.name(matrixName: face?.name,
                            fallback: ChatRowText.senderName(row, roomTitle: roomTitle, copy: theme.copy))
        }
        if let name = face?.name, !name.isEmpty { return name }
        return ChatRowText.senderName(row, roomTitle: roomTitle, copy: theme.copy)
    }

    private func flatNameText(_ theme: ChatTheme) -> some View {
        Text(verbatim: flatName(theme))
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(theme.design.kit.color(.ink, scheme: scheme))
            .lineLimit(1)
    }

    @ViewBuilder private func flatContent(_ theme: ChatTheme) -> some View {
        let speech = ChatRowText.speech(row, kind: kind, roomTitle: roomTitle, theme: theme)
        switch row.item.kind {
        case .message:
            let blocks = messageBlocks(theme)
            let fold = foldState(blocks)
            VStack(alignment: .leading, spacing: 6) {
                if row.showsQuote {
                    QuoteView(row: row, roomTitle: roomTitle, onOwnBubble: false)
                }
                messageText(theme, blocks: blocks, surface: theme.design.kit.color(.ground, scheme: scheme))
                    .messageFold(fold.folded, size: dynamicTypeSize)
                    .spokenMessage(speech, links: links(blocks), actions: actions)
                    .accessibilityIdentifier("message.body.\(row.id)")
                    .accessibilitySortPriority(1)
                if fold.showsToggle {
                    foldToggle(theme, folded: fold.folded)
                        .padding(.vertical, MessageFoldToggle.reach)
                }
                botAPIKeyboard(theme)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            bubble(theme)
        }
    }

    @ViewBuilder private func bubble(_ theme: ChatTheme) -> some View {
        let shape = Self.shape(position: row.grouping.position, trailing: trailing)
        let kit = theme.design.kit
        let fill = kit.color(trailing ? .bubbleOwn : .surface, scheme: scheme)
        let speech = ChatRowText.speech(row, kind: kind, roomTitle: roomTitle, theme: theme)
        switch row.item.kind {
        case let .image(width, height):
            imageBubble(theme, width: width, height: height, fill: fill, shape: shape, speech: speech)
        case .file where row.item.media?.isVoice == true:
            if let media = row.item.media {
                VoiceNoteBubble(row: row, media: media, trailing: trailing, fill: fill, shape: AnyShape(shape),
                                speech: speech, meta: showsMeta ? AnyView(BubbleMeta(row: row)) : nil,
                                transcript: VoiceTranscriptPresentation.line(for: row.item),
                                gutter: avatarSlot, flat: flat)
            }
        case let .file(name):
            fileBubble(theme, name: name, shape: shape, speech: speech)
        case let .placeholder(reason):
            let placeholder = ChatRowText.placeholder(reason, copy: theme.copy)
            let corner = cornerPlacement(endsInText: true, text: placeholder)
            withMeta(theme, placement: corner, onOwnFill: false) {
                CornerRoomText(AttributedString(placeholder), room: room(theme, corner))
                    .font(.body.italic())
                    .foregroundStyle(theme.quiet(scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .rowSpeech(speech)
            }
            .overlay(shape.strokeBorder(theme.color("frame", scheme), lineWidth: 1))
        default:
            textBubble(theme, shape: shape, fill: fill, speech: speech)
        }
    }

    @ViewBuilder private func imageBubble(_ theme: ChatTheme, width: Double?, height: Double?,
                                          fill: Color, shape: UnevenRoundedRectangle,
                                          speech: RowSpeech) -> some View {
        let size = ImageBox.size(width: width, height: height)
        let footer = showsMeta && (dynamicTypeSize.isAccessibilitySize || row.grouping.showsEdited || size.width < 140)
        if row.item.media != nil {
            VStack(alignment: .leading, spacing: 0) {
                MediaImageContent(row: row, width: size.width, height: size.height,
                                  fill: fill, shape: AnyShape(shape), roomTitle: roomTitle, kind: kind)
                    .overlay(alignment: .bottomTrailing) {
                        if row.item.body.isEmpty, showsMeta, !footer { BubbleMeta(row: row, onMedia: true) }
                    }
                if row.item.body.isEmpty, footer {
                    BubbleMeta(row: row, onOwnBubble: trailing)
                        .padding(theme.design.kit.space(.s2))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                } else if !row.item.body.isEmpty {
                    let corner = cornerPlacement(endsInText: true, text: row.item.body)
                    withMeta(theme, placement: corner) {
                        mediaCaption(theme, room: room(theme, corner))
                            .accessibilityHidden(true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.top, 8)
                            .padding(.bottom, 10)
                    }
                }
                botAPIKeyboard(theme)
            }
            .frame(width: row.item.body.isEmpty && !footer ? size.width : max(size.width, 200), alignment: .leading)
            .background(fill, in: shape)
            .clipShape(shape)
        } else {
            VStack(alignment: .trailing, spacing: 0) {
                ImageBox(width: width, height: height, fill: fill, shape: shape)
                    .overlay(alignment: .bottomTrailing) {
                        if showsMeta, !footer { BubbleMeta(row: row, onMedia: true) }
                    }
                if footer { BubbleMeta(row: row) }
            }
            .rowSpeech(speech)
        }
    }

    @ViewBuilder private func fileBubble(_ theme: ChatTheme, name: String,
                                         shape: UnevenRoundedRectangle, speech: RowSpeech) -> some View {
        let kit = theme.design.kit
        let card = kit.color(.surface, scheme: scheme)
        if row.item.media != nil {
            VStack(alignment: .leading, spacing: 0) {
                MediaFileContent(row: row, fill: .clear,
                                 tileFill: kit.color(.fillQuiet, scheme: scheme),
                                 shape: AnyShape(shape), roomTitle: roomTitle, roomKind: kind,
                                 meta: showsMeta ? AnyView(BubbleMeta(row: row)) : nil)
                if let line = VoiceTranscriptPresentation.line(for: row.item) {
                    VoiceTranscriptSection(row: row, line: line, design: theme.design,
                                           ink: theme.color("ink", scheme), trailing: false,
                                           gutter: avatarSlot, flat: flat, hasMeta: false)
                        .padding(.horizontal, kit.space(.s2))
                        .frame(maxWidth: VoiceNoteBubble.width)
                }
            }
            .background(card, in: shape)
            .atumKitElevation(.one, in: shape)
        } else {
            withMeta(theme, placement: cornerPlacement(endsInText: false, text: ""), onOwnFill: false) {
                FileCard(name: name)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .rowSpeech(speech)
            }
            .background(card, in: shape)
            .atumKitElevation(.one, in: shape)
        }
    }

    @ViewBuilder private func textBubble(_ theme: ChatTheme, shape standardShape: UnevenRoundedRectangle,
                                         fill standardFill: Color, speech: RowSpeech) -> some View {
        let style = bubbleStyle(theme, standardShape: standardShape, standardFill: standardFill)
        let blocks = messageBlocks(theme)
        let fold = foldState(blocks)
        let corner = textPlacement(fold, blocks: blocks)
        let showsRowToggle = fold.showsToggle && !hasKeyboard
        let bodyBottom: CGFloat = fold.showsToggle ? 4 : (corner == .row && !hasKeyboard ? 4 : 9)
        let core = withMeta(theme, placement: corner, onOwnFill: style.onOwnFill, ink: style.metaInk,
                            hasAccessory: showsRowToggle,
                            accessory: {
                                if showsRowToggle {
                                    foldToggle(theme, folded: fold.folded, ink: style.text)
                                }
                            }) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    if row.showsQuote {
                        QuoteView(row: row, roomTitle: roomTitle, onOwnBubble: style.onOwnFill, ink: style.quoteInk)
                    }
                    messageText(theme, blocks: blocks, room: room(theme, corner), ink: style.text, surface: style.fill)
                        .messageFold(fold.folded, size: dynamicTypeSize)
                        .spokenMessage(speech, links: links(blocks), actions: actions)
                        .accessibilityIdentifier("message.body.\(row.id)")
                        .accessibilitySortPriority(1)
                }
                .padding(.horizontal, 14)
                .padding(.top, 9)
                .padding(.bottom, bodyBottom)
                if fold.showsToggle, hasKeyboard {
                    foldToggle(theme, folded: fold.folded, ink: style.text)
                        .padding(.vertical, MessageFoldToggle.reach)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                botAPIKeyboard(theme)
            }
        }
        .background(style.fill, in: style.shape)
        Group {
            if row.showsQuote {
                core.accessibilityElement(children: .contain)
            } else {
                core
            }
        }
        .environment(\.colorScheme, style.innerScheme ?? scheme)
        .overlay {
            if let border = style.border { style.shape.strokeBorder(border, lineWidth: 1) }
        }
        .modifier(IncomingElevation(trailing: trailing || style.border != nil, shape: style.shape))
    }

    private struct BubbleStyle {
        let shape: UnevenRoundedRectangle
        let fill: Color
        var text: Color?
        var border: Color?
        var innerScheme: ColorScheme?
        var onOwnFill: Bool
        var metaInk: Color?
        var quoteInk: Color?
    }

    private func bubbleStyle(_ theme: ChatTheme, standardShape: UnevenRoundedRectangle,
                             standardFill: Color) -> BubbleStyle {
        let kit = theme.design.kit
        switch bubbleLook {
        case nil:
            return BubbleStyle(shape: standardShape, fill: standardFill, onOwnFill: trailing)
        case .opaque?:
            return BubbleStyle(shape: standardShape,
                               fill: kit.color(trailing ? .bubbleOwn : .sunk, scheme: scheme),
                               onOwnFill: trailing)
        case let .pack(owner, app)?:
            let bubble = trailing ? owner : app
            let tone = LookColorComponents(hex: bubble.fill)?.tone ?? LookAppearance(scheme)
            let text = Color(lookHex: bubble.text)
            func secondary(_ dimmed: Double) -> Color {
                text.opacity(LookSecondaryInk.opacity(foreground: bubble.text, fill: bubble.fill, dimmed: dimmed))
            }
            return BubbleStyle(shape: ChatBubbleLook.shape(bubble.corners, kit: kit),
                               fill: Color(lookHex: bubble.fill), text: text,
                               border: Color(lookHex: bubble.border), innerScheme: tone.colorScheme,
                               onOwnFill: false,
                               metaInk: secondary(BubbleMeta.ownOpacity),
                               quoteInk: secondary(QuoteView.ownOpacity))
        }
    }

    private func textPlacement(_ fold: FoldState, blocks: [MarkdownBlocks.Block]) -> BubbleCornerPlacement {
        let endsInText = !fold.showsToggle && !hasKeyboard
            && ((row.item.isOwn && !rendersOwnRichText) || NativeRichText.endsInText(blocks))
        return cornerPlacement(endsInText: endsInText, text: row.item.body)
    }

    private func cornerPlacement(endsInText: Bool, text: String) -> BubbleCornerPlacement {
        guard showsMeta else { return .hidden }
        return endsInText && !dynamicTypeSize.isAccessibilitySize ? .inline(rightToLeft: BubbleMeta.endsRightToLeft(text)) : .row
    }

    private func room(_ theme: ChatTheme, _ placement: BubbleCornerPlacement) -> AttributedString? {
        guard case .inline = placement else { return nil }
        return BubbleMeta.room(row, theme: theme)
    }

    private var hasKeyboard: Bool {
        guard let botAPI = row.item.botAPI else { return false }
        if botAPI.rich != nil { return !richKeyboardRows.isEmpty }
        return !(botAPI.keyboard?.isEmpty ?? true)
    }

    private var richKeyboardRows: [[BotAPIRichMessage.VisibleButton]] {
        guard let rich = row.item.botAPI?.rich else { return [] }
        return rich.visibleKeyboard(in: BotAPIRichTaps(row: row, kind: kind, app: appBot).context)
    }

    private func withMeta<Content: View, Accessory: View>(
        _ theme: ChatTheme,
        placement: BubbleCornerPlacement,
        onOwnFill: Bool? = nil,
        ink: Color? = nil,
        hasAccessory: Bool = false,
        @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() },
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        let kit = theme.design.kit
        return BubbleCornerContainer(placement: placement, edge: kit.space(.s3), bottom: kit.space(.s2),
                                     hasAccessory: hasAccessory, content: content,
                                     meta: { BubbleMeta(row: row, onOwnBubble: onOwnFill ?? trailing, ink: ink) },
                                     accessory: accessory)
    }

    private struct FoldState {
        var folded = false
        var showsToggle = false
    }

    private func foldState(_ blocks: [MarkdownBlocks.Block]) -> FoldState {
        _ = foldTick
        guard case .message = row.item.kind, searchHighlight == nil else { return FoldState() }
        let long = MessageFoldMeasure.isLong(item: row.item, id: row.id, parsedBody: parsedBody,
                                             blocks: blocks, gutter: avatarSlot, flat: flat, size: dynamicTypeSize)
        return FoldState(folded: MessageFoldStore.session.isFolded(row.id, isLong: long, isGrowing: isGrowing),
                         showsToggle: MessageFoldBook.showsToggle(isLong: long, isGrowing: isGrowing))
    }

    private func foldToggle(_ theme: ChatTheme, folded: Bool, ink: Color? = nil) -> some View {
        MessageFoldToggle(rowID: row.id, folded: folded) {
            if folded { interactions.opening(row.id) }
            MessageFoldStore.session.toggle(row.id, wasFolded: folded)
            foldTick &+= 1
            if !folded { interactions.folded(row.id) }
        }
        .messageControl()
        .foregroundStyle(ink ?? (trailing ? theme.design.kit.color(.onBubbleOwn, scheme: scheme)
                                          : theme.color("ink", scheme)))
    }

    @ViewBuilder private func botAPIKeyboard(_ theme: ChatTheme) -> some View {
        if row.item.botAPI?.rich != nil {
            let rows = richKeyboardRows
            if !rows.isEmpty {
                BotAPIRichKeyboard(row: row, kind: kind, rows: rows, isReplyActive: isBotReplyActive)
                    .messageControl()
            }
        } else if let keyboard = row.item.botAPI?.keyboard, !keyboard.isEmpty {
            VStack(spacing: 6) {
                ForEach(Array(keyboard.enumerated()), id: \.offset) { rowIndex, buttons in
                    HStack(spacing: 6) {
                        ForEach(Array(buttons.enumerated()), id: \.offset) { buttonIndex, button in
                            Button {
                                actions.openLink(button.url.absoluteString)
                            } label: {
                                Text(verbatim: button.label)
                                    .font(.subheadline.weight(.semibold))
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, minHeight: 34)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.roundedRectangle(radius: 9))
                            .tint(theme.color("actionStrong", scheme))
                            .accessibilityIdentifier("bot-api.button.\(row.id).\(rowIndex).\(buttonIndex)")
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
            .messageControl()
        }
    }

    @ViewBuilder private func mediaCaption(_ theme: ChatTheme, room: AttributedString?) -> some View {
        if trailing {
            CornerRoomText(AttributedString(row.item.body), room: room)
                .font(.body)
                .foregroundStyle(theme.design.kit.color(.onBubbleOwn, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
        } else {
            NativeRichText(blocks: parsed?.blocks ?? MarkdownBlocks.blocks(MessageMarkup.parse(row.item.markdownBody)),
                           metaRoom: room)
        }
    }

    private func messageBlocks(_ theme: ChatTheme) -> [MarkdownBlocks.Block] {
        guard !row.item.isOwn || rendersOwnRichText else { return [] }
        if searchHighlight == nil, let parsed { return parsed.blocks }
        let text = parsedBody ?? MessageMarkup.parse(row.item.markdownBody)
        let displayed = searchHighlight.map { searchPainted(text, $0, theme) } ?? text
        return MarkdownBlocks.blocks(displayed)
    }

    private func messageText(_ theme: ChatTheme, blocks: [MarkdownBlocks.Block], room: AttributedString? = nil,
                             ink: Color? = nil, surface: Color? = nil) -> some View {
        let textInk = ink ?? (trailing ? theme.design.kit.color(.onBubbleOwn, scheme: scheme)
                                       : theme.color("ink", scheme))
        return VStack(alignment: .leading, spacing: 6) {
            if row.item.isOwn && !rendersOwnRichText {
                let text = searchHighlight.map { searchPainted(AttributedString(row.item.body), $0, theme) }
                    ?? AttributedString(row.item.body)
                CornerRoomText(text, room: room)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                NativeRichText(blocks: blocks, metaRoom: room, surface: surface, ink: textInk,
                               disclosure: $disclosure)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(textInk)
    }

    private func searchPainted(_ text: AttributedString, _ highlight: ChatSearchHighlight,
                               _ theme: ChatTheme) -> AttributedString {
        let ink = trailing ? theme.design.kit.color(.onBubbleOwn, scheme: scheme) : theme.color("ink", scheme)
        let onInk = trailing ? theme.design.kit.color(.bubbleOwn, scheme: scheme)
                             : theme.design.kit.color(.onInk, scheme: scheme)
        return ChatSearchPaint.paint(text, highlight: highlight, wash: ink.opacity(0.16), current: ink, onCurrent: onInk)
    }

    static func shape(position: RunPosition?, trailing: Bool) -> UnevenRoundedRectangle {
        let big = ChatLayout.bubbleRadius
        let small = ChatLayout.runRadius
        let position = position ?? .single
        let top = position == .middle || position == .last ? small : big
        let bottom = position == .first || position == .middle ? small : big
        return trailing
            ? UnevenRoundedRectangle(topLeadingRadius: big, bottomLeadingRadius: big,
                                     bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous)
            : UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom,
                                     bottomTrailingRadius: big, topTrailingRadius: big, style: .continuous)
    }
}

struct ImageBox: View {
    let width: Double?
    let height: Double?
    let fill: Color
    let shape: UnevenRoundedRectangle

    @Environment(\.chatRowEnvironment.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    static let maxSide: CGFloat = 240
    static let minSide: CGFloat = 96

    var body: some View {
        let size = Self.size(width: width, height: height)
        ZStack {
            shape.fill(fill)
            Image(theme?.design.symbol("Photo") ?? "ph.image")
                .font(.title2)
                .foregroundStyle(theme?.color("muted", scheme) ?? .secondary)
        }
        .frame(width: size.width, height: size.height)
    }

    static func size(width: Double?, height: Double?) -> CGSize {
        guard let width, let height, width > 0, height > 0 else {
            return CGSize(width: maxSide, height: maxSide * 3 / 4)
        }
        let aspect = width / height
        var box = aspect >= 1
            ? CGSize(width: maxSide, height: maxSide / aspect)
            : CGSize(width: maxSide * aspect, height: maxSide)
        box.width = max(minSide, box.width.rounded())
        box.height = max(minSide, box.height.rounded())
        return box
    }
}

struct FileCard: View {
    let name: String

    @Environment(\.chatRowEnvironment.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 10) {
            Image(theme?.design.symbol("File") ?? "ph.file")
                .font(.title3)
                .foregroundStyle(theme?.color("muted", scheme) ?? .secondary)
            Text(verbatim: name.isEmpty ? (theme?.copy.text(.file) ?? "") : name)
                .font(.body)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

struct SenderLine: View {
    let name: String
    let showsAvatar: Bool
    var avatarKind: AtumAvatarKind = .person
    var appBot: AppBotPresentation? = nil

    @Environment(\.chatRowEnvironment.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 6) {
            if showsAvatar {
                if let appBot { AppBotAvatar(app: appBot, size: 20) }
                else { AtumAvatar(kind: avatarKind, name: name, size: 20) }
            }
            Text(verbatim: name)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(theme?.quiet(scheme) ?? .secondary)
                .lineLimit(1)
        }
        .padding(.leading, 4)
        .accessibilityHidden(true)
    }
}

private extension View {
    func spokenMessage(_ speech: RowSpeech, links: [(text: String, url: URL)], actions: ChatActions) -> some View {
        rowSpeech(speech)
            .accessibilityActions {
                ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                    Button(link.text) { actions.openLink(link.url.absoluteString) }
                }
            }
    }
}

private struct SendEntrance: ViewModifier {
    let row: ChatRow

    @Environment(\.chatRowEnvironment.reducesMotion) private var reduceMotion
    @State private var landed = false

    static let rise: CGFloat = 28
    static let freshSeconds: TimeInterval = 3

    private var plays: Bool {
        !ChatMotion.disabledForUITests && row.item.isOwn && row.delivery == .sending
            && abs(row.item.timestamp.timeIntervalSinceNow) < Self.freshSeconds
    }

    func body(content: Content) -> some View {
        let pending = plays && !landed
        content
            .offset(y: pending && !reduceMotion ? Self.rise : 0)
            .opacity(pending ? 0 : 1)
            .onAppear {
                guard plays, !landed else { return }
                withAnimation(ChatMotion.animation(.send, reduceMotion: reduceMotion)) { landed = true }
            }
    }
}

private struct IncomingElevation<S: InsettableShape>: ViewModifier {
    let trailing: Bool
    let shape: S

    func body(content: Content) -> some View {
        if trailing {
            content
        } else {
            content.atumKitElevation(.one, in: shape)
        }
    }
}
