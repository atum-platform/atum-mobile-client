# HDR2: the header ledge, everywhere — inventory and fix

Lane HDR2, 1 Dec 2026. Branch `fix/hdr2-ledge-everywhere`, based on
`origin/main` `7fb0dab3` (r18 integration, which includes HDR1).

Owner report (1 Dec, again that night): "Every page on mobile seems to have
that weird ledge on the header." The ledge is iOS 26 resolving a scroll
view's top edge under a bar to the **hard** scroll-edge style: a divider over a
flat opaque band that cuts content in a straight line. HDR1
([plan](hdr1-root-headers.md)) pinned the soft edge in `atumDesign(visual:)`,
installed on the tab view (tabs and pushed screens) and in sheets that
reinstall `atumDesign`. A sheet or full-screen cover is its own presentation
hierarchy, so a presented root that did not reinstall `atumDesign` fell back
to `automatic`.

## How the inventory was read

This is a static reading of the source at `7fb0dab3`. Nothing ran on a
simulator: the Mac was under memory pressure (swap above 7 GB of 8 GB), so the
hosted UI tests below are the first runtime proof.

- **Soft** means the scroll view sits under a modifier that sets
  `.scrollEdgeEffectStyle(.soft, for: .vertical)`. That is `atumDesign` on an
  ancestor in the same presentation hierarchy, or a view's own style.
- **Automatic → hard** means no such ancestor. LOOK-EDGE found on the iPhone
  simulator that `automatic` under a bar renders hard.
- Each presentation's root was checked for `.atumDesign(` in its closure or in
  the body of the presented type.
- A sweep for `toolbarBackground(.visible)`, `UINavigationBarAppearance`,
  `configureWithOpaqueBackground`, `.scrollEdgeEffectStyle(.hard)` and opaque
  top `safeAreaInset`/`safeAreaBar` found none. The only `toolbarBackground` is
  the media viewer's `.hidden`. The only top `safeAreaBar`s are the root
  headers (HDR1, no ground) and the room-upgrade notice. Every `Divider()` in the
  app is inside a menu or a list, not under a header.

## Inventory

### Tab roots and pushed screens (one hierarchy under `RootTabs`)

| Surface | Before HDR2 | After |
| --- | --- | --- |
| Chats root (`HomeScreen`, `safeAreaBar` header) | soft (HDR1) | soft |
| Discover root (`StoreScreen`, `PhoneRootHeader`) | soft (HDR1) | soft |
| Drive root (`DriveScreen`, `PhoneRootHeader`) and pushed folders | soft (HDR1) | soft |
| Team Space root (`CompanyWorkspaceViews`) | soft (HDR1) | soft |
| Chat transcript (pushed, `AppRoot` `navigationDestination`) | soft (its own LOOK-EDGE style) | soft |
| Group threads, pins, company thread panels (pushed) | soft (inherit) | soft |
| Settings index and its pushed pages, Store, Legal, Purchases, Approvals, assistant detail | soft (the Settings sheet reinstalls `atumDesign`, `RootTabs.swift:83`) | soft |
| Store item sheet, its pushed review step | soft (`StoreItemSheet` reinstalls) | soft |
| Chat info panel and its pushed pages (`ChatPanelHost`) | soft (reinstalls, `ChatPanelHost.swift:103`) | soft |

### Sheets and full-screen covers (each its own hierarchy)

All 69 app presentations now go through `atumSheet` / `atumFullScreenCover`.
The 15 marked **ledge** below had no soft edge before HDR2.

