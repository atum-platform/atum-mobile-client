import AtumChat
import SwiftUI

/// The quiet line under a bubble, now for the failed mark and the readers
/// only (Polish P7, UX audit issue 4, owner 2026-11-28): the time, "đã sửa"
/// and the sending clock are in the bubble's trailing corner (`BubbleMeta`,
/// desktop `bubbleMeta`), so a message that sends and settles unread draws
/// no line at all and the row never changes height for it.
/// - "Chưa gửi được" with a warning glyph when it failed (tapping it offers
///   "Thử lại" and "Xóa"), and the readers' faces under the message each
///   receipt names (B7, B8). One read signal (desktop #89, owner
///   2026-11-19): no check and no "Đã gửi"; the faces are the only receipt.
/// - In a team space's flat runs (no bubble, the header carries the time),
///   "đã sửa" and the sending clock stay here (TL-5, desktop's under-message
///   clock when there is no corner).
/// Copy lives only in the long-press menu (B20); the inline copy under the
/// newest answer is gone, so the menu's "Sao chép" is the one.
///
/// The words are in the bubble's accessibility label; only the failed mark
/// and the readers ("Đã xem"/"Đã xem · N") are their own (actionable)
/// elements. B26's warning on a failed send is the composer's
/// (`SendFailureWatch`), so it plays once whichever row fails.
struct DeliveryLine: View {
    let row: ChatRow
    let kind: RoomKind

    @Environment(\.chatTheme) private var theme
    @Environment(\.messageActions) private var presenter
    @Environment(\.colorScheme) private var scheme
    @Environment(\.chatOwnUserID) private var ownUserID
    @Environment(\.chatRoomFace) private var roomFace
    @Environment(\.chatMembers) private var members
    @Environment(\.chatFlatRuns) private var flat

    /// Whether the line has anything to show; the bubble row draws it only
    /// then.
    static func shows(_ row: ChatRow, flat: Bool) -> Bool {
        hasMark(row, flat: flat) || (flat && row.grouping.showsEdited)
    }

    /// R16 L4-C (blip diagnosis 4a): the Seen line's height, kept empty
    /// under my newest message in my assistant's chat until the agent's
    /// receipt fills it (`seenSlotRowID`). Desktop draws the agent's face
    /// under the message its receipt names (`send-state.tsx`); here a receipt
    /// that lands seconds later on that message (the +30 s case) no longer
    /// adds the line's height and moves every row above the bottom.
    struct ReservedSeenSlot: View {
        var body: some View {
            Color.clear
                .frame(height: ReaderAvatarMarks.lineHeight)
                .accessibilityHidden(true)
        }
    }

    /// The row that keeps an empty Seen slot: in my assistant's chat (whose
    /// agent reads every message it answers), my newest settled message,
    /// image or file in a bubble. Nil anywhere else, so a person's or
    /// group chat draws exactly as before.
    static func seenSlotRowID(in rows: [ChatRow], kind: RoomKind, flat: Bool) -> String? {
        guard kind == .assistant, !flat else { return nil }
        guard let row = rows.last(where: { row in
            guard row.item.isOwn else { return false }
            switch row.item.kind {
            case .message, .image, .file: return true
            default: return false
            }
        }) else { return nil }
        return shows(row, flat: false) ? nil : row.id
    }

    /// A bubble's sending clock is in its corner; a flat run's is here.
    static func hasMark(_ row: ChatRow, flat: Bool) -> Bool {
        switch row.delivery {
        case .none: false
        case .sending: flat
        case .failed, .seen: true
        }
    }

    var body: some View {
        if let theme {
            let quiet = theme.quiet(scheme)
            let showsEdited = flat && row.grouping.showsEdited
            let hasMark = Self.hasMark(row, flat: flat)
            HStack(spacing: 4) {
                if showsEdited {
                    Text(theme.copy.text(.edited))
                        .font(.caption)
                        .foregroundStyle(quiet)
                        .accessibilityHidden(true)
                }
                if showsEdited && hasMark { separator(quiet) }
                mark(theme)
            }
            .padding(.horizontal, theme.design.kit.space(.s1))
            // Polish P3: the clock gives way to the readers' faces with a
            // quick fade instead of a pop.
            .chatMotion(.quick, value: row.delivery)
            // `.contain` keeps the line's identifier on the line itself, so the
            // Seen faces inside keep their own (`delivery.seen`); without it
            // SwiftUI stamps this ID on each child.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("delivery.line.\(row.id)")
        }
    }

    private func separator(_ color: Color) -> some View {
        Text(verbatim: "·")
            .font(.caption)
            .foregroundStyle(color)
            .accessibilityHidden(true)
    }

