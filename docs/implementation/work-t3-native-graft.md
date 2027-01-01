# Work tab: native T3 graft host (REQ-T3-MOBILE-LITERAL-GRAFT-01)

The personal Work tab hosts T3 Code's own React Native mobile app through
`expo-brownfield`. Until the generated runtime is linked, the tab keeps the
web graft (`WorkT3WebGraftView`), which stays in the tree as the fallback.

## Layers

| Layer | File | Role |
| --- | --- | --- |
| Lifecycle (P1-G) | `ios/Sources/AtumNativeAPI/WorkGraftLifecycle.swift` | Owner fence, cleanup marker, runtime disposal, fail-closed wipe |
| Peer bridge (P1-A) | `ios/Sources/AtumNativeAPI/WorkPeerBridge.swift` | Mac discovery and lazy, generation-fenced credential issuance |
| Host bridge (P1-D2) | `ios/Sources/AtumNativeAPI/WorkGraftHostBridge.swift` | Message wire to JS, chrome state, link policy, reconnect evidence |
| Controller (P1-D2) | `ios/Sources/AtumNativeAPI/WorkGraftController.swift` | Composes the three; what the Work tab draws |
| Storage adapter (P1-D2) | `ios/Sources/AtumNativeAPI/WorkGraftSystemStorage.swift` | Container-scoped files, T3-scoped Keychain, host-only cookies |
| expo-brownfield seam | `ios/App/Work/AtumWorkHostBridge.swift` | `ReactNativeHostManager`, `ReactNativeViewController`, `BrownfieldMessaging` |
| View | `ios/App/Work/WorkT3NativeGraftView.swift` | Account-level states, Safari sheet, link notices, tab-bar hiding, Atum's root header |

Every rule sits in `AtumNativeAPI` and is covered by SwiftPM tests
(`WorkGraftHostBridgeTests`, `WorkGraftControllerTests`,
`WorkGraftSystemStorageTests`, `WorkGraftLifecycleTests`, `WorkPeerBridgeTests`).
The app file is only the expo-brownfield seam.

## Activation

`AtumWorkHostBridge.swift` guards the runtime with
`#if canImport(AtumWorkMobile)`. `AtumWorkMobile` is the framework
expo-brownfield generates; it imports `ExpoBrownfield` only internally, so the
guard names the generated module. The default project still uses the web
host, including Mac priority. A release with the verified framework linked
to the app target resolves `WorkGraftNativeLink.host` and mounts
`WorkT3NativeGraftView`. Keep the framework out of extension targets.

The bundle must ship `storageManifest.json`. Missing inventory keeps Work
locked until the runtime and its cleanup instructions can be verified.

## Personal and Company Work

Personal Work now needs just one account read. `MobileWorkStore` sends
`x-atum-capabilities: 1` to `/api/matrix/v1/me` through `NativeDomainClient`.
The client reconciles the OIDC account. Repeated sign-in and shell callbacks
share one in-flight request. Offline, sign-out or a client change retires it
before the next owner can see its answer. No phone enrollment is required.
The old phone routes, signer, polling and thread store have been retired.
The three frozen fixture packs remain pinned.

The host shares the current tab bar, Company pages, theme and Matrix SDK.
Company Work still owns its approval flow. Account deletion keeps the
previous hashed pending-wipe key so a failed key deletion is retried after
an upgrade. Devices & Macs still offers Mac priority from either host.

| State | Navigation and access | Local Work data |
| --- | --- | --- |
| Starting or missing a capability result | Wait for a verified personal account and entitlement | Preserve the owner fence |
| Offline, failed lookup or identity mismatch | Withdraw the tab and reject stale replies | No inferred deletion |
| Signed-in beta account with an entitled relay | Allow the personal tab for this installation only | Check the fence before mounting |
| Sign-out recovery in progress | Invalidate the bridge generation synchronously and dispose the runtime | Keep the fence, drafts and outbox until the final receipt check |
| Recovery interrupted | Require a fresh binding and capability decision | Only the same installation can reopen its data |
| Confirmed denial, account switch, fence or committed sign-out | Retire access even if preflight is still stopping | Record the cleanup marker before wiping and verifying the inventory |
| Cleanup failed | Keep Work locked, including for another account | Retry from the marker or require a relaunch |
| Company space selected | Keep Company navigation independent | No owner change |

The owner token is scoped to the random installation generation minted on
explicit sign-in. An app update keeps it. The host records validated tunnel
origins before disclosing them to the runtime.

## Verification

Run `python3 -m unittest discover -s tests` from the repository root and
`swift test --filter 'Work|PhoneApproval|Company|TeamSpace|AtumCopyTable|MultiMac|SpaceShellState|SessionLifecycle'`
from `ios`. Keep `docs/contracts` in the checkout for the Company board
greetings. Exercise the linked runtime separately on a phone. Check that
choosing Your Macs, reconnecting once, opening Devices & Macs and switching
to Company all preserve navigation. Test automatic connection independently.

