import Foundation

// Team Space wave 1 (phone): the words of browse, join, create, members, edit,
// leave, archive and restore. Every key is the desktop's own
// (`apps/desktop/shared/matrix-team-space-copy.ts`), read from the design
// export first and, until it carries the key, from the generated pending
// tables (`TeamSpaceWave1PendingCopy`, `TeamSpaceWave3PendingCopy`).

extension TeamSpaceCopy {
    private static let w1 = "shared.matrix-team-space-copy.copy."

    // Browse (Mattermost `browse_channels`)
    var browseTitle: String { text(Self.w1 + "browseTitle") }
    var browseChannelsItem: String { text(Self.w1 + "browseChannelsItem") }
    var browseSearchLabel: String { text(Self.w1 + "browseSearchLabel") }
    var browseFilterPublic: String { text(Self.w1 + "browseFilterPublic") }
    var browseFilterArchived: String { text(Self.w1 + "browseFilterArchived") }
    var browseEmpty: String { text(Self.w1 + "browseEmpty") }
    var browseNone: String { text(Self.w1 + "browseNone") }
    var browseLoadFailed: String { text(Self.w1 + "browseLoadFailed") }
    var browseRoomsNotReady: String { text(Self.w1 + "browseRoomsNotReady") }
    var joinedBadge: String { text(Self.w1 + "joinedBadge") }
    var joinChannel: String { text(Self.w1 + "joinChannel") }
    var publicChannel: String { text(Self.w1 + "publicChannel") }
    var privateChannel: String { text(Self.w1 + "privateChannel") }
    var archivedTag: String { text(Self.w1 + "archivedTag") }

    // Create (Mattermost `create_or_edit_channel`)
    var channelPurposeLabel: String { text(Self.w1 + "channelPurposeLabel") }
    var channelPurposeOptional: String { text(Self.w1 + "channelPurposeOptional") }
    var channelPurposePlaceholder: String { text(Self.w1 + "channelPurposePlaceholder") }
    var channelPurposeTooLong: String { text(Self.w1 + "channelPurposeTooLong") }
    var channelVisibilityLabel: String { text(Self.w1 + "channelVisibilityLabel") }
    var visibilityPublic: String { text(Self.w1 + "visibilityPublic") }
    var visibilityPublicHint: String { text(Self.w1 + "visibilityPublicHint") }
    var visibilityPrivate: String { text(Self.w1 + "visibilityPrivate") }
    var visibilityPrivateHint: String { text(Self.w1 + "visibilityPrivateHint") }
    var channelPeopleSearch: String { text(Self.w1 + "channelPeopleSearch") }
    var addingPeople: String { text(Self.w1 + "addingPeople") }
    var channelAddsFailed: String { text(Self.w1 + "channelAddsFailed") }

    // A channel's menu and info (Mattermost `channel_info`)
    var channelMembersMenu: String { text(Self.w1 + "channelMembersMenu") }
    var addPeople: String { text(Self.w1 + "addPeople") }
    var editChannel: String { text(Self.w1 + "editChannel") }
    var archiveChannel: String { text(Self.w1 + "archiveChannel") }
    var restoreChannel: String { text(Self.w1 + "restoreChannel") }
    var archivedBanner: String { text(Self.w1 + "archivedBanner") }
    func leaveChannelTitle(_ name: String) -> String { text(Self.w1 + "leaveChannelTitle", name) }
    var leaveChannelPublic: String { text(Self.w1 + "leaveChannelPublic") }
    var leaveChannelPrivate: String { text(Self.w1 + "leaveChannelPrivate") }
    var leaveChannelConfirm: String { text(Self.w1 + "leaveChannelConfirm") }
    func archiveChannelTitle(_ name: String) -> String { text(Self.w1 + "archiveChannelTitle", name) }
    var archiveChannelBody: String { text(Self.w1 + "archiveChannelBody") }
    var archiveChannelConfirm: String { text(Self.w1 + "archiveChannelConfirm") }

    // Edit (Mattermost `edit_channel`)
    var detailsPublicLine: String { text(Self.w1 + "detailsPublicLine") }
    var detailsPrivateLine: String { text(Self.w1 + "detailsPrivateLine") }
    var detailsVisibilityFixed: String { text(Self.w1 + "detailsVisibilityFixed") }
    var saveChanges: String { text(Self.w1 + "saveChanges") }
    var savingChanges: String { text(Self.w1 + "savingChanges") }

