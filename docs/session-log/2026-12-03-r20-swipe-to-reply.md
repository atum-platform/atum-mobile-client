# R20 swipe-to-reply regression

Hosted iOS 26.2 UI shard 0 at `e7ee8093` passed the edge-back swipe and
menu-reply tests. The interior swipe targeted `message.body.chat.actions.0002`
and moved 240 points to the right. The reply chip never appeared and the
transcript disappeared after that first drag.

The XCResult's synthesized event starts at `(107.5, 200.5)` and ends at
`(347.5, 200.5)` in a 390 × 844 point window. The matching screen recording
shows the answer in the same visible position at 11.763 and 16.747 seconds,
with the drag starting over its text. At 17.077 seconds the chat starts
dismissing, and at 17.120 seconds the scripted root is visible. The failure
hierarchy has no transcript or reply chip. The stable target and horizontal
path identify the system content back swipe as the winner inside the bubble.
The attachments contain no UIKit recognizer state trace, so the precise
reason the reply pan lost remains unconfirmed.
[Hosted test run and artifact](https://github.com/atum-platform/atum-mobile-client/actions/runs/47074911582/artifacts/15710000097)

The bubble pan now defines the failure dependencies through UIKit's
recognizer overrides. It yields to the navigation controller's edge pan and
has priority over that controller's full-width content pan. The existing
direction and edge filters still decide whether the reply pan accepts the
touch. The UI test verifies that its starting point is in the visible
transcript, fixes both ends of one drag to the window, and checks that the
reply chip previews the selected answer, the transcript stays open, and no
menu appears. The companion edge test still requires the chat to close
without a reply.
[UIKit gesture failure requirements](https://developer.apple.com/documentation/uikit/preferring-one-gesture-over-another)

The Swift 6 iOS Simulator SDK type-check passed for the changed recognizer
and both swipe test methods in an isolated harness. Seven existing pure
swipe and emoji rule cases passed in a standalone XCTest run, including the
vertical-direction and leading-edge cases. The design linter, 24 repository
lint and source tests, and `git diff --check` passed. The full app UI tests
remain pending while the capture worker owns the local build lock. Run the
two swipe cases and the transcript scroll coverage on the assembled revision
to verify runtime arbitration.
