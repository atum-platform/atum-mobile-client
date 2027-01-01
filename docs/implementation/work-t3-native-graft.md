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

## Integration check

The host shares the current tab bar, Company pages, theme and Matrix SDK
selection. Native Work reports which chrome to hide only while selected.
The two host paths use the same personal entitlement. Opening a Company
space must keep its own navigation and approval flow.

For this integration, `python3 -m unittest discover -s tests` passed 111
checks. The 22 changed Swift files passed `xcrun swiftc -frontend -parse`.
The Xcode project passed `plutil -lint` and its host source entries matched
the XcodeGen delta from `ios/project.yml`. These checks cover source and
project wiring. Verify the linked runtime separately on a phone.

The bundle must ship `storageManifest.json` (P1-B inventory). If it is
missing, the lifecycle refuses to mount and Work stays locked (fail closed).

## Account rules

- Owner token: SHA-256 of the installation generation (a random UUID minted at
  each explicit sign-in), formatted as a v4 UUID
  (`WorkGraftAccess.ownerToken(installationGeneration:)`).
- `LiveAppModel.syncWorkGraftAccess()` runs from every `resetMobileWorkStore()`
  call (sign-out preflight, account switch, fence, domain-client change) and
  on each change of `workGraftAccessKey` (sign-in, entitlement, beta, fence).
- Sign-out, account switch, fence and a known loss of `work_relay` dispose the
  runtime and wipe T3 storage. Unknown capabilities (offline, rebinding) never
  wipe: they keep the decision for the same owner and only lock out a
  different owner. A fresh process does nothing until the account is signed in
  and its capabilities are known; mounting then checks the owner fence.
- An owner-matched negative response from discovery is reported before the
  app loses the distinction between a denial and an unavailable response.
  A missing capabilities document alone does not authorize a wipe.
- Switching company space does not touch the graft.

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

P1-D1 answers `peers.probe` with `{kind, event}` for a current recovery or
`{kind: "ambiguous"}`. A revocation can arrive before the first snapshot.
A Reconnect tap is single-use and expires after two seconds. If VoiceOver
activates a control without a touch or JS preflight takes longer, a native
Reconnect button names the Mac and authorizes only the pending request.
The prompt expires after ten seconds, before the JS request timeout.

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