    // Members (Mattermost `manage_channel_members`)
    var channelOwnerTag: String { text(Self.w1 + "channelOwnerTag") }
    var memberPending: String { text(Self.w1 + "memberPending") }
    var removeFromChannel: String { text(Self.w1 + "removeFromChannel") }
    var cancelChannelInvite: String { text(Self.w1 + "cancelChannelInvite") }
    var memberListHidden: String { text(Self.w1 + "memberListHidden") }
    var membersLoadFailed: String { text(Self.w1 + "membersLoadFailed") }
    var addPeopleTitle: String { text(Self.w1 + "addPeopleTitle") }
    var addPeopleSearch: String { text(Self.w1 + "addPeopleSearch") }
    var addPeopleEmpty: String { text(Self.w1 + "addPeopleEmpty") }
    var addPersonAction: String { text(Self.w1 + "addPersonAction") }
    func personInvited(_ name: String) -> String { text(Self.w1 + "personInvited", name) }
    func personRemoved(_ name: String) -> String { text(Self.w1 + "personRemoved", name) }
    var you: String { text(Self.w1 + "you") }

    // Email invitations (desktop invite sheet)
    func inviteEmailRow(_ email: String) -> String { text(Self.w1 + "inviteSheet.emailRow", email) }
    func inviteEmailInvited(_ email: String) -> String { text(Self.w1 + "inviteSheet.emailInvited", email) }
    var inviteEmailNotSent: String { text(Self.w1 + "inviteSheet.emailNotSent") }
}

// MARK: Review round 2

// PENDING-COPY, phone-proposed (Team Space wave 1, review round 2, 2026-12-01).
// The desktop copy table has no words yet for visibility conversion, group DM
// conversion, the directory invite and "setting up", so these are proposed here
// in the app's tone and await the design export (listed in
// docs/implementation/team-space-w1-iphone.md, "Review round 2"). `TeamSpaceCopy`
// reads the export first. "Setting up…" is the desktop's own
// `conversationSettingUp` value, copied verbatim. Templates use {0}.

enum TeamSpaceWave1Round2Copy {
    static let prefix = "ios.team-space-w1r2.copy."

