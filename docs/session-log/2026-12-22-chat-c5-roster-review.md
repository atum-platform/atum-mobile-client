# C5 native roster review

Reviewed REQ-CHAT-NATIVE-ELEMENTX-CUT-50-01 at `3076f583` against `0b5468ee`.
The native room list still drives membership and updates. The pinned SDK
(`b76612d8`) omits event IDs, extension keys and shields from remote latest
events. A typed message alone cannot rule out a transcript or learning sidecar.
Use the cached, validated entry for an unchanged summary. New remote bodies
require a one-shot local reset before publication. Outside the 15 eligible
rooms, the last safe preview can remain stale or empty. Local echoes and
undecryptable placeholders still take the direct path. No back-pagination
or persistent roster timeline listeners are added.

Protected and unknown rooms reject sent-in-clear items and unshielded retained
previews. Room metadata only retains positive encryption evidence. The display
handoff checks the account, and the snapshot schema advances to 2 to discard
potentially unsafe older cached previews before first paint. A cold launch
after upgrade must repopulate the list.

Cancellation holds each of four slots until the SDK returns. Room refresh,
eligibility changes, chat attachment, background, lost sync and teardown fence
stale results. The open conversation owns timeline creation. A temporary reset
listener cancels its own handle and waits at most two seconds after registration.
The shared HTTP transport rechecks authority at dispatch and refuses redirects.
It surfaces redirects as transport errors and limits responses to 4 MiB.

Swift 6 type checking exposed lost tuple labels in the bot account-data read.
The focused check used the pinned SDK declarations and isolated app dependencies
for the listener, projection, transport and roster test call sites. SwiftPM
tests, Swift 6 parsing, design lint, public guard and script tests are the local
checks. Full iOS compilation and device latency measurements remain separate
release checks. No push, PR or CI in this review.