| Site | Kind | Presented root | Before HDR2 | After |
| --- | --- | --- | --- | --- |
| `Account/AccountScreen.swift:257` | sheet | `FounderDraftSheet` | **automatic → hard (ledge)** | soft (`atumSheet`) |
| `Account/AccountScreen.swift:266` | sheet | `RecoveryKeySheet` | **automatic → hard (ledge)** | soft (`atumSheet`) |
| `Account/AccountScreen.swift:287` | sheet | `SecuritySheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Account/AccountScreen.swift:292` | sheet | `RecoveryKeySaveView` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Account/AccountSettingsDetail.swift:113` | sheet | `DeleteAccountRequestSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Account/AccountSettingsDetail.swift:130` | sheet | `AccountPlanConnectSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Account/DeleteAccountRequestSheet.swift:60` | sheet | `DeleteAccountMailComposer` | system controller (not app-drawn) | soft (`atumSheet`) |
| `AppBots/AppOnboardingViews.swift:72` | cover | `SafariView` | system controller (not app-drawn) | soft (`atumFullScreenCover`) |
| `AppRoot.swift:178` | sheet | `AIProviderConsentSheet` | **automatic → hard (ledge)** | soft (`atumSheet`) |
| `AppRoot.swift:244` | cover | `SafariView` | system controller (not app-drawn) | soft (`atumFullScreenCover`) |
| `AppRoot.swift:247` | cover | `SafariView` | system controller (not app-drawn) | soft (`atumFullScreenCover`) |
| `AppRoot.swift:253` | sheet | `AppOnboardingSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `AppRoot.swift:268` | sheet | `ContinueOnMacSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `AppRoot.swift:274` | sheet | `RecoveryKeySheet` | **automatic → hard (ledge)** | soft (`atumSheet`) |
| `AppRoot.swift:292` | sheet | `RecoveryKeySaveView` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Chat/Actions/ChatActionsCapture.swift:34` | sheet | `ForwardPickerSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Chat/Actions/ChatActionsHost.swift:92` | sheet | `ForwardPickerSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Chat/AgentScreen/AgentScreenHost.swift:71` | cover | `AgentScreenPage` | soft (root reinstalled `atumDesign`) | soft (`atumFullScreenCover`) |
| `Chat/SharedCollections/SharedCollectionsSection.swift:745` | cover | `MediaViewer` | **automatic → hard (ledge)** | soft (`atumFullScreenCover`) |
| `Chat/SharedCollections/SharedCollectionsSection.swift:751` | cover | `SafariView` | system controller (not app-drawn) | soft (`atumFullScreenCover`) |
| `Chat/SharedCollections/SharedCollectionsSection.swift:758` | sheet | `SharedActivityView` | system controller (not app-drawn) | soft (`atumSheet`) |
| `Chat/Views/AgentDeskPage.swift:127` | sheet | `AgentDeskExporter` | system controller (not app-drawn) | soft (`atumSheet`) |
| `Chat/Views/AppPanelPages.swift:282` | cover | `SafariView` | system controller (not app-drawn) | soft (`atumFullScreenCover`) |
| `Chat/Views/AssistantCard.swift:342` | sheet | `PhoneConversationModelPicker` | **automatic → hard (ledge)** | soft (`atumSheet`) |
| `Chat/Views/AssistantCard.swift:365` | sheet | `PhoneModelDestinationsPicker` | **automatic → hard (ledge)** | soft (`atumSheet`) |
| `Chat/Views/AssistantCard.swift:377` | sheet | `AssistantRoutinesView` | **automatic → hard (ledge)** | soft (`atumSheet`) |
| `Chat/Views/AssistantHomeSheet.swift:84` | sheet | `AssistantHomeMoveSheet` | **automatic → hard (ledge)** | soft (`atumSheet`) |
| `Chat/Views/ChatInfoSheet.swift:537` | sheet | `ReportSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Chat/Views/ChatPanelHost.swift:263` | sheet | `ReportSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Chat/Views/ChatScreen.swift:344` | sheet | `ConversationPickerSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Chat/Views/ChatScreen.swift:365` | sheet | `ChatPanelHost` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Chat/Views/ChatScreen.swift:382` | sheet | `ContinueOnMacSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Chat/Views/ChatScreen.swift:440` | cover | `SafariView` | system controller (not app-drawn) | soft (`atumFullScreenCover`) |
| `Chat/Views/ChatScreen.swift:443` | cover | `MediaViewer` | **automatic → hard (ledge)** | soft (`atumFullScreenCover`) |
| `Chat/Views/Composer.swift:549` | ~~sheet~~ | ~~`AttachSheet`~~ | n/a: 6 Dec 2026 (REQ-2026-12-06-02) the `+` is a native `Menu` (`AttachMenuContent`), no sheet | n/a |
| `Chat/Views/Composer.swift:787` | sheet | `PhoneConversationModelPicker` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Chat/Views/MessageMenu.swift:642` | sheet | `MessageActionsSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Chat/Views/MessageMenu.swift:645` | sheet | `SelectTextSheet` | **automatic → hard (ledge)** | soft (`atumSheet`) |
| `Chat/Views/MessageMenu.swift:654` | sheet | `FailedSendSheet` | **automatic → hard (ledge)** | soft (`atumSheet`) |
| `Chat/Views/MessageMenu.swift:657` | sheet | `ReportSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Chat/Views/PhoneModelPickerList.swift:240` | sheet | `AccountPlanConnectSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Company/CompanyThreadsViews.swift:67` | sheet | `CompanyThreadPanel` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Company/CompanyWorkspaceViews.swift:317` | sheet | `CompanyOverviewSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Company/CompanyWorkspaceViews.swift:330` | sheet | `TeamSpaceActivitySheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Company/CompanyWorkspaceViews.swift:339` | sheet | `TeamSpaceThreadsSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Company/CompanyWorkspaceViews.swift:356` | sheet | `TeamSpaceSavedSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Company/CompanyWorkspaceViews.swift:381` | sheet | `CompanySwitcherSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Company/CompanyWorkspaceViews.swift:387` | sheet | `CompanyCreateForm` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Company/CompanyWorkspaceViews.swift:408` | sheet | `CompanyInviteSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Company/CompanyWorkspaceViews.swift:432` | sheet | `TeamSpaceMessageSearchSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Company/CompanyWorkspaceViews.swift:440` | sheet | `CompanyInviteJoinSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Company/CompanyWorkspaceViews.swift:447` | sheet | `CompanyChannelCreateSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Company/CompanyWorkspaceViews.swift:1475` | sheet | `CompanyInviteJoinSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Company/ConversationViews.swift:195` | sheet | `ConversationPickerSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Debug/S6ScriptedHost.swift:52` | sheet | `AIProviderConsentSheet` | **automatic → hard (ledge)** | soft (`atumSheet`) |
| `Debug/S6ScriptedHost.swift:129` | cover | `SafariView` | system controller (not app-drawn) | soft (`atumFullScreenCover`) |
| `Debug/ScriptedSecurityHost.swift:65` | sheet | `SecuritySheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Drive/DriveGalleryView.swift:78` | sheet | `DriveShareSheet` | system controller (not app-drawn) | soft (`atumSheet`) |
| `Drive/DriveScreen.swift:34` | sheet | `DriveQuickLook / DriveActivityView` | system controller (not app-drawn) | soft (`atumSheet`) |
| `Drive/DriveScreen.swift:58` | sheet | `DriveGalleryView` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Home/HomeScreen.swift:595` | sheet | `HomeStartChatSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Home/HomeScreen.swift:606` | sheet | `AppCardSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Home/HomeScreen.swift:614` | sheet | `FounderDraftSheet` | **automatic → hard (ledge)** | soft (`atumSheet`) |
| `Recovery/RecoverySheets.swift:440` | sheet | `RestoreMessagesSheet` | **automatic → hard (ledge)** | soft (`atumSheet`) |
| `Security/DeviceVerificationPresenter.swift:58` | sheet | `DeviceVerificationView` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Shell/RootTabs.swift:65` | sheet | `AccountScreen (Settings)` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Store/ProtonTopUp.swift:43` | sheet | `ProtonTopUpSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Store/ProtonTopUp.swift:77` | sheet | `ProtonTopUpSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
| `Store/StoreScreen.swift:83` | sheet | `StoreItemSheet` | soft (root reinstalled `atumDesign`) | soft (`atumSheet`) |
The ledges with a bar over a scrolling list were the ones the owner could
see. Those were the assistant card's model picker, destinations and routines
(`AssistantCard`), the assistant home "move" sheet, the media viewer (cover),
Select Text, the failed-send sheet, the recovery-key and restore-messages
sheets, the founder draft and the AI-provider consent sheet. The composer's
model picker was already soft, because it reinstalls `atumDesign`. The same
picker opened from the assistant card was not.

