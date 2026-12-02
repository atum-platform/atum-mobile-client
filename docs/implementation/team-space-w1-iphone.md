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
   invitations, on private channels. *Round 2: the invitation fallback is gone
   (see "Review round 2").* The platform's `invite` action is the permission.
4. **Create with people.** A private channel can start with people (profile
   1.1 `initialMemberRefs`), in one atomic command. *Round 2: the
   create-then-add fallback is gone.*
5. **Join from Browse.** A channel the person is not in cannot be read as
   admitted, so the join uses the browse answer's own generation (wire 1.6
   carries it). It then waits, bounded by `CompanyConvergence`, for the room and
   the Matrix invite before opening the channel.
6. **Who sees members.** *Corrected in round 2:* the platform's
   `company_channel_read_v14` `members` checks `company_channel_audience`, so
   every active member reads the list, as in Mattermost. The phone now asks
   for it for every active member and shows the count only when the platform
   refuses.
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

## Review round 2 (1 December 2026)

Independent review: `_research/team-space-mattermost-1201/REVIEW-W1-CLIENTS.md`
(iPhone verdict "Don't ship"). Contracts: the wave 1 authority README on
`feat/team-space-w1-authority` and the group DM addendum on
`feat/team-space-w1-groupdm` (`spec/team-space-authority/v1/README.md`).

### iPhone P1 findings

| # | Finding | Resolution | State |
|---|---|---|---|
| 1 | Reconnect keeps stale authority; the directory does not protect every surface | `TeamSpaceChannelStore.refresh` applies reads in issue order (a slow older success is dropped). A definitive refusal (denied, missing, authentication, an unreadable answer) commits an empty directory, so every channel room closes. A transient failure keeps the committed directory, marks it `uncertain`, and withholds content. A failed admitted read leaves classification incomplete. `roomClassification` returns `.quarantined` for a room whose admission or company ended. A room whose create type claims a company **channel** (`TeamSpaceRoomType`, new) is quarantined like a conversation-typed one until a directory confirms it. Push open, foreground notification and `openRoom` gates use `isWithheldTeamSpaceRoom`. Search targets come from the admitted directory only, only while it is current (`CompanySearchTarget.targets(admitted:)`), and results are rechecked against those targets when shown and opened | Built, unit-tested |
| 2 | Rich push ignores Shell revocation during Matrix lag | The extension cannot ask the Shell, so the app writes positive authority into the shared directory: withheld rooms, each company's last successful admitted read, and per-room company and privacy. `TeamSpacePushAuthority` (AtumChat) keeps the alert generic for a withheld room, a Team Space-typed room with no entry, and a private channel whose company read is older than 15 minutes (`privateChannelFreshness`), or whose last read failed. New fallback reason `team_space_unverified` | Built, unit-tested |
| 3 | Private invites have no recipient flow; Cancel sends Remove | PR #981 has no viewer-scoped read of pending *channel* invitations, and the roster carries no invitation ID, so the phone can neither accept nor cancel by exact identity. Following Mattermost, which adds people to private channels directly: Add people is the profile 1.1 direct add only, never an invitation fallback. A pending row says "Invited" and offers no action, so the mislabelled Cancel is gone. For company invitations the invite sheet now lists people from the directory and invites them under wire 1.10 (`{requestId, memberMatrixUser, role}`), gated on the 1.10 capability probe and the owner/admin invitation family | Built, unit-tested. Recipient acceptance of a desktop-made private invitation needs a platform read (follow-up) |
| 4 | Create retry changes its idempotent input | The pending create keeps its exact command (route, profile header and body, topic and purpose included). The same request ID is reused only for identical input; any change mints a new one (`createRequestID`). The plain-create and invitation fallbacks are removed. A lost answer stays replayable; a refusal clears it | Built, unit-tested |
| 5 | Deferred auto-follow can overwrite an explicit unfollow | `companyAddAutomaticThreadFollows` decides inside the room's write queue against the latest record (`CompanyThreadAttention.addingAutomaticFollows` never adds an unfollowed root), writes once per room, and runs on the session that read the list, rechecking eligibility before the write. Whole-room account data stays last-write-wins across devices, as on the desktop | Built, unit-tested |

### iPhone P2 findings

| # | Finding | Resolution | State |
|---|---|---|---|
| 6 | Join or create can succeed without opening; stale generations reused | `land` rereads `GET H` on every attempt and opens only an active admission whose ready room the current admitted directory claims and this phone has joined. A bounded wait ends in the new `.preparing` result (Browse shows "You're in…"; Create closes, never offering a second create). A stale join reloads Browse; a stale command refreshes the directory; the Members screen rereads the roster after every Remove | Built, unit-tested |
| 7 | Threads inbox and pager diverge from desktop | The company inbox opens on Following, and Unread lists followed threads only (desktop `company-threads.tsx`). Not changed: participation is still inferred from the root and latest reply, and the per-room catch-up stays at four pages | Partly built: filters done; SDK participation signal and paging continuation not started |
| 8 | Unread return point, level picker, muted mention counts, `@here`/`@all`, older mentions | Not in this wave's scope; these are later-wave rows (record "Known follow-ups"). Reply opening the thread still needs the mini and a tenant | Not started (later waves) |

