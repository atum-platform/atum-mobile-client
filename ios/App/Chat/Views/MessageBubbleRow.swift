import AtumChat
import AtumNativeAPI
import SwiftUI

/// A bubble row (B16, B17, B19): my messages on the right in the Kit's
/// `bubble-own` (the theme's ink) with `on-bubble-own`
/// text, people's on the left on `surface` with `shadow-1`, with
/// first/middle/last corner shapes inside a sender run. A bubble hugs its
/// content and grows with longer text up to the widest bubble (the row less a
/// 48 pt far-side gap, `BubbleGeometry`), then wraps
// Preserve user-visible identity, state and recovery behavior across connection changes.
/// placeholders share it.
///
// Preserve user-visible identity, state and recovery behavior across connection changes.
/// assistant, an app) shows no face and no face gutter. A group shows the
/// sender's name above the first bubble of a run and the sender's face beside
/// the last one, aligned to its bottom; the run's other bubbles keep an empty
/// face-wide gutter so the run lines up (`RowGrouping.showsFace`).
///
/// In the bubble's trailing corner: "đã sửa", the time and, while my
/// message sends, the sending clock (`BubbleMeta`, Polish P7). Under the
/// bubble: reaction chips (B22), and my failed mark or the readers' faces
/// (B7, B8, `DeliveryLine`). A long press on the bubble opens the menu (B20), whose
/// Copy is the only one.
///
/// VoiceOver reads the bubble as one element: sender, time, content and
/// delivery (B16), with an action per link. A reply's quote is its own
/// button inside the bubble, read after the message, as in answers (B21).
struct MessageBubbleRow: View {
    let row: ChatRow
    let kind: RoomKind
    let roomTitle: String
    /// The store's off-main parse (`ParsedBody`): text, blocks and links. Nil
    /// for my own messages and while the parse is pending, when the row
    /// parses on the main actor as before.
    let parsed: ParsedBody?
    /// HC-6: the open search's matches in this message.
    var searchHighlight: ChatSearchHighlight? = nil
    /// The agent may still be writing this message: it never folds.
    var isGrowing = false
    /// Whether this row's Bot API reply buttons are currently active.
    var isBotReplyActive = false

