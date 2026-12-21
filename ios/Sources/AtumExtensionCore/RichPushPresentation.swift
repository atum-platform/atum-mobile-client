import Foundation

/// SDK-free projection of a fetched notification. Raw event JSON is never display input.
public struct RichPushItem: Sendable {
    public enum Kind: Sendable {
        case text(String), notice(String), emote(String)
        case image, video, audio, file, location, sticker, invite, undecryptable, unsupported
    }
    public let senderID: String
    public let senderName: String?
    public let roomName: String?
    public let isDirect: Bool
    public let kind: Kind

    public init(senderID: String, senderName: String?, roomName: String?, isDirect: Bool, kind: Kind) {
        self.senderID = senderID; self.senderName = senderName; self.roomName = roomName
        self.isDirect = isDirect; self.kind = kind
    }
}

public enum RichPushPresentation {
    public struct Copy: Sendable {
        public let generic: String
        public let unnamed, image, video, audio, file, sticker, invite: String?
        public init(generic: String, unnamed: String? = nil, image: String? = nil, video: String? = nil,
                    audio: String? = nil, file: String? = nil, sticker: String? = nil, invite: String? = nil) {
            self.generic = generic; self.unnamed = unnamed; self.image = image; self.video = video
            self.audio = audio; self.file = file; self.sticker = sticker; self.invite = invite
        }
    }
    /// How loudly an alert arrives. A cold invitation is someone asking, not
    /// a chat the person already chose: it lands quietly in Notification
    /// Center (`UNNotificationInterruptionLevel.passive`, no sound), while
    /// messages in accepted chats keep the normal sound and banner.
    public enum Interruption: Equatable, Sendable {
        case active
        case passive
    }

    public struct Content: Equatable, Sendable {
        public let title, subtitle, body: String
        /// The validated sender name (or the exported "unnamed" word) and,
        /// in a group, the validated room name: the communication intent's
        /// person and group names. Never push-supplied.
        public var senderName: String = ""
        public var roomName: String? = nil
        public var interruption: Interruption = .active

        public init(title: String, subtitle: String, body: String, senderName: String = "",
                    roomName: String? = nil, interruption: Interruption = .active) {
            self.title = title; self.subtitle = subtitle; self.body = body
            self.senderName = senderName; self.roomName = roomName
            self.interruption = interruption
        }
    }
    public enum Result: Equatable, Sendable {
        case generic, passiveGeneric, suppress, content(Content)
    }

    /// Maximum byte length accepted for `m.ignored_user_list` account data in
    /// the memory-constrained notification extension (256 KiB).
    public static let maxIgnoredUserListBytes = 256 * 1_024

    /// The interruption for an event kind: only an invitation is passive.
    public static func interruption(for kind: RichPushItem.Kind) -> Interruption {
        if case .invite = kind { return .passive }
        return .active
    }

    /// `ignoredUserIDs` is the account's `m.ignored_user_list` as the local
    /// store holds it. A blocked person's invitation (or any event from them
    /// that still reached the extension) is dropped like a filtered event.
    /// When `allowsRichContent` is false (e.g. Team Space authority denial),
    /// an invitation stays `.passiveGeneric` (`.passive`, no sound) rather
    /// than falling back to a loud generic alert.
    ///
    /// `botControls` are a verified catalog bot's own push controls for this
    /// event (`BotAPIPushControls.verified`). They apply only when their
    /// sender is the item's: `silent` makes the alert passive and soundless,
    /// and `preview` replaces the body of an alert that would show content.
    /// A suppressed alert stays suppressed and a generic one never gains text.
    public static func map(_ item: RichPushItem, ownUserID: String, copy: Copy,
                           ignoredUserIDs: Set<String> = [],
                           allowsRichContent: Bool = true,
                           botControls: BotAPIPushControls? = nil) -> Result {
        let result = mapEvent(item, ownUserID: ownUserID, copy: copy, ignoredUserIDs: ignoredUserIDs,
                              allowsRichContent: allowsRichContent)
        guard let controls = botControls, controls.senderID == item.senderID else { return result }
        switch result {
        case .suppress, .passiveGeneric:
            return result
        case .generic:
            return controls.silent ? .passiveGeneric : .generic
        case let .content(content):
            let body = allowsRichContent ? controls.preview ?? content.body : content.body
            return .content(Content(title: content.title, subtitle: content.subtitle, body: body,
                                    senderName: content.senderName, roomName: content.roomName,
                                    interruption: controls.silent ? .passive : content.interruption))
        }
    }

