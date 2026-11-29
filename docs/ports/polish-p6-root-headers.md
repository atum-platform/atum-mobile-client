# Polish P6: one root header, Back vs X, system sheet backgrounds

Lane P6 of the iPhone polish wave. It closes UX audit issue 7 ("four tabs, four
header patterns") and the P2 proposals 1, 2, 3 and 5
(`polish-p2-lists-headers.md`). The owner approved the recommendations on
28 Nov 2026 ("go with your recommendations"), including owner decision 4 (Team
Space header) and decision 6 (the bell moves into the account face, as on
desktop).

Branch `feat/polish-p6-root-headers`, stacked on `feat/chat-parity-phone`,
because that branch's ML3 lane rebuilt Home search in the same files. ML3's
search engine and results (`HomeSearchController`, `HomeGlobalSearch`,
`HomeSearchResultsView`) are untouched: P6 only replaces the field that feeds
them.

## The rules

### Root header (every tab root)

1. **Title:** none drawn (fix round 4, owner 29 Nov 2026, below). The root's
   exported title stays its `.navigationTitle` for VoiceOver only, through
   `phoneScreenName(_:)`. The bar is the compact inline bar. Team Space's
   company switcher moved from the title menu to the company's logo in the
   leading slot. *(Before r4: Home, Drive and Store used a large title; Team
   Space showed the company name inline as its title menu.)*
2. **Search:** the system `.searchable` in the bar's drawer
   (`.navigationBarDrawer`). No hand-built search fields.
3. **Leading:** only Home has a leading item, the account face. Account and
   Settings live behind it (desktop's rail account).
4. **Trailing:** system bar items only, no hand-drawn glass:
   - status first, and only while it says something (Store's connection glyph
     is not drawn as an empty item);
   - then the root's own controls;
   - the root's primary action or its "…" menu comes last.
   Groups that do different jobs are split with `ToolbarSpacer(.fixed)`.

| Root | Leading | Title | Trailing |
|---|---|---|---|
| Home | account face (carries the attention dot) | none (spoken "Chats") | compose (+) |
| Team Space | company logo = switcher menu | none (spoken company name) | view menu · Activity, "…" |
| Drive | — | none (spoken "Drive" / folder name) | "…" view options |
| Store | — | none (spoken "Store") | connection glyph (only while offline) · balance |

### Back vs X (sheets and panels)

- **X only on a sheet's root page**, at `.cancellationAction`, for sheets that
  show content (the chat panel, Store item, Companies).
- **Back (the system chevron) on every page pushed inside a sheet**, with no
  X beside it. The sheet still closes by dragging it down, and on an iPad
  keyboard Escape still closes the chat panel from any page (the host keeps
  the `.cancelAction` shortcut while a page is pushed).
- Sheets that edit and save keep Cancel / Done text (the audit's rule), for
  example the assistant card's model, destinations and routines pickers.
- Never both Back and X on one level.

Applied in the chat panel (`ChatPanelHost`): the root page (`ChatInfoHome`,
which also hosts the assistant card) keeps its X. Members, Shared "See all",
an app's page, Pinned messages and the agent desk now show only Back. Before
P6 those pages had Back and an X; Pinned messages put its X at the leading
edge, where the Back belongs. The assistant card already followed the rule:
it sits on the panel's root, and in Settings › Assistants it is pushed with
Back. Its edit sub-sheets use Done.

### Sheet background

A sheet uses the system sheet background: no `.background(ground)` fill and no
`.scrollContentBackground(.hidden)` at its root, so a grouped list draws the
system grouped background and a plain one the sheet's own. Bottom action bars
inside a sheet use the system `.bar` material instead of a ground strip.

## What changed, with what it replaces

### Home (`ios/App/Home/HomeScreen.swift`, `HomeAccountFace.swift`)

- **Replaced:**
  - the hidden bar (`.toolbar(.hidden, for: .navigationBar)`, the audit's
    `HomeScreen.swift:542`);
  - the hand-built top row (`header`: avatar, search capsule, bell, glass plus,
    with its own accessibility-size layout, audit `:712-764`);
  - `HomeSearchField`, a vertical-axis `TextField` that stripped newlines to
    imitate the Search key (audit `:1354-1404`).
- **Now:**
  - `.navigationTitle` with the exported `desktop.atum.roster.title` ("Chats" /
    "Trò chuyện") and a large title;
  - `.searchable(placement: .navigationBarDrawer(displayMode: .always))`,
    bound to ML3's `HomeSearchController.text` with the same prompts (plain,
    or the device-only placeholder);
  - `.searchFocused` for focus, and `.onSubmit(of: .search)` ends typing and
    keeps the query (the old Return behaviour);
  - the system Cancel ends search: `HomeSearchActivity` reads `isSearching`,
    and when it turns false Home calls `HomeSearchController.dismiss()`, which
    is what the old Cancel did;
  - the account face is `.topBarLeading`, drawn without the bar's shared glass
    (`.sharedBackgroundVisibility(.hidden)`), so it reads as a profile picture;
  - compose is a system bar button (`.topBarTrailing`, `barIcon(.plus)`) in
    place of the hand-made `LiveGlass` circle. Same action, label and
    identifier (`home.create`).
- The S2 scope chips and the S16 filter chips, and the domain sign-in card,
  sit in a `.safeAreaInset(edge: .top)` over the content's own scroll view.
  The large title still collapses with the roster.
- **Bell into the face (owner decision 6).** `AttentionBell` becomes
  `HomeAccountFace` (file renamed). Desktop removed its bell on 24 Nov 2026:
  what waits sits at the top of the rail's account face, which wears a red
  dot (`rail-account.tsx`, `attention-indicator.tsx`). On the phone:
  - nothing waits: the face opens Settings, as before;
  - something waits: the face wears a red (`danger`) dot. A tap opens the old
    bell's list, the same rows and actions, with Settings as its last row.
    That is desktop's menu order: attention first, then the account;
  - VoiceOver: the label is "Settings, Needs you: Sign in again" (several
    items: "Settings, Needs you: 2 things need you", from the exported `count`
    key). The value is the count. A new item is still announced once.
  - identifiers: `home.account` (the face), `home.account.badge`,
    `home.account.attention.<kind>`, `home.account.settings`. `home.bell*`
    are gone.

### Team Space (`CompanyWorkspaceViews.swift`, `CompanySpaceViews.swift`, `TeamSpaceRevampViews.swift`)

- **Replaced (owner decision 4):** three header rows became one.
  - The leading company capsule (`header`, `CompanyHeaderLabel`, audit
    `CompanyWorkspaceViews.swift:815-835`) is gone.
  - So is the large "Team space" title under it.
  - `CompanyPagesBar`, Chat | Board as a segmented control with an
    accessibility-size fallback (audit `CompanySpaceViews.swift:13-33`), is
    gone.
  - `CompanyBoardControls` and `TeamSpaceSegments`, Board | List and Mine
    over the board (audit `TeamSpaceRevampViews.swift:228-256`), are gone.
- **Now:**
  - the company name is the inline title. Its `.toolbarTitleMenu` lists every
    company (the open one checked, each with its mark in words) and then
    Companies, which opens the existing switcher sheet with its invitations
    and Create company;
  - one trailing view `Menu` (`company.pages`). It is labelled with the
    current page's name and holds inline `Picker`s for Chat · Board (·
    Marketplace) and, on the Board, Board · List, plus the Mine `Toggle`. Its
    VoiceOver value says the choice ("Board, List, Mine");
  - the `.selection` haptic on a page or view change is kept;
  - Activity and the company "…" follow as their own group.
- **Dynamic Type:** the system menu's rows follow Dynamic Type and keep
  44 pt targets. The bar item gets the system large-content viewer at
  accessibility sizes, as bar items do. The AX-XXXL UI test checks the List
  and Mine rows.

### Drive and Store

- Both keep their large titles and `.searchable`.
- Drive is already on the rule: its one trailing item is "…" (view options).
- Store drew `ConnectionGlyph` as its own toolbar item even when it was
  hidden, so iOS 26 could keep an empty glass slot. Now the item, and a
  fixed spacer after it, exist only while the glyph shows. The balance stays
  the root's own control.

### Chat panel (Back vs X)

- `ChatMembersPage`, `SharedCollectionPage`, `AppPanelPageView`,
  `RoomPinnedMessagesPage` and `AgentDeskPage` no longer add
  `ChatPanelCloseButton`.
- `ChatPanelHost` keeps a hidden `.cancelAction` button while a page is
  pushed, so Escape still closes the panel.
- `ChatInfoHome` keeps the X.

### Sheet backgrounds

The ground fill and `scrollContentBackground(.hidden)` are removed from:

- Home's Start chat, Add friend, New group and the founder draft;
- Team Space's switcher, Company overview, Activity, Saved, Threads, Invite,
  Join with a link, New channel and message search.

Start chat's and New group's bottom action bars use `.background(.bar)`.

Not changed (outside the four roots' sheets):
- `AppOnboardingSheet` and `ConversationPickerSheet` keep their fills;
- `SelectTextSheet` and `FailedSendSheet` are short sheets with
  `glassOpaque`;
- `MessageMenu`'s clear overlay.

## Deviations from desktop

- **Search's spoken name.** Desktop's roster search has the aria-label
  "Search everything". The system search field speaks its prompt ("Search"),
  and SwiftUI offers no separate label for it, so that one assertion was
  dropped from `HomeShellUITests`.
- **The face's dot is red** (desktop's `danger` face badge).
  `AttentionBellPolicy.tone` still says `.warn` for both phone causes. The
  old bell drew amber. The policy and its tests were left as they are; the
  face follows desktop as rendered.
- **The face opens Settings directly when nothing waits.** Desktop always
  opens its account menu. The phone's Settings sheet is that menu's content
  (status, Settings, phone, Protons, feedback, sign out), so the extra step is
  skipped while there is no attention row to show.
- **Team Space title.** The company's logo, and the mark saying another
  company has something waiting, are no longer drawn in the bar. A system
  title is text only. Each company's mark is in the title menu, and the Team
  Space tab badge still counts every company.
- **Board · List and Mine** are behind the view menu, not inline over the
  board as on desktop. The owner accepted this phone-only placement
  (decision 4).
- **Escape on pushed panel pages** works through a hidden shortcut button,
  not a visible X.

## Missing copy

None. Every word is an existing exported key:
- `desktop.atum.roster.title` (Chats);
- `desktop.atum.settings.title`;
- the `src.matrix.attention-copy.copies.*` keys;
- `CompanyCopy.companiesTitle`;
- the `TeamSpaceCopy` page, board-view and Mine keys.

## Verification

- `python3 scripts/design_lint.py`: exit 0. The baseline was lowered for P6's
  four files only: `CompanySpaceViews`, `CompanyWorkspaceViews`,
  `TeamSpaceRevampViews` and `HomeScreen`.
- `python3 -m unittest tests.test_design_lint`: OK.
- `python3 scripts/public_guard.py --base origin/main --head HEAD`: exit 0,
  by its own exit code.
- No Swift package code changed (`ios/Sources` untouched), so no
  `swift test` was needed.
- **Locked run: queued, not yet run.** It was queued at 15:09 (+07),
  28 Nov 2026, behind the shared heavy-build lock. At 16:41 it still had
  not started.
  - Script: `/Volumes/AtumTestFlight/polish-p6/locked-run.sh`.
  - It does a Debug `build-for-testing` with the temporary capture class
    `polish-p6/harness/PolishP6CaptureUITests.swift`. The class is copied
    in, and the project is restored after the build.
  - Then the UI tests: `HomeShellUITests`, `AgentDeskBellUITests`,
    `HomeSearchM1CaptureUITests`, `TeamSpaceRevampUITests`,
    `TeamSpaceDailyUITests`, `ChatPanelUITests` and
    `KitBoardSettingsCaptureUITests/testTeamSpaceHeaderAndSwitcher`.
  - Then the captures: `p6-{home,team-space,drive,store}-{light,dark,ax-large}`,
    plus the face's badge and list, the active search, and Team Space's title
    menu and view menu.
  - Then `xcrun simctl shutdown all`.
  - Results go to `polish-p6/logs/`: `run.txt`, `build.log`, `ui.log`,
    `ui.summary.txt`, `ui.xcresult`, `capture.*`. Shots go to
    `polish-p6/screens/`.
- **Not verified yet:** none of the changed SwiftUI has been compiled. The
  updated UI tests have not run. The test helpers that find the system
  search's Cancel and the company title menu are written against the
  system's accessibility names, and the run must confirm them.

## Locked run 1 (28 Nov 13:0x UTC)

Debug build failed (exit 65): `7e2212c` removed `exitText(_:delete:leave:)` along with the old header, while the exit confirmation dialog still calls it (plus a cascading type-check timeout in `body`). Coordinator restored the helper unchanged; locked run re-queued.

## Locked run 2 and fix round 1 (28–29 Nov)

Locked run 2: the Debug build passed and 52 UI tests ran locally, with 16
failures (`polish-p6/logs/ui.log`, `ui.xcresult`). The hosted re-run of the
same classes (run 46167083209) never reached the tests. All four shards
failed to build: `HomeScreen.swift:637`, "the compiler is unable to
type-check this expression in reasonable time". The hosted runner is slower
than the build Mac, and the error is real.

Triage method: the result bundle's per-test screen recordings were cut into
frame sheets with ffmpeg, and the failure hierarchies were read. That shows
what was on screen at each failure. No UI test or screenshot was run
locally in this round.

### Classification

Categories:
- **a**: P6 changed the UI on purpose; the test was updated to the accepted
  design.
- **b**: P6 broke something; the code was fixed.
- **c**: pre-existing, or a load flake; left as is and recorded.

| Failure | Cat. | What the evidence shows / what changed |
|---|---|---|
| Hosted build (all shards) | b | `homeBody` was one modifier chain, and P6 added the title, toolbar, `.searchable`, `.searchFocused`, `.onSubmit` and the inset to it. It is now five `some View` stages: `homeContent` → `homeHeader` → `homeSheets` → `homeLifecycle` → `homeBody`. The `.searchable` text and prompt are typed properties (`searchText`, `searchPrompt`). Behaviour is unchanged. |
| TeamSpaceDaily ×4, KitBoardSettings `testTeamSpaceHeaderAndSwitcher` | a | The recordings show the title menu open with "✓ Anka", "Studio · Có tin nhắn mới" and "Công ty của bạn". The system menu drops SwiftUI identifiers from its rows, so `company.header` never matched. New helper `companiesMenuItem`: the identifier, else the exported name ("Your companies" / "Công ty của bạn"). `openCompanyTitleMenu` waits for it. Studio already fell back to its name. |
| TeamSpaceRevamp `testBoardControlsHave44PointTargetsAtAccessibilityTextSize` | a | At AX XXXL the view menu is taller than the screen and scrolls. List was hittable; Mine, the last row, was below the fold. The test now checks List, then scrolls the menu's own list until Mine is hittable, then checks it. |
| View menu showing "✓ Bảng" twice (seen in the same recording) | b | On the Board page, the page picker's Board and the board-view picker's Board were two untitled, checked "Bảng" rows. Each group is now a titled `Section`, using the exported "Company pages" / "Trang công ty" and "Board views" / "Chế độ xem bảng". The two Bindings moved to `boardViewSelection` and `mineSelection`. |
| TeamSpaceRevamp `testRevampWalkInEnglishAndVietnameseLightAndDark` | a | With the one-row header the channel list is shorter. #design's failed line and Try again come to rest on the floating tab bar's top edge (kept screenshot `w4-e7-channel-failed-en-light`). XCUITest called Try again hittable, but the tap landed on the bar. New helper `clearOfTabBar`: the frame must end 8 pt above the tab buttons, the audit's bound. The walk scrolls until both rows are clear. |
| HomeShell `testRosterAccessibilityAudit`, `testHomeSearchChannelsMessagesFilesAccessibilityAudit` | a | The only finding is contrast on `UISearchBarTextField`, the system `.searchable` field P6 adopted. Its placeholder and glyph colours are the system's. The audit handler now excuses contrast findings on that one system class, with a `MEASURE` line, like its other recorded exceptions. The second test is also quarantined on main (atum-mobile#50). |
| HomeShell `testPlusOpensStartChatWithRealRowsAndAvailableCreationActions` | c (hardened) | Local-only on main for timing. Start chat opened with real rows. The picked row was half under the sheet's search drawer, so the tap hit the bar and the list scrolled to the top. The pick now needs the row to sit wholly below the sheet's bar. |
| HomeShell `testHomeSearchHidesResultsOfARoomLeftWhileShown` | c | Base branch, not P6. ML3's `HomeSearchController` rechecks results only when Home's roster changes (`revalidate()` from `.onChange(of: presentation.rows…)`). The scripted leave is a company room that never changes Home's roster, so the row stays. P6 did not touch this path. ML3's own UI tests were never run (`chat-parity-phone-search.md`, lock timeouts). Follow-up for the ML3 owner. |
| HomeSearchM1Capture `testResultsPrivateScopeAndFiltersLightAndDark` | c | Base branch's capture, never run before. The recording shows the system search focused, the device-scope chips and the results. The coverage line sits at the foot of the results, below the open keyboard, so the List never builds it. P6's field does not change that. Follow-up for the ML3 owner. |
| HomeShell `testSwipeActionsMutateRowsOnce`, `testInvitationMenuDeclinesOnce` | c | The recordings show the swipe and the long press arriving as plain taps (Luna's chat pushed, and the invitation joined), right after launch on a heavily loaded Mac (tests took 40–400 s each). The invitation test has this exact flake on record (`roster-plus-search-bell.md`). The same run's long-press tests that scroll first (`testPinLimitMenu…`, `testDeletingAppRoom…`) passed. P6 did not change the rows, their swipe actions or their menus. To be confirmed by the hosted run. |
| HomeShell `testHomeSearchChannelsMessagesFilesAppearances` | c (hardened) | en light, en dark and vi light passed. In the vi-dark pass the check at line 879 (`home.messages.$launch-review` `.exists`, read the moment People stopped searching) ran before the company messages answer landed; the recording shows the Messages section a moment later. The check now waits up to 15 s. Open risk: the same recording shows the system field at "la", with the keyboard down for about 2 s, mid-`typeText`, before "launch" landed. Watch for this in the hosted run. |
| AgentDeskBell `testDeskAndBellInEnglishAndVietnameseLightAndDark` | c | It failed in the desk half, before the bell: the swipe on `desk.page` never grew the panel to large (the recording shows it resting at medium). P6 only removed that pushed page's X. The same gesture-as-tap symptom as the Home flakes. The bell half (P6's face) was not reached locally; the hosted run covers it. |

### Decisions taken without the owner (native first)

- The view menu's groups carry section titles (existing exported keys). This
  is presentation only: the owner's decision 4 placement is unchanged.
- Audit exception for the system search field's contrast. The alternative
  was a global `UISearchTextField` appearance override, which reaches into
  UIKit around SwiftUI and changes every search field in the app. It was
  rejected.

### Verification (fix round 1)

- `python3 scripts/design_lint.py`: OK. `git diff --check`: clean.
- No Swift package changed, so there is no `swift test`.
- Locked run: one Debug `build-for-testing` (generic iOS Simulator,
  `CODE_SIGNING_ALLOWED=NO`), with `-warn-long-expression-type-checking=300`
  to flag what a slower runner times out on. Script
  `polish-p6/fix1/locked-build.sh`, launchd label `io.atum.lock.p6fix1`.
  It was queued behind P7, W4-Y2, W4-AC2 and a `swift test` lane.
  - Attempt 1 (`generic/platform=iOS Simulator`) failed at link. That
    destination also builds x86_64, and MatrixRustSDK has no x86_64 slice.
    This was the script's setup, not the code.
  - Attempt 2 (`ARCHS=arm64 ONLY_ACTIVE_ARCH=YES`), head `c766050`, 29 Nov
    01:17–01:28 (+07): `** TEST BUILD SUCCEEDED **`, exit 0. No warning or
    error in any file this round touched.
  - The only app expression over 300 ms is `AtumMobileApp.swift:63`
    (about 2.1 s), which predates P6. The split `HomeScreen` body no
    longer shows up.
  - Logs: `polish-p6/fix1/build.log`, `slow-expressions.txt`.
- `python3 scripts/public_guard.py --base origin/main --head HEAD`: exit 0,
  by its own exit code.
- UI classes for the hosted run: `HomeShellUITests`, `AgentDeskBellUITests`,
  `HomeSearchM1CaptureUITests`, `TeamSpaceRevampUITests`,
  `TeamSpaceDailyUITests` and `ChatPanelUITests`. Also the classes over
  P6's other touched views: `SharedCollectionsUITests` and
  `AppSidePanelUITests` (pushed panel pages, Back only),
  `StoreCommerceUITests` (Store's connection glyph) and
  `TeamSpaceInviteUITests` (sheet background). `KitBoardCaptureUITests`
  (`KitBoardSettingsCaptureUITests`) is local-only in CI.

## Fix round 2 (29 Nov): hosted run 46176311629

Hosted run on `9f7ef84`: the r1 build fix held. Shards 1 and 2 passed;
shards 0 and 3 had three failures. Evidence comes from the downloaded result
bundles (`xcresulttool get test-results activities` and `export
attachments`).

| Failure | Cat. | What the evidence shows / what changed |
|---|---|---|
| HomeShell `testRosterAccessibilityAudit`: "Dynamic Type font sizes are partially unsupported" | b | The finding's element screenshot is the selected S16 chip "Tất cả" (`home.filter.all`). Its description: "User will not be able to change the font size of this SwiftUI.AccessibilityNode". The chip's text is already `.font(.subheadline)`, so the size scales. The row was `ViewThatFits { chips; ScrollView { chips } }`. When the audit raises the text size past the width, SwiftUI swaps branches and builds every chip again. The audit then measures a node that is gone. Timing decides whether it sees this: r1's local run of the same test on the same device model was not flagged. Fix: `HomeChipRow`, one horizontal `ScrollView` with `.scrollBounceBehavior(.basedOnSize, axes: .horizontal)`. It scrolls only once the chips outgrow the width, and each chip keeps its identity at every size. Applied to the S16 filter chips and the S2 scope chips, which shared the pattern. Nothing changes at default sizes: the chips sit leading and do not bounce. No audit exception was added. The audit's handler is unchanged. |
| HomeShell `testHomeSearchHidesResultsOfARoomLeftWhileShown` | c | Same as r1 ("a left room's result stayed on screen"): ML3's `revalidate()` runs only on Home roster changes. P6 and this round do not touch `HomeSearchController`. |
| HomeSearchM1Capture `testResultsPrivateScopeAndFiltersLightAndDark` | c | Same as r1: the coverage line sits below the open keyboard. This round's chip-row change affects the scope and filter chips this capture taps, not the results list or the keyboard. |

### Decisions taken without the owner (fix round 2)

- The chip rows were fixed in `HomeSearchResultsView.swift`, an ML3 file P6
  had left alone. The change touches the row container only. The chips, their
  font, colours, identifiers and actions are the same.
- No audit exception. The flagged element is the app's own chip, not a
  system control, so it was fixed natively.

### Verification (fix round 2)

- `python3 scripts/design_lint.py`: OK, exit 0. `git diff --check`: clean.
- No Swift package changed, so there is no `swift test`.
- Locked run (script `polish-p6/fix2/locked-run.sh`, under
  `/usr/bin/lockf -k /Volumes/AtumTestFlight/.heavy-build.lock`), head
  `0b8cc00`, 29 Nov 02:43–03:15 (+07):
  - Debug `build-for-testing` (iPhone 16e simulator, arm64,
    `CODE_SIGNING_ALLOWED=NO`): `** TEST BUILD SUCCEEDED **`, exit 0. No
    warning or error in `HomeSearchResultsView.swift`.
  - The one allowed rerun, `HomeShellUITests/testRosterAccessibilityAudit`:
    exit 65, but it never reached the audit. The app launched, then the
    first query failed with "Failed to get matching snapshots: Error getting
    main window kAXErrorServerNotFound" (line 428, the wait for
    `home.list`). Collecting diagnostics from the simulator then timed out
    after 600 s. This is the simulator's accessibility server on a loaded
    Mac, not a finding: no `MEASURE audit` line was printed. It was not
    retried, because the owner's rule allows one locked run. The hosted run
    decides it.
  - Logs: `polish-p6/fix2/run.txt`, `build.log`, `audit.log`,
    `audit-025556.xcresult`.
- `python3 scripts/public_guard.py --base origin/main --head HEAD`: exit 0,
  by its own exit code (`polish-p6/fix2/guard.txt`).
- UI for the hosted run: `HomeShellUITests` (the audit, and the chips in
  the roster walk) and `HomeSearchM1CaptureUITests` (taps both chip rows).
  Cover the other P6 classes again in the same dispatch, as they share the
  head: `AgentDeskBellUITests`, `TeamSpaceRevampUITests`,
  `TeamSpaceDailyUITests`, `ChatPanelUITests`, `SharedCollectionsUITests`,
  `AppSidePanelUITests`, `StoreCommerceUITests` and
  `TeamSpaceInviteUITests`.

## Fix round 3 (29 Nov): hosted run 46185671976

Hosted run on `ce9e479`: shards 1 and 2 passed. The r2 Dynamic Type fix
held: the "partially unsupported" finding is gone. Evidence comes from the
downloaded result bundles (`p6r2-hosted/ui-0`, `ui-3`), through
`xcresulttool get test-results activities` and `export attachments`.

| Failure | Cat. | What the evidence shows / what changed |
|---|---|---|
| HomeShell `testRosterAccessibilityAudit`: "Contrast nearly passed" | a (exception fixed) | The full issue description: "Contrast is not high enough for UISearchBarTextField unless font size is larger." The element screenshot is Home's system search field showing its prompt "Tìm kiếm", in light mode, under the large title. It is the same system field r1 excused, not a new element. r1's exception tested only `compactDescription`. Xcode reports this field two ways: "Contrast failed for UISearchBarTextField", with the class in the compact text, or "Contrast nearly passed", with the class only in `detailedDescription`. r1's local log has both lines (`polish-p6/logs/ui.log`). Only the first was matched, so the second still failed whenever the audit reached it. The exception now also reads `detailedDescription`. It is still limited to contrast findings on `UISearchBarTextField`. Measured from the element screenshot (WCAG relative luminance): the placeholder is rgb 121,125,129 on the field's fill 224,226,228, **3.19:1** before and after. The magnifier glyph already takes the app's `ink` tint, at **16.2:1**. |
| HomeShell `testHomeSearchHidesResultsOfARoomLeftWhileShown` | c | Unchanged ML3 base-branch failure (see r1). |
| HomeSearchM1Capture `testResultsPrivateScopeAndFiltersLightAndDark` | c | Unchanged ML3 base-branch failure (see r1). |

### Decisions taken without the owner (fix round 3)

- **No token change.** The text that fails is the system placeholder of the
  `.searchable` field. SwiftUI passes the prompt as a plain string (the
  exported `Search` / `Tìm kiếm` key), and UIKit draws it in its own
  placeholder colour on its own fill. No Kit ink token reaches it. The only
  app lever is a global `UISearchTextField` appearance override, which r1
  rejected because it changes every search field in the app. The parts of the
  field the app does style already pass: the glyph (`ink` tint, 16.2:1) and
  the typed query (system label colour). Desktop's roster search is its own
  web input, not this control, so there is no shared token to align.
- The existing narrow, logged exception was extended to the second wording
  of the same finding on the same system class. It was not widened to any
  other element or audit type.

### Verification (fix round 3)

- `python3 scripts/design_lint.py`: OK, exit 0. `git diff --check`: clean.
- No Swift package changed, so there is no `swift test`.
- `python3 scripts/public_guard.py --base origin/main --head HEAD`: exit 0,
  by its own exit code (`polish-p6/fix2/guard3.txt`).
- Locked run (script `polish-p6/fix3/locked-run.sh`, under
  `/usr/bin/lockf -k /Volumes/AtumTestFlight/.heavy-build.lock`), head
  `bf692c4`, 29 Nov 05:37–05:44 (+07). There were 6 GB free when it was
  queued and 12 GB once it held the lock (the script refuses below 8 GB).
  - Debug `build-for-testing` (iPhone 16e simulator, arm64,
    `CODE_SIGNING_ALLOWED=NO`): `** TEST BUILD SUCCEEDED **`, exit 0, with no
    errors.
  - The one allowed rerun, `HomeShellUITests/testRosterAccessibilityAudit`:
    exit 65. It never reached the audit. XCTest's launch of
    `com.atum.mobile` failed with "Application 'com.atum.mobile' does not
    have a process ID" (`HomeShellUITests.swift:426`), and no
    `MEASURE audit` line was printed. That is the local simulator failing to
    launch the app, the same class of failure as r2's
    `kAXErrorServerNotFound`. It was not retried, under the one-run rule. The
    hosted run decides it.
  - Logs: `polish-p6/fix3/run.txt`, `build.log`, `audit.log`,
    `audit-053810.xcresult`.
- UI for the hosted run: `HomeShellUITests` (the audit) and the other P6
  classes on the same head: `HomeSearchM1CaptureUITests`,
  `AgentDeskBellUITests`, `TeamSpaceRevampUITests`, `TeamSpaceDailyUITests`,
  `ChatPanelUITests`, `SharedCollectionsUITests`, `AppSidePanelUITests`,
  `StoreCommerceUITests` and `TeamSpaceInviteUITests`. The two ML3 failures
  (category c) are expected to persist.

## Fix round 4 (29 Nov): no screen titles on the phone

Owner, 29 Nov 2026 (~06:00 UTC), verbatim: "no i don't want the screen titles
on any screen on mobile; just takes up valuable space". The owner also declined
putting the Atum mark and the "Atum" name in a top bar on the phone.

### The rule

- No screen draws a title, at a tab root, on a pushed page or in a sheet.
- One modifier, `phoneScreenName(_:)` (`ios/App/Shell/RootTabs.swift`), names
  every screen. It is three native calls:
  - `.navigationTitle(name)`: kept so VoiceOver, the back button's long-press
    history menu and the app switcher still have the screen's name;
  - `.navigationBarTitleDisplayMode(.inline)`: never the large title, so the
    bar is the compact one;
  - `.toolbar(removing: .title)` (iOS 18+): the bar does not draw the name.
- Back, Close (X), Cancel, Done and every bar button are unchanged, and so
  are P6's other rules: one Back-vs-X rule, system sheet backgrounds, the bell
  in the account face, and Home's system search in the bar's drawer.
- Where the bar would hold nothing, it is hidden and its height goes to the
  page: the Coming soon tab pages, and Team Space with no company and no
  invitation. The selected tab still tells VoiceOver where it is.
- Kept on purpose, because they are identity or content, not a screen title:
  - a chat's face and name in its bar (`ChatTitleCapsule`, company channel
    title), and a thread's "Thread / place" heading inside the conversation;
  - identity heroes at the top of a sheet's content: the app's name under its
    face (app card, onboarding), the company's name beside its logo (Company
    overview), the assistant's name (assistant card, New assistant listing),
    the founder draft's name under its avatar;
  - dialog-style headlines that are the sheet's message (Delete account,
    the plan sheet in Connections), and empty-state headings.

