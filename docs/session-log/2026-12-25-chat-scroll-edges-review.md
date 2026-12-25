# Chat scroll edges on iOS

Reviewed REQ-CHAT-BOTTOM-LEDGE-LIQUID-GLASS-01 at `4dbd28d2` against
`92b5f349`. The navigation bar and the composer need space for the native
soft edge. Expanding the collection through the container safe area also
lets it extend under a SwiftUI sibling whose height UIKit can miss. A
positive bottom inset alone can represent just the home indicator.

Measure the vertical overlap between the readable SwiftUI viewport and the
expanded collection. Both respect the keyboard. The controller subtracts
the inherited UIKit safe area and sets only the remaining overlap through
`additionalSafeAreaInsets`. This keeps automatic content adjustment and the
existing follow, reading anchor and search calculations on one set of
insets. The jump pill, notices, search and composer share the original bar.
No extra drawing or keyboard observers are involved.

The debug probe marks the transcript by its accessibility identifier. The
scripted test waits for that sample, compares the safe edges with the bar
and composer frames, and checks the latest row and both soft styles.
Existing top-only callers still accept the old probe format.

Local checks cover Swift 6 parsing, focused app and UI test type checking
for the iOS 26 deployment target with the 27.3 Simulator SDK, chat package
tests, the Python source checks, design lint and public guard. An isolated
check exercised the parser and 21 inset transitions. This host has no
Simulator runtime. Hosted UI tests and a visual check while scrolled up
with the jump pill visible remain necessary before release.
