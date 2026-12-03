# Hide the covered roster from the search audit

Board run 46921611504 reached the end of its UI suite and failed because the AX5 search audit reported contrast on Luna’s preview. Luna does not match the Lan query. The full-screen search left the roster mounted so dismissing it restores the same scroll position, but XCTest could still inspect text from under the overlay. Fade the covered roster out and disable hits while search is open. The audit still checks the visible search screen and asserts that Lan is reachable and the covered Luna row cannot be reached.

On the mini, XCTest still enumerated the covered list node through its native cell wrapper after the roster was hidden. Apply accessibility hiding to each covered row and check whether it can be hit while retaining the full contrast audit.
