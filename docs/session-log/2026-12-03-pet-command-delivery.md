# PET-CMD on iPhone

The r19 Actions popover could drop Wave, Sit, and Lounge. The button set
`actionsPresented` to false and immediately sent the command, while the
driver still held the previous SwiftUI input. The engine treats the open
menu as a motion pause and consumes the command in that state. The later
input update could resume roaming but had no command to play.

Desktop at design pin `1675822c` closes the menu and publishes the command
batch together (`apps/desktop/src/matrix/pet/actions.ts`, `gesture`). The
phone driver now clears the menu pause before the command beat. The next
SwiftUI input update agrees with the driver. Reduce Motion, away, and work
still take precedence. The engine retains desktop's `wave`, `waiting`, and
`lounging` poses and the 1.8-second command dwell.

The four bundled sheets in r19 integration `79d959e2` match those on the
implementation base `7166bac6`. All four WebP digests matched the pinned
catalog. Every sheet has four distinct waving frames and at least three
distinct frames each for waiting and lounging. All three rows differ from
idle. This investigation found no missing asset for the reported actions.

Both new driver tests failed with the old command ordering and passed with
the fix. A minimal macOS Swift package compiled the production driver and
ran 30 passing tests covering command delivery, engine, sprites, and seat.
Swift source parsing, design lint, and `git diff --check` passed. The iOS
app build and on-device popover playback remain to be verified during
integration.

After #139 merged, the pet fix was integrated with main at d1516955.
The production driver and its tests are identical to the reviewed 6917de2e
revision. The coordinator reran the 30 focused host tests with no failures,
parsed the changed Swift sources and passed design lint. The earlier hosted
iOS build and tests passed on the pet branch. The integrated head must pass
PR checks before merge. Playback on an installed iPhone remains outstanding.