    @ViewBuilder private func mark(_ theme: ChatTheme) -> some View {
        let muted = theme.color("muted", scheme)
        switch row.delivery {
        case .none:
            EmptyView()
        case .sending where !flat:
            EmptyView()
        case .sending:
            Image(theme.design.symbol("Clock"))
                .font(.caption)
                .foregroundStyle(muted)
                .accessibilityHidden(true)
        case .failed:
            Button {
                presenter?.showFailedSend(row)
            } label: {
                Label {
                    Text(theme.copy.text(.notSent))
                } icon: {
                    Image(theme.design.symbol("AlertCircle"))
                }
                .font(.footnote)
                .foregroundStyle(theme.color("danger", scheme))
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(AccessibilityID.sendFailed)
        case let .seen(readerCount):
            ReaderAvatarMarks(readers: readers, readerCount: readerCount, kind: kind, roomFace: roomFace,
                              members: members, scheme: scheme, theme: theme)
        }
    }

    /// The projection's readers; a row the core composed itself carries
    /// only the receipt IDs.
    private var readers: [ChatReader] {
        if !row.readers.isEmpty { return row.readers }
        return row.item.receiptUserIDs.filter { $0 != ownUserID }.map { ChatReader(userID: $0) }
    }
}

/// §9.1 Seen, as desktop's `MatrixSendState` draws it
/// (`src/matrix/send-state.tsx`): the readers' own faces under the message
/// their receipt names, the first three in receipt order, 16 pt and
/// overlapping by 6 pt, then "+N" for the rest. Tapping them lists every
/// reader's name (desktop's tooltip). The row's accessibility label already
/// says "Đã xem"/"Đã xem · N"; the button adds the names.
struct ReaderAvatarMarks: View {
    let readers: [ChatReader]
    let readerCount: Int
    let kind: RoomKind
    let roomFace: ChatFace?
    let members: [String: ChatInfoMember]
    let scheme: ColorScheme
    let theme: ChatTheme

    @State private var showsNames = false

    /// Desktop `SEEN_AVATARS`.
    static let shownFaces = 3
    static let faceSize: CGFloat = 16
    /// The line's height in the row (`ReservedSeenSlot` keeps it).
    static let lineHeight: CGFloat = 20
    static let overlap: CGFloat = 6
    /// The smallest hit region the accessibility audit accepts.
    static let minHit: CGFloat = 44
    /// Slop around the visible faces: 20 + 2 * 12 = 44 tall, and one face
    /// (16) + 2 * 14 = 44 wide; wider marks only get wider.
    static let hitSlop = EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)

    private struct ReaderFace: Identifiable {
        let id: String
        let face: ChatFace
    }

    private var readerFaces: [ReaderFace] {
        readers.map { ReaderFace(id: $0.userID,
                                 face: ChatFace.reader($0, kind: kind, roomFace: roomFace, members: members)) }
    }

    var body: some View {
        let faces = readerFaces
        let shown = Array(faces.prefix(Self.shownFaces))
        let extra = max(max(readerCount, faces.count) - shown.count, 0)
        let names = faces.map(\.face.name).joined(separator: ", ")
        Button {
            showsNames = true
        } label: {
            HStack(spacing: 4) {
                HStack(spacing: -Self.overlap) {
                    ForEach(shown) { entry in
                        // One frame for the placeholder and the loaded photo,
                        // so art arriving later never resizes the line.
                        ChatFaceView(face: entry.face, size: Self.faceSize)
                            .frame(width: Self.faceSize, height: Self.faceSize)
                    }
                }
                if extra > 0 {
                    Text(verbatim: "+\(extra)")
                        .font(.caption)
                        .foregroundStyle(theme.quiet(scheme))
                }
            }
            .frame(minHeight: Self.lineHeight)
            .padding(Self.hitSlop)
            .frame(minWidth: Self.minHit, minHeight: Self.minHit)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The faces' fixed-size initials are drawing, not text: assistive
        // tech gets a plain button (its label and the names are set below),
        // so the §2.10 Dynamic Type audit does not read them as type.
        .accessibilityRepresentation {
            Button(theme.copy.text(.seen)) { showsNames = true }
                .disabled(names.isEmpty)
        }
        // The faces draw at 16 pt; the button's frame (its hit and
        // accessibility region) is 44 pt (§2.10 audit, HIG). The negative
        // padding hands the slop back so the line keeps its 20 pt row and
        // the faces stay where they were; it reaches into the space around
        // the line, not into another control.
        .padding(Self.hitSlop.negated)
        .disabled(names.isEmpty)
        .popover(isPresented: $showsNames, arrowEdge: .top) {
            Text(verbatim: names)
                .font(.footnote)
                .foregroundStyle(theme.design.kit.color(.ink, scheme: scheme))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .presentationCompactAdaptation(.popover)
                .accessibilityIdentifier("delivery.seen.names")
        }
        .accessibilityLabel(kind == .assistant ? theme.copy.text(.seen)
                            : theme.copy.text(.seenBy, .number(Int64(max(readerCount, faces.count)))))
        .accessibilityValue(names)
        .accessibilityIdentifier("delivery.seen")
    }
}

private extension EdgeInsets {
    var negated: EdgeInsets { EdgeInsets(top: -top, leading: -leading, bottom: -bottom, trailing: -trailing) }
}

extension EnvironmentValues {
    /// R16 L4-C: the one row that keeps an empty Seen slot
    /// (`DeliveryLine.seenSlotRowID`), set by the transcript.
    @Entry var chatSeenSlotRowID: String? = nil
}
