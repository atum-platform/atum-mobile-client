# REQ-MOBILE-CRASH-SENTRY-AND-BOARD-NAV-01 review

Reviewed 04e54d6d against b0705b9c. The Swift 6 simulator compiler emitted
both Objective-C window accessors with MainActor isolation. The getter
reads existing scenes and the setter stores a weak reference. The Board
selection path does not change space. New entries, restores and room
opens continue to use fresh confirmation.

Clearing only snapshots on refusal left the old company selected and its
rooms available to Home search. Reuse the list-removal path to quarantine
rooms and drop channel, conversation and snapshot data. A list denial
or terminal 401 is retryable on the next directory read. A snapshot
refusal, wrong company ID or inactive viewer removes only that company.
A wire downgrade still hides the feature. The leave journal loads before
saved-space restore, and replay uses the original server list so local
filtering cannot acknowledge a leave.

Focused Swift 6 checks on the iOS 26 simulator target covered the changed
methods, router, diagnostics and app test cases with unrelated dependencies
stubbed. SwiftPM does not run the app target. Verify the installed app on
lock, foreground return and Board navigation in the release lane.