    static let tables: [String: [String: String]] = [
        prefix + "settingUp": [
            "en": "Setting up…", "vi": "Đang thiết lập…", "ja": "準備中…", "zh": "正在设置…", "zh-Hant": "正在設定…",
        ],
        prefix + "settingUpChannel": [
            "en": "You're in. The channel shows in your list as soon as it's ready.",
            "vi": "Bạn đã vào. Kênh sẽ hiện trong danh sách ngay khi sẵn sàng.",
            "ja": "参加しました。準備ができ次第、リストに表示されます。",
            "zh": "你已加入。频道准备好后会出现在你的列表中。",
            "zh-Hant": "你已加入。頻道準備好後會出現在你的列表中。",
        ],
        prefix + "convertToPrivate": [
            "en": "Convert to private channel", "vi": "Chuyển thành kênh riêng tư",
            "ja": "プライベートチャンネルに変換", "zh": "转换为私有频道", "zh-Hant": "轉換為私人頻道",
        ],
        prefix + "convertToPrivateTitle": [
            "en": "Convert {0} to a private channel?", "vi": "Chuyển {0} thành kênh riêng tư?",
            "ja": "{0} をプライベートチャンネルに変換しますか？", "zh": "将 {0} 转换为私有频道？",
            "zh-Hant": "將 {0} 轉換為私人頻道？",
        ],
        prefix + "convertToPrivateBody": [
            "en": "Members and history stay. After this, people join only when someone adds them.",
            "vi": "Thành viên và lịch sử được giữ nguyên. Sau đó, chỉ ai được thêm vào mới tham gia được.",
            "ja": "メンバーと履歴はそのまま残ります。以降は追加された人だけが参加できます。",
            "zh": "成员和历史记录都会保留。之后只有被添加的人才能加入。",
            "zh-Hant": "成員和歷史記錄都會保留。之後只有被新增的人才能加入。",
        ],
        prefix + "convertToPrivateConfirm": [
            "en": "Convert", "vi": "Chuyển", "ja": "変換", "zh": "转换", "zh-Hant": "轉換",
        ],
        prefix + "convertToPublic": [
            "en": "Convert to public channel", "vi": "Chuyển thành kênh công khai",
            "ja": "パブリックチャンネルに変換", "zh": "转换为公开频道", "zh-Hant": "轉換為公開頻道",
        ],
        prefix + "convertToPublicTitle": [
            "en": "Make {0} public?", "vi": "Công khai {0}?", "ja": "{0} を公開しますか？",
            "zh": "公开 {0}？", "zh-Hant": "公開 {0}？",
        ],
        prefix + "convertToPublicBody": [
            "en": "Anyone in the company can then find and join it. People who join later can read earlier messages, including ones sent while it was private.",
            "vi": "Sau đó, mọi người trong công ty đều có thể tìm và tham gia. Người tham gia sau có thể đọc tin nhắn trước đó, kể cả tin gửi khi kênh còn riêng tư.",
            "ja": "会社の誰でも見つけて参加できるようになります。後から参加した人も、プライベートだった間のメッセージを含む過去のメッセージを読めます。",
            "zh": "之后公司里的任何人都能找到并加入。之后加入的人可以阅读之前的消息，包括频道私有期间发送的消息。",
            "zh-Hant": "之後公司裡的任何人都能找到並加入。之後加入的人可以閱讀之前的訊息，包括頻道私人期間傳送的訊息。",
        ],
        prefix + "convertToPublicConfirm": [
            "en": "Make public", "vi": "Công khai", "ja": "公開する", "zh": "公开", "zh-Hant": "公開",
        ],
        prefix + "groupConvertBody": [
            "en": "This group becomes a private channel. The person you add can read earlier messages and files.",
            "vi": "Nhóm này sẽ thành kênh riêng tư. Người bạn thêm có thể đọc tin nhắn và tệp trước đó.",
            "ja": "このグループはプライベートチャンネルになります。追加した人は過去のメッセージとファイルを読めます。",
            "zh": "这个群组会变成私有频道。你添加的人可以阅读之前的消息和文件。",
            "zh-Hant": "這個群組會變成私人頻道。你新增的人可以閱讀之前的訊息和檔案。",
        ],
        prefix + "groupConvertSubmit": [
            "en": "Convert and add", "vi": "Chuyển và thêm", "ja": "変換して追加", "zh": "转换并添加",
            "zh-Hant": "轉換並新增",
        ],
        prefix + "directoryPeople": [
            "en": "People", "vi": "Mọi người", "ja": "ユーザー", "zh": "用户", "zh-Hant": "使用者",
        ],
        prefix + "directoryInvite": [
            "en": "Invite", "vi": "Mời", "ja": "招待", "zh": "邀请", "zh-Hant": "邀請",
        ],
    ]
}

extension TeamSpaceCopy {
    private static let r2 = TeamSpaceWave1Round2Copy.prefix

    var settingUp: String { text(Self.r2 + "settingUp") }
    var settingUpChannel: String { text(Self.r2 + "settingUpChannel") }
    var convertToPrivate: String { text(Self.r2 + "convertToPrivate") }
    func convertToPrivateTitle(_ name: String) -> String { text(Self.r2 + "convertToPrivateTitle", name) }
    var convertToPrivateBody: String { text(Self.r2 + "convertToPrivateBody") }
    var convertToPrivateConfirm: String { text(Self.r2 + "convertToPrivateConfirm") }
    var convertToPublic: String { text(Self.r2 + "convertToPublic") }
    func convertToPublicTitle(_ name: String) -> String { text(Self.r2 + "convertToPublicTitle", name) }
    var convertToPublicBody: String { text(Self.r2 + "convertToPublicBody") }
    var convertToPublicConfirm: String { text(Self.r2 + "convertToPublicConfirm") }
    var groupConvertBody: String { text(Self.r2 + "groupConvertBody") }
    var groupConvertSubmit: String { text(Self.r2 + "groupConvertSubmit") }
    var directoryPeople: String { text(Self.r2 + "directoryPeople") }
    var directoryInvite: String { text(Self.r2 + "directoryInvite") }
}
