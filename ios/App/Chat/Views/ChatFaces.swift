import AtumChat
import SwiftUI

/// One squircle face in the chat (§9.1): the room's agent or bot, a group
/// member, or a reader in a Seen row. `matrixAvatarURI` is the Matrix media
/// URI; `avatar` is the product identity Home shows for the room (the
/// eclipse, the agent's photo, the catalog app's avatar).
struct ChatFace: Equatable {
    var name: String
    var kind: AtumAvatarKind
    var matrixAvatarURI: String?
    var avatar: LiveProductAvatar?
    var sha256: String?
    var candidates: [LiveProductRemoteArt]
    /// The sender's or reader's Matrix user ID; nil for the room's own face.
    /// A row's face can change kind (a sender first drawn from the event,
    /// then as a member once the member list loads) and photo URI; this
    /// keeps it the same person, so its photo is not dropped in between.
    var userID: String? = nil
    /// The room's own face: its Matrix room ID, so the title changing from
    /// the store's to the room info's is still the same face.
    var roomID: String? = nil

    /// Desktop MatrixPersonAvatar uses an identified agent's roster photo
    /// before its Matrix member photo. Other members use their Matrix photo.
    var prefersRosterPhoto: Bool {
        guard kind == .assistant || kind == .atum else { return false }
        if case .photo = avatar { return true }
        return false
    }

    static func room(_ avatar: LiveProductAvatar?, matrixURI: String?, sha256: String?,
                     candidates: [LiveProductRemoteArt], name: String,
                     kind: AtumAvatarKind, roomID: String? = nil) -> ChatFace {
        ChatFace(name: name, kind: kind, matrixAvatarURI: matrixURI, avatar: avatar,
                 sha256: sha256, candidates: candidates, roomID: roomID)
    }

    /// An incoming sender's face: in a 1:1 chat the room's agent or app keeps
    /// the room's own photo; a person, and every member of a group (an app
    /// or an assistant included), uses their Matrix profile avatar, an app's
    /// in a squircle (`AvatarKind.member`).
    static func incoming(_ item: ChatItem, kind: RoomKind, roomTitle: String,
                         roomFace: ChatFace?, members: [String: ChatInfoMember]) -> ChatFace {
        if let member = members[item.sender] {
            return memberFace(member, kind: kind, roomFace: roomFace)
        }
        let userID = item.sender.isEmpty ? nil : item.sender
        if let roomFace, kind.senderWearsRoomFace {
            let name = item.senderName?.isEmpty == false ? item.senderName! : roomTitle
            return ChatFace(name: name, kind: roomFace.kind,
                            matrixAvatarURI: item.senderAvatarURI ?? roomFace.matrixAvatarURI,
                            avatar: roomFace.avatar, sha256: roomFace.sha256,
                            candidates: roomFace.candidates, userID: userID)
        }
        let name = item.senderName?.isEmpty == false ? item.senderName! : roomTitle
        return ChatFace(name: name, kind: kind == .assistant ? .assistant : .person,
                        matrixAvatarURI: item.senderAvatarURI, avatar: nil, sha256: nil,
                        candidates: [], userID: userID)
    }

    /// A typer's face in the typing footer (desktop `TypingParticipantAvatar`):
    /// the member's own face once the member list has them, else the live
    /// SDK avatar with the display-safe name. An unnamed typer keeps the
    /// placeholder initial; its Matrix ID is only the face's identity.
    static func typing(_ participant: TypingParticipant, kind: RoomKind, roomTitle: String,
                       roomFace: ChatFace?, members: [String: ChatInfoMember]) -> ChatFace {
        if let member = members[participant.id] {
            var face = memberFace(member, kind: kind, roomFace: roomFace)
            if face.name.isEmpty { face.name = participant.name ?? "" }
            if face.matrixAvatarURI == nil { face.matrixAvatarURI = participant.avatarURI }
            return face
        }
        if let roomFace, kind.senderWearsRoomFace {
            return ChatFace(name: participant.name ?? roomTitle, kind: roomFace.kind,
                            matrixAvatarURI: participant.avatarURI ?? roomFace.matrixAvatarURI,
                            avatar: roomFace.avatar, sha256: roomFace.sha256,
                            candidates: roomFace.candidates, userID: participant.id)
        }
        return ChatFace(name: participant.name ?? "",
                        kind: participant.isAgent ? .assistant : .person,
                        matrixAvatarURI: participant.avatarURI, avatar: nil, sha256: nil,
                        candidates: [], userID: participant.id)
    }

    /// TOUCH2 (spec H1): the face in the message menu's header, Element X's
    /// sender avatar. Anyone else's message uses `incoming`. My own uses my
    /// member photo, or else the profile the event carries, and never the
    /// room's face, which in a 1:1 chat belongs to the other side. `ownName`
    /// is the monogram's fallback when neither has a name.
    static func menuSender(_ item: ChatItem, kind: RoomKind, roomTitle: String, roomFace: ChatFace?,
                           members: [String: ChatInfoMember], ownName: String) -> ChatFace {
        guard item.isOwn else {
            return incoming(item, kind: kind, roomTitle: roomTitle, roomFace: roomFace, members: members)
        }
        let member = members[item.sender]
        let name = [member?.name, item.senderName].compactMap { $0 }.first { !$0.isEmpty } ?? ownName
        return ChatFace(name: name, kind: .person,
                        matrixAvatarURI: member?.matrixAvatarURI ?? item.senderAvatarURI,
                        avatar: nil, sha256: nil, candidates: [],
                        userID: item.sender.isEmpty ? nil : item.sender)
    }

