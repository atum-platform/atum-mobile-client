# Personal Work copy and presentation coverage

After the retired RD-7 personal Work views (`WorkTabRootView`,
`WorkThreadDetailView`, `WorkApprovalAndQuestionViews`) were removed in favor
of the single-client web and native T3 hosts, `MobileWorkPresentation`,
`WorkPendingCopy`, and `WorkCopyResolver` were trimmed to the live personal
Work surface only.

All surviving copy remains unchanged across all five locales
(`en`, `vi`, `ja`, `zh`, `zh-Hant`), NFC-normalized, and covered by
`MobileWorkPresentationTests` and `WorkPendingCopyTests`.

## Summary

| Surface | Before | After | Retired |
| --- | ---: | ---: | ---: |
| `MobileWorkPresentation.PinnedKey` | 43 | 12 | 31 |
| `WorkPendingCopy.Key` | 177 (175 JSON + 2 inline) | 39 (all JSON) | 138 |
| Localized strings in `WorkPendingCopy` | 885 | 195 | 690 |
| Parameterized `WorkPendingCopy` keys (`%1$@`) | 23 | 8 | 15 |

## Surviving `MobileWorkPresentation` surface

- `PinnedKey` (12 cases):
  - `work`: `RootTabs` (`.work` tab title), `WorkT3WebGraftView` (fallback host label)
  - `offline`, `refresh`, `rateLimited`: `WorkT3WebGraftView`
  - `loading`, `tryAgain`: `WorkT3WebGraftView`, `WorkT3NativeGraftView`
  - `search`, `cancel`, `dismiss`: `WorkT3NativeGraftView`
  - `reconnect`, `signOutPendingTitle`, `linkHeld`: `WorkT3NativeGraftView` (also
    pinned in `scripts/design-ship-policy.json` `keepKeys` and verified by
    `tests/test_copy_keys_in_pin.py`)
- `Argument` (`.text(String)`), `Text` (`.pending`, `.pinned`, `pendingString(locale:)`),
  and `fill(_:_:)`
- `Tone` (`.neutral`, `.attention`, `.active`, `.success`, `.danger`):
  `WorkT3WebGraftView`, `WorkMacPriorityView`, `WorkCopyResolver` (`kitRole`, `WorkStatusChip`)
- Time and locale helpers: `localeIdentifier(_:)`, `parseTimestamp(_:)`,
  `relativePhrase(for:now:language:)`, `lastSeen(_:now:language:)` (drives the
  `hostLastSeen` footnote in `WorkT3WebGraftView`)

Retired from `MobileWorkPresentation`: `Notice`, `.count(Int)`, `.diffSummary`,
`updated`, `lastUpdated`, `durationPhrase`, `workedFor`, count/badge/pairing
formatters, thread/group/filter/search helpers, `HostPhase`/`ListPhase`/`RootState`/
`EmptyContent`, `DetailPhase`/work-log/role helpers, approval/question/reply
state machines and evidence rows, D-3 draft helpers, and `AccessibilityID`.

## Surviving `WorkPendingCopy.Key` coverage (39 keys)

| Consumer | Count | Keys |
| --- | ---: | --- |
| `WorkT3WebGraftView` (web host; 2 shared with native host) | 19 | `hostOnline`, `hostAsleep`, `hostLastSeen` (`%1$@`, via `MobileWorkPresentation.lastSeen`), `emptyNoMacTitle`, `emptyNoMacBody`, `emptyMacOfflineTitle` (`%1$@`), `emptyMacOfflineBody`, `emptyMacAsleepTitle` (`%1$@`), `emptyMacAsleepBody`, `hostRestrictedTitle` (`%1$@`), `hostRestrictedBody`, `errorMacUnreachableTitle` (`%1$@`), `errorMacUnreachableBody`, `errorPhoneOfflineTitle`, `errorPhoneOfflineBody`, `errorFeatureUnavailableTitle`, `errorFeatureUnavailableBody`, `errorGenericTitle`, `errorGenericBody` |
| `WorkT3NativeGraftView` (native host, additional keys) | 10 | `searchPrompt`, `hostsSectionTitle`, `actionStartTask`, `graftSignOutFinishingTitle`, `graftSignOutFinishingBody`, `graftSignOutIncompleteBody`, `graftRelaunchRequiredTitle`, `graftRelaunchRequiredBody`, `graftPreviewOnMacTitle`, `graftPreviewOnMacBody` |
| `WorkMacPriorityView` | 1 | `executionBadgeMac` |
| `AtumCopyTableTests` | 1 | `groupNeedsYou` |
| Remaining P1-E locked graft copy pack (`REQ-T3-MOBILE-LITERAL-GRAFT-01`) | 8 | `graftSignedOutTitle` (`%1$@`), `graftSignedOutBody`, `graftVerifyFailedTitle` (`%1$@`), `graftVerifyFailedBody`, `graftDiagnosticCode` (`%1$@`), `graftClockSkewTitle`, `graftClockSkewBody`, `graftOpenOnMac` |

## Untouched sibling surfaces

- Company Work (`CompanyWorkPendingCopy`, `CompanyWorkCopyResolver`)
- Phone Approvals (`PhoneApprovalPendingCopy`, `PhoneApprovalCopy`)
- Multi-Mac priority copy (`MultiMacCopy`) and `AtumNativeAPI`
- Vendored design export (`ios/Vendor/AtumDesign`) and `scripts/design-ship-policy.json`