## Wire contract (JS `apps/mobile/src/atum/hostBridge.ts`)

- JS to native requests `{id, op, generation}`: `peers.get`,
  `peers.issueCredential {deviceServiceId, environmentId, reason}`.
- Native replies `{replyTo, generation, payload}`.
- Native pushes: `peers.snapshot`, `account.teardown {id}`,
  `peers.probe {id, deviceServiceId, environmentId}`,
  `chrome.update {bottomTabBarInset, topHeaderInset}`, `chrome.search {query, active}`,
  `chrome.action {action}`.
- JS events: `peers.requireReconnect {deviceServiceId, environmentId}`,
  `account.teardown.ack`, `peers.refresh`, `transport.failed`,
  `account.cleanupRequired {reason: owner_mismatch}`, `link.open {url, target}`,
  `chrome.state {depth, keyboardVisible}`,
  `chrome.rootState {canNewTask, canNewProject, activeTab, connectionBanner}`.
- `initialProps`: `contract` (`atum.work.host/1`), `generation`,
  `ownerToken`, `bottomTabBarInset`, `topHeaderInset`, `nativeRootHeader: true`.
  No secret and no account identifier.
- Every tunnel origin is recorded in the lifecycle fence before a snapshot or
  credential carrying it reaches JS; if recording fails, nothing is sent.

A reconnect confirmation names the Mac and applies only to the pending
request. The native prompt expires after 40 seconds. The JS user reconnect
request allows 60 seconds. Leaving Work or revoking access cancels a pending
confirmation.

## Tab bar

Hidden while T3 reports `depth > 0` or the keyboard is up, only while Work is
the selected tab and the runtime is mounted. Switching tabs, teardown and
`depth == 0` restore it. `RootTabs` receives the same value
(`workHidesTabBar`) for its iOS 26.2 fallback.

## Root header (REQ-WORK-NATIVE-CHROME-NORMALIZATION-01)

Work's root wears the same `PhoneRootHeader` as Drive and Discover, not a copy:
`SpaceSwitchPersonFace`, `HomeSearchField`, `PhoneRootHeaderPreferences`, then "+"
(`PhoneRootHeaderGlyph` on `PhoneRootHeaderGlass`). `nativeRootHeader: true` tells
JS to draw no header, logo or "Work" title of its own at depth 0.

- **Visibility.** Mounted: only while Work is selected and `depth == 0`
  (`WorkGraftChromeState.showsRootHeader`). The keyboard hides the tab bar but
  never the header, whose own field may have raised it. Not mounted (connecting,
  cleanup, locked): always, without "+", so Team Space and Settings stay reachable.
- **`topHeaderInset`.** The header row's measured height *below* the system's top
  safe area, 0 at `depth > 0`. JS adds it to its own `insets.top`. Both insets are
  clamped to 0...200 and rounded to the half point (`WorkGraftWire.inset`), as in
  `chrome.ts`. The runtime view sits behind the `safeAreaBar` rather than inside
  it, so the bar never widens the safe area T3 reads and is not counted twice.
- **`chrome.search`.** One line, at most 512 UTF-16 units, sent on change only.
  `active` is true while the field is edited or holds text. Cancel, leaving the
  tab, a teardown and another account clear it. A pushed result keeps the query.
- **`chrome.action`.** `newTask`, `newProject`, `openEnvironments`, `openSettings`.
  Sent only after the first `chrome.rootState` of the generation. Until then
  Preferences and "Your Macs" open Atum's Settings › Devices & Macs instead.
- **`chrome.rootState`.** Absent or null fields default to false, "" or none; a
  field of the wrong type drops the message, as does a foreign generation. The
  first report also makes native repeat `chrome.update` and any search, which a
  bundle that was still loading would have missed. `connectionBanner` (first 200
  units) titles the menu's Macs section.

**JS must send `chrome.rootState` once its root is listening**, even when
everything is false. Without it "+" cannot start a task.

## Links

`link.open` goes through `WorkGraftLinkPolicy`: local and private-network
hosts show "Previews open on your Mac"; purchase hosts and commerce paths show
the held-link line (`LinkPolicy`); other web links open in
`SFSafariViewController`; other schemes are dropped.

## Known gaps (cross-lane follow-ups)

- "+" reuses locked strings ("Start task", "Create project", "Your Macs",
  "Devices & Macs"). "Create project" also covers opening an existing repo; the
  copy owner may want strings of its own for New task and Add project.
- The root header over the real runtime (inset, touches, VoiceOver order) still
  needs a look on the release Mac or a phone.
- The JS `storageManifest.json` should list `Library/Caches/t3-upload-*`,
  `tmp/t3-save-*` and `tmp/t3-preview-*`. The host already unions them
  (`WorkGraftStorageManifest.verifiedTemporaryPrefixes`).
- `requiresRelaunchAfterDisposal` is false. If G0.14 cannot prove that
  `cleanupPreviousInstance()` releases the runtime, set it to true;
  the "Reopen Atum to use Work" state is already wired.
