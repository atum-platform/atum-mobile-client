# P0-iOS-A: Ignored people error, retry and unignore-failure states

Step 1 (`511655aa`) replaced the permanent DM/group creation latches and added `IgnoredPeopleLoad`, `IgnoredPeopleState` and `IgnoredPeopleController` (`ios/App/Account/IgnoredPeopleState.swift`). No view used the controller yet.

Step 2 binds `IgnoredPeopleList` to `IgnoredPeopleController`. The view used to collapse a `nil` read from `actions.ignoredPeople` into `[]`. Offline, signed-out and failed reads therefore showed "No one is blocked". A `false` result from `setIgnored` was dropped without feedback. The view now has four states:

- `.loading`: the existing `AtomWait` row (`account.ignored.loading`).
- `.failed` (nil read or missing action): `security-copy.copies.error` (`account.ignored.failed`) with a bordered capsule `security-copy.copies.retry` button (`account.ignored.retry`) that reloads. This is the same `AnyLayout` row as the failed-devices row in `AccountSettingsDetail`, and it stacks vertically at accessibility Dynamic Type sizes. It uses no glyph-column inset because these rows have no glyph column.
- `.loaded([])`: the existing `moderation-copy.copies.empty` (`account.ignored.empty`). It appears only when the read actually returned an empty list.
- `.loaded(people)`: the existing rows. Every Unblock button is disabled while any unignore is in flight. A failed unignore keeps the row and shows `conversation-copy.copies.error` (`account.ignored.unignore.error`), matching desktop `ignored-people.tsx`.

All copy keys already exist in `ios/Vendor/AtumDesign/Localizable.xcstrings`. No keys were added.

Verification: `python3 scripts/design_lint.py` passed with 552 baseline findings. Its existing note about `MediaViewer.swift` is unrelated and was not changed. `xcodebuild build-for-testing` on the `AtumMobileStateTests` scheme for the generic iOS Simulator (arm64, no signing, throwaway DerivedData that was deleted afterwards) printed `TEST BUILD SUCCEEDED` with no warnings in `IgnoredPeopleList.swift`. Step 1's `AccountSettingsStateTests` cover the controller's state logic. The view states have not yet been checked visually on a simulator.

Follow-ups: `ios/App/Chat/ChatMenuModel.swift:47` still maps a nil ignored-people read to `[]`. It was out of scope for this step.
