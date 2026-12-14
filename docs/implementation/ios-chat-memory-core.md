# iOS chat memory core

The account-scoped store uses the existing native JSON decoder and authenticated
transport for `atum.chat-memory/1`. The 51 shared fixtures (26 accepted, 25
rejected) were compared field by field with the frozen protocol at
`5308de27b6d450bb9efda352bd009010e5681f62`. Both source hashes matched.

## Ordering and send decisions

- A protected send needs a fresh single-room GET for the intended generation.
  A later observation of lost capability, ineligibility or an uncertain OFF
  can veto a delayed response even at the same generation. Keep routing sends
  through the gate while excluded or awaiting the outcome of ON, including
  when the badge has disappeared.
- A background GET cannot identify the writer of a generation. Keep the
  pending PUT for exact replay. Its stored result identifies the original
  generation for queued messages. Preserve any same-generation read that
  already observed a change in enforcement or eligibility.
- Higher room generations win. For two list snapshots at the same generation,
  the higher server revision takes precedence over request order. Single-room
  reads carry no list revision.

Three regression tests reproduced the ordering and replay failures before
the fix. All 22 chat memory tests passed afterward with complete Swift
concurrency checking. The composer integration must retain the account, room
and intended generation of each queued message and hold it on any failed
authorization.
