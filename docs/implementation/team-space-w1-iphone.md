# Team Space wave 1: iPhone (stream B-phone), 1 December 2026

Owner authorization (2026-12-01): Team Space reaches Mattermost parity ("follow
Mattermost extremely closely... All features, all behaviors need to be
parity"); wave 1 approved. Owner update the same day: Team Space looks like
Slack, so its avatars use the app's existing squircle (personal chats keep
circles). Behaviour follows Mattermost mobile; layout follows Slack where they
differ.

The brief asked for `docs/session-logs/`. That path is git-ignored in this
public repo (`.gitignore` "Public source hygiene"), so this record lives here
with the other implementation records.

Branch `feat/team-space-w1-iphone` from `origin/main` (`cf8f948`). Local commits
only; nothing pushed.

## What was built

| Scope item | State | Where |
|---|---|---|
| 1. Private-channel admission: browse public, join, leave, create public/private, add/invite a person; an outsider never sees a private name or history | Built, unit-tested; UI type-checked, not yet run on a simulator | `TeamSpaceBrowseChannelsView`, `TeamSpaceCreateChannelView`, `TeamSpaceChannelAdmissionSection` (Leave), `TeamSpaceChannelStore.join/leave/create/add` |
| 2. Channel membership: the actual members list, remove (permitted roles), a removed device loses access on reconnect | Built, unit-tested | `TeamSpaceChannelMembersView`, `TeamSpaceAddChannelPeopleView`, `CompanyRoomDirectory.replaceAdmitted`, `CompanyWorkspaceModel.applyAdmittedDirectory` |
| 3. Phone invitations: existing account, email, share link, expired/revoked link, double acceptance | Email invite added; the other four already worked on the phone (`CompanyInviteJoin`: expired, revoked, used up, already a member and replay) | `CompanyInviteSheet` email row, `TeamSpaceChannelStore.inviteByEmail` |
| 4. Reply opens the thread (Mattermost CRT): the parent stays in the channel, replies grouped, the thread list catches up, mentions auto-follow | Built, unit-tested | `MessageMenuRules` `replyThread`, `RoomThreadsMatrix.companyThreadRoots` paging, `CompanyThreads.automaticFollowsToKeep` |
| 5. Channel settings: rename, purpose, header, archive (read-only) and restore | Built, unit-tested | `TeamSpaceChannelSettingsView`, Archive/Restore in `TeamSpaceChannelAdmissionSection` |
| Owner update: squircle avatars in Team Space | Built, unit-tested | `AvatarShapePolicy.frame(for:surface:)`, `\.atumAvatarSurface` |

Nothing here is live. Every row is "built, not live" until the coordinator
builds it on the mini, the platform contract is proven against a test tenant
and a release ships.

### Screens (Mattermost mobile reference → phone)

- **Browse channels** (`app/screens/browse_channels`): search, Public / Archived
  filter, "Joined" badge, purpose and member count; a tap joins and lands in the
  channel; "+" creates. Entry: Workplace "Channels" header "+" → Browse channels.
- **Create channel** (`app/screens/create_or_edit_channel`): name, purpose,
  header, Public or Private (chosen once), and for a private channel the first
  people. Entry: "+" → Create channel, or "+" in Browse.
- **Channel info** (`app/screens/channel_info`): visibility line and archived
  banner, Members (count), Add people, Edit channel, then Restore / Leave /
  Archive with confirmations. Mattermost mobile keeps Leave and Archive in
  Channel info, so the header "…" menu only adds Members, Add people and Edit.
- **Members** (`app/screens/manage_channel_members`): active members and pending
  invitations, "You" and owner tags, Remove (or Cancel invitation) through a row
  menu, a swipe action and a confirmation; "+" adds people. A member who may not
  read the list sees the count and the platform's line.
- **Add people** (`app/screens/channel_add_members`): searchable company roster,
  one Add per row.
- **Edit channel** (`app/screens/edit_channel`): name, purpose, header, and the
  fixed visibility line; Save sends only the changed fields.
- **Channel list**: private channels show a lock instead of "#".
- **Invite sheet**: a complete address shows "Invite {email}" when the install
  creates email invitations; the answer is the same whether or not the address
  has an account.

## Server routes (one client module)