    @Environment(\.chatTheme) private var theme
    @Environment(\.chatActions) private var actions
    @Environment(\.colorScheme) private var scheme
    @Environment(\.chatRoomFace) private var roomFace
    @Environment(\.chatMembers) private var members
    @Environment(\.chatFlatRuns) private var flat
    @Environment(\.chatNeutralPeerFace) private var neutralPeerFace
    /// The open company's bot in a verified Team Space chat (flat runs only).
    @Environment(\.chatCompanyBot) private var companyBot
    @Environment(\.chatLoadMatrixThumbnail) private var loadMatrixThumbnail
    @Environment(\.chatSeenSlotRowID) private var seenSlotRowID
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.chatRowInteractions) private var interactions
    /// W4-AH2: a look's bubbles (desktop PR #188); nil keeps the phone's own.
    @Environment(\.chatBubbleLook) private var bubbleLook
    /// Bot API 1.2: the chat's catalog app, for a rich message's routes.
    @Environment(\.appBotPresentation) private var appBot
    /// Bumped by the fold toggle: the session's fold book is not observed.
    @State private var foldTick = 0
    /// Opened `<details>` and revealed spoilers in this message's Matrix
    /// HTML, shared by the drawn text and its VoiceOver link actions.
    @State private var disclosure = RichTextDisclosure()

    /// Mine sit on the right in a bubble, except in a team space's flat runs,
    /// where everyone's sit on the left.
    private var trailing: Bool { row.item.isOwn && !flat }

    /// The sender's face: beside the last bubble of an incoming run in a
    /// group, and at the top of a team space's flat run. Nil elsewhere.
    /// Own messages in flat runs use `ChatFace.menuSender` so they never
    /// borrow the DM peer's portrait while member profiles load.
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

    /// Grouping decides (`RowGrouping.showsFace`): groups only, the run's
    /// last bubble only, never mine.
    private var showsAvatar: Bool { !trailing && row.grouping.showsFace }
    /// The face gutter is kept for every incoming bubble of a group, drawn
    /// or not, so a run's bubbles line up. A 1:1 chat has none: its bubbles
    /// start at the side margin.
    private var reservesAvatar: Bool { !trailing && kind.showsSenderFace }
    private var avatarSlot: CGFloat { reservesAvatar ? Self.avatarSize + Self.avatarGap : 0 }

    private var parsedBody: AttributedString? { parsed?.attributed }

    /// My own message drawn from its Matrix HTML (sent from desktop, or with
    /// the phone's mention links): the pipeline parses mine only then. Plain
    /// ones show literally (B6), and so does a search's paint.
    private var rendersOwnRichText: Bool { row.item.isOwn && parsed != nil && searchHighlight == nil }

    /// Links in a person's message (mine show literally, B6, unless they
    /// carry Matrix HTML), for VoiceOver. With sections or spoilers, only the
    /// links in what `blocks` draws now (`RichTextDisclosure`, the text's
    /// own state): none in a closed section or a hidden spoiler.
    private func links(_ blocks: [MarkdownBlocks.Block]) -> [(text: String, url: URL)] {
        // Mine drawn plain (no HTML, or a search's paint) offers no link
        // actions, so none from the cached parse can reach hidden content.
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
                BubbleWithAvatarLayout(trailing: trailing, reservesAvatar: reservesAvatar,
                                       showsAvatar: showsAvatar,
                                       avatarSize: Self.avatarSize, gap: Self.avatarGap) {
                    bubble(theme)
                        .chatRowMenu(row, kind: kind, roomTitle: roomTitle, parsedBody: parsedBody)
                        .modifier(LinkPreviewLoading(item: row.item))
                    if showsAvatar, let face {
                        ChatFaceView(face: face, size: Self.avatarSize)
                    }
                }
                // Bot API 1.2: a rich message's cards, under its bubble.
                BotAPIRichCardsAttachment(row: row, kind: kind, isReplyActive: isBotReplyActive, leading: avatarSlot)
                // Chat parity S11: a plain room's link card, on the message's side.
                LinkPreviewAttachment(row: row, leading: avatarSlot, trailing: trailing)
                if !row.item.reactions.isEmpty {
                    ReactionChips(row: row, trailing: trailing)
                        .padding(.leading, avatarSlot)
                }
                // Chat parity S4 (M2): the thread summary under a root in an
                // eligible group, on the root's side; nothing elsewhere.
                ThreadSummaryAttachment(row: row, leading: avatarSlot)
                // agent-turns/1.7: the answer a fallback model gave says so,
                // in one faint line under it (desktop `SubscriptionFallbackLine`).
                if let fallback = row.item.answeredByFallback, !row.item.isRedacted {
                    SubscriptionFallbackLine(fallback: fallback, rowID: row.id)
                        .padding(.leading, avatarSlot)
                }
                if DeliveryLine.shows(row, flat: false) {
                    DeliveryLine(row: row, kind: kind)
                        .padding(.leading, avatarSlot)
                } else if seenSlotRowID == row.id {
                    // R16 L4-C (blip diagnosis 4a): my newest message in my
                    // assistant's chat keeps the Seen line's place, so the
                    // agent's face lands in it without moving the transcript.
                    DeliveryLine.ReservedSeenSlot()
                }
            }
            .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(row.accessibilityID)
            .modifier(SendEntrance(row: row))
        }
    }

    /// FlowPhone3 › Team channel: a 36 pt round face, the bold name and the
    /// time open a run; the text follows edge to edge in `.body` ink, with no
    /// bubble; later lines of the run sit under the name. Files and images
    /// keep their cards.
    private func flatRun(_ theme: ChatTheme) -> some View {
        let startsRun = row.grouping.position?.startsRun ?? true
        let kit = theme.design.kit
        let bot = botSender
        return HStack(alignment: .top, spacing: Self.flatGap) {
            if let face, let bot {
                // REQ-TEAMSPACE-BOT-PROFILE-HEADER-CLICK-01: the bot's canonical
                // face opens its profile (the name below carries VoiceOver's button).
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
                            flatNameText(theme)
                                .accessibilityHidden(true)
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
                BotAPIRichCardsAttachment(row: row, kind: kind, isReplyActive: isBotReplyActive)
                LinkPreviewAttachment(row: row)
                if !row.item.reactions.isEmpty {
                    ReactionChips(row: row, trailing: false)
                }
                if let fallback = row.item.answeredByFallback, !row.item.isRedacted {
                    SubscriptionFallbackLine(fallback: fallback, rowID: row.id)
                }
                if DeliveryLine.shows(row, flat: true) {
                    DeliveryLine(row: row, kind: kind)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(row.accessibilityID)
        .modifier(SendEntrance(row: row))
    }

    /// The run's name: the member's own name (mine too), as Slack shows it.
    private func flatName(_ theme: ChatTheme) -> String {
        if let bot = botSender {
            // The bot's canonical name wins over a stale Matrix display name.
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

    /// REQ-TEAMSPACE-BOT-PROFILE-HEADER-CLICK-01: this flat-run row is the open
    /// company's bot (`CompanyBotChatPolicy.isBotSender`); never in a bubble
    /// chat, an unverified bot-DM claim or for my own messages.
    private var botSender: CompanyBotChatRows? {
        guard flat, let companyBot, companyBot.isBot(row.item, neutralRoomFace: neutralPeerFace) else { return nil }
        return companyBot
    }

    @ViewBuilder private func flatContent(_ theme: ChatTheme) -> some View {
        let speech = ChatRowText.speech(row, kind: kind, roomTitle: roomTitle, theme: theme)
        switch row.item.kind {
        case .message:
            VStack(alignment: .leading, spacing: 6) {
                if row.showsQuote {
                    QuoteView(row: row, roomTitle: roomTitle, onOwnBubble: false)
                }
                let blocks = messageBlocks(theme)
                let fold = foldState(blocks)
                messageText(theme, blocks: blocks, surface: theme.design.kit.color(.ground, scheme: scheme))
                    .messageFold(fold.folded, size: dynamicTypeSize)
                    .spokenMessage(speech, links: links(blocks), actions: actions)
                    .accessibilityIdentifier("message.body.\(row.id)")
                    .accessibilitySortPriority(1)
                if fold.showsToggle {
                    // A flat run has no time row to share: the toggle keeps
                    // a full-height row of its own.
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

    static let flatFace: CGFloat = 36
    static let flatGap: CGFloat = 10

    @ViewBuilder private func bubble(_ theme: ChatTheme) -> some View {
        let shape = Self.shape(position: row.grouping.position, trailing: trailing)
        let kit = theme.design.kit
        let fill = kit.color(trailing ? .bubbleOwn : .surface, scheme: scheme)
        let speech = ChatRowText.speech(row, kind: kind, roomTitle: roomTitle, theme: theme)
        switch row.item.kind {
        case let .image(width, height):
            if row.item.media != nil {
                let size = ImageBox.size(width: width, height: height)
                VStack(alignment: .leading, spacing: 0) {
                    MediaImageContent(row: row, width: size.width, height: size.height,
                                      fill: fill, shape: AnyShape(shape),
                                      roomTitle: roomTitle, kind: kind)
                        .overlay(alignment: .bottomTrailing) {
                            if row.item.body.isEmpty, showsMeta {
                                BubbleMeta(row: row, onMedia: true)
                            }
                        }
                    if !row.item.body.isEmpty {
                        // The caption spans the card, so the meta sits in
                        // the card's corner, over the room the caption's
                        // last line ends in.
                        let corner = cornerPlacement(endsInText: true, text: row.item.body)
                        withMeta(theme, placement: corner, bottomPad: 10) {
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
                .frame(width: row.item.body.isEmpty ? size.width : max(size.width, 200), alignment: .leading)
                .background(fill, in: shape)
                .clipShape(shape)
            } else {
                ImageBox(width: width, height: height, fill: fill, shape: shape)
                    .overlay(alignment: .bottomTrailing) {
                        if showsMeta { BubbleMeta(row: row, onMedia: true) }
                    }
                    .rowSpeech(speech)
            }
        case .file where row.item.media?.isVoice == true:
            // R17 VN2: a voice note plays in its bubble (desktop
            // `rich-row.tsx` `case 'voice'`), sent or received.
            if let media = row.item.media {
                // V2b: its transcript inline under the player.
                VoiceNoteBubble(row: row, media: media, trailing: trailing, fill: fill, shape: AnyShape(shape),
                                speech: speech, meta: showsMeta ? AnyView(BubbleMeta(row: row)) : nil,
                                transcript: VoiceTranscriptPresentation.line(for: row.item),
                                gutter: avatarSlot, flat: flat)
            }
        case let .file(name):
            // Kit file card (STYLE §10): `surface` with `shadow-1` on either
            // side, a 40 pt `fill-quiet` tile; never the ink bubble.
            let card = kit.color(.surface, scheme: scheme)
            if row.item.media != nil {
                // Desktop `MatrixFileCard`: the time sits at the far end of
                // the card's second (kind or size) line, as Telegram draws a
                // file.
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
                withMeta(theme, placement: cornerPlacement(endsInText: false, text: ""), bottomPad: 10,
                         onOwnFill: false) {
                    FileCard(name: name)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .rowSpeech(speech)
                }
                .background(card, in: shape)
                .atumKitElevation(.one, in: shape)
            }
        case let .placeholder(reason):
            // Never cut short: at the largest text sizes the line wraps and
            // keeps its meaning (B19).
            let placeholder = ChatRowText.placeholder(reason, copy: theme.copy)
            let corner = cornerPlacement(endsInText: true, text: placeholder)
            withMeta(theme, placement: corner, bottomPad: 9, onOwnFill: false) {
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

    /// A text bubble (with its quote when it has one). On a look it takes the
    /// look's fill, text, border and corners (`ChatBubbleLook`).
    @ViewBuilder private func textBubble(_ theme: ChatTheme, shape standardShape: UnevenRoundedRectangle,
                                         fill standardFill: Color, speech: RowSpeech) -> some View {
        let style = bubbleStyle(theme, standardShape: standardShape, standardFill: standardFill)
        let shape = style.shape
        let fill = style.fill
        let blocks = messageBlocks(theme)
        let fold = foldState(blocks)
        let corner = textPlacement(fold, blocks: blocks)
        Group {
            if row.showsQuote {
                // The quote and the message are two elements in one bubble;
                // the message is read first (B16), then the quote (B21).
                withMeta(theme, placement: corner, bottomPad: textBottom(fold),
                         onOwnFill: style.onOwnFill, ink: style.metaInk,
                         accessory: rowToggle(theme, fold, ink: style.text)) {
                    BubbleStack(tightens: MessageFold.tightensBubble(showsToggle: fold.showsToggle)) {
                        VStack(alignment: .leading, spacing: 6) {
                            QuoteView(row: row, roomTitle: roomTitle, onOwnBubble: style.onOwnFill,
                                      ink: style.quoteInk)
                            messageText(theme, blocks: blocks, room: room(theme, corner), ink: style.text, surface: fill)
                                .messageFold(fold.folded, size: dynamicTypeSize)
                                .spokenMessage(speech, links: links(blocks), actions: actions)
                                .accessibilityIdentifier("message.body.\(row.id)")
                                .accessibilitySortPriority(1)
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 9)
                        .padding(.bottom, textPad(fold))
                        stackToggle(theme, fold, ink: style.text)
                        botAPIKeyboard(theme)
                    }
                }
                .background(fill, in: shape)
                .accessibilityElement(children: .contain)
            } else {
                withMeta(theme, placement: corner, bottomPad: textBottom(fold),
                         onOwnFill: style.onOwnFill, ink: style.metaInk,
                         accessory: rowToggle(theme, fold, ink: style.text)) {
                    BubbleStack(tightens: MessageFold.tightensBubble(showsToggle: fold.showsToggle)) {
                        messageText(theme, blocks: blocks, room: room(theme, corner), ink: style.text, surface: fill)
                            .messageFold(fold.folded, size: dynamicTypeSize)
                            .padding(.horizontal, 14)
                            .padding(.top, 9)
                            .padding(.bottom, textPad(fold))
                            .spokenMessage(speech, links: links(blocks), actions: actions)
                            .accessibilityIdentifier("message.body.\(row.id)")
                        stackToggle(theme, fold, ink: style.text)
                        botAPIKeyboard(theme)
                    }
                }
                .background(fill, in: shape)
            }
        }
        // A pack bubble's own scheme follows its fill, so the Kit words inside
        // it (quote, Show more, buttons) read on it (desktop re-scopes the ramp).
        .environment(\.colorScheme, style.innerScheme ?? scheme)
        .overlay {
            if let border = style.border { shape.strokeBorder(border, lineWidth: 1) }
        }
        // A pack bubble draws its declared border instead of the Kit lift.
        .modifier(IncomingElevation(trailing: trailing || style.border != nil, shape: shape))
    }

    private struct BubbleStyle {
        let shape: UnevenRoundedRectangle
        let fill: Color
        /// Declared text and border colours (a pack only).
        var text: Color?
        var border: Color?
        var innerScheme: ColorScheme?
        /// True only when the fill really is `bubble-own` (no look, or the
        /// opaque look on my side): the corner time and the quote then take
        /// `on-bubble-own`. A pack bubble is not, even when mine.
        var onOwnFill: Bool
        /// The corner time's ink on a pack bubble: the pack's text at
        /// desktop's meta 0.66 (`.composer-human-message .matrix-bubble-meta`
        /// is `currentColor` at 0.66), or at full strength when that would
        /// read below 4.5:1 on this side's fill (`LookSecondaryInk`, review
        /// r1). Nil without a pack: the Kit inks.
        var metaInk: Color?
        /// The quote's ink on a pack bubble, resolved the same way from the
        /// quote's 0.72. Nil without a pack.
        var quoteInk: Color?
    }

    private func bubbleStyle(_ theme: ChatTheme, standardShape: UnevenRoundedRectangle,
                             standardFill: Color) -> BubbleStyle {
        let kit = theme.design.kit
        switch bubbleLook {
        case nil:
            return BubbleStyle(shape: standardShape, fill: standardFill, onOwnFill: trailing)
        case .opaque?:
            // Kit bubbles in the ground's tone; a person's bubble sits on `sunk`.
            return BubbleStyle(shape: standardShape,
                               fill: kit.color(trailing ? .bubbleOwn : .sunk, scheme: scheme),
                               onOwnFill: trailing)
        case let .pack(owner, app)?:
            let bubble = trailing ? owner : app
            let tone = LookColorComponents(hex: bubble.fill)?.tone ?? LookAppearance(scheme)
            let text = Color(lookHex: bubble.text)
            // Secondary ink is measured against this side's own fill; Kit
            // `ink-3` on a pack fill is not (about 1.3:1 on `#777777`).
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

    // MARK: The corner time (`BubbleMeta`, Polish P7)

    /// A bubble has its corner time or edit mark; a team space's flat runs
    /// keep theirs in the run's header and the line under it.
    private var showsMeta: Bool { !flat && BubbleMeta.shows(row) }

    /// Desktop `data-matrix-meta-flow`: text that ends in a paragraph, a
    /// heading or a list item ends in the corner's room; a code block, a
    /// table, a quote or a rule last, a fold toggle or Bot API buttons put
    /// the corner on its own row.
    private func textPlacement(_ fold: FoldState, blocks: [MarkdownBlocks.Block]) -> BubbleCornerPlacement {
        let endsInText = !fold.showsToggle && !hasKeyboard
            && ((row.item.isOwn && !rendersOwnRichText) || NativeRichText.endsInText(blocks))
        return cornerPlacement(endsInText: endsInText, text: row.item.body)
    }

    private func cornerPlacement(endsInText: Bool, text: String) -> BubbleCornerPlacement {
        guard showsMeta else { return .hidden }
        return endsInText ? .inline(rightToLeft: BubbleMeta.endsRightToLeft(text)) : .row
    }

    /// The room the corner keeps at the end of the last line, when it sits
    /// there.
    private func room(_ theme: ChatTheme, _ placement: BubbleCornerPlacement) -> AttributedString? {
        guard case .inline = placement else { return nil }
        return BubbleMeta.room(row, theme: theme)
    }

    /// What sits under the bubble's last part, for the meta's own row:
    /// the buttons' 8 pt, the toggle's none, or the text's 9 pt.
    private func textBottom(_ fold: FoldState) -> CGFloat {
        hasKeyboard ? 8 : fold.showsToggle ? 0 : 9
    }

    /// The text's own bottom padding: 9 pt, or 4 pt above the fold's
    /// toggle row (on the time row, or stacked above Bot API buttons).
    private func textPad(_ fold: FoldState) -> CGFloat {
        fold.showsToggle ? 4 : 9
    }

    private var hasKeyboard: Bool {
        guard let botAPI = row.item.botAPI else { return false }
        if botAPI.rich != nil { return !richKeyboardRows.isEmpty }
        return !(botAPI.keyboard?.isEmpty ?? true)
    }

    /// A rich message's typed keyboard rows that may be drawn: held purchase
    /// pages and commerce routes are gone (`LinkPolicy`). Which reply row
    /// sends does not change what is drawn, only what is enabled.
    private var richKeyboardRows: [[BotAPIRichMessage.VisibleButton]] {
        guard let rich = row.item.botAPI?.rich else { return [] }
        return rich.visibleKeyboard(in: BotAPIRichTaps(row: row, kind: kind, app: appBot).context)
    }

    /// The content with the meta in its corner. The layout is always there,
    /// so the content keeps its identity when the corner changes.
    /// `onOwnFill` is true only when the bubble really is filled with
    /// `bubble-own`: a placeholder (a stroke over `ground`) and a file card
    /// (`surface`) are not, even when mine, so their corner takes the
    /// people's ink. `on-bubble-own` there measured about 1.05:1 in light.
    /// `accessory` shares the meta's row at its leading edge (the fold's
    /// Show more, `BubbleCornerAccessory`).
    private func withMeta<Content: View>(_ theme: ChatTheme, placement: BubbleCornerPlacement,
                                         bottomPad: CGFloat, onOwnFill: Bool? = nil, ink: Color? = nil,
                                         accessory: AnyView? = nil,
                                         @ViewBuilder content: () -> Content) -> some View {
        let kit = theme.design.kit
        return BubbleCornerLayout(placement: placement, contentBottom: bottomPad,
                                  edge: kit.space(.s3), bottom: kit.space(.s2)) {
            content()
            if placement != .hidden {
                BubbleMeta(row: row, onOwnBubble: onOwnFill ?? trailing, ink: ink)
            }
            if let accessory {
                accessory.layoutValue(key: BubbleCornerAccessory.self, value: true)
            }
        }
    }

    // MARK: Long messages fold (`MessageFold`)

    private struct FoldState {
        var folded = false
        var showsToggle = false
    }

    /// Whether this message folds now, and whether it shows its toggle. Only
    /// text messages fold, and never while the open search marks words in
    /// them (a match could sit under the fold).
    private func foldState(_ blocks: [MarkdownBlocks.Block]) -> FoldState {
        _ = foldTick
        guard case .message = row.item.kind, searchHighlight == nil else { return FoldState() }
        let long = MessageFoldMeasure.isLong(
            item: row.item,
            id: row.id,
            parsedBody: parsedBody,
            blocks: blocks,
            gutter: avatarSlot,
            flat: flat,
            size: dynamicTypeSize
        )
        return FoldState(folded: MessageFoldStore.session.isFolded(row.id, isLong: long, isGrowing: isGrowing),
                         showsToggle: MessageFoldBook.showsToggle(isLong: long, isGrowing: isGrowing))
    }

    /// The toggle on the bubble's time row (owner, 2026-12-11: WhatsApp's
    /// Read more beside the time, no row of its own). With Bot API buttons
    /// under the text it stays above them instead (`stackToggle`), next to
    /// the text it opens.
    private func rowToggle(_ theme: ChatTheme, _ fold: FoldState, ink: Color?) -> AnyView? {
        guard fold.showsToggle, !hasKeyboard else { return nil }
        return AnyView(foldToggle(theme, folded: fold.folded, ink: ink))
    }

    /// The toggle on a row of its own above Bot API buttons: its full 44 pt,
    /// which would otherwise overhang the buttons' own targets.
    @ViewBuilder private func stackToggle(_ theme: ChatTheme, _ fold: FoldState, ink: Color?) -> some View {
        if fold.showsToggle, hasKeyboard {
            foldToggle(theme, folded: fold.folded, ink: ink)
                .padding(.vertical, MessageFoldToggle.reach)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func foldToggle(_ theme: ChatTheme, folded: Bool, ink: Color? = nil) -> some View {
        MessageFoldToggle(rowID: row.id, folded: folded) {
            // Show more: the transcript takes its hold before the row grows.
            if folded { interactions.opening(row.id) }
            MessageFoldStore.session.toggle(row.id, wasFolded: folded)
            foldTick &+= 1
            if !folded { interactions.folded(row.id) }
        }
        .messageControl()
        .foregroundStyle(ink ?? (trailing ? theme.design.kit.color(.onBubbleOwn, scheme: scheme)
                                          : theme.color("ink", scheme)))
    }

    /// Native URL-only buttons from authenticated per-message Bot API
    /// metadata. The contract's nested arrays are kept as rows; every tap
    /// goes through the same LinkPolicy/in-app Safari router as body links.
    @ViewBuilder private func botAPIKeyboard(_ theme: ChatTheme) -> some View {
        if row.item.botAPI?.rich != nil {
            // Bot API 1.2: the rich block's typed keyboard replaces the v1.1
            // one (which repeats it as URL buttons for older clients).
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
                            .accessibilityIdentifier(
                                "bot-api.button.\(row.id).\(rowIndex).\(buttonIndex)"
                            )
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

    /// One set of display blocks for folding, corner placement and drawing.
    /// The pipeline's blocks as they are; a search's paint or a pending parse
    /// splits them here.
    private func messageBlocks(_ theme: ChatTheme) -> [MarkdownBlocks.Block] {
        guard !row.item.isOwn || rendersOwnRichText else { return [] }
        if searchHighlight == nil, let parsed { return parsed.blocks }
        let text = parsedBody ?? MessageMarkup.parse(row.item.markdownBody)
        let displayed = searchHighlight.map { searchPainted(text, $0, theme) } ?? text
        return MarkdownBlocks.blocks(displayed)
    }

    /// The time and edit mark occupy `room` at the end of the last line.
    /// `ink` is a look pack's declared text colour (W4-AH2).
    /// `surface` is what the text is drawn on (the bubble's fill), for the
    /// Matrix HTML colour contrast rule.
    private func messageText(_ theme: ChatTheme, blocks: [MarkdownBlocks.Block], room: AttributedString? = nil,
                             ink: Color? = nil, surface: Color? = nil) -> some View {
        let textInk = ink ?? (trailing ? theme.design.kit.color(.onBubbleOwn, scheme: scheme)
                                       : theme.color("ink", scheme))
        return VStack(alignment: .leading, spacing: 6) {
            if row.item.isOwn && !rendersOwnRichText {
                // B6: what I type is sent and shown as plain text.
                if let searchHighlight {
                    CornerRoomText(searchPainted(AttributedString(row.item.body), searchHighlight, theme), room: room)
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    CornerRoomText(AttributedString(row.item.body), room: room)
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                NativeRichText(blocks: blocks, metaRoom: room, surface: surface, ink: textInk,
                               disclosure: $disclosure)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(textInk)
    }

    /// HC-6: desktop paints every match as a 16% ink wash and the current
    /// one in ink with the on-accent colour; in my own bubble the bubble's
    /// text colour plays the ink.
    private func searchPainted(_ text: AttributedString, _ highlight: ChatSearchHighlight,
                               _ theme: ChatTheme) -> AttributedString {
        let ink = trailing ? theme.design.kit.color(.onBubbleOwn, scheme: scheme) : theme.color("ink", scheme)
        let onInk = trailing ? theme.design.kit.color(.bubbleOwn, scheme: scheme)
                             : theme.design.kit.color(.onInk, scheme: scheme)
        return ChatSearchPaint.paint(text, highlight: highlight, wash: ink.opacity(0.16), current: ink, onCurrent: onInk)
    }

    static let avatarSize: CGFloat = 24
    static let avatarGap: CGFloat = 7

    /// B16: round everywhere except the inner corners between two bubbles of
    /// one run, on the sender's side.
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

/// B19: an image is a box of its final size (from `ImageInfo`) with a photo
/// glyph and no download in S1; S4 draws the thumbnail in the same box, so
/// nothing shifts.
struct ImageBox: View {
    let width: Double?
    let height: Double?
    let fill: Color
    let shape: UnevenRoundedRectangle

    @Environment(\.chatTheme) private var theme
    @Environment(\.colorScheme) private var scheme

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

    static let maxSide: CGFloat = 240
    static let minSide: CGFloat = 96

    /// The box keeps the image's aspect ratio inside 240 × 240 pt, never
    /// thinner than 96 pt; with no size, a 4:3 box.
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

/// B19: a file (or a video or audio clip in v1) is a row with its name; S4
/// adds the size and Quick Look.
struct FileCard: View {
    let name: String

    @Environment(\.chatTheme) private var theme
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

/// B16: the sender's name above the first bubble of a run, in groups only
// Preserve user-visible identity, state and recovery behavior across connection changes.
/// name, like a person's or my assistant's). The face sits beside the run's
/// last bubble instead (`BubbleWithAvatarLayout`); `showsAvatar` is kept for
/// callers that want a small face beside the name.
struct SenderLine: View {
    let name: String
    let showsAvatar: Bool
    var avatarKind: AtumAvatarKind = .person
    var appBot: AppBotPresentation? = nil

    @Environment(\.chatTheme) private var theme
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
        .accessibilityHidden(true) // the row's label names the sender
    }
}

private extension View {
    /// The message as one element (B16) with an action per link in it (B17).
    func spokenMessage(_ speech: RowSpeech, links: [(text: String, url: URL)], actions: ChatActions) -> some View {
        rowSpeech(speech)
            .accessibilityActions {
                ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                    Button(link.text) { actions.openLink(link.url.absoluteString) }
                }
            }
    }
}

/// A bubble, with the sender's face beside the last bubble of a group run,
// Preserve user-visible identity, state and recovery behavior across connection changes.
/// do the same). The face gutter is reserved for every incoming bubble in a
/// group so the run never jumps sideways; a 1:1 chat reserves none. The
/// bubble is offered the widest-bubble width (`BubbleGeometry.maxWidth`:
/// the row less the gutter and the far-side gap) and takes only what its
/// content needs. My own bubbles
/// keep the trailing edge with no gutter.
struct BubbleWithAvatarLayout: Layout {
    var trailing: Bool
    var reservesAvatar: Bool
    var showsAvatar: Bool
    var avatarSize: CGFloat
    var gap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let full = proposal.width ?? 360
        let bubble = subviews[0].sizeThatFits(childProposal(row: full))
        let height = max(bubble.height, showsAvatar ? avatarSize : 0)
        return CGSize(width: full, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let bubble = subviews[0].sizeThatFits(childProposal(row: bounds.width))
        let x = trailing ? bounds.maxX - bubble.width : bounds.minX + inset
        let height = max(bubble.height, showsAvatar ? avatarSize : 0)
        subviews[0].place(at: CGPoint(x: x, y: bounds.minY + height - bubble.height),
                          proposal: ProposedViewSize(bubble))
        guard showsAvatar, subviews.count > 1 else { return }
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + height - avatarSize),
                          proposal: ProposedViewSize(width: avatarSize, height: avatarSize))
    }

    private var inset: CGFloat { reservesAvatar ? avatarSize + gap : 0 }

    private func childProposal(row: CGFloat) -> ProposedViewSize {
        let width = BubbleGeometry.maxWidth(row: Double(row), gutter: Double(inset),
                                            margin: Double(ChatLayout.sideMargin))
        return ProposedViewSize(width: CGFloat(width).rounded(.down), height: nil)
    }
}

/// Polish P3 (audit issue 2): my message rises out of the composer when its row
/// lands, instead of popping in at its final place: Messages and Telegram move
/// the bubble out of the field in a 0.3 s spring. The bubble, its chips and its
/// delivery line move together, so the clock never pops in after the bubble.
///
/// Only a row that is mine, still sending and stamped in the last few seconds
/// plays it: a fresh local echo. History, a reopened chat and incoming rows
/// never do. The row's layout is final from the first frame and only its
/// drawing moves (offset and opacity), so the transcript's follow and anchor
/// logic sees one insert, as before. Under Reduce Motion the row only fades in;
/// under the UI-test flag it appears at once.
private struct SendEntrance: ViewModifier {
    let row: ChatRow

    @Environment(\.chatReducesMotion) private var reduceMotion
    @State private var landed = false

    /// How far below its place the bubble starts: about the composer's
    /// field-to-transcript gap, so it reads as leaving the field.
    static let rise: CGFloat = 28
    /// How recent a sending row must be to count as just sent.
    static let freshSeconds: TimeInterval = 3

    private var plays: Bool {
        !ChatMotion.disabledForUITests && row.item.isOwn && row.delivery == .sending
            && abs(row.item.timestamp.timeIntervalSinceNow) < Self.freshSeconds
    }

    func body(content: Content) -> some View {
        // Read once, when the row first draws: a later state (sent, seen) never
        // moves a row that has already landed.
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

/// Kit: a person's bubble sits on `surface` with `shadow-1`; your own ink
/// bubble needs no lift.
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