### Contract alignment

- **Visibility conversion (PR #981).** `CompanyChannelCommand.setVisibility`
  posts `H/set-visibility` on wire 1.4 with exactly `{requestId, visibility,
  expectedChannelGeneration}` and no profile header; `CompanyChannelVisibilityReceipt`
  is closed and bound to the channel and visibility asked. `GET H` now reads
  response headers: `Atum-Channel-Publish-Exposes-Prior-History: true` is the
  capability. Channel info offers Convert to private channel (creator or
  company owner/admin) and Convert to public channel (owner/admin only, after
  the warning that later joiners read earlier messages). `#general` never
  shows them; the onboarding channel's `default_channel_protected` refusal is
  shown as the platform's line. Edit no longer says visibility is fixed where
  conversion exists.
- **Members list.** Every active member reads it (see decision 6).
- **Group DM addendum.** New groups have at most eight people including the
  initiator (`CompanyConversation.newGroupMaximumParticipants`; the picker is
  seven others); larger existing rooms still decode. The conversation list
  reads `Atum-Group-DM-Conversion: true`. Add people on a **group** converts it
  in place (`ConversationConvertSheet`: one person, a channel name, the
  disclosure) through `POST …/conversations/{id}/convert` on wire 1.5; the
  receipt must name the same ID and room; the model refreshes both directories
  until the same room is this company's admitted channel. Without the header a
  group offers no Add people (no fresh-room fallback). A **DM** still grows into
  a new group through `…/expand`, as Mattermost makes a new group message. A
  converted room keeps its conversation create type, so the channel store's
  join of a directory-claimed room is directory-confirmed.
- **Not done here (follow-ups):** wire 1.8 paged reads (single-shot 1.4/1.6
  stay complete under the 100-channel and 100-membership caps, current rows
  first); the modern company invitation family for the recipient (1.6
  `GET /company-invitations`, 1.10 accept/decline/cancel/resend, 1.11 leave);
  the 1.9 email status and claim routes. The phone keeps the 1.1 accept, which
  admits a handle-less 1.10 invitee per the 1.10 contract.

### Copy

Words the desktop table does not have yet (conversion, group conversion,
directory invite, "You're in…") are phone-proposed PENDING-COPY in
`TeamSpaceChannelCopy.swift` (`TeamSpaceWave1Round2Copy`, prefix
`ios.team-space-w1r2.copy.`), in en, vi, ja, zh and zh-Hant. "Setting up…"
is the desktop's `conversationSettingUp`, copied verbatim. They need the next
design-export repin and a copy review.

### Verification (this Mac, no xcodebuild, disk about 4 GiB free)

See the final table in the round 2 handoff; summary: the package modules
type-check, the package suites run in a scratch XCTest bundle, and the App
target was type-checked against the iOS 26 simulator SDK with empty stand-in
modules for MatrixRustSDK, Sentry, Textual and AtumVoiceNote (their noise is
filtered to the files this round changed). App-hosted tests
(`TeamSpaceChannelStoreTests`) need the mini.

### For the coordinator on the mini (round 2)

```bash
cd ios
swift test --filter 'CompanyChannelAdmission|TeamSpaceRound2Contract|CompanyChannelCommandRunner|TeamSpaceThreadAutoFollow|TeamSpaceReplyThread|TeamSpacePushAuthority|CommunicationNotificationPolicy|ThreadMenu|ComposerAndMenu|BubbleGrouping|CompanyThreadsPolicy|CompanyInvites|CompanyWorkspacePolicy|CompanyConversations|CompanyMessageSearch'
xcodebuild -project AtumMobile.xcodeproj -scheme AtumMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath /tmp/ts-w1-dd test \
  -only-testing:AtumMobileTests/TeamSpaceChannelStoreTests \
  -only-testing:AtumMobileTests/ConversationTests \
  -only-testing:AtumMobileTests/TeamSpaceInviteTests \
  -only-testing:AtumMobileTests/TeamSpaceStructureTests
# Screenshots (scripted host, no server): Browse, Create, the invite sheet.
xcrun simctl boot 'iPhone 17' || true
xcrun simctl install booted /tmp/ts-w1-dd/Build/Products/Debug-iphonesimulator/AtumMobile.app
xcrun simctl launch booted com.atum.mobile -AtumScripted home.roster -AtumScriptedChannelAdmission
xcrun simctl io booted screenshot /tmp/ts-w1-r2-teamspace.png
# Afterwards: delete /tmp/ts-w1-dd (DerivedData) to give the disk back.
```

Channel info's Convert rows, the group conversion sheet and the directory
invite need a test tenant with the PR #981 and group DM addendum builds (the
scripted host has no channel chat). Live proof still owed: a stale phone
removed while offline, then reconnected; a queued push after removal; the
private channel push window; conversion on two devices.

## CI fix round (1 December 2026)