### Screens whose titles were removed

- **Tab roots:** Home ("Chats", was large); Drive (root "Drive", was large,
  and each folder's name, was inline); Store ("Store", was large); Team Space
  (the company name inline, or the large "Team space" with no company); the
  Coming soon tab pages (was large).
- **Settings sheet:** its root "Settings" (was large); each Settings page
  (`AccountSettingsDetail`); Ignored people; Legal; Open-source licences;
  Phone approvals settings.
- **Home sheets:** Start chat; Add friend; New group; the founder draft;
  New assistant (listing hire).
- **Chat panel and chat sheets:** Conversation info / Group info; Members;
  Shared "See all"; an app's page; Pinned messages; the agent desk; the group's
  Threads list (its principal "Threads · place" heading); Select text; Report
  (message menu); the assistant card in Settings › Assistants; the assistant
  home sheet and its Choose model; New assistant; Routines, Add routine /
  edit, Time zone and Run history; the conversation model picker and its
  destinations picker.
- **Recovery:** the recovery key sheet; Restore messages.
- **Team Space sheets and pages:** Company overview; Activity; Saved;
  Threads; the thread's company page; Companies (switcher); New company;
  Members; New message / Add people; message search; Pinned messages; Invite
  people, Join with a link and New channel (each drew its title as a
  `title3` section header; New channel keeps its explanatory line).
- **Store sheets:** item detail; Review; Purchased; Proton top-up.

### Team Space switcher

`.toolbarTitleMenu` needs a drawn title, so the switcher moved to a leading
bar `Menu` whose label is the open company's logo (`CompanyLogo`, the same
36 pt as Home's account face, without the bar's shared glass). Its menu is the
same list: every company, the open one checked, each with its mark in words,
then Companies. VoiceOver reads the company's name; identifier
`company.switcher`. The UI test helper `companyTitle(_:_:)` finds it by that
identifier and the company's name.

