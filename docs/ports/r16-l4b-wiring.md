# R16 Lane B account and navigation wiring

Integration base `e280a8fb` combines the R16 root headers, Team Space beta gate,
composer model state, Matrix cache, chat first paint and native display snapshots.

## Matrix and navigation

- The app admits the local timeline for a current SDK-joined room with personal
  classification and eligible create state. The Home snapshot supplies display
  data. Explicit taps push independently of timeline setup and emit navigation
  and first usable rows signposts. Company, invite and app-join paths retain
  their admission rules.
- Launch restore can decide as soon as the SDK has published local rooms. It
  prepares the store under the existing bounded launch cover, then reveals the
  chat after the first SDK batch, including a real cache miss. Notifications,
  explicit navigation and the deadline can supersede preparation. Tab return
  uses the retained tab path. SDK-confirmed removal clears that path even when
  its tab is inactive. The path observer keeps the selected tab's presentation
  active when it receives the resulting inactive-tab pop.
- The launch policy still requires the existing company classification and
  Matrix private Chief of Staff state check. A fully offline relaunch without
  that proof shows the roster when the launch hold ends. A same-account cached
  roster remains available for an explicit open once the SDK confirms membership.
- Attachment is scoped to the store, Matrix session and session epoch. Session
  readiness does not reopen an attached local timeline. The selected room's
  member read enriches the roster and updates people presentation and mention
  candidates. Optimistic roster mutations reconcile at `.synced`. An empty
  first batch during identity replacement keeps the transcript rows and lets
  background pagination continue.
- The Home snapshot writer binds to the Matrix account and reconciled
  installation. It writes only with a synced roster and fresh agents and apps
  reads. It observes readiness changes as well as rows and persists a confirmed
  `[]`. A failed write leaves the last saved projection eligible for retry.

## First paint and native display

- Personal chat headers use the validated opened row and the same subtitle
  rules as chat info. The transcript reads the store's terminal unavailable
  state. Home identifies both disk and early SDK rows as cached for the
  transition to the authoritative list. The Team Space Coming soon page and
  Settings detail use `phoneScreenName`.
- Native profile and roster reads publish independently. Profile edits replace
  the persisted projection after a verified save. Roster reads share one
  ordering fence across refresh, hiring, creation and retirement. Confirmed
  retirement immediately withdraws the assistant's live action context.
- The cached roster is display-only and can seed inert Settings rows. Place
  and pet readers bind to the native generation. Their display fallback hooks
  require a current live assistant binding. Card-specific use of those hooks
  belongs to Lane F. Look uses the scoped gallery and live-catalog-qualified
  app manifests. The displayed ground warms verified bytes using the view's
  Reduce Transparency setting.
- Sign-out and archive retire the cache generations before withdrawal.
  Same-installation runtime replacement reopens the existing display cache
  under a new generation so late reads cannot write to it. Successful sign-out
  clears the Home file. If sign-out rolls back, Home can reopen its previous
  file and the cleared native display starts from a miss.

## Project and verification

XcodeGen provided entries for `NativeDisplayRefresh.swift` in the app,
`R16MatrixCacheTests.swift` and `ChatFirstPaintTests.swift` in app tests, and
`ChatFirstPaintUITests.swift` in UI tests. The retained project diff uses those
entries and removes duplicate UI registrations for `ChatGPTTrainingUITests`
and `PhoneModelPickerSettledReadsUITests`. `NativeDisplaySnapshots.swift` and
its tests use the Swift package source and test globs.

The package build with repository defaults and the focused package run passed
131 tests. The focused run included the identity-handover regression and stale
write rejection across a same-installation native display rebind. A Swift 6
language-mode build of all package targets is blocked by existing sendability
diagnostics in `OIDCSignIn.swift` at lines 141 and 180. The app and simulator
require the coordinator's hosted build. `AtumChat` built in Swift 6 mode, and
`NativeDisplayRefresh.swift` and `LiveAssistantProjections.swift` passed a
direct Swift 6 typecheck against the package modules.

Hosted app classes (`AtumMobileTests`)

- `R16MatrixCacheTests`, `ChatFirstPaintTests`, `S2StateTests`
- `TimelinePaginationPublicationTests`, `GroupTranscriptSDKTests`,
  `AppStartRosterTests`, `PhoneModelPickerCopyTests`
- `LiveAssistantProjectionsTests`, `AgentPlacePetPresentationTests`,
  `ChatLookStateTests`, `AccountAssistantRosterTests`, `AccountSettingsStateTests`

Hosted UI classes (`AtumMobileUITests`)

- `ChatFirstPaintUITests`, `S1MatrixUITests`, `HomeShellUITests`,
  `HomeChatsWave3UITests`, `TranscriptUITests`, `GScrollUITests`, `ExpiredSessionUITests`
- `AgentPlacePetUITests`, `ChatInfoUITests`, `ChatLookUITests`, `Wave2MediaBotUITests`
- `PhoneModelPickerSettledReadsUITests`, `PhoneModelPickerWorkUITests`,
  `PhoneModelPickerShortlistUITests`, `TeamSpaceRevampUITests`

Measure warm open, offline relaunch, cold miss and throttled refresh in the
assembled iPhone build. Compare tap-to-navigation and tap-to-usable-rows and
verify the reading anchor through refresh. The separate transcript blip
diagnosis has its own integration handoff.

- 30 Nov 2026 (coordinator): hosted full run 46303344829/46303348669 on 8113b38e failed to compile: `roomIsEncrypted` was a `let` after L4-A made it refreshable (`private(set) var` now), and `lookGallery()` returns an optional (nil = 404/older platform → `.unavailable`, keeping the last good gallery).