### UIKit-hosted scroll views (the SwiftUI modifier does not reach them)

| Surface | Before HDR2 | After |
| --- | --- | --- |
| Drive gallery PDF (`DrivePDFView`, PDFKit's own `UIScrollView`) | automatic → hard | soft (`atumSoftScrollEdgesInSubviews()`) |
| Media viewer zoom (`ZoomableMediaImage`, `UIScrollView`) | automatic | soft (`UIScrollView.atumSoftScrollEdges()`) |
| `TabBarItemIdentifiers`, `AgentScreenKeyCapture` | no scroll view | n/a |

### System controllers (not app-drawn; out of scope)

The in-app browser and the app panel's web pages (`SafariView` →
`SFSafariViewController`, run out of process), the share sheets
(`UIActivityViewController`), Quick Look (`QLPreviewController`) and the mail
composer draw their own bars. The app cannot set their scroll edges. They now
present through the seam as well, which changes nothing inside them.

### Popovers

`HomeAccountFace`, `DeliveryLine` and `AgentPetStage` use
`.presentationCompactAdaptation(.popover)`. They stay popovers on iPhone and
have no bar, so they have no ledge and are not routed through the seam.

## Fix: one seam

`ios/App/DesignSystem/AtumKitAppSupport.swift`:

- `View.atumSoftScrollEdges()` is the app's single edge rule
  (`.scrollEdgeEffectStyle(.soft, for: .vertical)`). `atumDesign(visual:)`
  now calls it.