All calls go through `CompanyChannelAdmissionAPI`
(`ios/Sources/AtumNativeAPI/CompanyChannelAdmissionPolicy.swift`). Its
production implementation is `NativeDomainClient+ChannelAdmission.swift`, which
uses the same modern Shell routes and `Atum-Company-Wire` values as the desktop
(`apps/desktop/electron/matrix/company-team-space.ts` `teamSpaceRoute`):

| Route | Wire | Use |
|---|---|---|
| `GET /companies/{id}/channels` | 1.4 | admitted directory (the only channels shown while admission is on) |
| `GET /companies/{id}/channels/{channelId}` | 1.4 | fresh generations before every command |
| `GET /companies/{id}/channels/browse` | 1.6 | joinable public browse |
| `GET /companies/{id}/channels/{channelId}/members` | 1.4 | channel members |
| `POST /companies/{id}/channels` | 1.4 (+ `Atum-Company-Channel-Command: 1.1` with people) | create |
| `POST /companies/{id}/channels/{channelId}/{join,leave,invite,accept,decline,cancel,remove,update-metadata,archive,restore}` | 1.4 | commands |
| `POST /companies/{id}/channels/{channelId}/members` | 1.4 + profile 1.1 | direct add |
| `POST /companies/{id}/email-invitations` | 1.9 | email invitation |

The existing routes kept as they were: invite by handle (1.1/1.3), invite links
(1.2: list, create, revoke, preview, redeem) and capabilities (1.3).

Missing or stubbed: none were stubbed, because every wave 1 operation already
has a route. Not called yet: `POST …/channels/{channelId}/set-visibility`
(convert to private), which is still in progress on the platform branch
`feat/team-space-w1-authority`; it is outside this wave's list. Unverified:
whether each route accepts the native bearer (audit "What remains unverified").
The platform stream owns that proof.

## Decisions

1. **The admitted directory is authoritative.** While channel admission is on,
   the 1.4 admitted directory replaces a company's channel room claims
   (`CompanyRoomDirectory.replaceAdmitted`). Unlike the 1.1 absorb, a room the
   person was removed from loses its claim, so it disappears from the sidebar,
   threads, activity and search, and its open chat closes (`onLeft`). This runs
   on every company read, including foreground and reconnect. The 1.1 directory
   is still read for compatibility but can never widen the admitted set.
2. **Every command is decided on a fresh read** (desktop `runChannelCommand`).
   A failed read sends nothing. A stale generation (409
   `admission_generation_conflict`) is shown as the platform's line. A lost
   answer keeps its request id and the same press replays it. A replay never
   reads again and never mints a new id.
3. **Add people means add now (Mattermost).** The phone sends company channel
   command 1.1 `add` for public and private channels. The desktop only offers
   invitations, on private channels. On an install without the profile (400),
   a private channel falls back to the 1.4 invitation. The platform's `invite`
   action is the permission either way.
4. **Create with people.** A private channel can start with people (profile
   1.1 `initialMemberRefs`). An install without the profile refuses with 400,
   so the phone creates the channel alone under a new request and then adds the
   people one at a time.
5. **Join from Browse.** A channel the person is not in cannot be read as
   admitted, so the join uses the browse answer's own generation (wire 1.6
   carries it). It then waits, bounded by `CompanyConvergence`, for the room and
   the Matrix invite before opening the channel.
6. **Who sees members.** The platform lets only the channel's creator and
   company admins read the list (`company_channel_read_v14` `members`).
   Mattermost lets every member read it. The phone follows the platform and
   shows the count and its line to everyone else. Recorded as a parity
   question for the platform stream.
7. **Reply opens the thread.** In a Team Space channel or conversation, the
   long-press menu has one "Reply" (`MessageMenuItem.replyThread`) that opens
   the thread, as in Mattermost mobile with collapsed reply threads. Inside a
   thread, or on a row that cannot be a root, Reply still quotes. Personal
   groups keep both Reply and Reply in thread. Old quoted replies still render.
   Thread replies were already hidden from the channel transcript and shown as
   a summary under the parent.
8. **Auto-follow is persisted.** Mattermost follows a thread you start, reply
   to or are mentioned in, and keeps that on the server. The desktop computes
   the same rule from the newest page, so a mention that leaves the page lost
   the follow. The phone now writes such follows into the same room account
   data (`io.atum.thread_attention.v1`): at most 5 per room per read, after the
   read, and never over an explicit unfollow. The desktop reads them as
   explicit follows, so both clients agree.
9. **The thread list catches up.** A room's thread list now reads up to 4 pages
   (stopping when a page adds nothing, and at most `CompanyThreads.roomMaximum`),
   so older followed threads come back.
