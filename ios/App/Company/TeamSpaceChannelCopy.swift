import AtumChat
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

    static let tables: [String: [String: String]] = AtumCopyTable.load(
        named: "TeamSpaceWave1Round2Copy", bundle: AtumCopyTable.resourceBundle
    ).entries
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
