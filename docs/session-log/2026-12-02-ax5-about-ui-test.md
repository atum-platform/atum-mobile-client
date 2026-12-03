# AX5 About-editor UI test, 2026-12-02

Follow-up AX5-ABOUT from `atum-platform/atum-mobile#50`.

Hosted runs 46792699423, 46797944886, and 46806272745 reached the
reopened editor but eventually lost the scroll-container match. The
recording from 46792699423 shows the software keyboard remained open
without the keyboard toolbar. The old hint-search gestures started over
the keyboard, and a later downward drag could pull the sheet closed.
Run 46801408297 timed out acquiring the app's launch assertion.

The UI test now scrolls in the editor gutter above the current keyboard
frame and checks the entire length hint is visible. It retains the saved
personality, cross-device purpose, conflict, localized hint, and write-count
checks. The test rejoins the hosted suite through `ui-tests.yml`.

Verification uses the workflow's exact method selector on hosted macOS.

The first verification run, 46925219627, built and ran the method. It reached
the hint check, but the gesture at `(12, 529)` was still in the keyboard's
glass above its reported keys. The next revision leaves room for the glass
and anchors the gesture to the form padding beside the purpose field.

The second run, 46943834373, scrolled the form, but the focused long purpose
still filled the viewport. The same recording shows the hint immediately
above Personality when opening via that row. The test now closes the editor
after verifying Edit opens on Purpose, then reopens it on Personality to
verify the full hint and its Vietnamese text after the rebased save.

## Home roster audit contrast

Hosted runs 46967397133 (PR 137, UI shard 1) and 46921611504 flagged
the Search control's AX5 timestamp and unread count as one SwiftUI
contrast node. The exported element and app screenshots show the text on
two backgrounds. The action log places the node at (16, 361, 337, 59) pt
and gives it the covered roster's message preview as its label. The test
matches the frame to the lower line of Lan's visible search result and
records the exception only when the time against the row and the count
against the pill each reach 4.5:1.

The Swift measurement returned 5.45:1 and 16.86:1 on the exported
screenshots. Edited copies with either text run below AA or the count
invisible were rejected. Xcode 27 built the arm64 simulator UI-test
bundle with `build-for-testing`. The change is confined to UI tests.

## 2026-12-03 05:3x UTC: merged main after #138

#138 (120-min UI shard limit + covered-roster fix) merged first. `HomeShellUITests.testHomeSearchRosterMatchAccessibilityAuditControl` conflicted: main asserts the search row is hittable and the covered roster row is unreachable; this branch keeps the AX5 roster-metadata contrast handler on the audit. The resolution keeps both. Verified with `swiftc -parse`; hosted UI shards verify the rest.