    private static func mapEvent(_ item: RichPushItem, ownUserID: String, copy: Copy,
                                 ignoredUserIDs: Set<String>, allowsRichContent: Bool) -> Result {
        guard item.senderID != ownUserID else { return .suppress }
        guard !ignoredUserIDs.contains(item.senderID) else { return .suppress }
        let interruption = interruption(for: item.kind)
        let genericFallback: Result = interruption == .passive ? .passiveGeneric : .generic
        guard allowsRichContent else { return genericFallback }
        switch item.kind {
        case .undecryptable, .unsupported: return .generic
        default: break
        }
        guard let sender = displayName(item.senderName, userID: item.senderID) ?? copy.unnamed else { return genericFallback }
        let body: String
        switch item.kind {
        case let .text(text), let .notice(text): body = text
        // Matrix emotes are already the action: /me waves -> "Name waves".
        case let .emote(action):
            guard !action.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .generic }
            body = sender + " " + action
        case .image: body = copy.image ?? copy.generic
        case .video: body = copy.video ?? copy.generic
        case .audio: body = copy.audio ?? copy.generic
        case .file: body = copy.file ?? copy.generic
        case .sticker: body = copy.sticker ?? copy.generic
        case .invite: body = copy.invite ?? copy.generic
        case .location:
            // PENDING-COPY: no exported location notification phrase.
            body = copy.generic
        case .undecryptable, .unsupported: return .generic
        }
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return genericFallback }
        if item.isDirect {
            return .content(Content(title: sender, subtitle: "", body: body, senderName: sender,
                                    interruption: interruption))
        }
        guard let room = displayName(item.roomName, userID: item.senderID) else {
            // An unnamed or sanitized-name group invite still delivers quietly
            // using the safe sender layout, never falling back to a loud push.
            if case .invite = item.kind {
                return .content(Content(title: sender, subtitle: "", body: body, senderName: sender,
                                        interruption: .passive))
            }
            return .generic
        }
        // Element X's group layout: room title, sender subtitle, message body.
        return .content(Content(title: room, subtitle: sender, body: body, senderName: sender, roomName: room,
                                interruption: interruption))
    }

    /// The user IDs in `m.ignored_user_list` account data. Accepts the event
    /// content (`{"ignored_users": {…}}`, what the SDK's `accountData` read
    /// returns) or a whole event (`{"type": …, "content": {…}}`). Anything
    /// unreadable or oversized is an empty list: the server already withholds
    /// ignored users' invitations, so this is a second, local line only.
    public static func ignoredUserIDs(accountDataJSON json: String?) -> Set<String> {
        guard let json, json.utf8.count <= maxIgnoredUserListBytes,
              let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let content = (object["content"] as? [String: Any]) ?? object
        guard let users = content["ignored_users"] as? [String: Any] else { return [] }
        return Set(users.keys.filter { $0.hasPrefix("@") && $0.contains(":") })
    }

    private static func displayName(_ raw: String?, userID: String) -> String? {
        guard let name = MatrixPersonName.name(raw, userID: userID),
              name != MatrixPersonName.localpart(userID),
              name != userID.split(separator: ":", maxSplits: 1).last.map(String.init),
              name.range(of: #"^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+(?:[:][0-9]+)?$"#, options: .regularExpression) == nil,
              !name.contains("@"), !name.hasPrefix("!"), !name.hasPrefix("#"),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return name
    }
}

/// A catalog bot's push controls for one fetched event (`io.atum.bot_api.rich`
/// `notify` and `push_preview`, bot API 1.2). Built only from the SDK's raw
/// event (never the push payload), only in a room the app recorded as that
/// bot's chat, only when the room is known to be unencrypted, and only after
/// the full `BotAPIMessage.parse` authority checks: the raw event's sender is
/// the expected catalog bot, an edit is read from `m.new_content` alone, and
/// the rich block binds to the v1 block.
public struct BotAPIPushControls: Equatable, Sendable {
    /// Bounds the raw event the extension parses (Matrix's event size limit).
    public static let maximumEventBytes = 65_536

    public let senderID: String
    public let silent: Bool
    public let preview: String?

    public init(senderID: String, silent: Bool, preview: String?) {
        self.senderID = senderID
        self.silent = silent
        self.preview = preview
    }

    /// Nil unless every check passes and the block asks for something.
    /// `roomIsEncrypted` must be a known `false`; an unknown state is refused.
    public static func verified(eventJSON: String, sender: String, expectedCatalogBotUserID: String?,
                                roomIsEncrypted: Bool?) -> BotAPIPushControls? {
        guard let expected = expectedCatalogBotUserID, !expected.isEmpty, sender == expected,
              roomIsEncrypted == false, eventJSON.utf8.count <= maximumEventBytes,
              let message = BotAPIMessage.parse(
                  latestJSON: eventJSON,
                  authorization: .init(expectedCatalogBotUserID: expected, itemSender: sender,
                                       roomIsEncrypted: false)),
              let rich = message.rich else { return nil }
        let silent = rich.notify == .silent
        guard silent || rich.pushPreview != nil else { return nil }
        return BotAPIPushControls(senderID: sender, silent: silent, preview: rich.pushPreview)
    }
}