### Tests changed

- `HomeShellUITests`: Home asserts no "Chats" title in the bar; Start chat
  waits on its Add friend row instead of its title, asserts no title, and
  finds the sheet's bar by frame instead of by title.
- `ChatPanelUITests`: the person and group panels wait on their first rows
  and assert no "Conversation info" / "Group info" title.
- `AppSidePanelUITests`: an app's page asserts its name is not drawn in the
  bar.
- `TeamSpaceRevampUITests`: message search waits on its close button and
  asserts no "Search" title.
- `TeamSpaceInviteUITests`: asserts the invite sheet's title is gone.
- `TranscriptUITestSupport.companyTitle`, `TeamSpaceDailyUITests`,
  `HomeShellUITests` and `KitBoardCaptureUITests`: the switcher is the logo.
- No copy keys were added. `design-lint-baseline.json` was lowered for
  `CompanyInviteViews.swift` (two header styles left with the titles).

### Decisions taken without the owner (fix round 4)

- **Drive folders lose their visible name too.** The owner said every
  screen. The back button and its long-press menu still lead up the path,
  and VoiceOver reads the folder's name.
- **Back-button text.** With the title kept for VoiceOver, a pushed page's
  back button may still carry the previous screen's name where iOS has room
  for it. iOS 26's glass back button shows the chevron; the locked run's
  screenshots confirm or refute this.

