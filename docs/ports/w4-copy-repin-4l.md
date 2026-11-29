# Wave 4l chat parity export repin

The iPhone imports desktop `a0e27fd70c15ab741295288bc5b1e89d71e872bd`, the merge
commit of desktop PR #196 (same tree as its head `e9b1562b`), with `scripts/import-design-exports`. The manifest SHA-256 is
`3c52af7932f3923bbcda294c176c3417bc5259a3d8777ebd3a2ae208adab94c0`.
This revision includes waves 4m and 4n. The catalog and copy contract grow
from 4,229 to 4,360 keys. The comparison found zero removed keys and zero
changes to retained parameter contracts. Seven retained strings were
refreshed for Discover. The Vietnamese tab and Protons settings row now
read `Khám phá`, which the two Home shell UI assertions expect.

**Pending pin move.** After desktop #196 merges, the coordinator should
import its merge commit and change the revision assertion in
`tests/test_copy_keys_in_pin.py`. Confirm the manifest SHA-256 and 4,360-key
count match this import.

## Chat copy reads

- Home uses `src.matrix.roster-message-results-copy.copy.*`. `searched.one`
  and `searched.other` become `searched`, and `phone.deviceChats.one` and
  `phone.deviceChats.other` become `phone.deviceChats`. `skipped` also takes
  a count through the exported plural contract. `AtumCopy` selects the
  `.count=0` and `.count=1` variants. `LiveDesign.text(_:words:)` supplies
  numeric count arguments and the text argument for `phone.earliestMatch`.
  The search words and the zero, singular, and plural samples matched the
  old copy in all five locales.
- Phone trust reads the 4l keys directly. The unnamed requester uses
  `shared.matrix-phone-trust-copy.copy.incomingBody.device=null` and passes
  an empty string to satisfy the nullable argument contract. The other 13
  remaps below use existing pinned wording, as specified by the desktop
  export. The 21 remaining leaves retain their phone-trust key names.
- S15 reads all seven `src.matrix.room-upgrade-copy.copies.*` keys
  directly. The export matches the old fallback in every locale. The Swift
  contract test now checks the pinned phrases for `moved`, `open`, `join`,
  `unconfirmed`, `unavailable`, `continues`, and `earlier`.

| Former phone-trust leaf | Pinned key |
| --- | --- |
| `confirmWaitingBody` | `src.matrix.security-copy.copies.waiting` |
| `useKeyInstead` | `shared.matrix-approval-copy.copies.useKey` |
| `incomingTitle` | `src.matrix.security-copy.copies.request` |
| `confirmedToast` | `src.matrix.security-copy.copies.done` |
| `notConfirmedTitle` | `src.matrix.security-copy.copies.cancelled` |
| `peerCancelledBody` | `shared.matrix-approval-copy.copies.declined` |
| `timedOutBody` | `shared.matrix-approval-copy.copies.timeout` |
| `unavailableBody` | `shared.matrix-approval-copy.copies.slow` |
| `keyTitle` | `src.matrix.security-copy.copies.recoveryTitle` |
| `verifyFirstBody` | `src.matrix.security-copy.copies.thisMacUnverified` |
| `retryNotReady` | `src.matrix.security-copy.copies.error` |
| `readyBody` | `src.matrix.security-copy.copies.readySetUp` |
| `keyNotSaved` | `src.matrix.security-copy.copies.recoveryOff` |

## Recovery copy for the next desktop export

- `src.matrix.mobile-copy.mobilePhoneCopy.recoverySignOutWait`
- `src.matrix.mobile-copy.mobilePhoneCopy.recoverySignOutWaiting`

`RecoverySheets.swift` already checks `design.copy.contains` separately
for each key. Its English button label and message continue to serve as
fallbacks. Both keys are in `PENDING` until the desktop export supplies
them.

## Verification

| Local check | Exit | Result |
| --- | --- | --- |
| `python3 scripts/import-design-exports --verify` | 0 | Matches the pinned manifest. |
| `python3 -m unittest discover -s tests -p test_import_design_exports.py` | 0 | 8 tests passed. |
| `python3 -m unittest tests.test_copy_keys_in_pin` | 0 | 7 tests passed. |
| `python3 -m unittest discover -s tests` | 1 | 89 tests, 3 failures, 34 errors, 7 skipped. The starting commit had the same failures and errors plus the copy-key pin failure fixed here. |
| `python3 scripts/design_lint.py` | 0 | No design lint drift. |
| `git diff --check` | 0 | No whitespace errors. |

The outbound guard runs against the committed head with
`python3 scripts/public_guard.py --base origin/main --head HEAD`.
Hosted Swift and iOS checks still need to compile the readers and run the
search, trust, room-upgrade, and Discover assertions.

## Pin moved to the #196 merge commit (29 Nov)

Desktop #196 merged as `a0e27fd7` after all 29 checks passed on `e9b1562b`. The two commits have identical trees, so `scripts/import-design-exports a0e27fd7 --source ~/projects/atum-desktop` changed only `atum-design.lock`'s revision; the manifest SHA-256 is unchanged (`3c52af79…`). `--verify` exits 0, and `tests/test_copy_keys_in_pin.py` now expects the merge commit.
