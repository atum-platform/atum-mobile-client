# UI test repairs for PR #142

## Shard 0 · Shared collections

Hosted UI shard 0 failed `SharedCollectionsUITests.testPersonPreviewSeeAllAndPhotoViewer`
at the first file row after the media preview screenshot. The row was in the
accessibility hierarchy. Ten full-application swipes alternated up and down
as the row overshot the helper's top and bottom margins. The other four
methods in the suite passed on that run.

The test now drags in the scroll container's gutter, using the chat info list
for previews and the pushed media scroll view for pagination. Steps are bounded
and shrink as the row approaches the center of the usable area. The caller
supplies the search direction when a lazy row has yet to enter the hierarchy.
At the scroll limit the helper still accepts a stationary, hittable target
within the viewport. Preview counts, screenshots, pagination, viewer, and
the empty, partial, retry, and offline checks remain covered.

## Shard 1 · New assistant setup

Hosted UI shard 1 failed `HomeShellUITests.testNewAssistantShowsCloudDisclosureAndKeepsTheSameSetupRunning`
after successfully revealing the cloud disclosure. Six right-edge drags could
not bring the name field back into the visible area above the keyboard and
pinned Create button.

The test now enters the unused name at the top of the form, then reveals the
disclosure and submits through the pinned button. The first local run reached
Retry, but XCTest could not inspect the name while the resized sheet had its
row unloaded. The test now uses bounded drags in the form's left gutter after
the sheet resizes to locate the row and check that it is disabled before tapping
Retry. Create and Retry must still send the same name.
Duplicate refusal stays covered by `testADuplicateNameIsRefusedBeforeAnythingIsCreated`.

## Verification

- Swift parsed the changed UI test files and `git diff --check` passed.
- On an iPhone 16e simulator running iOS 27.0 under the shared build lock,
  `build-for-testing` succeeded. The exact shared collections test passed in
  116.045 seconds. One gutter drag reached the first file row, and the test
  completed pagination and captured the photo viewer (`exact.xcresult`).
- The other four `SharedCollectionsUITests` methods and the assistant
  duplicate-name rejection test passed on the same simulator (`related.xcresult`).
- The rebuilt exact assistant setup test passed in 129.282 seconds. It revealed
  the disclosure, used the pinned Create button, reached the disabled name
  field with one gutter drag after Retry appeared, and verified both submissions
  used the same name (`assistant-final.xcresult`). The simulator shut down after
  the locked run.
- The public guard passed against `origin/main` for the staged repair.