10. **Squircle avatars inside Team Space (owner, 2026-12-01).** The existing app
    squircle is reused (`AvatarShapePolicy.appCornerRadiusRatio`, continuous
    corners). A new `AvatarSurface` (`personal` / `teamSpace`) is set through
    `\.atumAvatarSurface` at the Team Space roots (Workplace, a company channel
    or conversation chat, and the wave 1 sheets). Personal chats keep the Kit
    rule. The hairline edge stays on app tiles only. To verify on the mini:
    views pushed through `navigationDestination` from a Team Space chat (the
    thread screen) should inherit the surface.
11. **Copy.** Every new string is the desktop's own
    (`apps/desktop/shared/matrix-team-space-copy.ts`), generated verbatim for
    en, vi, ja, zh and zh-Hant into `TeamSpaceWave1PendingCopy.swift` by
    `scripts/generate-team-space-w1-copy.py`. `TeamSpaceCopy` reads the design
    export first. PENDING-COPY keys are listed in that file and need the next
    design-export repin.
12. **Project file.** Only the new files' entries were added to
    `ios/AtumMobile.xcodeproj/project.pbxproj`, using XcodeGen IDs. XcodeGen was
    run in a scratch copy named `atum-mobile-client` and the 20 added lines were
    spliced in. The tracked project was not regenerated, following the earlier
    streams' rule.

## Verification done here (this Mac, no xcodebuild)

- 158 XCTest cases pass in a scratch xctest bundle built with `swiftc`
  (AtumChat and AtumNativeAPI as dylibs). The new suites are
  `CompanyChannelAdmissionTests`, `CompanyChannelCommandRunnerTests`,
  `CompanyChannelAdmissionRouteTests` (through the real `NativeDomainClient`
  transport and allowlist), `TeamSpaceThreadAutoFollowTests`,
  `TeamSpaceReplyThreadTests` and `TeamSpaceChannelStoreTests` (with the
  `AtumMobile` import stripped for the scratch run). These existing suites still
  pass: `ThreadMenuTests`, `ComposerAndMenuTests`, `BubbleGroupingTests` (now
  with surface cases), `CompanyThreadsPolicyTests`, `CompanyInvitesTests` and
  `CompanyWorkspacePolicyTests`.
- `CompanyInvitesTests` changed on purpose: its fixture's install has email
  creation ready, so the abilities now include `inviteEmail`.
- The whole App target was type-checked against the iOS 26 simulator SDK with a
  generated type-name-only `MatrixRustSDK` stub. No diagnostics remain in any
  file written or edited here. All remaining errors are stub noise: Matrix SDK
  members, Textual and the voice-note engine.

## For the coordinator on the mini

```bash
cd ios
# Package suites (contract, routes, runner, threads, menu, avatar policy):
swift test --filter 'CompanyChannelAdmission|CompanyChannelCommandRunner|TeamSpaceThreadAutoFollow|TeamSpaceReplyThread|ThreadMenu|ComposerAndMenu|BubbleGrouping|CompanyThreadsPolicy|CompanyInvites|CompanyWorkspacePolicy'
# App target build and app-level tests (AtumMobileTests):
xcodebuild -project AtumMobile.xcodeproj -scheme AtumMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath /tmp/ts-w1-dd test \
  -only-testing:AtumMobileTests/TeamSpaceChannelStoreTests \
  -only-testing:AtumMobileTests/TeamSpaceInviteTests \
  -only-testing:AtumMobileTests/TeamSpaceStructureTests
```

Simulator captures without a server: launch the scripted host with
`-AtumScripted home.roster -AtumScriptedChannelAdmission` and open Team Space.
That shows the lock on #design, "+" → Browse channels (#general joined,
#marketing to join, archived #launch-2025), "+" → Create channel (public,
private and people), and the invite sheet's email row. The scripted host has no
channel chat, so Channel info, Members, Edit, Leave, Archive and Reply opening
the thread need a test tenant or the existing chat fixtures.

## Known follow-ups

- Directory picking of existing accounts (wire 1.10) on the phone. Today the
  phone invites by exact @handle.
- Convert to private once the platform's `set-visibility` lands.
- Live proof against a test tenant: admin, member and outsider; a stale phone
  removed while offline, then reconnected; and native bearer acceptance on each
  route.
- Per-channel notification preferences, return-to-unread and full-history
  search are later waves.