Hosted CI on the round 2 head (`0d44ff9c`, run 46620820955, job "App target
and AppTests") ran 686 tests with 6 failures in 3 tests. Each was traced to
round 2.

| Test | Root cause | Fix |
| --- | --- | --- |
| `ConversationTests.testAColdNotificationForACompanyTypedDMWaitsForTheDirectoryAndNeverOpensUnderChats` (4 assertions) | Round 2 made an unread admitted channel directory keep room classification incomplete. The ConversationTests fixture advertises channel admission (wire 1.4, active) but wires no admission client, so `classificationComplete` never became true. The "unlisted" model then still awaited the directory, held the push and never denied it. | Test fixture: channel admission is `inactive` in `ConversationTests`. Production wires the workspace and admission clients from the same `domainClient`, so this combination does not happen there. Round 2's rule stays: an advertised directory that was never read keeps classification open. |
| `ConversationTests.testOnlyTheDirectoryMakesARoomAConversationAndAClaimedUnlistedOneShowsNowhere` | Same cause: classification incomplete, so the personal room read `.unknown`. | Same fixture change. |
| `S2StateTests.testRemoteCompanyRemovalEvictsOnlyItsRooms` | Round 2 quarantines a removed company's rooms on purpose: never shown as Personal, never opened. The test still expected `.unknown`. | Test updated to `.quarantined`. It now also asserts that the room is withheld, that the other company's room is not withheld, and that a personal room stays `.personal` across the eviction. |

Code fix found while tracing (not caught by CI): `channelAdmission.refresh`
returns true only for a read that became current, and round 2 used that Bool
as "the directory settled". A definitive refusal (denied, missing, a final
sign-in refusal) therefore kept classification incomplete for as long as the
server refused, which left unclaimed rooms `.unknown` rather than Personal. The
intended rule is that only a transient failure keeps classification open. A
definitive refusal closes every channel room and settles. The new
`TeamSpaceChannelStore.isSettled(companyID:)` is true for a `.current` or
`.denied` authority. `CompanyWorkspaceModel.refresh` and `refreshCompany` use
it. `TeamSpaceChannelStoreTests.testADefinitiveRefusalAdmitsNothingAndATransientFailureWithholds`
asserts it for all three outcomes.

Over-quarantine check: eviction quarantines only the removed company's channel
rooms, its conversation rooms and its private-CoS room (`applyList`). Personal
rooms and other companies' rooms are untouched. The quarantine set is trimmed
to the Matrix room list on every reconcile, so a room the person has left
drops out.

Verification (this Mac, about 2.4 GiB free, no xcodebuild): `swiftc -parse` is
clean on the five edited files. `TeamSpaceChannelStore.swift` type-checks with
no errors against freshly emitted AtumChat and AtumNativeAPI modules. Hosted CI
will run the App target and AppTests on the next push.

## Merge of `main` into this branch (2026-12-02)

`origin/main` (c38ef94f, 38 commits ahead of the merge base cf8f9489) was merged
in with a real merge commit, no rebase. One content conflict, and two checks
that were already red at the branch head.

| Item | What happened | Resolution |
|---|---|---|
| `Company/CompanySpaceReads.swift` `homeSearchTargets()` | This branch made channel targets come from the admitted directory (private channels in, revoked ones out) while main added the REL-B1 beta gate (`TeamSpaceBetaGate(betaFeatures:).isHidden`) as the first guard. | Both kept: the beta guard first, then the admission-aware company set. `homeSearchChannels()` merged cleanly, with main's gate and this branch's `channelContentAllowed`. |
| `tests/test_copy_keys_in_pin.py` | Red before the merge: 55 `shared.matrix-team-space-copy.copy.*` keys in `TeamSpaceWave1PendingCopy.swift` were not registered. | Registered as PENDING (`PENDING` block plus `PENDING_TABLE_READERS` entry reading through `TeamSpaceCopy.swift`, which checks `copy.contains(` first). Same rule the board slice uses. |
| `scripts/design_lint.py` | Red before the merge: `CompanyInviteViews` spacing 13>12, `ConversationViews` padding 27>25 and spacing 13>10. | On-grid values use kit tokens (`atum.kit.space(.s2/.s3/.s4)`); the 2 pt name/detail stacks and the 10 pt composer-bar inset keep their exact values with a reasoned `design-lint: allow`. Baseline file untouched. |

Verification on this Mac (no Xcode, disk ~5 GiB): the CI Python set
(`import-design-exports --verify`, `test_copy_keys_in_pin`, `design_lint` and its
test, `test_ios_project_sources`), `plutil -lint` on the project file, and
`swiftc -parse` on the merged Swift files. Xcode build and tests run on hosted CI.

## R19 merge preparation

Merged public `main` at `184f30ed`.

Keep group-DM conversion and the existing add-people picker inside R19's `atumSheet`. Keep Team Space's squircle environment and R19's page identifier inside the root header boundary. Route the channel chrome, Browse and Create sheets through the same soft-edge helper. Keep the pending Team Space copy registrations beside the upstream slow-Mac fallback key.

The public workflow's Python checks, offline export and copy inventory verification, design lint, and project plist lint passed locally. Full discovery includes tests for private SDK tooling and legacy pins that already fail on public main. App and UI builds still need the hosted macOS lane.
