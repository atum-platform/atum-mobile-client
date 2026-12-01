import Foundation

// What the phone's board offers a viewer, decided from the card the platform
// sent and the viewer's own member. Every rule mirrors the platform so the
// phone never offers a change it knows will be refused (atum-platform
// `0324_company_master_board.sql` `company_board_command`, desktop
// `company-board.tsx` `move` and `matrix-company-board-ownership.ts`). The
// platform still decides: a refused command is shown as refused.

/// What the platform has said the phone's board may show beyond the 1.1 card.
///
/// `attachmentMetadata`: file names and sizes on a card. OFF until the platform
/// advertises an audience-safe attachment projection (review round 2, P1-3: a
/// company-wide card can carry a channel file's metadata to members outside that
/// channel). No wire field carries it yet; the capability answer that adds it
/// sets this, and nothing else changes on the phone.
public struct CompanyBoardFeatures: Equatable, Sendable {
    public let attachmentMetadata: Bool

    public init(attachmentMetadata: Bool = false) {
        self.attachmentMetadata = attachmentMetadata
    }

    /// What the phone shows today.
    public static let current = CompanyBoardFeatures()
}

/// The viewer of a board: their member ref in the company and whether they
/// manage it (owner or admin). `manages == nil` is not known yet: the phone then
/// offers only what the card itself grants (review round 2), never manager-only
/// choices.
public struct CompanyBoardViewer: Equatable, Sendable {
    public let memberRef: String?
    public let manages: Bool?

    public init(memberRef: String?, manages: Bool?) {
        self.memberRef = memberRef
        self.manages = manages
    }
}

public enum CompanyBoardPolicy {
    /// The platform's owner cap (`MATRIX_COMPANY_BOARD_LIMITS.owners`).
    public static let maximumOwners = 20

    /// The statuses the status control offers for `card`, in board order,
    /// without the one it has. Empty means the control is not drawn.
    ///
    /// - A Suggested card is only accepted, into To do, In progress or Blocked,
    ///   and only when the platform says this viewer may (`canAccept`).
    /// - Otherwise a card moves between the four accepted columns when the
    ///   viewer may edit it. Done is offered only to the card's owners and to
    ///   owners/admins of the company (SQL: completion is the assignee's or an
    ///   owner/admin's decision).
    /// - Moving a card back to Suggested is not offered: only a Chief of Staff
    ///   card may go back there, and the phone leaves that to the desktop.
    public static func statusChoices(for card: CompanyBoardCard, viewer: CompanyBoardViewer) -> [CompanyBoardStatus] {
        guard !card.archived else { return [] }
        if card.status == .suggested {
            return card.canAccept ? [.toDo, .inProgress, .blocked] : []
        }
        guard card.canEdit else { return [] }
        // Confirmed authority only (review round 2): an unknown role is not an
        // owner/admin, so Done waits for the member snapshot unless the viewer
        // is one of the card's owners (its assignees), which the card itself says.
        let mayComplete = viewer.manages == true
            || (viewer.memberRef.map(card.owners.contains) ?? false)
        return CompanyBoardStatus.allCases.filter { status in
            status != .suggested && status != card.status && (status != .done || mayComplete)
        }
    }

    /// The change that moves `card` to `status`: accepting a Suggested card, else a status patch.
    public static func change(moving card: CompanyBoardCard, to status: CompanyBoardStatus) -> CompanyBoardCommand.Change {
        card.status == .suggested ? .accept(status) : .status(status)
    }

    /// "Assign to me" is offered when the viewer may edit the card, is not
    /// already an owner, and the platform would take the change: owners and
    /// admins may add themselves while there is room; a member may claim only
    /// a card nobody owns (a member's patch may name no other owner).
    public static func canAssignSelf(_ card: CompanyBoardCard, viewer: CompanyBoardViewer) -> Bool {
        guard let me = viewer.memberRef, card.canEdit, !card.archived, !card.owners.contains(me),
              card.owners.count < maximumOwners else { return false }
        // Joining other owners is the confirmed owner/admin override; an unknown role
        // may only claim a card nobody owns, as any member may.
        return viewer.manages == true || card.owners.isEmpty
    }

    /// The card's attachments the phone may show: none until the platform
    /// advertises that it projects attachment metadata only to each file's own
    /// audience (`CompanyBoardFeatures.attachmentMetadata`).
    public static func visibleAttachments(_ card: CompanyBoardCard,
                                          features: CompanyBoardFeatures) -> [CompanyBoardAttachment] {
        features.attachmentMetadata ? (card.attachments ?? []) : []
    }

    /// The whole ownership change for "Assign to me": the viewer joins the
    /// owners, the primary owner stays (or becomes the viewer when there was
    /// none), and the participants are sent back exactly as they were.
    public static func assigningSelf(_ card: CompanyBoardCard, viewer: CompanyBoardViewer) -> CompanyBoardCommand.Change? {
        guard canAssignSelf(card, viewer: viewer), let me = viewer.memberRef else { return nil }
        let owners = card.owners + [me]
        return .owners(owners: owners, primaryOwner: card.primaryOwner ?? owners.first,
                       participants: card.participants)
    }

    /// The board's columns, each with its cards in the platform's order.
    /// Suggested shows only while it has cards (it is the Chief of Staff's inbox).
    public static func columns(_ cards: [CompanyBoardCard]) -> [(status: CompanyBoardStatus, cards: [CompanyBoardCard])] {
        CompanyBoardStatus.allCases.compactMap { status in
            let column = cards.filter { $0.status == status }
            if status == .suggested && column.isEmpty { return nil }
            return (status, column)
        }
    }

    /// A date is due through its whole day in its zone; an instant at that moment.
    /// A Done card is never overdue.
    public static func isOverdue(_ card: CompanyBoardCard, now: Date) -> Bool {
        guard card.status != .done, let due = card.due else { return false }
        switch due {
        case let .date(day, zone):
            guard let end = CompanyBoardTime.day(day, timeZone: zone) else { return false }
            return end < now
        case let .instant(at, _):
            return at < now
        }
    }
}