    /// A reader in a Seen row, as desktop's `MatrixSendState` draws one: the
    /// member's own photo when the member list has them; in a 1:1 chat (my
    /// assistant's, an app's, a person's) the room's face, which is the
    /// reader's (desktop: the agent's roster photo); otherwise the profile
    /// the reader's own messages carry (`ChatReader`: a Team Space channel
    /// or a member list still loading). The monogram is the last resort, of
    /// the display name, never of the raw Matrix ID.
    ///
    /// Before 2026-11-11 an unknown reader always fell back to a monogram of
    /// its Matrix ID: the phone loads no member list for assistant, app and
    /// Team Space chats, so the agent's Seen face was "@" or a bare letter.
    static func reader(_ reader: ChatReader, kind: RoomKind, roomFace: ChatFace?,
                       members: [String: ChatInfoMember]) -> ChatFace {
        if let member = members[reader.userID] {
            return memberFace(member, kind: kind, roomFace: roomFace)
        }
        if kind.senderWearsRoomFace, let roomFace {
            return ChatFace(name: reader.name ?? roomFace.name, kind: roomFace.kind,
                            matrixAvatarURI: reader.avatarURI ?? roomFace.matrixAvatarURI,
                            avatar: roomFace.avatar, sha256: roomFace.sha256,
                            candidates: roomFace.candidates, userID: reader.userID)
        }
        return ChatFace(name: readerName(reader), kind: .person, matrixAvatarURI: reader.avatarURI,
                        avatar: nil, sha256: nil, candidates: [], userID: reader.userID)
    }

    /// The reader's name for the tap list and the monogram: the member's,
    /// the profile's, else the Matrix ID's localpart.
    static func readerName(_ reader: ChatReader, members: [String: ChatInfoMember] = [:]) -> String {
        if let name = members[reader.userID]?.name, !name.isEmpty { return name }
        if let name = reader.name, !name.isEmpty { return name }
        return MatrixPersonName.localpart(reader.userID)
    }

    /// A known member's face. Before 2026-11-05 an agent or app member always
    /// borrowed the room's face, so in a group it wore the group's photo.
    private static func memberFace(_ member: ChatInfoMember, kind: RoomKind,
                                   roomFace: ChatFace?) -> ChatFace {
        if member.isAssistant || member.isApp, kind.senderWearsRoomFace, let roomFace {
            return ChatFace(name: member.name.isEmpty ? roomFace.name : member.name,
                            kind: roomFace.kind, matrixAvatarURI: member.matrixAvatarURI,
                            avatar: roomFace.avatar, sha256: roomFace.sha256,
                            candidates: roomFace.candidates, userID: member.userID)
        }
        return ChatFace(name: member.name,
                        kind: .member(isApp: member.isApp, isAssistant: member.isAssistant),
                        matrixAvatarURI: member.matrixAvatarURI, avatar: nil, sha256: nil,
                        candidates: [], userID: member.userID)
    }
}

/// The shared squircle renderer for rows, the typing bubble and Seen marks.
/// It never starts a network read for a raw `mxc` URI: the app's Matrix client
/// owns that (and its cache), as on Home and in the info sheet.
/// `AtumSourcedAvatar` draws a photo Home already decoded on the first frame
/// and keeps it while the same face's source changes. The task key is the
/// source and the Matrix user ID: name-only profile updates never blank or
/// reload the photo.
struct ChatFaceView: View {
    let face: ChatFace
    let size: CGFloat

    @Environment(\.chatRowEnvironment.loadMatrixThumbnail) private var loadMatrixThumbnail

    var body: some View {
        AtumSourcedAvatar(kind: face.kind, name: face.name, mark: face.avatar?.agentMark, size: size,
                          source: face.source, identity: face.identity,
                          loadMatrixThumbnail: loadMatrixThumbnail?.load)
    }
}

extension ChatFace {
    @MainActor var source: AtumAvatarSource {
        AtumAvatarSource(matrixURI: matrixAvatarURI, avatar: avatar, sha256: sha256,
                         declared: candidates, prefersRemote: prefersRosterPhoto)
    }

    /// Who the face is, for `AtumSourcedAvatar`: a sender's or reader's
    /// Matrix user ID, whatever kind or photo URI the face has meanwhile
    /// (a `.person` from the event becoming a `.member` from the member
    /// list). The room's own face is its room ID; without either, its kind
    /// and name stand in.
    var identity: String {
        if let userID { return "user|\(userID)" }
        if let roomID { return "room|\(roomID)" }
        return "face|\(kind)|\(name)"
    }
}
