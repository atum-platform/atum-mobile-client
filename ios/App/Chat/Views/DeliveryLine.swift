import AtumChat
import AtumNativeAPI
import SwiftUI

/// Delivery mark line beneath a bubble (failed send mark or reader avatars;
/// flat runs also show "edited" and the sending clock here).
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

    static func shows(_ row: ChatRow, flat: Bool) -> Bool {
        hasMark(row, flat: flat) || (flat && row.grouping.showsEdited)
    }

    /// Reserves the Seen line height under the latest assistant message so a
    /// late read receipt lands in place with zero height shift (`ChatOpenBlipUITests`).
    struct ReservedSeenSlot: View {
        var body: some View {
            Color.clear
                .frame(height: ReaderAvatarMarks.lineHeight)
                .accessibilityHidden(true)
        }
    }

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
            HStack(spacing: theme.design.kit.space(.s1)) {
                if showsEdited {
                    Text(theme.copy.text(.edited))
                        .font(.caption)
                        .foregroundStyle(quiet)
                        .accessibilityHidden(true)
                }
                if showsEdited && hasMark {
                    Text(verbatim: "·")
                        .font(.caption)
                        .foregroundStyle(quiet)
                        .accessibilityHidden(true)
                }
                mark(theme)
            }
            .padding(.horizontal, theme.design.kit.space(.s1))
            .chatMotion(.quick, value: row.delivery)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("delivery.line.\(row.id)")
        }
    }

    @ViewBuilder private func mark(_ theme: ChatTheme) -> some View {
        switch row.delivery {
        case .none:
            EmptyView()
        case .sending where !flat:
            EmptyView()
        case .sending:
            Image(theme.design.symbol("Clock"))
                .font(.caption)
                .foregroundStyle(theme.color("muted", scheme))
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

    private var readers: [ChatReader] {
        if !row.readers.isEmpty { return row.readers }
        return row.item.receiptUserIDs.filter { $0 != ownUserID }.map { ChatReader(userID: $0) }
    }
}

/// Overlapping reader faces under the message their receipt names, with tap popover for full names.
struct ReaderAvatarMarks: View {
    let readers: [ChatReader]
    let readerCount: Int
    let kind: RoomKind
    let roomFace: ChatFace?
    let members: [String: ChatInfoMember]
    let scheme: ColorScheme
    let theme: ChatTheme

    @State private var showsNames = false

    static let shownFaces = 3
    static let faceSize: CGFloat = 16
    static let lineHeight: CGFloat = 20
    static let overlap: CGFloat = 6
    static let minHit: CGFloat = 44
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
            HStack(spacing: theme.design.kit.space(.s1)) {
                HStack(spacing: -Self.overlap) {
                    ForEach(shown) { entry in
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
        .accessibilityRepresentation {
            Button(theme.copy.text(.seen)) { showsNames = true }
                .disabled(names.isEmpty)
        }
        .padding(Self.hitSlop.negated)
        .disabled(names.isEmpty)
        .popover(isPresented: $showsNames, arrowEdge: .top) {
            Text(verbatim: names)
                .font(.footnote)
                .foregroundStyle(theme.design.kit.color(.ink, scheme: scheme))
                .padding(.horizontal, theme.design.kit.space(.s3))
                .padding(.vertical, theme.design.kit.space(.s2))
                .presentationCompactAdaptation(.popover)
                .accessibilityIdentifier("delivery.seen.names")
        }
        .accessibilityLabel(kind == .assistant ? theme.copy.text(.seen)
                            : theme.copy.text(.seenBy, .number(Int64(max(readerCount, faces.count)))))
        .accessibilityValue(names)
        .accessibilityIdentifier("delivery.seen")
    }
}

/// The quiet "Answered on {Mac}" line under a final answer one of the owner's
/// own Macs gave (`ServedOnMac`). It needs this account's name for that Mac:
/// with none (another chat, an unknown Mac, a list not read yet or a switched
/// account) it draws nothing, and it never shows an ID.
struct ServedOnMacLine: View {
    let served: ServedOnMac
    let rowID: String

    @Environment(\.chatTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.chatOwnMacNames) private var macNames

    var body: some View {
        if let theme, let name = served.name(in: macNames) {
            HStack(spacing: theme.design.kit.space(.s1)) {
                Image(theme.design.symbol(AtumGlyph.laptop.rawValue))
                    .accessibilityHidden(true)
                Text(verbatim: MultiMacText.text(theme.design, .servedOnMac, macName: name))
                    .lineLimit(2)
            }
            .font(.caption)
            .foregroundStyle(theme.quiet(scheme))
            .padding(.horizontal, theme.design.kit.space(.s1))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(MultiMacText.text(theme.design, .servedOnMacA11y, macName: name))
            .accessibilityIdentifier("served.line.\(rowID)")
        }
    }
}

/// Reads this account's Mac names once an answer on screen needs one. A leaf,
/// so a new row never redraws the chat for it.
struct ServedMacNames: View {
    let chat: ConversationStore
    let macs: WorkRelayPriorityStore

    /// The newest answering Mac still without a name.
    private var unnamed: String? {
        let names = macs.macNames
        return chat.snapshot.rows.last { row in
            row.item.visibleServedOnMac.map { $0.name(in: names) == nil } ?? false
        }?.item.visibleServedOnMac?.deviceServiceID
    }

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .task(id: unnamed) {
                if let unnamed { await macs.loadMacNames(including: unnamed) }
            }
    }
}

/// `MultiMacCopy` in the app's language: the pinned export's value once it
/// carries the key, else the locked table.
@MainActor
enum MultiMacText {
    static func text(_ design: LiveDesign, _ key: MultiMacCopy.Key,
                     macName: String? = nil, rank: Int? = nil) -> String {
        if design.copy.contains(key.rawValue) {
            return MultiMacCopy.fill(design.text(key.rawValue), macName: macName, rank: rank)
        }
        return MultiMacCopy.text(key, locale: design.locale, macName: macName, rank: rank)
    }
}

private extension EdgeInsets {
    var negated: EdgeInsets { EdgeInsets(top: -top, leading: -leading, bottom: -bottom, trailing: -trailing) }
}

extension EnvironmentValues {
    @Entry var chatSeenSlotRowID: String? = nil
    /// The owner's own Macs by device ID, installed by `ChatScreen` in the
    /// owner's private assistant chat only.
    @Entry var chatOwnMacNames: [String: String] = [:]
}