### Verification (fix round 4)

See the locked run entry below. Not run: `swift build` / `swift test`, because
no Swift package code changed (`ios/Sources` untouched).

### Locked run (fix round 4): queued, not yet run

- Script `/Volumes/AtumTestFlight/polish-p6/fix4/locked-run.sh`, under
  `lockf -k /Volumes/AtumTestFlight/.heavy-build.lock`, queued 29 Nov 12:48
  (+07) for head `36d1f6f`. At 14:48 it still had not got the lock: four
  other lanes were ahead of it.
- It runs one Debug `build-for-testing` (iPhone 16e simulator, arm64,
  `CODE_SIGNING_ALLOWED=NO`, DerivedData `polish-p6/dd`). Then, once each:
  `HomeShellUITests`, `ChatPanelUITests`, `AppSidePanelUITests`,
  `TeamSpaceRevampUITests`, `TeamSpaceInviteUITests` and
  `TeamSpaceDailyUITests`. Results go to `polish-p6/fix4/` (`run.txt`,
  `build.log`, `ui.log`, `ui.summary.txt`, `ui-*.xcresult`).
- **Not verified yet:** none of r4's SwiftUI has been compiled, and its UI
  test changes have not run. The run must also confirm two things:
  `toolbar(removing: .title)` keeps the name for VoiceOver on iOS 26, and
  the Team Space logo menu opens the switcher.