- `atumSheet(isPresented:|item:)` and `atumFullScreenCover(isPresented:|item:)`
  wrap the system presentations and apply `atumSoftScrollEdges()` to the
  presented root. Nothing else about the presentation changes, including
  detents, background and environment. A view's own style still wins (innermost).
  Every `.sheet(` and `.fullScreenCover(` under `ios/App` was renamed
  mechanically. Popovers were not.
- `UIScrollView.atumSoftScrollEdges()` and
  `UIView.atumSoftScrollEdgesInSubviews()` are the UIKit twin. They set
  `topEdgeEffect.style` and `bottomEdgeEffect.style` to `.soft`.

New code cannot miss the seam. `tests/test_scroll_edge_seam.py` (run by the
public-client design-lint step) fails on:

- a bare `.sheet(`/`.fullScreenCover(` under `ios/App`
- a `.hard`/`.automatic` scroll edge, `UINavigationBarAppearance`,
  `configureWithOpaqueBackground` or `toolbarBackground(.visible`
- a file that builds a `UIScrollView`/`PDFView`/`UITableView`/`UICollectionView`
  without calling `atumSoftScrollEdges`

No other visual changes. Bars, grounds, headers and the contrast audit are as
they were.

## Runtime proof: the scroll-edge probe

The Debug-only `ScrollEdgeProbe` (`AtumMobileApp.swift`) runs with
`-AtumUITestScrollEdgeProbe` and `-AtumUITestProbeDir`. Twice a second it
writes the UIKit-resolved `topEdgeEffect.style` of every vertical scroll view
that has a top safe area (that is, one under a bar) to `scroll-edges.txt`.
`AtumUITestCase.assertSoftTopEdges` keeps a screenshot (`hdr2-edge-<surface>`)
and fails on any `hard` or `automatic` entry. It logs `MEASURE hdr2.edge …`.

| Test | Surfaces |
| --- | --- |
| `HomeShellUITests/testEveryTabSettingsAndAPushedChatKeepTheSoftTopEdge` | Chats, Discover, Drive, Team Space tabs; Settings sheet; a Settings page pushed in it; a chat pushed from the roster |
| `ChatInfoUITests/testTranscriptAndInfoSheetKeepTheSoftTopEdge` | transcript; chat info sheet |
| `PhoneModelPickerCatalogUITests/testThePickerKeepsTheSoftTopEdge` | model picker sheet |
| `StoreCommerceUITests/testCatalogAndItemSheetKeepTheSoftTopEdge` | Discover catalog; Store item sheet |
| `DriveRevampUITests/testFolderAndGalleryKeepTheSoftTopEdge` | Drive root; pushed folder; gallery picture; gallery PDF (PDFKit) |

**Assumption to confirm on the first hosted run:** SwiftUI's
`scrollEdgeEffectStyle` is expected to land on the backing `UIScrollView`'s
`topEdgeEffect.style`. If every surface reads `automatic`, including the
transcript (whose soft edge LOOK-EDGE verified by eye), the probe cannot see
SwiftUI's style on that OS. In that case fix the probe, not the app.

## Verification (local)

- `python3 -m unittest tests.test_scroll_edge_seam`: 4 tests, OK.
- `python3 scripts/design_lint.py`: OK. `python3 -m unittest
  tests.test_design_lint tests.test_ios_project_sources`: 16 tests, OK.
- `xcrun swiftc -parse` on all 41 edited Swift files: no errors (syntax
  only).
- No xcodebuild, simulator or `swift test` run: swap use stayed above 7 GB,
  over the 6.5 GB limit. The App target is not in the Swift package, so
  `swift test` would not cover it anyway. The hosted lane check is the first
  compile.

Hosted runs for the coordinator:

- App build (compile proof), the PR's `App target and AppTests` job.
- UI: `HomeShellUITests`, `ChatInfoUITests`, `PhoneModelPickerCatalogUITests`,
  `StoreCommerceUITests`, `DriveRevampUITests`. Focused selectors are the five
  methods in the table above.

## Open

- **Visual check on device.** Check the assistant card's model picker,
  routines, Select Text, the media viewer and a Drive PDF. Each shows the soft
  fade under its bar, not a band.
- **If the owner still sees a ledge on a tab root** after this build (HDR1 and
  HDR2 both say soft there), the probe log for that tab
  (`MEASURE hdr2.edge chats …`) settles whether UIKit holds `soft`. If it does,
  the band is drawn by something else, not by the scroll edge.
